import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../../core/models/song.dart';
import '../../core/services/youtube_search_service.dart';
import '../../lounge/lounge_models.dart';
import '../../lounge/queue_controller.dart';
import '../../lounge/youtube_lounge_client.dart';
import '../../sync/room_sync_protocol.dart';

const int defaultTvHubPort = 48723;

/// Pure-Dart local WebSocket + HTTP + UDP hub server that runs on the TV box.
///
/// Owns a single warm YouTube Lounge connection to SmartTube and authoritative
/// [QueueController] state, serializing mutations from all connected phones/PCs
/// through a FIFO chain and broadcasting synchronized snapshots to every client.
class TvHubServer {
  final int _port;
  final int _discoveryPort;
  final bool _enableUdp;
  final InternetAddress? _bindAddress;
  final YouTubeLoungeClient _lounge;
  final bool _ownsLounge;
  final QueueController _queue;
  final bool _ownsQueue;
  final YouTubeSearchService _search;
  final bool _ownsSearch;
  final Future<void> Function()? _onWakeSmartTube;
  final Future<int?> Function(int level)? _onSetLocalVolume;
  final Future<int?> Function()? _onGetLocalVolume;
  final void Function(PairedTv updatedTv)? _onSmartTubeUpdated;
  final Duration _wakeTimeout;
  final Duration _postWakeSettle;
  final Duration _playConfirmTimeout;
  final int _maxColdPlayRetries;
  final Duration _positionSyncInterval;
  Timer? _positionSyncTimer;
  Timer? _postActionSyncTimer;
  double? _localSeekOverride;
  DateTime? _localSeekHoldUntil;
  String? _localSeekVideoId;
  int _playAttemptId = 0;

  final StreamController<Map<String, dynamic>> _stateController =
      StreamController<Map<String, dynamic>>.broadcast();
  final Set<WebSocket> _wsClients = {};
  final Set<String> _hydratedVideoIds = {};

  String _tvName;
  PairedTv? _linkedTv;
  final TvCapabilities _capabilities = const TvCapabilities();
  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  StreamSubscription<LoungeEvent>? _loungeEventSub;
  StreamSubscription<RemoteConnectionState>? _loungeStateSub;
  StreamSubscription<PlaybackSnapshot>? _playbackSub;
  Future<void> _mutationChain = Future<void>.value();
  int? _localVolumeOverride;
  DateTime? _localVolumeUpdatedAt;
  bool _volumeInFlight = false;
  int? _pendingVolume;
  bool _running = false;
  bool _stopped = false;

  TvHubServer({
    String tvName = 'YT Karaoke TV',
    int port = defaultTvHubPort,
    int discoveryPort = defaultRoomDiscoveryPort,
    bool enableUdp = true,
    InternetAddress? bindAddress,
    YouTubeLoungeClient? loungeClient,
    QueueController? queueController,
    YouTubeSearchService? searchService,
    Future<void> Function()? onWakeSmartTube,
    Future<int?> Function(int level)? onSetLocalVolume,
    Future<int?> Function()? onGetLocalVolume,
    void Function(PairedTv updatedTv)? onSmartTubeUpdated,
    Duration wakeTimeout = const Duration(seconds: 8),
    Duration postWakeSettle = const Duration(milliseconds: 1500),
    Duration playConfirmTimeout = const Duration(milliseconds: 2200),
    int maxColdPlayRetries = 2,
    Duration positionSyncInterval = const Duration(seconds: 4),
  })  : _tvName = tvName.trim().isEmpty ? 'YT Karaoke TV' : tvName.trim(),
        _port = port,
        _discoveryPort = discoveryPort,
        _enableUdp = enableUdp,
        _bindAddress = bindAddress,
        _lounge = loungeClient ?? YouTubeLoungeClient(),
        _ownsLounge = loungeClient == null,
        _queue = queueController ?? QueueController(),
        _ownsQueue = queueController == null,
        _search = searchService ?? YouTubeSearchService(),
        _ownsSearch = searchService == null,
        _onWakeSmartTube = onWakeSmartTube,
        _onSetLocalVolume = onSetLocalVolume,
        _onGetLocalVolume = onGetLocalVolume,
        _onSmartTubeUpdated = onSmartTubeUpdated,
        _wakeTimeout = wakeTimeout,
        _postWakeSettle = postWakeSettle,
        _playConfirmTimeout = playConfirmTimeout,
        _maxColdPlayRetries = maxColdPlayRetries,
        _positionSyncInterval = positionSyncInterval;

  PlaybackSnapshot _effectivePlaybackSnapshot() {
    final now = DateTime.now();
    final base = _lounge.playbackSnapshot;
    var effectivePos = base.interpolatedPosition(now);
    final seekOverride = _localSeekOverride;
    final seekUntil = _localSeekHoldUntil;
    if (seekOverride != null &&
        seekUntil != null &&
        now.isBefore(seekUntil) &&
        base.videoId == _localSeekVideoId) {
      if ((effectivePos - seekOverride).abs() <= 3.0) {
        _localSeekOverride = null;
        _localSeekHoldUntil = null;
      } else {
        effectivePos = seekOverride;
      }
    }
    final override = _localVolumeOverride;
    if (override == null) {
      return base.copyWith(positionSeconds: effectivePos, updatedAt: now);
    }
    return base.copyWith(
      positionSeconds: effectivePos,
      updatedAt: now,
      volume: override,
      muted: override == 0,
    );
  }

  int? get boundPort => _httpServer?.port;
  int get clientCount => _wsClients.length;
  String get tvName => _tvName;
  PairedTv? get linkedSmartTube => _linkedTv;
  RemoteConnectionState get loungeState => _lounge.connectionState;
  PlaybackSnapshot get playbackSnapshot => _effectivePlaybackSnapshot();
  QueueSnapshot get queueSnapshot => _queue.snapshot;
  Stream<Map<String, dynamic>> get stateStream => _stateController.stream;

  Future<int> start() async {
    if (_running && _httpServer != null) {
      return _httpServer!.port;
    }
    if (_stopped) {
      throw StateError('TvHubServer has already been stopped');
    }

    final host = _bindAddress ?? InternetAddress.anyIPv4;
    HttpServer server;
    try {
      server = await HttpServer.bind(host, _port);
    } on SocketException {
      if (_port == 0) rethrow;
      server = await HttpServer.bind(host, 0);
    }

    _httpServer = server;
    _running = true;

    _queue.updateSyncMetadata(
      syncMode: 'tv_hub',
      peerCount: _wsClients.length,
      isHost: true,
    );

    _loungeEventSub = _lounge.events.listen(_handleLoungeEvent);
    _loungeStateSub = _lounge.connectionStates.listen((_) => _broadcastState());
    _playbackSub = _lounge.playbackSnapshots.listen((_) => _broadcastState());

    server.listen(
      _handleHttpRequest,
      onError: (_) {},
    );

    if (_enableUdp) {
      await _startUdpResponder(server.port);
    }

    if (_positionSyncInterval > Duration.zero) {
      _positionSyncTimer = Timer.periodic(_positionSyncInterval, (_) {
        if (_stopped || _wsClients.isEmpty) return;
        if (_lounge.connectionState != RemoteConnectionState.connected) return;
        final state = _lounge.playbackSnapshot.state;
        if (state == LoungePlaybackState.playing ||
            state == LoungePlaybackState.buffering) {
          unawaited(_lounge.getNowPlaying());
        }
      });
    }

    final getter = _onGetLocalVolume;
    if (getter != null) {
      unawaited(
        getter().then((vol) {
          if (_stopped || vol == null || _localVolumeOverride != null) return;
          _localVolumeOverride = vol.clamp(0, 100);
          _localVolumeUpdatedAt = DateTime.now();
          _broadcastState();
        }).catchError((_) {}),
      );
    }

    _broadcastState();
    return server.port;
  }

  Future<void> _startUdpResponder(int wsPort) async {
    try {
      final socket = await RawDatagramSocket.bind(
        _bindAddress ?? InternetAddress.anyIPv4,
        _discoveryPort,
        reuseAddress: true,
      );
      if (!_running || _stopped) {
        socket.close();
        return;
      }
      _udpSocket = socket;
      socket.listen(
        (event) {
          if (event != RawSocketEvent.read || !_running || _stopped) return;
          while (true) {
            final datagram = socket.receive();
            if (datagram == null) break;
            final text = utf8.decode(datagram.data, allowMalformed: true);
            if (!isTvDiscoverProbe(text)) continue;
            final beacon = encodeTvHubBeacon(
              screenId: _linkedTv?.screenId ?? '',
              name: _tvName,
              wsPort: wsPort,
            );
            socket.send(
              utf8.encode(beacon),
              datagram.address,
              datagram.port,
            );
          }
        },
        onError: (_) {},
      );
    } catch (_) {
      // Continue serving HTTP/WS even if UDP discovery port is unavailable.
    }
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    if (!_running || _stopped) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }

    final path = request.uri.path;
    if (request.method == 'GET' && path == '/api/health') {
      final payload = jsonEncode({
        'ok': true,
        'mode': 'tv_hub',
        'tvName': _tvName,
        'screenId': _linkedTv?.screenId ?? '',
        'loungeConnected':
            _lounge.connectionState == RemoteConnectionState.connected,
        'clients': _wsClients.length,
      });
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(payload);
      await request.response.close();
      return;
    }

    if (request.method == 'GET' &&
        path == '/hub' &&
        WebSocketTransformer.isUpgradeRequest(request)) {
      try {
        final ws = await WebSocketTransformer.upgrade(request);
        _handleWsClient(ws);
      } catch (_) {
        // Ignore aborted upgrades.
      }
      return;
    }

    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  void _schedulePostActionSync() {
    if (_positionSyncInterval <= Duration.zero || _stopped) return;
    _postActionSyncTimer?.cancel();
    _postActionSyncTimer = Timer(const Duration(milliseconds: 750), () {
      if (_stopped ||
          _lounge.connectionState != RemoteConnectionState.connected) {
        return;
      }
      unawaited(_lounge.getNowPlaying());
    });
  }

  void _handleWsClient(WebSocket ws) {
    if (!_running || _stopped) {
      ws.close();
      return;
    }

    ws.pingInterval = const Duration(seconds: 5);
    _wsClients.add(ws);
    _queue.updateSyncMetadata(
      syncMode: 'tv_hub',
      peerCount: _wsClients.length,
      isHost: true,
    );
    _broadcastState();

    ws.listen(
      (data) {
        if (!_running || _stopped || data is! String) return;
        _handleIncomingWsMessage(ws, data);
      },
      onDone: () => _removeWsClient(ws),
      onError: (_) => _removeWsClient(ws),
      cancelOnError: true,
    );
  }

  void _removeWsClient(WebSocket ws) {
    if (!_wsClients.remove(ws)) return;
    if (!_running || _stopped) return;
    _queue.updateSyncMetadata(
      syncMode: 'tv_hub',
      peerCount: _wsClients.length,
      isHost: true,
    );
    _broadcastState();
  }

  void _handleIncomingWsMessage(WebSocket ws, String raw) {
    dynamic decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final map = Map<String, dynamic>.from(decoded);
    final type = map['type'];

    if (type == 'ping') {
      try {
        if (ws.readyState == WebSocket.open) {
          ws.add(jsonEncode({
            'type': 'pong',
            'ts': DateTime.now().millisecondsSinceEpoch,
          }));
        }
      } catch (_) {}
      return;
    }

    if (type == 'queue') {
      _runSerialized(() => _handleQueueMessage(map));
    } else if (type == 'command') {
      _handleCommandMessage(map);
    }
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

  Song? _parseSong(dynamic raw) {
    if (raw is! Map) return null;
    try {
      return Song.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  int? _parseInt(dynamic raw) => raw is num ? raw.toInt() : null;

  Future<void> _handleQueueMessage(Map<String, dynamic> map) async {
    final action = map['action'];
    if (action is! String) return;

    QueueCommandPlan plan = QueueCommandPlan.none;

    switch (action) {
      case 'playNow':
        final song = _parseSong(map['song']);
        if (song == null) return;
        plan = _queue.playNow(song);
        break;
      case 'add':
        final song = _parseSong(map['song']);
        if (song == null) return;
        final tvIsPlaying = map['tvIsPlaying'] is bool
            ? map['tvIsPlaying'] as bool
            : _lounge.playbackSnapshot.isActivePlayback;
        plan = _queue.addSong(song, tvIsPlaying: tvIsPlaying);
        break;
      case 'playNext':
        final song = _parseSong(map['song']);
        if (song == null) return;
        plan = _queue.playNext(song);
        break;
      case 'remove':
        final index = _parseInt(map['index']);
        if (index == null) return;
        plan = _queue.removeAt(index);
        break;
      case 'reorder':
        final oldIndex = _parseInt(map['oldIndex']);
        final newIndex = _parseInt(map['newIndex']);
        if (oldIndex == null || newIndex == null) return;
        plan = _queue.reorder(oldIndex, newIndex);
        break;
      case 'jump':
        final index = _parseInt(map['index']);
        if (index == null) return;
        plan = _queue.jumpToIndex(index);
        break;
      default:
        return;
    }

    // Broadcast queue mutation immediately (< 15ms) before awaiting TV wake/Lounge.
    _broadcastState();
    try {
      await _executePlan(plan);
    } finally {
      _broadcastState();
    }
  }

  void _handleCommandMessage(Map<String, dynamic> map) {
    final action = map['action'];
    if (action is! String) return;

    switch (action) {
      case 'play':
        _runSerialized(() async {
          try {
            final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
            if (_lounge.connectionState != RemoteConnectionState.connected ||
                !wasPlaying) {
              final wakeRes = await _ensureSmartTubeReady();
              if (_queue.snapshot.items.isNotEmpty) {
                await _playCurrentQueueOnLounge(
                  didWake: wakeRes.didWake,
                  wasAlreadyPlaying: wasPlaying,
                );
              } else {
                await _lounge.play();
              }
            } else {
              await _lounge.play();
            }
            _schedulePostActionSync();
          } finally {
            _broadcastState();
          }
        });
        break;
      case 'pause':
        _playAttemptId++;
        unawaited(_lounge.pause());
        _schedulePostActionSync();
        break;
      case 'next':
        _runSerialized(() async {
          final plan = _queue.next();
          _broadcastState();
          try {
            await _executePlan(plan);
            _schedulePostActionSync();
          } finally {
            _broadcastState();
          }
        });
        break;
      case 'previous':
        _runSerialized(() async {
          final plan = _queue.previous();
          _broadcastState();
          try {
            await _executePlan(plan);
            _schedulePostActionSync();
          } finally {
            _broadcastState();
          }
        });
        break;
      case 'seekTo':
        final seconds = map['seconds'];
        if (seconds is num) {
          final target = math.max(0.0, seconds.toDouble());
          _localSeekOverride = target;
          _localSeekVideoId = _lounge.playbackSnapshot.videoId;
          _localSeekHoldUntil =
              DateTime.now().add(const Duration(milliseconds: 1500));
          _broadcastState();
          unawaited(_lounge.seekTo(target));
          _schedulePostActionSync();
        }
        break;
      case 'setVolume':
        final level = map['level'];
        if (level is num) {
          final target = level.round().clamp(0, 100);
          _localVolumeOverride = target;
          _localVolumeUpdatedAt = DateTime.now();
          _broadcastState();
          unawaited(_enqueueVolume(target));
        }
        break;
    }
  }

  Future<void> _enqueueVolume(int target) async {
    _pendingVolume = target;
    if (_volumeInFlight) return;
    _volumeInFlight = true;
    try {
      while (!_stopped && _pendingVolume != null) {
        final next = _pendingVolume!;
        _pendingVolume = null;
        final localSetter = _onSetLocalVolume;
        if (localSetter != null) {
          try {
            final applied = await localSetter(next);
            if (applied != null) {
              _localVolumeOverride = applied.clamp(0, 100);
              _localVolumeUpdatedAt = DateTime.now();
              _broadcastState();
              continue;
            }
          } catch (_) {
            // Fall through to Lounge setVolume on local failure.
          }
        }
        await _lounge.setVolume(next);
      }
    } finally {
      _volumeInFlight = false;
    }
  }

  Future<({bool ready, bool didWake})> _ensureSmartTubeReady() async {
    if (_stopped) return (ready: false, didWake: false);
    if (_lounge.connectionState == RemoteConnectionState.connected &&
        _lounge.isBound) {
      return (ready: true, didWake: false);
    }

    final linked = _linkedTv;
    if (linked != null && !_lounge.isBound) {
      unawaited(connectSmartTube(linked));
    }

    final wake = _onWakeSmartTube;
    if (wake != null) {
      try {
        await wake();
      } catch (_) {}
    }

    if (_lounge.connectionState != RemoteConnectionState.connected ||
        !_lounge.isBound) {
      try {
        await _lounge.connectionStates
            .firstWhere(
              (s) => s == RemoteConnectionState.connected && _lounge.isBound,
            )
            .timeout(_wakeTimeout);
      } catch (_) {
        // Timeout or closed stream; fall through to current status check.
      }
    }

    final ready = _lounge.connectionState == RemoteConnectionState.connected &&
        _lounge.isBound;
    if (ready && !_stopped && _postWakeSettle > Duration.zero) {
      await Future<void>.delayed(_postWakeSettle);
    }
    return (ready: ready && !_stopped, didWake: true);
  }

  Future<void> _sendSetPlaylistWithConfirm({
    required String videoId,
    required int currentIndex,
    required List<String> videoIds,
    required bool didWake,
    required bool wasAlreadyPlaying,
  }) async {
    final normalizedIndex = currentIndex < 0 ? 0 : currentIndex;
    final attemptId = ++_playAttemptId;
    await _lounge.setPlaylist(
      videoId: videoId,
      currentIndex: normalizedIndex,
      videoIds: videoIds,
    );
    if (!_stopped &&
        (didWake || !wasAlreadyPlaying) &&
        _maxColdPlayRetries > 0 &&
        _playConfirmTimeout > Duration.zero) {
      unawaited(
        _confirmPlaybackOrRetry(
          attemptId: attemptId,
          videoId: videoId,
          currentIndex: normalizedIndex,
          videoIds: videoIds,
          alreadyWoke: didWake,
        ),
      );
    }
  }

  Future<void> _confirmPlaybackOrRetry({
    required int attemptId,
    required String videoId,
    required int currentIndex,
    required List<String> videoIds,
    required bool alreadyWoke,
  }) async {
    bool isTargetActive(PlaybackSnapshot s) =>
        s.videoId == videoId &&
        (s.state == LoungePlaybackState.playing ||
            s.state == LoungePlaybackState.buffering);

    var woke = alreadyWoke;
    for (var retry = 0; retry < _maxColdPlayRetries; retry++) {
      if (_stopped ||
          _playAttemptId != attemptId ||
          isTargetActive(_lounge.playbackSnapshot)) {
        return;
      }
      try {
        await _lounge.playbackSnapshots
            .firstWhere(isTargetActive)
            .timeout(_playConfirmTimeout);
      } catch (_) {
        // Timeout or closed stream — re-check state below.
      }
      if (_stopped ||
          _playAttemptId != attemptId ||
          isTargetActive(_lounge.playbackSnapshot)) {
        return;
      }
      if (!woke) {
        final wake = _onWakeSmartTube;
        if (wake != null) {
          try {
            await wake();
          } catch (_) {}
        }
        woke = true;
        if (!_stopped && _postWakeSettle > Duration.zero) {
          await Future<void>.delayed(_postWakeSettle);
        }
      }
      if (_stopped ||
          _playAttemptId != attemptId ||
          isTargetActive(_lounge.playbackSnapshot)) {
        return;
      }
      await _lounge.setPlaylist(
        videoId: videoId,
        currentIndex: currentIndex,
        videoIds: videoIds,
      );
    }
  }

  Future<void> _playCurrentQueueOnLounge({
    required bool didWake,
    required bool wasAlreadyPlaying,
  }) async {
    final snapshot = _queue.snapshot;
    if (snapshot.items.isEmpty) return;
    final idx = (snapshot.currentIndex >= 0 &&
            snapshot.currentIndex < snapshot.items.length)
        ? snapshot.currentIndex
        : 0;
    final song = snapshot.items[idx];
    final ids = snapshot.items.map((s) => s.videoId).toList();
    await _sendSetPlaylistWithConfirm(
      videoId: song.videoId,
      currentIndex: idx,
      videoIds: ids,
      didWake: didWake,
      wasAlreadyPlaying: wasAlreadyPlaying,
    );
  }

  Future<void> _executePlan(QueueCommandPlan plan) async {
    switch (plan.kind) {
      case QueueActionKind.setPlaylist:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
        final wakeRes = await _ensureSmartTubeReady();
        await _sendSetPlaylistWithConfirm(
          videoId: videoId,
          currentIndex: plan.currentIndex,
          videoIds: plan.videoIds,
          didWake: wakeRes.didWake,
          wasAlreadyPlaying: wasPlaying,
        );
        break;
      case QueueActionKind.addVideo:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
        if (_lounge.connectionState != RemoteConnectionState.connected ||
            !_lounge.isBound) {
          final wakeRes = await _ensureSmartTubeReady();
          if (!_lounge.playbackSnapshot.isActivePlayback &&
              _queue.snapshot.items.isNotEmpty) {
            await _playCurrentQueueOnLounge(
              didWake: wakeRes.didWake,
              wasAlreadyPlaying: wasPlaying,
            );
          } else {
            await _lounge.addVideo(videoId);
          }
        } else if (!wasPlaying && _queue.snapshot.items.length == 1) {
          await _playCurrentQueueOnLounge(
            didWake: false,
            wasAlreadyPlaying: false,
          );
        } else {
          await _lounge.addVideo(videoId);
        }
        break;
      case QueueActionKind.insertVideo:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
        if (_lounge.connectionState != RemoteConnectionState.connected ||
            !_lounge.isBound) {
          final wakeRes = await _ensureSmartTubeReady();
          if (!_lounge.playbackSnapshot.isActivePlayback &&
              _queue.snapshot.items.isNotEmpty) {
            await _playCurrentQueueOnLounge(
              didWake: wakeRes.didWake,
              wasAlreadyPlaying: wasPlaying,
            );
          } else {
            await _lounge.insertVideo(videoId);
          }
        } else if (!wasPlaying && _queue.snapshot.items.length == 1) {
          await _playCurrentQueueOnLounge(
            didWake: false,
            wasAlreadyPlaying: false,
          );
        } else {
          await _lounge.insertVideo(videoId);
        }
        break;
      case QueueActionKind.removeVideo:
        if (plan.videoId != null && plan.videoId!.isNotEmpty) {
          await _lounge.removeVideo(plan.videoId!);
        }
        break;
      case QueueActionKind.next:
        final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
        if (_lounge.connectionState != RemoteConnectionState.connected ||
            !wasPlaying) {
          final wakeRes = await _ensureSmartTubeReady();
          final videoId = plan.videoId;
          if (videoId != null && videoId.isNotEmpty) {
            await _sendSetPlaylistWithConfirm(
              videoId: videoId,
              currentIndex: plan.currentIndex,
              videoIds: plan.videoIds,
              didWake: wakeRes.didWake,
              wasAlreadyPlaying: wasPlaying,
            );
          } else {
            await _lounge.next();
          }
        } else {
          await _lounge.next();
        }
        break;
      case QueueActionKind.previous:
        final wasPlaying = _lounge.playbackSnapshot.isActivePlayback;
        if (_lounge.connectionState != RemoteConnectionState.connected ||
            !wasPlaying) {
          final wakeRes = await _ensureSmartTubeReady();
          final videoId = plan.videoId;
          if (videoId != null && videoId.isNotEmpty) {
            await _sendSetPlaylistWithConfirm(
              videoId: videoId,
              currentIndex: plan.currentIndex,
              videoIds: plan.videoIds,
              didWake: wakeRes.didWake,
              wasAlreadyPlaying: wasPlaying,
            );
          } else {
            await _lounge.previous();
          }
        } else {
          await _lounge.previous();
        }
        break;
      case QueueActionKind.none:
        break;
    }
  }

  void _handleLoungeEvent(LoungeEvent event) {
    if (_stopped) return;
    if (event is NowPlayingEvent) {
      final videoId = event.videoId;
      if (videoId != null && videoId.isNotEmpty) {
        _queue.onTvNowPlaying(videoId);
        unawaited(_hydrateVideoIfNeeded(videoId));
        _broadcastState();
      }
    } else if (event is PlaylistModifiedEvent) {
      final videoId = event.videoId;
      if (videoId != null && videoId.isNotEmpty) {
        _queue.onTvNowPlaying(videoId);
        unawaited(_hydrateVideoIfNeeded(videoId));
        _broadcastState();
      }
    } else if (event is VolumeChangedEvent) {
      final updatedAt = _localVolumeUpdatedAt;
      if (updatedAt == null ||
          DateTime.now().difference(updatedAt) >
              const Duration(milliseconds: 1500)) {
        _localVolumeOverride = event.volume.clamp(0, 100);
        _broadcastState();
      }
    }
  }

  Future<void> _hydrateVideoIfNeeded(String videoId) async {
    if (_stopped || !_hydratedVideoIds.add(videoId)) return;
    try {
      final song = await _search.getVideoById(videoId);
      if (song == null || _stopped) return;
      _queue.onTvNowPlaying(videoId, hydratedSong: song);
      _broadcastState();
    } catch (_) {
      // Non-fatal metadata enrichment failure.
    }
  }

  Future<void> updateTvName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == _tvName) return;
    _tvName = trimmed;
    _broadcastState();
  }

  Future<PairedTv> linkSmartTubeWithCode(String code) async {
    final tv = await _lounge.pairWithCode(code);
    await connectSmartTube(tv);
    final linked = _linkedTv ?? tv;
    _onSmartTubeUpdated?.call(linked);
    return linked;
  }

  Future<bool> connectSmartTube(PairedTv tv) async {
    _linkedTv = tv;
    _broadcastState();
    final ok = await _lounge.connect(
      tv,
      onTokenRefreshed: (updated) {
        _linkedTv = updated;
        _onSmartTubeUpdated?.call(updated);
        _broadcastState();
      },
    );
    _broadcastState();
    return ok;
  }

  Future<bool> connectSmartTubeByScreenId(
    String screenId, {
    String? name,
  }) async {
    final token = await _lounge.refreshLoungeToken(screenId);
    final tv = PairedTv(
      screenId: screenId,
      loungeToken: token,
      name: (name != null && name.trim().isNotEmpty) ? name.trim() : _tvName,
      lastConnectedAt: DateTime.now(),
    );
    final ok = await connectSmartTube(tv);
    if (ok) {
      _onSmartTubeUpdated?.call(_linkedTv ?? tv);
    }
    return ok;
  }

  Future<void> disconnectSmartTube() async {
    await _lounge.disconnect();
    _broadcastState();
  }

  Map<String, dynamic> _buildStatePayload() {
    _queue.updateSyncMetadata(
      syncMode: 'tv_hub',
      peerCount: _wsClients.length,
      isHost: true,
    );
    return {
      'type': 'state',
      'tvName': _tvName,
      'screenId': _linkedTv?.screenId ?? '',
      'loungeConnected':
          _lounge.connectionState == RemoteConnectionState.connected,
      'connectionState': _lounge.connectionState.name,
      'playbackSnapshot': _effectivePlaybackSnapshot().toJson(),
      'queueSnapshot': _queue.snapshot.toJson(),
      'capabilities': _capabilities.toJson(),
      'clientCount': _wsClients.length,
      'activeTv': _linkedTv?.toJson(),
    };
  }

  void _broadcastState() {
    if (_stopped) return;
    final payload = _buildStatePayload();
    if (!_stateController.isClosed) {
      _stateController.add(payload);
    }
    if (_wsClients.isEmpty) return;
    final encoded = jsonEncode(payload);
    for (final ws in List<WebSocket>.from(_wsClients)) {
      try {
        if (ws.readyState == WebSocket.open) {
          ws.add(encoded);
        }
      } catch (_) {
        // Ignore send errors; onDone/onError removes dead sockets.
      }
    }
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    _running = false;
    _playAttemptId++;
    _positionSyncTimer?.cancel();
    _positionSyncTimer = null;
    _postActionSyncTimer?.cancel();
    _postActionSyncTimer = null;

    await _loungeEventSub?.cancel();
    _loungeEventSub = null;
    await _loungeStateSub?.cancel();
    _loungeStateSub = null;
    await _playbackSub?.cancel();
    _playbackSub = null;

    final clients = List<WebSocket>.from(_wsClients);
    _wsClients.clear();
    for (final ws in clients) {
      try {
        await ws.close();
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

    if (_ownsLounge) {
      await _lounge.dispose();
    }
    if (_ownsQueue) {
      _queue.dispose();
    }
    if (_ownsSearch) {
      _search.dispose();
    }

    if (!_stateController.isClosed) {
      await _stateController.close();
    }
  }
}
