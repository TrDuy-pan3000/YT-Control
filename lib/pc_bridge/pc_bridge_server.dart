import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../core/models/song.dart';
import '../core/services/youtube_search_service.dart';
import '../lounge/lounge_models.dart';
import '../lounge/queue_controller.dart';
import '../lounge/youtube_lounge_client.dart';
import '../sync/lan_room_sync.dart';
import 'pc_storage.dart';

class PcBridgeServer {
  static const String apiVersion = '2.0.0';

  final String webDir;
  final int port;
  final Duration idleShutdownDelay;
  final void Function()? onIdleShutdown;
  final bool enableUdp;

  final YouTubeLoungeClient _lounge;
  final QueueController _queue;
  late final LanRoomSync _roomSync;
  final YouTubeSearchService _search;
  final PcStorage _storage;

  final bool _ownsLounge;
  final bool _ownsQueue;
  final bool _ownsRoomSync;
  final bool _ownsSearch;

  HttpServer? _server;
  Timer? _idleTimer;
  final Set<WebSocket> _wsClients = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];

  List<PairedTv> _savedTvs = [];
  List<PairedTv> _discoveredTvs = [];
  PairedTv? _activeTv;
  String? _lastScreenId;
  String? _connectionError;
  final TvCapabilities _capabilities = const TvCapabilities();
  LanTvShareResponder? _tvShareResponder;
  bool _roomSyncActive = false;
  bool _started = false;
  bool _stopped = false;
  Future<void> _planChain = Future<void>.value();

  WebSocket? _hubWs;
  StreamSubscription<dynamic>? _hubSub;
  bool _usingTvHub = false;
  RemoteConnectionState _hubConnectionState = RemoteConnectionState.disconnected;
  PlaybackSnapshot _hubPlayback = PlaybackSnapshot.initial();
  QueueSnapshot _hubQueue = QueueSnapshot.empty();
  TvCapabilities _hubCapabilities = const TvCapabilities();

  late final String _normalizedWebRoot;

  PcBridgeServer({
    required this.webDir,
    this.port = 48721,
    this.idleShutdownDelay = const Duration(seconds: 6),
    this.onIdleShutdown,
    this.enableUdp = true,
    YouTubeLoungeClient? loungeClient,
    QueueController? queueController,
    LanRoomSync? roomSync,
    YouTubeSearchService? searchService,
    PcStorage? storage,
  })  : _lounge = loungeClient ?? YouTubeLoungeClient(),
        _ownsLounge = loungeClient == null,
        _queue = queueController ?? QueueController(),
        _ownsQueue = queueController == null,
        _ownsRoomSync = roomSync == null,
        _search = searchService ?? YouTubeSearchService(),
        _ownsSearch = searchService == null,
        _storage = storage ?? PcStorage() {
    _roomSync = roomSync ??
        LanRoomSync(
          queueController: _queue,
          onExecutePlan: _executePlan,
          isTvPlaying: () => _lounge.playbackSnapshot.isActivePlayback,
          enableUdp: enableUdp,
        );
    _normalizedWebRoot = _resolveCanonicalRoot(webDir);
  }

  int? get boundPort => _server?.port;

  static String _resolveCanonicalRoot(String dirPath) {
    final dir = Directory(dirPath);
    String resolved;
    try {
      resolved = dir.resolveSymbolicLinksSync();
    } catch (_) {
      resolved = dir.absolute.path;
    }
    return _normalizeSlashes(resolved, ensureTrailingSlash: true);
  }

  static String _normalizeSlashes(
    String path, {
    bool ensureTrailingSlash = false,
  }) {
    var normalized = path.replaceAll('\\', '/');
    while (normalized.contains('//')) {
      normalized = normalized.replaceAll('//', '/');
    }
    if (ensureTrailingSlash && !normalized.endsWith('/')) {
      normalized = '$normalized/';
    }
    return normalized;
  }

  Future<int> start() async {
    if (_started) {
      return _server!.port;
    }
    _started = true;
    _stopped = false;

    _savedTvs = await _storage.loadTvs();
    _lastScreenId = await _storage.loadLastScreenId();

    if (enableUdp) {
      final responder = LanTvShareResponder(getSharedTvs: () => _savedTvs);
      _tvShareResponder = responder;
      unawaited(responder.start());
    }

    _subscriptions.add(
      _lounge.connectionStates.listen((state) {
        if (_usingTvHub) return;
        if (state == RemoteConnectionState.connected) {
          _connectionError = null;
        }
        _broadcastState();
      }),
    );
    _subscriptions.add(
      _lounge.playbackSnapshots.listen((_) {
        if (_usingTvHub) return;
        _broadcastState();
      }),
    );
    _subscriptions.add(
      _lounge.events.listen((event) {
        if (_usingTvHub) return;
        if (event is NowPlayingEvent &&
            event.videoId != null &&
            event.videoId!.isNotEmpty) {
          _queue.onTvNowPlaying(event.videoId!);
          if (_roomSync.isHost) {
            _roomSync.broadcastCurrentSnapshot();
          }
        }
      }),
    );
    _subscriptions.add(
      _queue.stream.listen((_) {
        if (_usingTvHub) return;
        _broadcastState();
      }),
    );

    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    } on SocketException {
      if (port == 0) rethrow;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    }
    _server = server;

    server.listen(
      _handleRequest,
      onError: (_) {},
    );

    return server.port;
  }

  Future<void> _executePlan(QueueCommandPlan plan) {
    final completer = Completer<void>();
    _planChain = _planChain.then((_) async {
      try {
        await _dispatchPlanToLounge(plan);
      } catch (_) {
        // Swallow transient command errors to keep chain alive.
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    });
    return completer.future;
  }

  Future<void> _dispatchPlanToLounge(QueueCommandPlan plan) async {
    if (!_lounge.isBound) return;

    switch (plan.kind) {
      case QueueActionKind.setPlaylist:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        await _lounge.setPlaylist(
          videoId: videoId,
          currentIndex: plan.currentIndex < 0 ? 0 : plan.currentIndex,
          videoIds: plan.videoIds.isEmpty ? null : plan.videoIds,
        );
        break;
      case QueueActionKind.addVideo:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        await _lounge.addVideo(videoId);
        break;
      case QueueActionKind.insertVideo:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        await _lounge.insertVideo(videoId);
        break;
      case QueueActionKind.removeVideo:
        final videoId = plan.videoId;
        if (videoId == null || videoId.isEmpty) return;
        await _lounge.removeVideo(videoId);
        break;
      case QueueActionKind.next:
        await _lounge.next();
        break;
      case QueueActionKind.previous:
        await _lounge.previous();
        break;
      case QueueActionKind.none:
        break;
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    if (_stopped) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }

    final path = request.uri.path;
    final method = request.method.toUpperCase();

    try {
      if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(request)) {
        await _handleWebSocketUpgrade(request);
        return;
      }

      if (path == '/api' || path.startsWith('/api/')) {
        await _handleApiRequest(request, method);
        return;
      }

      if (method == 'GET' || method == 'HEAD') {
        await _handleStaticRequest(request, isHead: method == 'HEAD');
        return;
      }

      await _sendJson(
        request.response,
        HttpStatus.methodNotAllowed,
        {'error': 'Method not allowed'},
      );
    } catch (e) {
      try {
        await _sendJson(
          request.response,
          HttpStatus.internalServerError,
          {'error': e.toString()},
        );
      } catch (_) {}
    }
  }

  Future<void> _handleWebSocketUpgrade(HttpRequest request) async {
    WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(request);
    } catch (_) {
      return;
    }

    if (_stopped) {
      await ws.close();
      return;
    }

    _idleTimer?.cancel();
    _idleTimer = null;
    _wsClients.add(ws);

    _sendWsSafe(ws, jsonEncode(_buildStatePayload()));

    ws.listen(
      (_) {},
      onDone: () => _onWsClosed(ws),
      onError: (_) => _onWsClosed(ws),
      cancelOnError: true,
    );
  }

  void _onWsClosed(WebSocket ws) {
    final removed = _wsClients.remove(ws);
    if (!removed || _stopped) return;

    if (_wsClients.isEmpty) {
      _idleTimer?.cancel();
      _idleTimer = Timer(idleShutdownDelay, () {
        if (!_stopped && _wsClients.isEmpty) {
          onIdleShutdown?.call();
        }
      });
    }
  }

  Map<String, dynamic> _buildStatePayload() => {
        'type': 'state',
        'connectionState': _usingTvHub
            ? _hubConnectionState.name
            : _lounge.connectionState.name,
        'connectionError': _connectionError,
        'playbackSnapshot': _usingTvHub
            ? _hubPlayback.toJson()
            : _lounge.playbackSnapshot.toJson(),
        'queueSnapshot':
            _usingTvHub ? _hubQueue.toJson() : _queue.snapshot.toJson(),
        'capabilities': _usingTvHub
            ? _hubCapabilities.toJson()
            : _capabilities.toJson(),
        'savedTvs': _savedTvs.map((tv) => tv.toJson()).toList(),
        'discoveredTvs': _discoveredTvs.map((tv) => tv.toJson()).toList(),
        'activeTv': _activeTv?.toJson(),
      };

  void _broadcastState() {
    if (_stopped || _wsClients.isEmpty) return;
    final payload = jsonEncode(_buildStatePayload());
    for (final ws in List<WebSocket>.from(_wsClients)) {
      _sendWsSafe(ws, payload);
    }
  }

  void _sendWsSafe(WebSocket ws, String payload) {
    try {
      if (ws.readyState == WebSocket.open) {
        ws.add(payload);
      }
    } catch (_) {}
  }

  Future<void> _handleApiRequest(HttpRequest request, String method) async {
    final res = request.response;
    final segments = request.uri.pathSegments;

    if (method == 'GET' && segments.length == 2 && segments[1] == 'health') {
      await _sendJson(res, HttpStatus.ok, {
        'ok': true,
        'version': apiVersion,
      });
      return;
    }

    if (method == 'GET' && segments.length == 2 && segments[1] == 'tvs') {
      await _sendJson(res, HttpStatus.ok, {
        'tvs': _savedTvs.map((tv) => tv.toJson()).toList(),
        'discoveredTvs': _discoveredTvs.map((tv) => tv.toJson()).toList(),
        'activeTv': _activeTv?.toJson(),
        'lastScreenId': _lastScreenId,
      });
      return;
    }

    if (method == 'GET' &&
        segments.length == 3 &&
        segments[1] == 'tvs' &&
        segments[2] == 'discover') {
      if (!enableUdp) {
        _discoveredTvs = [];
        _broadcastState();
        await _sendJson(res, HttpStatus.ok, {'tvs': const []});
        return;
      }
      final found = await LanRoomSync.discoverNearbyTvs();
      final discoveredHubs = <String, PairedTv>{
        for (final tv in found)
          if (tv.hasHub && tv.screenId.isNotEmpty) tv.screenId: tv,
      };
      if (discoveredHubs.isNotEmpty) {
        var changed = false;
        for (var i = 0; i < _savedTvs.length; i++) {
          final existing = _savedTvs[i];
          final hub = discoveredHubs[existing.screenId];
          if (hub != null &&
              (existing.hubHost != hub.hubHost ||
                  existing.hubPort != hub.hubPort)) {
            _savedTvs[i] = existing.copyWith(
              hubHost: hub.hubHost,
              hubPort: hub.hubPort,
            );
            changed = true;
          }
        }
        if (changed) {
          await _storage.saveTvs(_savedTvs);
        }
      }
      final savedIds = _savedTvs.map((t) => t.screenId).toSet();
      _discoveredTvs = found
          .where((tv) => tv.screenId.isEmpty || !savedIds.contains(tv.screenId))
          .toList();
      _broadcastState();
      await _sendJson(res, HttpStatus.ok, {
        'tvs': _discoveredTvs.map((tv) => tv.toJson()).toList(),
      });
      return;
    }

    if (method == 'POST' &&
        segments.length == 3 &&
        segments[1] == 'tvs' &&
        segments[2] == 'connect-discovered') {
      final body = await _readJsonBody(request);
      final screenId = body?['screenId']?.toString().trim() ?? '';
      final rawName = body?['name']?.toString().trim() ?? '';
      final rawHubHost = body?['hubHost']?.toString().trim();
      final hubHost =
          (rawHubHost != null && rawHubHost.isNotEmpty) ? rawHubHost : null;
      final hubPort = _parseInt(body?['hubPort']);
      final hasHub = hubHost != null && hubPort != null && hubPort > 0;
      if (screenId.isEmpty && !hasHub) {
        await _sendJson(
          res,
          HttpStatus.badRequest,
          {'error': 'Missing screenId'},
        );
        return;
      }

      if (hasHub) {
        final hubTv = PairedTv(
          screenId: screenId,
          loungeToken: '',
          name: rawName.isNotEmpty ? rawName : 'SmartTube TV',
          hubHost: hubHost,
          hubPort: hubPort,
          lastConnectedAt: DateTime.now(),
        );
        final hubOk = await _tryConnectTvHub(hubTv);
        if (hubOk) {
          _discoveredTvs.removeWhere(
            (item) => _matchesDiscoveredTv(item, hubTv),
          );
          _broadcastState();
          await _sendJson(res, HttpStatus.ok, {
            'ok': true,
            'tv': (_activeTv ?? hubTv).toJson(),
          });
          return;
        }
        if (screenId.isEmpty) {
          _connectionError = 'Không thể kết nối tới TV Hub.';
          _broadcastState();
          await _sendJson(res, HttpStatus.ok, {
            'ok': false,
            'tv': hubTv.toJson(),
            'error': _connectionError,
          });
          return;
        }
      }

      try {
        final token = await _lounge.refreshLoungeToken(screenId);
        final tv = PairedTv(
          screenId: screenId,
          loungeToken: token,
          name: rawName.isNotEmpty ? rawName : 'SmartTube TV',
          hubHost: hubHost,
          hubPort: hubPort,
          lastConnectedAt: DateTime.now(),
        );
        _upsertTv(tv);
        _discoveredTvs.removeWhere(
          (item) => _matchesDiscoveredTv(item, tv),
        );
        await _storage.saveTvs(_savedTvs);
        final ok = await _connectToTv(tv, skipHub: hasHub);
        await _sendJson(res, HttpStatus.ok, {
          'ok': ok,
          'tv': (_activeTv ?? tv).toJson(),
        });
      } on LoungeException catch (e) {
        await _sendJson(res, HttpStatus.badRequest, {'error': e.message});
      } catch (e) {
        await _sendJson(res, HttpStatus.badRequest, {'error': e.toString()});
      }
      return;
    }

    if (method == 'POST' &&
        segments.length == 3 &&
        segments[1] == 'tvs' &&
        segments[2] == 'pair') {
      final body = await _readJsonBody(request);
      final code = body?['code']?.toString() ?? '';
      try {
        final tv = await _lounge.pairWithCode(code);
        _upsertTv(tv);
        await _storage.saveTvs(_savedTvs);
        _broadcastState();
        await _sendJson(res, HttpStatus.ok, tv.toJson());
      } on LoungeException catch (e) {
        await _sendJson(res, HttpStatus.badRequest, {'error': e.message});
      } catch (e) {
        await _sendJson(res, HttpStatus.badRequest, {'error': e.toString()});
      }
      return;
    }

    if (method == 'DELETE' && segments.length == 3 && segments[1] == 'tvs') {
      final screenId = segments[2];
      _savedTvs.removeWhere((tv) => tv.screenId == screenId);
      await _storage.saveTvs(_savedTvs);

      if (_lastScreenId == screenId) {
        _lastScreenId = null;
        await _storage.saveLastScreenId(null);
      }

      if (_activeTv?.screenId == screenId) {
        await _disconnectActive();
      } else {
        _broadcastState();
      }

      await _sendJson(res, HttpStatus.ok, {'ok': true});
      return;
    }

    if (method == 'POST' &&
        segments.length == 4 &&
        segments[1] == 'tvs' &&
        segments[3] == 'online') {
      final screenId = segments[2];
      final tv = _findTv(screenId);
      if (tv == null) {
        await _sendJson(res, HttpStatus.notFound, {'error': 'TV not found'});
        return;
      }
      final online = await _lounge.isScreenOnline(tv.loungeToken);
      await _sendJson(res, HttpStatus.ok, {'online': online});
      return;
    }

    if (method == 'POST' && segments.length == 2 && segments[1] == 'connect') {
      final body = await _readJsonBody(request);
      final screenId = body?['screenId']?.toString() ?? '';
      final tv = _findTv(screenId);
      if (tv == null) {
        await _sendJson(res, HttpStatus.notFound, {'error': 'TV not found'});
        return;
      }

      final ok = await _connectToTv(tv);
      await _sendJson(res, HttpStatus.ok, {'ok': ok});
      return;
    }

    if (method == 'POST' &&
        segments.length == 2 &&
        segments[1] == 'disconnect') {
      await _disconnectActive();
      await _sendJson(res, HttpStatus.ok, {'ok': true});
      return;
    }

    if (method == 'GET' && segments.length == 2 && segments[1] == 'search') {
      final q = request.uri.queryParameters['q'] ?? '';
      final karaokeParam = request.uri.queryParameters['karaoke'];
      final karaoke = karaokeParam == null ||
          karaokeParam.toLowerCase() != 'false';
      final songs = await _search.search(q, karaokeMode: karaoke);
      await _sendJson(res, HttpStatus.ok, {
        'songs': songs.map((s) => s.toJson()).toList(),
      });
      return;
    }

    if (method == 'GET' && segments.length == 2 && segments[1] == 'suggest') {
      final q = request.uri.queryParameters['q'] ?? '';
      final karaokeParam = request.uri.queryParameters['karaoke'];
      final karaoke = karaokeParam == null ||
          karaokeParam.toLowerCase() != 'false';
      final suggestions = await _search.getSuggestions(q, karaokeMode: karaoke);
      await _sendJson(res, HttpStatus.ok, {
        'suggestions': suggestions,
      });
      return;
    }

    if (method == 'POST' && segments.length == 3 && segments[1] == 'queue') {
      await _handleQueueRequest(request, segments[2]);
      return;
    }

    if (method == 'POST' && segments.length == 2 && segments[1] == 'command') {
      await _handleCommandRequest(request);
      return;
    }

    await _sendJson(res, HttpStatus.notFound, {'error': 'Not found'});
  }

  Future<void> _handleQueueRequest(HttpRequest request, String action) async {
    final res = request.response;
    final body = await _readJsonBody(request);
    if (body == null) {
      await _sendJson(res, HttpStatus.badRequest, {'error': 'Invalid JSON'});
      return;
    }

    switch (action) {
      case 'play-now':
        final song = _parseSong(body['song']);
        if (song == null) {
          await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing song'});
          return;
        }
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'playNow',
            'song': song.toJson(),
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitPlayNow(song);
        } else {
          await _executePlan(_queue.playNow(song));
        }
        break;

      case 'add':
        final song = _parseSong(body['song']);
        if (song == null) {
          await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing song'});
          return;
        }
        final tvIsPlaying = body['tvIsPlaying'] is bool
            ? body['tvIsPlaying'] as bool
            : (_usingTvHub
                ? _hubPlayback.isActivePlayback
                : _lounge.playbackSnapshot.isActivePlayback);
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'add',
            'song': song.toJson(),
            'tvIsPlaying': tvIsPlaying,
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitAddSong(song, tvIsPlaying: tvIsPlaying);
        } else {
          await _executePlan(_queue.addSong(song, tvIsPlaying: tvIsPlaying));
        }
        break;

      case 'play-next':
        final song = _parseSong(body['song']);
        if (song == null) {
          await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing song'});
          return;
        }
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'playNext',
            'song': song.toJson(),
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitPlayNext(song);
        } else {
          await _executePlan(_queue.playNext(song));
        }
        break;

      case 'remove':
        final index = _parseInt(body['index']);
        if (index == null) {
          await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing index'});
          return;
        }
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'remove',
            'index': index,
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitRemoveAt(index);
        } else {
          await _executePlan(_queue.removeAt(index));
        }
        break;

      case 'reorder':
        final oldIndex = _parseInt(body['oldIndex']);
        final newIndex = _parseInt(body['newIndex']);
        if (oldIndex == null || newIndex == null) {
          await _sendJson(
            res,
            HttpStatus.badRequest,
            {'error': 'Missing oldIndex or newIndex'},
          );
          return;
        }
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'reorder',
            'oldIndex': oldIndex,
            'newIndex': newIndex,
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitReorder(oldIndex, newIndex);
        } else {
          await _executePlan(_queue.reorder(oldIndex, newIndex));
        }
        break;

      case 'jump':
        final index = _parseInt(body['index']);
        if (index == null) {
          await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing index'});
          return;
        }
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'queue',
            'action': 'jump',
            'index': index,
          });
        } else if (_roomSyncActive) {
          await _roomSync.submitJumpToIndex(index);
        } else {
          await _executePlan(_queue.jumpToIndex(index));
        }
        break;

      default:
        await _sendJson(res, HttpStatus.notFound, {'error': 'Not found'});
        return;
    }

    await _sendJson(res, HttpStatus.ok, {
      'ok': true,
      'queueSnapshot': (_usingTvHub ? _hubQueue : _queue.snapshot).toJson(),
    });
  }

  Future<void> _handleCommandRequest(HttpRequest request) async {
    final res = request.response;
    final body = await _readJsonBody(request);
    final action = body?['action']?.toString();

    if (action == null || action.isEmpty) {
      await _sendJson(res, HttpStatus.badRequest, {'error': 'Missing action'});
      return;
    }

    var ok = true;
    switch (action) {
      case 'play':
        if (_usingTvHub) {
          _sendHubJson({'type': 'command', 'action': 'play'});
        } else {
          ok = await _lounge.play();
        }
        break;
      case 'pause':
        if (_usingTvHub) {
          _sendHubJson({'type': 'command', 'action': 'pause'});
        } else {
          ok = await _lounge.pause();
        }
        break;
      case 'next':
        if (_usingTvHub) {
          _sendHubJson({'type': 'command', 'action': 'next'});
        } else if (_roomSyncActive) {
          await _roomSync.submitNext();
        } else {
          final plan = _queue.next();
          if (plan.kind != QueueActionKind.none) {
            await _executePlan(plan);
          } else {
            ok = await _lounge.next();
          }
        }
        break;
      case 'previous':
        if (_usingTvHub) {
          _sendHubJson({'type': 'command', 'action': 'previous'});
        } else if (_roomSyncActive) {
          await _roomSync.submitPrevious();
        } else {
          final plan = _queue.previous();
          if (plan.kind != QueueActionKind.none) {
            await _executePlan(plan);
          } else {
            ok = await _lounge.previous();
          }
        }
        break;
      case 'seekTo':
        final rawSeconds = body?['seconds'];
        final seconds = rawSeconds is num ? rawSeconds.toDouble() : 0.0;
        if (_usingTvHub) {
          _sendHubJson({
            'type': 'command',
            'action': 'seekTo',
            'seconds': seconds,
          });
        } else {
          ok = await _lounge.seekTo(seconds);
        }
        break;
      case 'setVolume':
        final rawLevel = body?['level'];
        final level =
            rawLevel is num ? rawLevel.round().clamp(0, 100) : 100;
        if (_usingTvHub) {
          _hubPlayback = _hubPlayback.copyWith(
            volume: level,
            muted: level == 0,
            updatedAt: DateTime.now(),
          );
          _broadcastState();
          _sendHubJson({
            'type': 'command',
            'action': 'setVolume',
            'level': level,
          });
        } else {
          ok = await _lounge.setVolume(level);
        }
        break;
      default:
        await _sendJson(
          res,
          HttpStatus.badRequest,
          {'error': 'Unknown action: $action'},
        );
        return;
    }

    await _sendJson(res, HttpStatus.ok, {'ok': ok});
  }

  bool _matchesDiscoveredTv(PairedTv item, PairedTv target) {
    if (target.screenId.isNotEmpty && item.screenId == target.screenId) {
      return true;
    }
    if (target.hasHub &&
        item.hubHost == target.hubHost &&
        item.hubPort == target.hubPort) {
      return true;
    }
    return false;
  }

  Future<void> _closeTvHub() async {
    _usingTvHub = false;
    final sub = _hubSub;
    _hubSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    final ws = _hubWs;
    _hubWs = null;
    if (ws != null) {
      try {
        await ws.close();
      } catch (_) {}
    }
  }

  void _sendHubJson(Map<String, dynamic> payload) {
    final ws = _hubWs;
    if (!_usingTvHub || ws == null) return;
    _sendWsSafe(ws, jsonEncode(payload));
  }

  Future<bool> _tryConnectTvHub(PairedTv tv) async {
    if (!tv.hasHub || _stopped) return false;
    final url = 'ws://${tv.hubHost}:${tv.hubPort}/hub';
    WebSocket? ws;
    try {
      ws = await WebSocket.connect(url)
          .timeout(const Duration(milliseconds: 2500));
    } catch (_) {
      try {
        await ws?.close();
      } catch (_) {}
      return false;
    }

    if (_stopped) {
      try {
        await ws.close();
      } catch (_) {}
      return false;
    }

    await _closeTvHub();
    _usingTvHub = true;
    _hubWs = ws;
    _hubConnectionState = RemoteConnectionState.connected;
    _connectionError = null;

    _roomSyncActive = false;
    await _roomSync.stop();
    await _lounge.disconnect();

    if (_stopped || !identical(_hubWs, ws)) {
      try {
        await ws.close();
      } catch (_) {}
      return false;
    }

    final connectedTv = tv.copyWith(lastConnectedAt: DateTime.now());
    _activeTv = connectedTv;
    if (connectedTv.screenId.isNotEmpty && connectedTv.loungeToken.isNotEmpty) {
      _upsertTv(connectedTv);
      _lastScreenId = connectedTv.screenId;
      await _storage.saveTvs(_savedTvs);
      await _storage.saveLastScreenId(_lastScreenId);
    }

    _hubSub = ws.listen(
      (data) {
        if (data is String) {
          _handleHubMessage(data, connectedTv);
        }
      },
      onDone: () => _handleHubClosed(ws!),
      onError: (_) => _handleHubClosed(ws!),
      cancelOnError: true,
    );

    _broadcastState();
    return true;
  }

  void _handleHubClosed(WebSocket ws) {
    if (!identical(_hubWs, ws)) return;
    _hubWs = null;
    final sub = _hubSub;
    _hubSub = null;
    _usingTvHub = false;
    _hubConnectionState = RemoteConnectionState.disconnected;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (!_stopped) {
      _broadcastState();
    }
  }

  void _handleHubMessage(String raw, PairedTv baseTv) {
    if (_stopped || !_usingTvHub) return;

    Map<String, dynamic>? msg;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        msg = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      return;
    }
    if (msg == null || msg['type'] != 'state') return;

    _hubConnectionState = RemoteConnectionState.connected;
    _connectionError = null;

    final rawPlayback = msg['playbackSnapshot'];
    if (rawPlayback is Map) {
      _hubPlayback = PlaybackSnapshot.fromJson(
        Map<String, dynamic>.from(rawPlayback),
      );
    }

    final rawQueue = msg['queueSnapshot'];
    if (rawQueue is Map) {
      final parsed = QueueSnapshot.fromJson(
        Map<String, dynamic>.from(rawQueue),
      );
      final clientCount =
          msg['clientCount'] is num ? (msg['clientCount'] as num).toInt() : 1;
      _hubQueue = parsed.copyWith(
        peerCount: math.max(0, clientCount - 1),
        syncMode: 'tv_hub',
        isHost: false,
      );
    }

    final rawCaps = msg['capabilities'];
    if (rawCaps is Map) {
      _hubCapabilities = TvCapabilities.fromJson(
        Map<String, dynamic>.from(rawCaps),
      );
    }

    final rawActive = msg['activeTv'];
    if (rawActive is Map) {
      final fromHub = PairedTv.fromJson(Map<String, dynamic>.from(rawActive));
      if (fromHub.screenId.isNotEmpty && fromHub.loungeToken.isNotEmpty) {
        final merged = fromHub.copyWith(
          hubHost: baseTv.hubHost,
          hubPort: baseTv.hubPort,
          lastConnectedAt: DateTime.now(),
        );
        final existing = _findTv(merged.screenId);
        final changed = existing == null ||
            existing.loungeToken != merged.loungeToken ||
            existing.hubHost != merged.hubHost ||
            existing.hubPort != merged.hubPort ||
            existing.name != merged.name;
        _activeTv = merged;
        if (changed) {
          _upsertTv(merged);
          _lastScreenId = merged.screenId;
          unawaited(_storage.saveTvs(_savedTvs));
          unawaited(_storage.saveLastScreenId(_lastScreenId));
        }
      }
    }

    _broadcastState();
  }

  Future<bool> _connectToTv(PairedTv tv, {bool skipHub = false}) async {
    _activeTv = tv;
    _connectionError = null;
    _broadcastState();

    if (!skipHub && tv.hasHub) {
      final hubOk = await _tryConnectTvHub(tv);
      if (hubOk) return true;
      if (tv.screenId.isEmpty) {
        _connectionError = 'Không thể kết nối tới TV Hub.';
        _broadcastState();
        return false;
      }
    }

    await _closeTvHub();

    final ok = await _lounge.connect(
      tv,
      onTokenRefreshed: (updatedTv) {
        _activeTv = updatedTv;
        _upsertTv(updatedTv);
        unawaited(_storage.saveTvs(_savedTvs));
        _broadcastState();
      },
    );

    if (ok && !_stopped) {
      final connectedTv = (_activeTv ?? tv).copyWith(
        lastConnectedAt: DateTime.now(),
      );
      _activeTv = connectedTv;
      _upsertTv(connectedTv);
      _lastScreenId = connectedTv.screenId;
      await _storage.saveTvs(_savedTvs);
      await _storage.saveLastScreenId(_lastScreenId);
      await _roomSync.start(
        screenId: connectedTv.screenId,
        tvName: connectedTv.name,
      );
      _roomSyncActive = true;
    } else {
      _roomSyncActive = false;
      _connectionError = 'Không thể kết nối tới TV.';
    }

    _broadcastState();
    return ok;
  }

  Future<void> _disconnectActive() async {
    _roomSyncActive = false;
    await _closeTvHub();
    await _roomSync.stop();
    await _lounge.disconnect();
    _hubConnectionState = RemoteConnectionState.disconnected;
    _activeTv = null;
    _connectionError = null;
    _broadcastState();
  }

  Future<void> _handleStaticRequest(
    HttpRequest request, {
    required bool isHead,
  }) async {
    final res = request.response;
    final rawPath = request.uri.path;

    // Decode URI safely and reject null bytes, backslashes, or traversal segments.
    String decodedPath;
    try {
      decodedPath = Uri.decodeComponent(rawPath);
    } catch (_) {
      res.statusCode = HttpStatus.badRequest;
      await res.close();
      return;
    }

    if (decodedPath.contains('\x00') || decodedPath.contains('\\')) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }

    final rawSegments = decodedPath
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (rawSegments.any((s) => s == '..' || s == '.')) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }

    final relativePath = rawSegments.join('/');
    File targetFile = relativePath.isEmpty
        ? File('${_normalizedWebRoot}index.html')
        : File('$_normalizedWebRoot$relativePath');

    if (!_isPathInsideWebRoot(targetFile.path)) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }

    if (await Directory(targetFile.path).exists()) {
      targetFile = File(
        _normalizeSlashes('${targetFile.path}/index.html'),
      );
    }

    var exists = await targetFile.exists();
    if (exists && !_isResolvedPathInsideWebRoot(targetFile)) {
      res.statusCode = HttpStatus.forbidden;
      await res.close();
      return;
    }

    if (!exists) {
      final lastSegment = rawSegments.isNotEmpty ? rawSegments.last : '';
      if (lastSegment.contains('.')) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      // SPA fallback to index.html for non-/api/ unknown GET paths.
      final fallback = File('${_normalizedWebRoot}index.html');
      if (await fallback.exists() && _isResolvedPathInsideWebRoot(fallback)) {
        targetFile = fallback;
        exists = true;
      }
    }

    if (!exists) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }

    final mimeType = _mimeTypeForPath(targetFile.path);
    res.headers.set(HttpHeaders.contentTypeHeader, mimeType);
    if (isHead) {
      final length = await targetFile.length();
      res.contentLength = length;
      await res.close();
      return;
    }

    await res.addStream(targetFile.openRead());
    await res.close();
  }

  bool _isPathInsideWebRoot(String candidatePath) {
    final normalized = _normalizeSlashes(File(candidatePath).absolute.path);
    if (Platform.isWindows) {
      return normalized.toLowerCase().startsWith(
            _normalizedWebRoot.toLowerCase(),
          );
    }
    return normalized.startsWith(_normalizedWebRoot);
  }

  bool _isResolvedPathInsideWebRoot(File file) {
    String resolved;
    try {
      resolved = _normalizeSlashes(file.resolveSymbolicLinksSync());
    } catch (_) {
      return false;
    }
    if (Platform.isWindows) {
      return resolved.toLowerCase().startsWith(
            _normalizedWebRoot.toLowerCase(),
          );
    }
    return resolved.startsWith(_normalizedWebRoot);
  }

  static String _mimeTypeForPath(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1) return 'application/octet-stream';
    final ext = path.substring(dot + 1).toLowerCase();
    switch (ext) {
      case 'html':
      case 'htm':
        return 'text/html; charset=utf-8';
      case 'js':
      case 'mjs':
        return 'application/javascript; charset=utf-8';
      case 'wasm':
        return 'application/wasm';
      case 'css':
        return 'text/css; charset=utf-8';
      case 'json':
        return 'application/json; charset=utf-8';
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'svg':
        return 'image/svg+xml';
      case 'ico':
        return 'image/x-icon';
      case 'ttf':
        return 'font/ttf';
      case 'woff':
        return 'font/woff';
      case 'woff2':
        return 'font/woff2';
      default:
        return 'application/octet-stream';
    }
  }

  PairedTv? _findTv(String screenId) {
    for (final tv in _savedTvs) {
      if (tv.screenId == screenId) return tv;
    }
    return null;
  }

  void _upsertTv(PairedTv tv) {
    final idx = _savedTvs.indexWhere((t) => t.screenId == tv.screenId);
    if (idx >= 0) {
      _savedTvs[idx] = tv;
    } else {
      _savedTvs.add(tv);
    }
  }

  Future<Map<String, dynamic>?> _readJsonBody(HttpRequest request) async {
    try {
      final raw = await utf8.decoder.bind(request).join();
      if (raw.trim().isEmpty) return <String, dynamic>{};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Song? _parseSong(dynamic raw) {
    if (raw is! Map) return null;
    try {
      return Song.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  int? _parseInt(dynamic raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }

  Future<void> _sendJson(
    HttpResponse response,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    response.write(jsonEncode(body));
    await response.close();
  }

  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;

    _idleTimer?.cancel();
    _idleTimer = null;

    await _closeTvHub();

    for (final sub in _subscriptions) {
      await sub.cancel();
    }
    _subscriptions.clear();

    final clients = List<WebSocket>.from(_wsClients);
    _wsClients.clear();
    for (final ws in clients) {
      try {
        await ws.close();
      } catch (_) {}
    }

    final responder = _tvShareResponder;
    _tvShareResponder = null;
    await responder?.stop();

    _roomSyncActive = false;
    if (_ownsRoomSync) {
      await _roomSync.dispose();
    } else {
      await _roomSync.stop();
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

    final server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } catch (_) {}
    }
  }
}
