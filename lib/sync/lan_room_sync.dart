import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../core/models/song.dart';
import '../lounge/lounge_models.dart';
import '../lounge/queue_controller.dart';
import 'room_sync_protocol.dart';

class LanRoomSync {
  final QueueController _queueController;
  final Future<void> Function(QueueCommandPlan plan) _onExecutePlan;
  final bool Function()? _isTvPlaying;
  final int _discoveryPort;
  final String _clientId;
  final bool _enableUdp;
  final InternetAddress? _bindAddress;
  final Duration _discoveryTimeout;
  final Duration _reelectDelay;

  String? _screenId;
  String? _tvName;
  String? _directHostAddress;
  int? _directHostPort;
  bool _running = false;
  bool _disposed = false;
  bool _isHost = false;
  int _startedAtMs = 0;
  int _generation = 0;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  final Set<WebSocket> _peers = {};
  final Map<WebSocket, String> _peerIds = {};

  WebSocket? _hostSocket;
  StreamSubscription<dynamic>? _hostSub;
  Timer? _reelectTimer;

  Future<void> _mutationChain = Future<void>.value();

  LanRoomSync({
    required QueueController queueController,
    required Future<void> Function(QueueCommandPlan plan) onExecutePlan,
    bool Function()? isTvPlaying,
    int discoveryPort = defaultRoomDiscoveryPort,
    String? clientId,
    bool enableUdp = true,
    InternetAddress? bindAddress,
    Duration discoveryTimeout = const Duration(milliseconds: 400),
    Duration reelectDelay = const Duration(milliseconds: 1500),
  })  : _queueController = queueController,
        _onExecutePlan = onExecutePlan,
        _isTvPlaying = isTvPlaying,
        _discoveryPort = discoveryPort,
        _clientId = clientId ?? _generateClientId(),
        _enableUdp = enableUdp,
        _bindAddress = bindAddress,
        _discoveryTimeout = discoveryTimeout,
        _reelectDelay = reelectDelay;

  static String _generateClientId() {
    final rng = Random();
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final suffix = rng.nextInt(1 << 20).toRadixString(36).padLeft(4, '0');
    return 'c-$ts-$suffix';
  }

  bool get isHost => _isHost;

  int get peerCount =>
      _isHost ? _peers.length : _queueController.snapshot.peerCount;

  int? get hostPort => _httpServer?.port;

  String get syncMode => _queueController.snapshot.syncMode;

  String get clientId => _clientId;

  String? get screenId => _screenId;

  Future<void> start({
    required String screenId,
    String? tvName,
    String? directHostAddress,
    int? directHostPort,
  }) async {
    if (_disposed) {
      throw StateError('LanRoomSync has already been disposed');
    }

    await stop();

    final gen = _generation;
    _screenId = screenId;
    _tvName = tvName;
    _directHostAddress = directHostAddress;
    _directHostPort = directHostPort;
    _running = true;

    if (directHostAddress != null && directHostPort != null) {
      await _connectAsPeer(directHostAddress, directHostPort, gen);
      return;
    }

    if (_enableUdp) {
      final beacon = await _discoverHost(screenId);
      if (_disposed || !_running || gen != _generation) return;
      if (beacon != null &&
          beacon.hostAddress != null &&
          beacon.hostAddress!.isNotEmpty) {
        try {
          await _connectAsPeer(beacon.hostAddress!, beacon.wsPort, gen);
          return;
        } catch (_) {
          if (_disposed || !_running || gen != _generation) return;
        }
      }
    }

    await _startAsHost(gen);
  }

  Future<RoomBeacon?> _discoverHost(String screenId) async {
    RawDatagramSocket? probeSocket;
    final beacons = <RoomBeacon>[];
    try {
      probeSocket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      probeSocket.broadcastEnabled = true;

      final sub = probeSocket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final datagram = probeSocket?.receive();
        if (datagram == null) return;
        final text = utf8.decode(datagram.data, allowMalformed: true);
        final beacon = parseBeacon(
          text,
          hostAddress: datagram.address.address,
        );
        if (beacon != null &&
            beacon.screenId == screenId &&
            beacon.hostId != _clientId) {
          beacons.add(beacon);
        }
      });

    final targets = await _broadcastTargets();
      final payload = utf8.encode(encodeProbe(screenId));
      for (final dst in targets) {
        try {
          probeSocket.send(payload, dst, _discoveryPort);
        } catch (_) {}
      }

      await Future<void>.delayed(_discoveryTimeout);
      await sub.cancel();
    } catch (_) {
      return null;
    } finally {
      probeSocket?.close();
    }

    if (beacons.isEmpty) return null;
    beacons.sort((a, b) {
      final cmp = a.startedAtMs.compareTo(b.startedAtMs);
      if (cmp != 0) return cmp;
      return a.hostId.compareTo(b.hostId);
    });
    return beacons.first;
  }

  Future<void> _startAsHost(int gen) async {
    final server = await HttpServer.bind(
      _bindAddress ?? InternetAddress.anyIPv4,
      0,
    );
    if (_disposed || !_running || gen != _generation) {
      await server.close(force: true);
      return;
    }

    _httpServer = server;
    _isHost = true;
    _startedAtMs = DateTime.now().millisecondsSinceEpoch;

    _queueController.updateSyncMetadata(
      syncMode: 'lan_host',
      peerCount: 0,
      isHost: true,
    );

    server.listen(
      (HttpRequest request) async {
        if (_disposed || !_running || gen != _generation) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          await request.response.close();
          return;
        }
        if (request.uri.path == '/room' &&
            WebSocketTransformer.isUpgradeRequest(request)) {
          try {
            final ws = await WebSocketTransformer.upgrade(request);
            _handleIncomingPeer(ws, gen);
          } catch (_) {
            // Connection closed before upgrade completed.
          }
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      },
      onError: (_) {},
    );

    if (_enableUdp) {
      await _startUdpResponder(gen);
    }
  }

  Future<void> _startUdpResponder(int gen) async {
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _discoveryPort,
        reuseAddress: true,
      );
      if (_disposed || !_running || gen != _generation) {
        socket.close();
        return;
      }
      _udpSocket = socket;
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          if (_disposed || !_running || gen != _generation || !_isHost) return;
          final datagram = socket.receive();
          if (datagram == null) return;
          final text = utf8.decode(datagram.data, allowMalformed: true);
          if (isTvDiscoverProbe(text)) {
            final currentScreenId = _screenId;
            if (currentScreenId != null && currentScreenId.isNotEmpty) {
              socket.send(
                utf8.encode(
                  encodeTvShareBeacon(
                    currentScreenId,
                    _tvName ?? 'SmartTube TV',
                  ),
                ),
                datagram.address,
                datagram.port,
              );
            }
            return;
          }
          final probedScreenId = parseProbe(text);
          final port = _httpServer?.port;
          if (probedScreenId != null &&
              probedScreenId == _screenId &&
              port != null) {
            final beacon = RoomBeacon(
              screenId: probedScreenId,
              wsPort: port,
              hostId: _clientId,
              startedAtMs: _startedAtMs,
            );
            socket.send(
              utf8.encode(encodeBeacon(beacon)),
              datagram.address,
              datagram.port,
            );
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Gracefully continue as host without UDP responder if port unavailable.
    }
  }

  void _handleIncomingPeer(WebSocket ws, int gen) {
    if (_disposed || !_running || gen != _generation) {
      ws.close();
      return;
    }

    _peers.add(ws);
    _updateHostMetadata();

    _sendSafe(ws, encodeRoomMessage(RoomQueueSnapshotMessage(_queueController.snapshot)));
    _broadcastPeerCount();

    ws.listen(
      (data) {
        if (_disposed || !_running || gen != _generation) return;
        if (data is! String) return;
        final msg = decodeRoomMessage(data);
        if (msg == null) return;

        if (msg is RoomHelloMessage) {
          _peerIds[ws] = msg.clientId;
        } else if (msg is RoomMutationRequestMessage) {
          _runSerialized(() => _applyMutationOnHost(msg));
        }
      },
      onDone: () => _removePeer(ws, gen),
      onError: (_) => _removePeer(ws, gen),
      cancelOnError: true,
    );
  }

  void _removePeer(WebSocket ws, int gen) {
    final removed = _peers.remove(ws);
    _peerIds.remove(ws);
    if (!removed || _disposed || !_running || gen != _generation || !_isHost) {
      return;
    }
    _updateHostMetadata();
    _broadcastPeerCount();
  }

  void _updateHostMetadata() {
    _queueController.updateSyncMetadata(
      syncMode: 'lan_host',
      peerCount: _peers.length,
      isHost: true,
    );
  }

  Future<void> _connectAsPeer(String host, int port, int gen) async {
    final ws = await WebSocket.connect('ws://$host:$port/room');
    if (_disposed || !_running || gen != _generation) {
      await ws.close();
      return;
    }

    _isHost = false;
    _hostSocket = ws;
    _queueController.updateSyncMetadata(
      syncMode: 'lan_peer',
      isHost: false,
    );

    _sendSafe(
      ws,
      encodeRoomMessage(
        RoomHelloMessage(clientId: _clientId, screenId: _screenId ?? ''),
      ),
    );

    _hostSub = ws.listen(
      (data) {
        if (_disposed || !_running || gen != _generation) return;
        if (data is! String) return;
        final msg = decodeRoomMessage(data);
        if (msg == null) return;

        if (msg is RoomQueueSnapshotMessage) {
          _queueController.applyRemoteSnapshot(
            msg.snapshot,
            syncModeOverride: 'lan_peer',
            isHostOverride: false,
          );
        } else if (msg is RoomPeerCountMessage) {
          _queueController.updateSyncMetadata(
            syncMode: 'lan_peer',
            peerCount: msg.count,
            isHost: false,
          );
        }
      },
      onDone: () => _onHostDisconnected(gen),
      onError: (_) => _onHostDisconnected(gen),
      cancelOnError: true,
    );
  }

  void _onHostDisconnected(int gen) {
    if (_disposed || !_running || gen != _generation) return;
    _hostSocket = null;
    _hostSub = null;
    _scheduleReelect(gen);
  }

  void _scheduleReelect(int gen) {
    _reelectTimer?.cancel();
    if (_disposed || !_running || gen != _generation) return;

    _reelectTimer = Timer(_reelectDelay, () async {
      if (_disposed || !_running || gen != _generation) return;
      final sid = _screenId;
      if (sid == null) return;

      if (_directHostAddress != null && _directHostPort != null) {
        try {
          await _connectAsPeer(_directHostAddress!, _directHostPort!, gen);
          return;
        } catch (_) {
          if (_disposed || !_running || gen != _generation) return;
          await _startAsHost(gen);
          return;
        }
      }

      try {
        await start(screenId: sid);
      } catch (_) {
        // Stay ready for next retry or manual restart.
      }
    });
  }

  Future<void> _runSerialized(Future<void> Function() action) {
    final completer = Completer<void>();
    _mutationChain = _mutationChain.then((_) async {
      try {
        await action();
        if (!completer.isCompleted) completer.complete();
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<void> _applyMutationOnHost(RoomMutationRequestMessage req) async {
    QueueCommandPlan plan = QueueCommandPlan.none;

    switch (req.mutation) {
      case 'addSong':
        if (req.song == null) return;
        final playing = req.tvIsPlaying ?? _isTvPlaying?.call() ?? false;
        plan = _queueController.addSong(req.song!, tvIsPlaying: playing);
        break;
      case 'playNow':
        if (req.song == null) return;
        plan = _queueController.playNow(req.song!);
        break;
      case 'playNext':
        if (req.song == null) return;
        plan = _queueController.playNext(req.song!);
        break;
      case 'removeAt':
        if (req.index == null) return;
        plan = _queueController.removeAt(req.index!);
        break;
      case 'reorder':
        if (req.oldIndex == null || req.newIndex == null) return;
        plan = _queueController.reorder(req.oldIndex!, req.newIndex!);
        break;
      case 'jumpToIndex':
        if (req.index == null) return;
        plan = _queueController.jumpToIndex(req.index!);
        break;
      case 'next':
        plan = _queueController.next();
        break;
      case 'previous':
        plan = _queueController.previous();
        break;
      default:
        return;
    }

    _updateHostMetadata();
    try {
      if (plan.kind != QueueActionKind.none) {
        await _onExecutePlan(plan);
      }
    } finally {
      broadcastCurrentSnapshot();
    }
  }

  Future<void> _submitMutation(RoomMutationRequestMessage req) {
    if (_isHost) {
      return _runSerialized(() => _applyMutationOnHost(req));
    }

    final socket = _hostSocket;
    if (socket != null && socket.readyState == WebSocket.open) {
      _sendSafe(socket, encodeRoomMessage(req));
    }
    return Future<void>.value();
  }

  Future<void> submitAddSong(Song song, {required bool tvIsPlaying}) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'addSong',
        song: song,
        tvIsPlaying: tvIsPlaying,
      ));

  Future<void> submitPlayNow(Song song) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'playNow',
        song: song,
      ));

  Future<void> submitPlayNext(Song song) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'playNext',
        song: song,
      ));

  Future<void> submitRemoveAt(int index) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'removeAt',
        index: index,
      ));

  Future<void> submitReorder(int oldIndex, int newIndex) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'reorder',
        oldIndex: oldIndex,
        newIndex: newIndex,
      ));

  Future<void> submitJumpToIndex(int index) =>
      _submitMutation(RoomMutationRequestMessage(
        mutation: 'jumpToIndex',
        index: index,
      ));

  Future<void> submitNext() =>
      _submitMutation(const RoomMutationRequestMessage(mutation: 'next'));

  Future<void> submitPrevious() =>
      _submitMutation(const RoomMutationRequestMessage(mutation: 'previous'));

  void broadcastCurrentSnapshot() {
    if (!_isHost) return;
    _updateHostMetadata();
    final encoded =
        encodeRoomMessage(RoomQueueSnapshotMessage(_queueController.snapshot));
    for (final peer in List<WebSocket>.from(_peers)) {
      _sendSafe(peer, encoded);
    }
  }

  void _broadcastPeerCount() {
    if (!_isHost) return;
    final encoded = encodeRoomMessage(RoomPeerCountMessage(_peers.length));
    for (final peer in List<WebSocket>.from(_peers)) {
      _sendSafe(peer, encoded);
    }
  }

  void _sendSafe(WebSocket ws, String payload) {
    try {
      if (ws.readyState == WebSocket.open) {
        ws.add(payload);
      }
    } catch (_) {
      // Ignore send errors; onDone/onError will clean up dead sockets.
    }
  }

  Future<void> stop() async {
    _generation += 1;
    _running = false;
    _isHost = false;

    _reelectTimer?.cancel();
    _reelectTimer = null;

    final hostSub = _hostSub;
    _hostSub = null;
    if (hostSub != null) {
      await hostSub.cancel();
    }

    final hostSocket = _hostSocket;
    _hostSocket = null;
    if (hostSocket != null) {
      try {
        await hostSocket.close();
      } catch (_) {}
    }

    final peersToClose = List<WebSocket>.from(_peers);
    _peers.clear();
    _peerIds.clear();
    for (final peer in peersToClose) {
      try {
        await peer.close();
      } catch (_) {}
    }

    final udp = _udpSocket;
    _udpSocket = null;
    udp?.close();

    final server = _httpServer;
    _httpServer = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }

    _queueController.updateSyncMetadata(
      syncMode: 'local',
      peerCount: 0,
      isHost: true,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop();
  }

  /// Broadcasts a lightweight UDP probe to discover already-paired TVs shared
  /// by other YT-Control phones or PCs on the same Wi-Fi (zero 12-digit code!).
  static Future<List<PairedTv>> discoverNearbyTvs({
    Duration timeout = const Duration(milliseconds: 1600),
    int discoveryPort = defaultRoomDiscoveryPort,
    InternetAddress? probeAddress,
    bool earlyExitAfterHub = true,
    Duration hubGraceWindow = const Duration(milliseconds: 120),
  }) async {
    RawDatagramSocket? socket;
    final found = <String, PairedTv>{};
    final probeBytes = utf8.encode(tvDiscoverProbe);
    DateTime? firstHubSeenAt;

    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
        reuseAddress: true,
      );
      socket.broadcastEnabled = true;

      final sub = socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          while (true) {
            final datagram = socket?.receive();
            if (datagram == null) break;
            final text = utf8.decode(datagram.data, allowMalformed: true);
            final hubBeacon = parseTvHubBeacon(
              text,
              hostAddress: datagram.address.address,
            );
            if (hubBeacon != null) {
              firstHubSeenAt ??= DateTime.now();
              final key = hubBeacon.screenId.isNotEmpty
                  ? hubBeacon.screenId
                  : 'hub:${hubBeacon.hostAddress}:${hubBeacon.wsPort}';
              final existing = found[key];
              if (existing == null || !existing.hasHub) {
                found[key] = PairedTv(
                  screenId: hubBeacon.screenId,
                  loungeToken: '',
                  name: hubBeacon.name,
                  hubHost: hubBeacon.hostAddress,
                  hubPort: hubBeacon.wsPort,
                  lastConnectedAt: DateTime.now(),
                );
              }
              continue;
            }
            final beacon = parseTvShareBeacon(
              text,
              hostAddress: datagram.address.address,
            );
            if (beacon != null && !found.containsKey(beacon.screenId)) {
              found[beacon.screenId] = PairedTv(
                screenId: beacon.screenId,
                loungeToken: '',
                name: beacon.name,
                lastConnectedAt: DateTime.now(),
              );
            }
          }
        },
        onError: (_) {},
      );

      final targets = probeAddress != null
          ? <InternetAddress>[probeAddress]
          : await _broadcastTargets();

      void sendAll() {
        for (final dst in targets) {
          try {
            socket?.send(probeBytes, dst, discoveryPort);
          } catch (_) {}
        }
      }

      // Send multiple spaced bursts so Wi-Fi power-save phones catch at least one,
      // but return promptly once a TV Hub answers.
      final stepMs = timeout.inMilliseconds >= 1200 ? 350 : 200;
      final sw = Stopwatch()..start();
      var nextSendAt = Duration.zero;
      while (sw.elapsed < timeout) {
        if (sw.elapsed >= nextSendAt && firstHubSeenAt == null) {
          sendAll();
          nextSendAt = sw.elapsed + Duration(milliseconds: stepMs);
        }
        if (earlyExitAfterHub && firstHubSeenAt != null) {
          final elapsedSinceHub = DateTime.now().difference(firstHubSeenAt!);
          if (elapsedSinceHub >= hubGraceWindow) break;
        }
        final remaining = timeout - sw.elapsed;
        if (remaining <= Duration.zero) break;
        final sliceMs = (earlyExitAfterHub && firstHubSeenAt != null) ? 30 : 40;
        final wait = remaining.inMilliseconds < sliceMs
            ? remaining
            : Duration(milliseconds: sliceMs);
        await Future<void>.delayed(wait);
      }

      await sub.cancel();
    } catch (_) {
      return const [];
    } finally {
      socket?.close();
    }

    return List<PairedTv>.unmodifiable(found.values);
  }

  /// Collects `255.255.255.255` plus the `/24` directed broadcast address of
  /// every active non-loopback IPv4 interface so multi-NIC Windows PCs (WSL,
  /// VirtualBox, VPN, Wi-Fi) always probe the real LAN subnet.
  static Future<List<InternetAddress>> _broadcastTargets() async {
    final targets = <String, InternetAddress>{
      '255.255.255.255': InternetAddress('255.255.255.255'),
    };
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final parts = addr.address.split('.');
          if (parts.length == 4) {
            final bcast = '${parts[0]}.${parts[1]}.${parts[2]}.255';
            targets.putIfAbsent(bcast, () => InternetAddress(bcast));
          }
        }
      }
    } catch (_) {
      // Fall back to global broadcast address only.
    }
    return targets.values.toList();
  }
}

/// Lightweight UDP responder that advertises already-paired TVs (`screenId` +
/// name only; never leaks `loungeToken`) so other phones/PCs on the same Wi-Fi
/// can pair with 1 tap without typing the 12-digit TV code.
class LanTvShareResponder {
  final List<PairedTv> Function() _getSharedTvs;
  final int _discoveryPort;
  final InternetAddress? _bindAddress;
  RawDatagramSocket? _socket;
  bool _running = false;

  LanTvShareResponder({
    required List<PairedTv> Function() getSharedTvs,
    int discoveryPort = defaultRoomDiscoveryPort,
    InternetAddress? bindAddress,
  })  : _getSharedTvs = getSharedTvs,
        _discoveryPort = discoveryPort,
        _bindAddress = bindAddress;

  int? get boundPort => _socket?.port;

  Future<void> start() async {
    if (_running) return;
    try {
      final socket = await RawDatagramSocket.bind(
        _bindAddress ?? InternetAddress.anyIPv4,
        _discoveryPort,
        reuseAddress: true,
      );
      _socket = socket;
      _running = true;
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read || !_running) return;
          final datagram = socket.receive();
          if (datagram == null) return;
          final text = utf8.decode(datagram.data, allowMalformed: true);
          if (!isTvDiscoverProbe(text)) return;
          final tvs = _getSharedTvs();
          for (final tv in tvs) {
            if (tv.screenId.isEmpty) continue;
            socket.send(
              utf8.encode(encodeTvShareBeacon(tv.screenId, tv.name)),
              datagram.address,
              datagram.port,
            );
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Gracefully skip if UDP port is unavailable or already exclusively bound.
    }
  }

  Future<void> stop() async {
    _running = false;
    final socket = _socket;
    _socket = null;
    socket?.close();
  }
}
