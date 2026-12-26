import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/models/song.dart';
import '../../lounge/lounge_models.dart';
import 'remote_transport.dart';

class BridgeLoungeTransport implements RemoteTransport {
  static const List<int> _reconnectBackoffSeconds = [1, 2, 4];
  static const Map<String, String> _jsonHeaders = {
    'Content-Type': 'application/json',
  };

  final String _baseUrl;
  final http.Client _http;
  final bool _ownsHttp;

  final ValueNotifier<RemoteConnectionState> _connectionState =
      ValueNotifier<RemoteConnectionState>(RemoteConnectionState.disconnected);
  final ValueNotifier<String?> _connectionError = ValueNotifier<String?>(null);
  final ValueNotifier<PlaybackSnapshot> _playbackSnapshot =
      ValueNotifier<PlaybackSnapshot>(PlaybackSnapshot.initial());
  final ValueNotifier<QueueSnapshot> _queueSnapshot =
      ValueNotifier<QueueSnapshot>(QueueSnapshot.empty());
  final ValueNotifier<TvCapabilities> _capabilities =
      ValueNotifier<TvCapabilities>(const TvCapabilities());
  final ValueNotifier<List<PairedTv>> _savedTvs =
      ValueNotifier<List<PairedTv>>(const []);
  final ValueNotifier<List<PairedTv>> _discoveredTvs =
      ValueNotifier<List<PairedTv>>(const []);
  final ValueNotifier<PairedTv?> _activeTv = ValueNotifier<PairedTv?>(null);

  WebSocketChannel? _wsChannel;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  bool _wsStarted = false;
  bool _disposed = false;
  DateTime? _volumeHoldUntil;
  DateTime? _seekHoldUntil;
  double? _seekHoldTarget;
  String? _seekHoldVideoId;
  bool _volumeInFlight = false;
  int? _pendingVolume;

  BridgeLoungeTransport({
    String? baseUrl,
    http.Client? httpClient,
  })  : _baseUrl = _normalizeBaseUrl(baseUrl ?? _defaultBaseUrl()),
        _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null;

  static String _defaultBaseUrl() {
    try {
      final base = Uri.base;
      if (base.scheme == 'http' || base.scheme == 'https') {
        return base.origin;
      }
    } catch (_) {
      // Fallback when Uri.base has no HTTP origin.
    }
    return 'http://127.0.0.1:48721';
  }

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'http://127.0.0.1:48721';
    return trimmed.endsWith('/')
        ? trimmed.substring(0, trimmed.length - 1)
        : trimmed;
  }

  Uri _uri(String path, [Map<String, String>? queryParameters]) {
    final uri = Uri.parse('$_baseUrl$path');
    if (queryParameters == null) return uri;
    return uri.replace(queryParameters: queryParameters);
  }

  Uri _wsUri() {
    final httpUri = Uri.parse(_baseUrl);
    final scheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    return httpUri.replace(
      scheme: scheme,
      path: '/ws',
      query: null,
      fragment: null,
    );
  }

  Map<String, dynamic>? _asMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  String _extractErrorMessage(http.Response response, String fallback) {
    try {
      final decoded = _asMap(jsonDecode(response.body));
      final err = decoded?['error'];
      if (err is String && err.trim().isNotEmpty) {
        return err.trim();
      }
    } catch (_) {
      // Use fallback message.
    }
    return fallback;
  }

  List<PairedTv> _parseTvList(Object? raw) {
    if (raw is! List) return const [];
    final list = <PairedTv>[];
    for (final item in raw) {
      final map = _asMap(item);
      if (map != null) {
        list.add(PairedTv.fromJson(map));
      }
    }
    return List<PairedTv>.unmodifiable(list);
  }

  RemoteConnectionState _parseConnectionState(Object? raw) {
    final name = raw?.toString();
    return RemoteConnectionState.values.firstWhere(
      (state) => state.name == name,
      orElse: () => RemoteConnectionState.disconnected,
    );
  }

  @override
  ValueListenable<RemoteConnectionState> get connectionState =>
      _connectionState;

  @override
  ValueListenable<String?> get connectionError => _connectionError;

  @override
  ValueListenable<PlaybackSnapshot> get playbackSnapshot => _playbackSnapshot;

  @override
  ValueListenable<QueueSnapshot> get queueSnapshot => _queueSnapshot;

  @override
  ValueListenable<TvCapabilities> get capabilities => _capabilities;

  @override
  ValueListenable<List<PairedTv>> get savedTvs => _savedTvs;

  @override
  ValueListenable<List<PairedTv>> get discoveredTvs => _discoveredTvs;

  @override
  ValueListenable<PairedTv?> get activeTv => _activeTv;

  @override
  Future<void> init() async {
    if (_disposed) return;
    await loadSavedTvs();
    _wsStarted = true;
    _connectWs();
  }

  void _connectWs() {
    if (_disposed || !_wsStarted || _wsChannel != null) return;

    try {
      final channel = WebSocketChannel.connect(_wsUri());
      _wsChannel = channel;
      _wsSub = channel.stream.listen(
        _handleWsMessage,
        onDone: () => _handleWsClosed(channel),
        onError: (_) => _handleWsClosed(channel),
        cancelOnError: true,
      );

      unawaited(
        channel.ready.then(
          (_) {
            if (!_disposed && identical(_wsChannel, channel)) {
              _reconnectAttempt = 0;
            }
          },
          onError: (_) => _handleWsClosed(channel),
        ),
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _handleWsClosed(WebSocketChannel channel) {
    if (!identical(_wsChannel, channel)) return;
    _wsChannel = null;
    final sub = _wsSub;
    _wsSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_disposed || !_wsStarted) return;
    _reconnectTimer?.cancel();
    final idx = _reconnectAttempt.clamp(0, _reconnectBackoffSeconds.length - 1);
    final delay = Duration(seconds: _reconnectBackoffSeconds[idx]);
    if (_reconnectAttempt < _reconnectBackoffSeconds.length - 1) {
      _reconnectAttempt++;
    }
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      _connectWs();
    });
  }

  PlaybackSnapshot _mergeIncomingPlayback(PlaybackSnapshot incoming) {
    final now = DateTime.now();
    var merged = incoming;
    final holdUntil = _volumeHoldUntil;
    if (holdUntil != null && now.isBefore(holdUntil)) {
      if ((incoming.volume - _playbackSnapshot.value.volume).abs() <= 2) {
        _volumeHoldUntil = null;
      } else {
        merged = merged.copyWith(
          volume: _playbackSnapshot.value.volume,
          muted: _playbackSnapshot.value.muted,
        );
      }
    }
    final seekUntil = _seekHoldUntil;
    final seekTarget = _seekHoldTarget;
    if (seekUntil != null && seekTarget != null) {
      if (now.isAfter(seekUntil) || incoming.videoId != _seekHoldVideoId) {
        _seekHoldUntil = null;
        _seekHoldTarget = null;
        _seekHoldVideoId = null;
      } else if ((incoming.positionSeconds - seekTarget).abs() <= 3.0) {
        _seekHoldUntil = null;
        _seekHoldTarget = null;
        _seekHoldVideoId = null;
      } else {
        merged = merged.copyWith(
          positionSeconds: seekTarget,
          updatedAt: _playbackSnapshot.value.updatedAt,
        );
      }
    }
    return merged;
  }

  void _handleWsMessage(dynamic raw) {
    if (_disposed || raw is! String) return;

    Map<String, dynamic>? msg;
    try {
      msg = _asMap(jsonDecode(raw));
    } catch (_) {
      return;
    }
    if (msg == null || msg['type'] != 'state') return;

    if (msg.containsKey('connectionState')) {
      _connectionState.value = _parseConnectionState(msg['connectionState']);
    }

    if (msg.containsKey('connectionError')) {
      final err = msg['connectionError'];
      _connectionError.value = err is String ? err : null;
    }

    final playbackMap = _asMap(msg['playbackSnapshot']);
    if (playbackMap != null) {
      _playbackSnapshot.value =
          _mergeIncomingPlayback(PlaybackSnapshot.fromJson(playbackMap));
    }

    final queueMap = _asMap(msg['queueSnapshot']);
    if (queueMap != null) {
      _queueSnapshot.value = QueueSnapshot.fromJson(queueMap);
    }

    final capsMap = _asMap(msg['capabilities']);
    if (capsMap != null) {
      _capabilities.value = TvCapabilities.fromJson(capsMap);
    }

    if (msg.containsKey('savedTvs') && msg['savedTvs'] is List) {
      _savedTvs.value = _parseTvList(msg['savedTvs']);
    }

    if (msg.containsKey('discoveredTvs') && msg['discoveredTvs'] is List) {
      _discoveredTvs.value = _parseTvList(msg['discoveredTvs']);
    }

    if (msg.containsKey('activeTv')) {
      final activeMap = _asMap(msg['activeTv']);
      _activeTv.value = activeMap != null ? PairedTv.fromJson(activeMap) : null;
    }
  }

  Future<void> _postJson(String path, Map<String, dynamic> body) async {
    try {
      await _http.post(
        _uri(path),
        headers: _jsonHeaders,
        body: jsonEncode(body),
      );
    } catch (_) {
      // Ignore transient bridge network errors.
    }
  }

  @override
  Future<List<PairedTv>> loadSavedTvs() async {
    if (_disposed) return const [];
    try {
      final response = await _http.get(_uri('/api/tvs'));
      if (response.statusCode != 200) return _savedTvs.value;

      final decoded = _asMap(jsonDecode(response.body));
      if (decoded == null) return _savedTvs.value;

      final tvs = _parseTvList(decoded['tvs']);
      final activeMap = _asMap(decoded['activeTv']);

      if (!_disposed) {
        _savedTvs.value = tvs;
        if (decoded['discoveredTvs'] is List) {
          _discoveredTvs.value = _parseTvList(decoded['discoveredTvs']);
        }
        _activeTv.value =
            activeMap != null ? PairedTv.fromJson(activeMap) : null;
      }
      return tvs;
    } catch (_) {
      return _savedTvs.value;
    }
  }

  @override
  Future<List<PairedTv>> scanNearbyTvs() async {
    if (_disposed) return const [];
    try {
      final response = await _http.get(_uri('/api/tvs/discover'));
      if (response.statusCode != 200) return _discoveredTvs.value;
      final decoded = _asMap(jsonDecode(response.body));
      final tvs = _parseTvList(decoded?['tvs']);
      if (!_disposed) {
        _discoveredTvs.value = tvs;
      }
      return tvs;
    } catch (_) {
      return _discoveredTvs.value;
    }
  }

  @override
  Future<bool> connectDiscoveredTv(PairedTv tv) async {
    if (_disposed) return false;
    try {
      final response = await _http.post(
        _uri('/api/tvs/connect-discovered'),
        headers: _jsonHeaders,
        body: jsonEncode({
          'screenId': tv.screenId,
          'name': tv.name,
          if (tv.hubHost != null) 'hubHost': tv.hubHost,
          if (tv.hubPort != null) 'hubPort': tv.hubPort,
        }),
      );
      final decoded = _asMap(jsonDecode(response.body));
      final ok = response.statusCode == 200 && decoded?['ok'] == true;
      if (!ok && !_disposed) {
        _connectionError.value = _extractErrorMessage(
          response,
          'Không thể kết nối tới TV vừa tìm thấy.',
        );
      } else if (ok && !_disposed) {
        final tvMap = _asMap(decoded?['tv']);
        final paired = tvMap != null ? PairedTv.fromJson(tvMap) : tv;
        _connectionError.value = null;
        _activeTv.value = paired;
        _discoveredTvs.value = List<PairedTv>.unmodifiable(
          _discoveredTvs.value.where((item) {
            if (tv.screenId.isNotEmpty && item.screenId == tv.screenId) {
              return false;
            }
            if (tv.hasHub &&
                item.hubHost == tv.hubHost &&
                item.hubPort == tv.hubPort) {
              return false;
            }
            return true;
          }).toList(),
        );
      }
      return ok;
    } catch (e) {
      if (!_disposed) {
        _connectionError.value = e.toString();
      }
      return false;
    }
  }

  @override
  Future<PairedTv> pairWithCode(String code) async {
    final response = await _http.post(
      _uri('/api/tvs/pair'),
      headers: _jsonHeaders,
      body: jsonEncode({'code': code}),
    );

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        _extractErrorMessage(
          response,
          'Ghép nối TV thất bại (${response.statusCode}).',
        ),
      );
    }

    final decoded = _asMap(jsonDecode(response.body));
    if (decoded == null) {
      throw Exception('Phản hồi ghép nối không hợp lệ.');
    }

    final tv = PairedTv.fromJson(decoded);
    if (!_disposed) {
      final next = _savedTvs.value
          .where((existing) => existing.screenId != tv.screenId)
          .toList();
      next.insert(0, tv);
      _savedTvs.value = List<PairedTv>.unmodifiable(next);
    }
    return tv;
  }

  @override
  Future<void> removeSavedTv(String screenId) async {
    final encodedId = Uri.encodeComponent(screenId);
    final response = await _http.delete(_uri('/api/tvs/$encodedId'));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(
        _extractErrorMessage(
          response,
          'Không thể xóa TV (${response.statusCode}).',
        ),
      );
    }
    if (!_disposed) {
      _savedTvs.value = List<PairedTv>.unmodifiable(
        _savedTvs.value.where((tv) => tv.screenId != screenId).toList(),
      );
      if (_activeTv.value?.screenId == screenId) {
        _activeTv.value = null;
      }
    }
  }

  @override
  Future<bool> checkTvOnline(PairedTv tv) async {
    try {
      final encodedId = Uri.encodeComponent(tv.screenId);
      final response = await _http.post(_uri('/api/tvs/$encodedId/online'));
      if (response.statusCode != 200) return false;
      final decoded = _asMap(jsonDecode(response.body));
      return decoded?['online'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> connect(PairedTv tv) async {
    try {
      final response = await _http.post(
        _uri('/api/connect'),
        headers: _jsonHeaders,
        body: jsonEncode({'screenId': tv.screenId}),
      );
      final decoded = _asMap(jsonDecode(response.body));
      final ok = response.statusCode == 200 && decoded?['ok'] == true;
      if (!ok && !_disposed) {
        _connectionError.value = _extractErrorMessage(
          response,
          'Không thể kết nối tới TV.',
        );
      } else if (ok && !_disposed) {
        _connectionError.value = null;
        _activeTv.value = tv;
      }
      return ok;
    } catch (e) {
      if (!_disposed) {
        _connectionError.value = e.toString();
      }
      return false;
    }
  }

  @override
  Future<void> ensureConnected() async {
    if (_disposed) return;
    if (_wsChannel == null && _wsStarted) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _connectWs();
    }
  }

  @override
  Future<void> disconnect() async {
    try {
      await _http.post(_uri('/api/disconnect'));
    } catch (_) {
      // Ignore transient bridge network errors.
    }
    if (!_disposed) {
      _activeTv.value = null;
    }
  }

  @override
  Future<List<Song>> searchSongs(
    String keyword, {
    bool karaokeMode = true,
  }) async {
    if (keyword.trim().isEmpty) return const [];
    try {
      final response = await _http.get(
        _uri('/api/search', {
          'q': keyword,
          'karaoke': '$karaokeMode',
        }),
      );
      if (response.statusCode != 200) return const [];

      final decoded = _asMap(jsonDecode(response.body));
      final rawSongs = decoded?['songs'];
      if (rawSongs is! List) return const [];

      final songs = <Song>[];
      for (final item in rawSongs) {
        final map = _asMap(item);
        if (map != null) {
          songs.add(Song.fromJson(map));
        }
      }
      return songs;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<String>> getSuggestions(
    String query, {
    bool karaokeMode = true,
  }) async {
    if (query.trim().isEmpty) return const [];
    try {
      final response = await _http.get(
        _uri('/api/suggest', {
          'q': query,
          'karaoke': '$karaokeMode',
        }),
      );
      if (response.statusCode != 200) return const [];

      final decoded = _asMap(jsonDecode(response.body));
      final raw = decoded?['suggestions'];
      if (raw is! List) return const [];

      return raw
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> playNow(Song song) =>
      _postJson('/api/queue/play-now', {'song': song.toJson()});

  @override
  Future<void> addToQueue(Song song) => _postJson('/api/queue/add', {
        'song': song.toJson(),
        'tvIsPlaying': _playbackSnapshot.value.isActivePlayback,
      });

  @override
  Future<void> playNext(Song song) =>
      _postJson('/api/queue/play-next', {'song': song.toJson()});

  @override
  Future<void> removeAt(int index) =>
      _postJson('/api/queue/remove', {'index': index});

  @override
  Future<void> reorder(int oldIndex, int newIndex) => _postJson(
        '/api/queue/reorder',
        {'oldIndex': oldIndex, 'newIndex': newIndex},
      );

  @override
  Future<void> jumpToIndex(int index) =>
      _postJson('/api/queue/jump', {'index': index});

  @override
  Future<void> play() => _postJson('/api/command', {'action': 'play'});

  @override
  Future<void> pause() => _postJson('/api/command', {'action': 'pause'});

  @override
  Future<void> next() => _postJson('/api/command', {'action': 'next'});

  @override
  Future<void> previous() => _postJson('/api/command', {'action': 'previous'});

  @override
  Future<void> seekTo(double seconds) {
    final target = seconds < 0 ? 0.0 : seconds;
    _seekHoldTarget = target;
    _seekHoldVideoId = _playbackSnapshot.value.videoId;
    _seekHoldUntil = DateTime.now().add(const Duration(milliseconds: 1500));
    _playbackSnapshot.value = _playbackSnapshot.value.copyWith(
      positionSeconds: target,
      updatedAt: DateTime.now(),
    );
    return _postJson(
      '/api/command',
      {'action': 'seekTo', 'seconds': target},
    );
  }

  @override
  Future<void> setVolume(int level) async {
    final clamped = level.clamp(0, 100);
    _volumeHoldUntil = DateTime.now().add(const Duration(milliseconds: 900));
    _playbackSnapshot.value = _playbackSnapshot.value.copyWith(
      volume: clamped,
      muted: clamped == 0,
      updatedAt: DateTime.now(),
    );
    _pendingVolume = clamped;
    if (_volumeInFlight) return;
    _volumeInFlight = true;
    try {
      while (!_disposed && _pendingVolume != null) {
        final next = _pendingVolume!;
        _pendingVolume = null;
        await _postJson(
          '/api/command',
          {'action': 'setVolume', 'level': next},
        );
      }
    } finally {
      _volumeInFlight = false;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _wsStarted = false;

    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    final sub = _wsSub;
    _wsSub = null;
    if (sub != null) {
      await sub.cancel();
    }

    final channel = _wsChannel;
    _wsChannel = null;
    if (channel != null) {
      try {
        await channel.sink.close();
      } catch (_) {}
    }

    if (_ownsHttp) {
      _http.close();
    }

    _connectionState.dispose();
    _connectionError.dispose();
    _playbackSnapshot.dispose();
    _queueSnapshot.dispose();
    _capabilities.dispose();
    _savedTvs.dispose();
    _discoveredTvs.dispose();
    _activeTv.dispose();
  }
}
