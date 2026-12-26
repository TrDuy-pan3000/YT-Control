import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'lounge_models.dart';
import 'lounge_parser.dart';

class LoungeException implements Exception {
  final String message;
  final int? statusCode;
  const LoungeException(this.message, {this.statusCode});

  @override
  String toString() =>
      'LoungeException($message${statusCode != null ? ', status=$statusCode' : ''})';
}

class YouTubeLoungeClient {
  static const String _pairingBase = 'https://www.youtube.com/api/lounge/pairing';
  static const String _bindUrl = 'https://www.youtube.com/api/lounge/bc/bind';
  static const List<int> _backoffSeconds = [2, 4, 8, 15];

  final http.Client _http;
  final bool _ownsHttp;
  final String clientId;
  final String clientName;
  final Duration commandTimeout;

  final StreamController<LoungeEvent> _eventsController =
      StreamController<LoungeEvent>.broadcast();
  final StreamController<RemoteConnectionState> _connController =
      StreamController<RemoteConnectionState>.broadcast();
  final StreamController<PlaybackSnapshot> _playbackController =
      StreamController<PlaybackSnapshot>.broadcast();

  final LoungeChunkParser _parser = LoungeChunkParser();

  PairedTv? _activeTv;
  void Function(PairedTv updatedTv)? _onTokenRefreshed;
  String? _sid;
  String? _gsessionId;
  int _rid = 0;
  int _ofs = 0;
  int _backoffIndex = 0;
  bool _manualDisconnect = true;
  bool _disposed = false;
  int _connectionGeneration = 0;
  http.Client? _pollClient;
  bool _volumeInFlight = false;
  int? _pendingVolume;
  DateTime? _volumeGraceUntil;
  DateTime? _seekGraceUntil;
  double? _seekGraceTarget;

  RemoteConnectionState _connectionState = RemoteConnectionState.disconnected;
  PlaybackSnapshot _playback = PlaybackSnapshot.initial();

  YouTubeLoungeClient({
    http.Client? httpClient,
    String? clientId,
    this.clientName = 'YT-Control',
    this.commandTimeout = const Duration(seconds: 10),
  })  : _http = httpClient ?? http.Client(),
        _ownsHttp = httpClient == null,
        clientId = clientId ?? _generateClientId();

  static String _generateClientId() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  Stream<LoungeEvent> get events => _eventsController.stream;
  Stream<RemoteConnectionState> get connectionStates => _connController.stream;
  Stream<PlaybackSnapshot> get playbackSnapshots => _playbackController.stream;

  RemoteConnectionState get connectionState => _connectionState;
  PlaybackSnapshot get playbackSnapshot => _playback;
  PairedTv? get activeTv => _activeTv;
  String? get sid => _sid;
  String? get gsessionId => _gsessionId;
  bool get isBound => _sid != null && _gsessionId != null;

  void _setConnectionState(RemoteConnectionState state) {
    if (_disposed) return;
    _connectionState = state;
    if (!_connController.isClosed) {
      _connController.add(state);
    }
  }

  void _emitPlayback(PlaybackSnapshot next) {
    if (_disposed) return;
    _playback = next;
    if (!_playbackController.isClosed) {
      _playbackController.add(next);
    }
  }

  /// Pair with a 12-digit TV Code displayed in SmartTube / YouTube TV Settings.
  Future<PairedTv> pairWithCode(String rawCode) async {
    final code = sanitizeTvCode(rawCode);
    if (code == null) {
      throw const LoungeException('Mã TV phải gồm đúng 12 chữ số.');
    }

    final response = await _http
        .post(
          Uri.parse('$_pairingBase/get_screen'),
          body: {'pairing_code': code},
        )
        .timeout(commandTimeout);

    if (response.statusCode != 200) {
      throw LoungeException(
        'Mã TV không hợp lệ hoặc đã hết hạn.',
        statusCode: response.statusCode,
      );
    }

    dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      throw const LoungeException('Phản hồi ghép nối không hợp lệ.');
    }

    final screen = decoded is Map ? decoded['screen'] : null;
    if (screen is! Map) {
      throw const LoungeException('Không tìm thấy thông tin TV từ mã này.');
    }

    final screenId = screen['screenId']?.toString();
    final loungeToken = screen['loungeToken']?.toString();
    if (screenId == null ||
        screenId.isEmpty ||
        loungeToken == null ||
        loungeToken.isEmpty) {
      throw const LoungeException('Thiếu screenId hoặc loungeToken từ YouTube.');
    }

    final name = screen['name']?.toString().trim();
    return PairedTv(
      screenId: screenId,
      loungeToken: loungeToken,
      name: (name != null && name.isNotEmpty) ? name : 'SmartTube TV',
      lastConnectedAt: DateTime.now(),
    );
  }

  /// Refreshes the short-lived lounge token for an already paired [screenId].
  Future<String> refreshLoungeToken(String screenId) async {
    final response = await _http
        .post(
          Uri.parse('$_pairingBase/get_lounge_token_batch'),
          body: {'screen_ids': screenId},
        )
        .timeout(commandTimeout);

    if (response.statusCode != 200) {
      throw LoungeException(
        'Không thể làm mới loungeToken.',
        statusCode: response.statusCode,
      );
    }

    final decoded = jsonDecode(response.body);
    final screens = decoded is Map ? decoded['screens'] : null;
    if (screens is List && screens.isNotEmpty && screens.first is Map) {
      final token = (screens.first as Map)['loungeToken']?.toString();
      if (token != null && token.isNotEmpty) {
        return token;
      }
    }
    throw const LoungeException('Không tìm thấy loungeToken mới.');
  }

  /// Checks whether the paired TV is currently online in Lounge.
  Future<bool> isScreenOnline(String loungeToken) async {
    try {
      final response = await _http
          .post(
            Uri.parse('$_pairingBase/get_screen_availability'),
            body: {'lounge_token': loungeToken},
          )
          .timeout(commandTimeout);

      if (response.statusCode != 200) return false;
      final decoded = jsonDecode(response.body);
      final screens = decoded is Map ? decoded['screens'] : null;
      if (screens is List && screens.isNotEmpty && screens.first is Map) {
        final status = (screens.first as Map)['status']?.toString();
        return status == 'online';
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Opens a Lounge session to [tv], auto-refreshing expired tokens when needed.
  Future<bool> connect(
    PairedTv tv, {
    void Function(PairedTv updatedTv)? onTokenRefreshed,
    bool startPolling = true,
  }) async {
    await disconnect();
    _manualDisconnect = false;
    _activeTv = tv;
    _onTokenRefreshed = onTokenRefreshed;
    _backoffIndex = 0;
    final gen = ++_connectionGeneration;

    _setConnectionState(RemoteConnectionState.connecting);

    final ok = await _bindWithTokenRetry(gen);
    if (!ok || _manualDisconnect || gen != _connectionGeneration) {
      return false;
    }

    await getNowPlaying();
    if (startPolling && !_manualDisconnect && gen == _connectionGeneration) {
      unawaited(_pollLoop(gen));
    }
    return true;
  }

  Future<bool> _bindWithTokenRetry(int gen, {bool alreadyRefreshed = false}) async {
    final tv = _activeTv;
    if (tv == null || _manualDisconnect || gen != _connectionGeneration) {
      return false;
    }

    _parser.reset(resetEventId: true);
    _sid = null;
    _gsessionId = null;
    _rid = 0;
    _ofs = 0;

    final query = <String, String>{
      'VER': '8',
      'v': '2',
      'RID': '${++_rid}',
      'CVER': '1',
      'loungeIdToken': tv.loungeToken,
      'app': 'youtube-desktop',
      'mdx-version': '3',
      'name': clientName,
      'id': clientId,
      'device': 'REMOTE_CONTROL',
    };

    try {
      final response = await _http
          .post(
            Uri.parse(_bindUrl).replace(queryParameters: query),
            headers: const {
              'Content-Type': 'application/x-www-form-urlencoded',
            },
          )
          .timeout(commandTimeout);

      if (_isAuthOrSidError(response.statusCode, response.body)) {
        if (!alreadyRefreshed) {
          final refreshed = await _tryRefreshActiveToken();
          if (refreshed) {
            return _bindWithTokenRetry(gen, alreadyRefreshed: true);
          }
        }
        _setConnectionState(RemoteConnectionState.error);
        return false;
      }

      if (response.statusCode != 200) {
        _setConnectionState(RemoteConnectionState.error);
        return false;
      }

      final events = _parser.addChunk(response.body);
      for (final event in events) {
        _handleEvent(event);
      }

      if (!isBound) {
        _setConnectionState(RemoteConnectionState.error);
        return false;
      }

      _backoffIndex = 0;
      if (_connectionState == RemoteConnectionState.connecting) {
        _setConnectionState(RemoteConnectionState.connected);
      }
      return true;
    } catch (_) {
      _setConnectionState(RemoteConnectionState.error);
      return false;
    }
  }

  Future<bool> _tryRefreshActiveToken() async {
    final tv = _activeTv;
    if (tv == null) return false;
    try {
      final newToken = await refreshLoungeToken(tv.screenId);
      final updated = tv.copyWith(
        loungeToken: newToken,
        lastConnectedAt: DateTime.now(),
      );
      _activeTv = updated;
      _onTokenRefreshed?.call(updated);
      return true;
    } catch (_) {
      return false;
    }
  }

  bool _isAuthOrSidError(int statusCode, String body) {
    if (statusCode == 401 || statusCode == 403) return true;
    if (statusCode == 400 &&
        body.toLowerCase().contains('unknown sid')) {
      return true;
    }
    if (statusCode == 404 &&
        body.toLowerCase().contains('unknown sid')) {
      return true;
    }
    return false;
  }

  Future<void> _pollLoop(int gen) async {
    while (!_manualDisconnect && !_disposed && gen == _connectionGeneration) {
      final tv = _activeTv;
      if (tv == null || !isBound) {
        final bound = await _bindWithTokenRetry(gen);
        if (!bound) {
          await _delayBackoff(gen);
          continue;
        }
      }

      final pollClient = _ownsHttp ? http.Client() : _http;
      if (_ownsHttp) _pollClient = pollClient;

      try {
        final uri = Uri.parse(_bindUrl).replace(queryParameters: {
          'VER': '8',
          'RID': 'rpc',
          'SID': _sid!,
          'gsessionid': _gsessionId!,
          'AID': '${_parser.lastEventId}',
          'CI': '0',
          'TYPE': 'xmlhttp',
          'loungeIdToken': _activeTv!.loungeToken,
        });

        final request = http.Request('GET', uri);
        final streamed = await pollClient.send(request);

        if (_isAuthOrSidError(streamed.statusCode, '')) {
          final body = await streamed.stream.bytesToString();
          if (_isAuthOrSidError(streamed.statusCode, body)) {
            await _tryRefreshActiveToken();
            _sid = null;
            _gsessionId = null;
            await _delayBackoff(gen);
            continue;
          }
        }

        if (streamed.statusCode != 200) {
          _sid = null;
          _gsessionId = null;
          await _delayBackoff(gen);
          continue;
        }

        _backoffIndex = 0;
        await for (final chunk in streamed.stream.transform(utf8.decoder)) {
          if (_manualDisconnect || gen != _connectionGeneration) break;
          final events = _parser.addChunk(chunk);
          for (final event in events) {
            _handleEvent(event);
          }
        }
      } catch (_) {
        if (_manualDisconnect || gen != _connectionGeneration) break;
        _setConnectionState(RemoteConnectionState.connecting);
        _sid = null;
        _gsessionId = null;
        await _delayBackoff(gen);
      } finally {
        if (_ownsHttp) {
          pollClient.close();
          if (identical(_pollClient, pollClient)) _pollClient = null;
        }
      }
    }
  }

  Future<void> _delayBackoff(int gen) async {
    if (_manualDisconnect || _disposed || gen != _connectionGeneration) return;
    final seconds = _backoffSeconds[_backoffIndex.clamp(0, _backoffSeconds.length - 1)];
    if (_backoffIndex < _backoffSeconds.length - 1) _backoffIndex++;
    await Future.delayed(Duration(seconds: seconds));
  }

  void _handleEvent(LoungeEvent event) {
    if (_disposed) return;

    switch (event) {
      case SidAssignedEvent(:final sid):
        _sid = sid;
        break;
      case GSessionAssignedEvent(:final gsessionId):
        _gsessionId = gsessionId;
        break;
      case LoungeStatusEvent(:final screenOnline):
        _setConnectionState(
          screenOnline
              ? RemoteConnectionState.connected
              : RemoteConnectionState.tvOffline,
        );
        break;
      case ScreenDisconnectedEvent():
        _setConnectionState(RemoteConnectionState.tvOffline);
        _emitPlayback(_playback.copyWith(
          state: LoungePlaybackState.idle,
          updatedAt: DateTime.now(),
        ));
        break;
      case NowPlayingEvent(
          :final videoId,
          :final listId,
          :final currentIndex,
          :final state,
          :final currentTime,
          :final duration,
        ):
        var effectiveTime = currentTime;
        final seekUntil = _seekGraceUntil;
        final seekTarget = _seekGraceTarget;
        if (seekUntil != null &&
            seekTarget != null &&
            videoId == _playback.videoId &&
            DateTime.now().isBefore(seekUntil)) {
          if ((currentTime - seekTarget).abs() <= 3.0) {
            _seekGraceUntil = null;
            _seekGraceTarget = null;
          } else {
            effectiveTime = _playback.positionSeconds;
          }
        }
        _emitPlayback(_playback.copyWith(
          videoId: videoId,
          clearVideoId: videoId == null,
          listId: listId,
          clearListId: listId == null,
          currentIndex: currentIndex,
          clearCurrentIndex: currentIndex == null,
          state: state,
          positionSeconds: effectiveTime,
          durationSeconds: duration,
          updatedAt: DateTime.now(),
        ));
        break;
      case StateChangeEvent(:final state, :final currentTime, :final duration):
        var effectiveTime = currentTime;
        final seekUntil = _seekGraceUntil;
        final seekTarget = _seekGraceTarget;
        if (seekUntil != null &&
            seekTarget != null &&
            DateTime.now().isBefore(seekUntil)) {
          if ((currentTime - seekTarget).abs() <= 3.0) {
            _seekGraceUntil = null;
            _seekGraceTarget = null;
          } else {
            effectiveTime = _playback.positionSeconds;
          }
        }
        _emitPlayback(_playback.copyWith(
          state: state,
          positionSeconds: effectiveTime,
          durationSeconds: duration > 0 ? duration : _playback.durationSeconds,
          updatedAt: DateTime.now(),
        ));
        break;
      case VolumeChangedEvent(:final volume, :final muted):
        final graceUntil = _volumeGraceUntil;
        if (graceUntil != null && DateTime.now().isBefore(graceUntil)) {
          if ((volume - _playback.volume).abs() > 2) {
            break;
          }
          _volumeGraceUntil = null;
        }
        _emitPlayback(_playback.copyWith(
          volume: volume,
          muted: muted,
          updatedAt: DateTime.now(),
        ));
        break;
      case PlaylistModifiedEvent(:final videoId, :final listId):
        final changedVideo = videoId != null && videoId != _playback.videoId;
        if (changedVideo) {
          _seekGraceUntil = null;
          _seekGraceTarget = null;
          _emitPlayback(_playback.copyWith(
            videoId: videoId,
            listId: listId ?? _playback.listId,
            state: LoungePlaybackState.buffering,
            positionSeconds: 0,
            durationSeconds: 0,
            updatedAt: DateTime.now(),
          ));
        } else {
          _emitPlayback(_playback.copyWith(
            videoId: videoId ?? _playback.videoId,
            listId: listId ?? _playback.listId,
            updatedAt: DateTime.now(),
          ));
        }
        break;
    }

    if (!_eventsController.isClosed) {
      _eventsController.add(event);
    }
  }

  /// Sends a single Lounge command (`req0__sc=<sc>`).
  /// Auto-refreshes the lounge token and retries once on 401/403 or `Unknown SID`.
  Future<bool> sendCommand(
    String sc, [
    Map<String, String> params = const {},
    bool isRetry = false,
  ]) async {
    final tv = _activeTv;
    if (tv == null || !isBound) return false;

    final query = <String, String>{
      'VER': '8',
      'v': '2',
      'SID': _sid!,
      'gsessionid': _gsessionId!,
      'RID': '${++_rid}',
      'CVER': '1',
      'loungeIdToken': tv.loungeToken,
      'app': 'youtube-desktop',
      'mdx-version': '3',
    };

    final body = <String, String>{
      'count': '1',
      'ofs': '${_ofs++}',
      'req0__sc': sc,
    };
    for (final entry in params.entries) {
      body['req0_${entry.key}'] = entry.value;
    }

    try {
      final response = await _http
          .post(
            Uri.parse(_bindUrl).replace(queryParameters: query),
            body: body,
          )
          .timeout(commandTimeout);

      if (_isAuthOrSidError(response.statusCode, response.body) && !isRetry) {
        final refreshed = await _tryRefreshActiveToken();
        if (refreshed) {
          final rebound = await _bindWithTokenRetry(
            _connectionGeneration,
            alreadyRefreshed: true,
          );
          if (rebound) {
            return sendCommand(sc, params, true);
          }
        }
        return false;
      }

      return response.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<bool> getNowPlaying() => sendCommand('getNowPlaying');

  Future<bool> setPlaylist({
    required String videoId,
    int currentIndex = 0,
    List<String>? videoIds,
    double currentTime = 0,
  }) {
    final params = <String, String>{
      'videoId': videoId,
      'currentIndex': '$currentIndex',
      if (currentTime > 0) 'currentTime': currentTime.toStringAsFixed(1),
      if (videoIds != null && videoIds.isNotEmpty)
        'videoIds': videoIds.join(','),
    };
    return sendCommand('setPlaylist', params);
  }

  Future<bool> addVideo(String videoId) =>
      sendCommand('addVideo', {'videoId': videoId});

  Future<bool> insertVideo(String videoId) =>
      sendCommand('insertVideo', {'videoId': videoId});

  Future<bool> removeVideo(String videoId) =>
      sendCommand('removeVideo', {'videoId': videoId});

  Future<bool> play() => sendCommand('play');
  Future<bool> pause() => sendCommand('pause');
  Future<bool> next() => sendCommand('next');
  Future<bool> previous() => sendCommand('previous');

  Future<bool> seekTo(double seconds) {
    final target = max(0.0, seconds);
    _seekGraceTarget = target;
    _seekGraceUntil = DateTime.now().add(const Duration(milliseconds: 1500));
    _emitPlayback(_playback.copyWith(
      positionSeconds: target,
      updatedAt: DateTime.now(),
    ));
    return sendCommand('seekTo', {'newTime': target.toStringAsFixed(1)});
  }

  Future<bool> setVolume(int level) async {
    final target = level.clamp(0, 100);
    _volumeGraceUntil = DateTime.now().add(const Duration(milliseconds: 1200));
    _emitPlayback(_playback.copyWith(
      volume: target,
      muted: target == 0,
      updatedAt: DateTime.now(),
    ));
    _pendingVolume = target;
    if (_volumeInFlight) return true;
    _volumeInFlight = true;
    var lastResult = true;
    try {
      while (!_disposed && !_manualDisconnect && _pendingVolume != null) {
        final next = _pendingVolume!;
        _pendingVolume = null;
        lastResult = await sendCommand('setVolume', {'volume': '$next'});
      }
      return lastResult;
    } finally {
      _volumeInFlight = false;
    }
  }

  Future<void> disconnect() async {
    _manualDisconnect = true;
    _connectionGeneration++;
    _pendingVolume = null;
    _volumeGraceUntil = null;
    _seekGraceUntil = null;
    _seekGraceTarget = null;
    _pollClient?.close();
    _pollClient = null;
    _sid = null;
    _gsessionId = null;
    _parser.reset(resetEventId: true);
    if (!_disposed) {
      _setConnectionState(RemoteConnectionState.disconnected);
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    await disconnect();
    if (_ownsHttp) {
      _http.close();
    }
    await _eventsController.close();
    await _connController.close();
    await _playbackController.close();
  }
}
