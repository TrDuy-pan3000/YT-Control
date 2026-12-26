import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/models/song.dart';
import '../../core/services/youtube_search_service.dart';
import '../../lounge/lounge_models.dart';
import '../../lounge/queue_controller.dart';
import '../../lounge/youtube_lounge_client.dart';
import '../../sync/lan_room_sync.dart';
import 'remote_transport.dart';

class DirectLoungeTransport implements RemoteTransport {
  static const String pairedTvsStorageKey = 'paired_tvs_v2';
  static const String lastPairedScreenIdKey = 'last_paired_screen_id';

  final YouTubeLoungeClient _lounge;
  final QueueController _queue;
  late final LanRoomSync _roomSync;
  final YouTubeSearchService _search;
  final Future<SharedPreferences>? _preferences;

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

  late final LanTvShareResponder _tvShareResponder;
  final Set<String> _hydratedVideoIds = <String>{};
  String? _lastHydratedListId;
  bool _disposed = false;

  StreamSubscription<LoungeEvent>? _eventsSub;
  StreamSubscription<PlaybackSnapshot>? _playbackSub;
  StreamSubscription<RemoteConnectionState>? _connSub;
  StreamSubscription<QueueSnapshot>? _queueSub;

  WebSocketChannel? _hubChannel;
  StreamSubscription<dynamic>? _hubSub;
  bool _usingTvHub = false;
  DateTime? _volumeHoldUntil;

  DirectLoungeTransport({
    YouTubeLoungeClient? loungeClient,
    QueueController? queueController,
    LanRoomSync? roomSync,
    YouTubeSearchService? searchService,
    Future<SharedPreferences>? preferences,
  })  : _lounge = loungeClient ?? YouTubeLoungeClient(),
        _queue = queueController ?? QueueController(),
        _search = searchService ?? YouTubeSearchService(),
        _preferences = preferences {
    _roomSync = roomSync ??
        LanRoomSync(
          queueController: _queue,
          onExecutePlan: _executePlan,
          isTvPlaying: () => _playbackSnapshot.value.isActivePlayback,
        );
    _tvShareResponder = LanTvShareResponder(
      getSharedTvs: () => _savedTvs.value,
    );

    _queueSnapshot.value = _queue.snapshot;
    _playbackSnapshot.value = _lounge.playbackSnapshot;
    _connectionState.value = _lounge.connectionState;
    _bindStreams();
  }

  PlaybackSnapshot _mergeIncomingPlayback(PlaybackSnapshot incoming) {
    final holdUntil = _volumeHoldUntil;
    if (holdUntil != null && DateTime.now().isBefore(holdUntil)) {
      if ((incoming.volume - _playbackSnapshot.value.volume).abs() <= 2) {
        _volumeHoldUntil = null;
        return incoming;
      }
      return incoming.copyWith(
        volume: _playbackSnapshot.value.volume,
        muted: _playbackSnapshot.value.muted,
      );
    }
    return incoming;
  }

  void _bindStreams() {
    _queueSub = _queue.stream.listen((snapshot) {
      if (_disposed || _usingTvHub) return;
      _queueSnapshot.value = snapshot;
    });

    _playbackSub = _lounge.playbackSnapshots.listen((snapshot) {
      if (_disposed || _usingTvHub) return;
      _playbackSnapshot.value = _mergeIncomingPlayback(snapshot);
    });

    _connSub = _lounge.connectionStates.listen((state) {
      if (_disposed || _usingTvHub) return;
      _connectionState.value = state;
      if (state == RemoteConnectionState.connected) {
        _connectionError.value = null;
      }
    });

    _eventsSub = _lounge.events.listen(_handleLoungeEvent);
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

  Future<SharedPreferences> _getPrefs() =>
      _preferences ?? SharedPreferences.getInstance();

  @override
  Future<void> init() async {
    if (_disposed) return;
    await loadSavedTvs();
    unawaited(_tvShareResponder.start());
  }

  @override
  Future<List<PairedTv>> scanNearbyTvs() async {
    if (_disposed) return const [];
    final found = await LanRoomSync.discoverNearbyTvs();

    final discoveredHubs = <String, PairedTv>{
      for (final tv in found)
        if (tv.hasHub && tv.screenId.isNotEmpty) tv.screenId: tv,
    };

    if (discoveredHubs.isNotEmpty && !_disposed) {
      var changed = false;
      final updatedSaved = <PairedTv>[];
      for (final existing in _savedTvs.value) {
        final hub = discoveredHubs[existing.screenId];
        if (hub != null &&
            (existing.hubHost != hub.hubHost ||
                existing.hubPort != hub.hubPort)) {
          updatedSaved.add(
            existing.copyWith(
              hubHost: hub.hubHost,
              hubPort: hub.hubPort,
            ),
          );
          changed = true;
        } else {
          updatedSaved.add(existing);
        }
      }
      if (changed) {
        await _persistSavedTvs(updatedSaved);
      }
    }

    final savedIds = _savedTvs.value.map((t) => t.screenId).toSet();
    final filtered = List<PairedTv>.unmodifiable(
      found.where(
        (tv) => tv.screenId.isEmpty || !savedIds.contains(tv.screenId),
      ),
    );
    if (!_disposed) {
      _discoveredTvs.value = filtered;
    }
    return filtered;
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

  void _removeDiscoveredTv(PairedTv tv) {
    if (_disposed) return;
    _discoveredTvs.value = List<PairedTv>.unmodifiable(
      _discoveredTvs.value
          .where((item) => !_matchesDiscoveredTv(item, tv))
          .toList(),
    );
  }

  @override
  Future<bool> connectDiscoveredTv(PairedTv tv) async {
    if (_disposed) return false;
    _connectionError.value = null;

    if (tv.hasHub) {
      final hubOk = await _tryConnectTvHub(tv);
      if (hubOk) {
        _removeDiscoveredTv(tv);
        return true;
      }
      if (tv.screenId.isEmpty) {
        if (!_disposed) {
          _connectionError.value = 'Không thể kết nối tới TV Hub.';
          _connectionState.value = RemoteConnectionState.error;
        }
        return false;
      }
    }

    try {
      final token = await _lounge.refreshLoungeToken(tv.screenId);
      final paired = tv.copyWith(
        loungeToken: token,
        lastConnectedAt: DateTime.now(),
      );
      await _upsertSavedTv(paired);
      _removeDiscoveredTv(paired);
      return connect(paired);
    } on LoungeException catch (e) {
      if (!_disposed) {
        _connectionError.value = e.message;
        _connectionState.value = RemoteConnectionState.error;
      }
      return false;
    } catch (e) {
      if (!_disposed) {
        _connectionError.value = e.toString();
        _connectionState.value = RemoteConnectionState.error;
      }
      return false;
    }
  }

  @override
  Future<List<PairedTv>> loadSavedTvs() async {
    if (_disposed) return const [];
    final prefs = await _getPrefs();
    final raw = prefs.getString(pairedTvsStorageKey);
    final parsed = <PairedTv>[];

    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          for (final entry in decoded) {
            if (entry is Map<String, dynamic>) {
              final tv = PairedTv.fromJson(entry);
              if (tv.screenId.isNotEmpty && tv.loungeToken.isNotEmpty) {
                parsed.add(tv);
              }
            } else if (entry is Map) {
              final tv = PairedTv.fromJson(Map<String, dynamic>.from(entry));
              if (tv.screenId.isNotEmpty && tv.loungeToken.isNotEmpty) {
                parsed.add(tv);
              }
            }
          }
        }
      } catch (_) {
        // Ignore corrupted saved list and return empty.
      }
    }

    final unmodifiable = List<PairedTv>.unmodifiable(parsed);
    if (!_disposed) {
      _savedTvs.value = unmodifiable;
    }
    return unmodifiable;
  }

  Future<void> _persistSavedTvs(List<PairedTv> tvs) async {
    final unmodifiable = List<PairedTv>.unmodifiable(tvs);
    if (!_disposed) {
      _savedTvs.value = unmodifiable;
    }
    final prefs = await _getPrefs();
    final encoded = jsonEncode(unmodifiable.map((t) => t.toJson()).toList());
    await prefs.setString(pairedTvsStorageKey, encoded);
  }

  Future<void> _upsertSavedTv(PairedTv tv) async {
    final next = _savedTvs.value
        .where((existing) => existing.screenId != tv.screenId)
        .toList();
    next.insert(0, tv);
    await _persistSavedTvs(next);
  }

  @override
  Future<PairedTv> pairWithCode(String code) async {
    final tv = await _lounge.pairWithCode(code);
    await _upsertSavedTv(tv);
    return tv;
  }

  @override
  Future<void> removeSavedTv(String screenId) async {
    final next =
        _savedTvs.value.where((tv) => tv.screenId != screenId).toList();
    await _persistSavedTvs(next);

    final prefs = await _getPrefs();
    if (prefs.getString(lastPairedScreenIdKey) == screenId) {
      await prefs.remove(lastPairedScreenIdKey);
    }

    if (_activeTv.value?.screenId == screenId) {
      await disconnect();
    }
  }

  @override
  Future<bool> checkTvOnline(PairedTv tv) =>
      _lounge.isScreenOnline(tv.loungeToken);

  Future<void> _saveLastScreenId(String screenId) async {
    final prefs = await _getPrefs();
    await prefs.setString(lastPairedScreenIdKey, screenId);
  }

  Map<String, dynamic>? _asMap(Object? raw) {
    if (raw is Map<String, dynamic>) return raw;
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return null;
  }

  Future<void> _closeTvHub() async {
    _usingTvHub = false;
    final sub = _hubSub;
    _hubSub = null;
    if (sub != null) {
      await sub.cancel();
    }
    final channel = _hubChannel;
    _hubChannel = null;
    if (channel != null) {
      try {
        await channel.sink.close();
      } catch (_) {}
    }
  }

  void _sendHubJson(Map<String, dynamic> payload) {
    final channel = _hubChannel;
    if (!_usingTvHub || channel == null) return;
    try {
      channel.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  Future<bool> _tryConnectTvHub(PairedTv tv) async {
    if (_disposed || !tv.hasHub) return false;
    final uri = Uri.parse('ws://${tv.hubHost}:${tv.hubPort}/hub');
    final channel = WebSocketChannel.connect(uri);
    try {
      await channel.ready.timeout(const Duration(milliseconds: 2500));
    } catch (_) {
      try {
        await channel.sink.close();
      } catch (_) {}
      return false;
    }

    if (_disposed) {
      try {
        await channel.sink.close();
      } catch (_) {}
      return false;
    }

    await _closeTvHub();
    _usingTvHub = true;
    _hubChannel = channel;

    await _roomSync.stop();
    await _lounge.disconnect();

    if (_disposed || !identical(_hubChannel, channel)) {
      try {
        await channel.sink.close();
      } catch (_) {}
      return false;
    }

    final connectedTv = tv.copyWith(lastConnectedAt: DateTime.now());
    _activeTv.value = connectedTv;
    _connectionState.value = RemoteConnectionState.connected;
    _connectionError.value = null;

    if (connectedTv.screenId.isNotEmpty && connectedTv.loungeToken.isNotEmpty) {
      await _upsertSavedTv(connectedTv);
      await _saveLastScreenId(connectedTv.screenId);
    }

    _hubSub = channel.stream.listen(
      (raw) => _handleHubMessage(raw, connectedTv),
      onDone: () => _handleHubClosed(channel),
      onError: (_) => _handleHubClosed(channel),
      cancelOnError: true,
    );
    return true;
  }

  void _handleHubClosed(WebSocketChannel channel) {
    if (!identical(_hubChannel, channel)) return;
    _hubChannel = null;
    final sub = _hubSub;
    _hubSub = null;
    _usingTvHub = false;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (!_disposed) {
      _connectionState.value = RemoteConnectionState.disconnected;
    }
  }

  void _handleHubMessage(dynamic raw, PairedTv baseTv) {
    if (_disposed || !_usingTvHub || raw is! String) return;

    Map<String, dynamic>? msg;
    try {
      msg = _asMap(jsonDecode(raw));
    } catch (_) {
      return;
    }
    if (msg == null || msg['type'] != 'state') return;

    _connectionState.value = RemoteConnectionState.connected;
    _connectionError.value = null;

    final playbackMap = _asMap(msg['playbackSnapshot']);
    if (playbackMap != null) {
      _playbackSnapshot.value =
          _mergeIncomingPlayback(PlaybackSnapshot.fromJson(playbackMap));
    }

    final queueMap = _asMap(msg['queueSnapshot']);
    if (queueMap != null) {
      final parsed = QueueSnapshot.fromJson(queueMap);
      final clientCount =
          msg['clientCount'] is num ? (msg['clientCount'] as num).toInt() : 1;
      _queueSnapshot.value = parsed.copyWith(
        peerCount: math.max(0, clientCount - 1),
        syncMode: 'tv_hub',
        isHost: false,
      );
    }

    final capsMap = _asMap(msg['capabilities']);
    if (capsMap != null) {
      _capabilities.value = TvCapabilities.fromJson(capsMap);
    }

    final activeMap = _asMap(msg['activeTv']);
    if (activeMap != null) {
      final fromHub = PairedTv.fromJson(activeMap);
      if (fromHub.screenId.isNotEmpty && fromHub.loungeToken.isNotEmpty) {
        final merged = fromHub.copyWith(
          hubHost: baseTv.hubHost,
          hubPort: baseTv.hubPort,
          lastConnectedAt: DateTime.now(),
        );
        PairedTv? existing;
        for (final item in _savedTvs.value) {
          if (item.screenId == merged.screenId) {
            existing = item;
            break;
          }
        }
        final changed = existing == null ||
            existing.loungeToken != merged.loungeToken ||
            existing.hubHost != merged.hubHost ||
            existing.hubPort != merged.hubPort ||
            existing.name != merged.name;
        _activeTv.value = merged;
        if (changed) {
          unawaited(_upsertSavedTv(merged));
          unawaited(_saveLastScreenId(merged.screenId));
        }
      }
    }
  }

  @override
  Future<bool> connect(PairedTv tv) async {
    if (_disposed) return false;
    _lastHydratedListId = null;
    _connectionError.value = null;
    _activeTv.value = tv;

    if (tv.hasHub) {
      final hubOk = await _tryConnectTvHub(tv);
      if (hubOk) return true;
      if (tv.screenId.isEmpty) {
        if (!_disposed) {
          _activeTv.value = null;
          _connectionError.value = 'Không thể kết nối tới TV Hub.';
          _connectionState.value = RemoteConnectionState.error;
        }
        return false;
      }
    }

    await _closeTvHub();

    try {
      final ok = await _lounge.connect(
        tv,
        onTokenRefreshed: _handleTokenRefreshed,
      );

      if (_disposed) return false;

      if (!ok) {
        _activeTv.value = null;
        _connectionError.value =
            'Không thể kết nối tới TV. Vui lòng kiểm tra SmartTube/YouTube trên TV.';
        return false;
      }

      final updatedTv = (_lounge.activeTv ?? tv).copyWith(
        lastConnectedAt: DateTime.now(),
      );
      _activeTv.value = updatedTv;
      await _upsertSavedTv(updatedTv);
      await _saveLastScreenId(updatedTv.screenId);

      await _roomSync.start(
        screenId: updatedTv.screenId,
        tvName: updatedTv.name,
      );
      return true;
    } on LoungeException catch (e) {
      if (!_disposed) {
        _activeTv.value = null;
        _connectionError.value = e.message;
        _connectionState.value = RemoteConnectionState.error;
      }
      return false;
    } catch (e) {
      if (!_disposed) {
        _activeTv.value = null;
        _connectionError.value = e.toString();
        _connectionState.value = RemoteConnectionState.error;
      }
      return false;
    }
  }

  void _handleTokenRefreshed(PairedTv updatedTv) {
    if (_disposed) return;
    if (_activeTv.value?.screenId == updatedTv.screenId) {
      _activeTv.value = updatedTv;
    }
    unawaited(_upsertSavedTv(updatedTv));
  }

  Future<void> _executePlan(QueueCommandPlan plan) async {
    switch (plan.kind) {
      case QueueActionKind.setPlaylist:
        final videoId = plan.videoId;
        if (videoId != null && videoId.isNotEmpty) {
          await _lounge.setPlaylist(
            videoId: videoId,
            currentIndex: plan.currentIndex >= 0 ? plan.currentIndex : 0,
            videoIds: plan.videoIds.isNotEmpty ? plan.videoIds : null,
          );
        }
        break;
      case QueueActionKind.addVideo:
        final videoId = plan.videoId;
        if (videoId != null && videoId.isNotEmpty) {
          await _lounge.addVideo(videoId);
        }
        break;
      case QueueActionKind.insertVideo:
        final videoId = plan.videoId;
        if (videoId != null && videoId.isNotEmpty) {
          await _lounge.insertVideo(videoId);
        }
        break;
      case QueueActionKind.removeVideo:
        final videoId = plan.videoId;
        if (videoId != null && videoId.isNotEmpty) {
          await _lounge.removeVideo(videoId);
        }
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

  void _handleLoungeEvent(LoungeEvent event) {
    if (_disposed || _usingTvHub) return;

    switch (event) {
      case NowPlayingEvent(:final videoId, :final listId):
        _handleNowPlayingOrPlaylist(videoId: videoId, listId: listId);
        break;
      case PlaylistModifiedEvent(:final videoId, :final listId):
        _handleNowPlayingOrPlaylist(videoId: videoId, listId: listId);
        break;
      case SidAssignedEvent():
      case GSessionAssignedEvent():
      case LoungeStatusEvent():
      case StateChangeEvent():
      case VolumeChangedEvent():
      case ScreenDisconnectedEvent():
        break;
    }
  }

  void _handleNowPlayingOrPlaylist({String? videoId, String? listId}) {
    if (_disposed) return;

    if (videoId != null && videoId.isNotEmpty) {
      _queue.onTvNowPlaying(videoId);
      if (_roomSync.isHost) {
        _roomSync.broadcastCurrentSnapshot();
      }
      if (_hydratedVideoIds.add(videoId)) {
        unawaited(_hydrateVideo(videoId));
      }
    }

    if (listId != null &&
        listId.isNotEmpty &&
        _roomSync.peerCount == 0 &&
        listId != _lastHydratedListId) {
      _lastHydratedListId = listId;
      unawaited(_hydratePlaylist(listId, activeVideoId: videoId));
    }
  }

  Future<void> _hydrateVideo(String videoId) async {
    try {
      final song = await _search.getVideoById(videoId);
      if (_disposed || song == null) return;
      _queue.onTvNowPlaying(videoId, hydratedSong: song);
      if (_roomSync.isHost) {
        _roomSync.broadcastCurrentSnapshot();
      }
    } catch (_) {
      // Keep placeholder metadata if lookup fails.
    }
  }

  Future<void> _hydratePlaylist(
    String listId, {
    String? activeVideoId,
  }) async {
    try {
      final songs = await _search.getPlaylistSongs(listId);
      if (_disposed || songs.isEmpty || _roomSync.peerCount > 0) return;
      _queue.hydratePlaylist(
        songs,
        activeVideoId: activeVideoId ?? _playbackSnapshot.value.videoId,
      );
      if (_roomSync.isHost) {
        _roomSync.broadcastCurrentSnapshot();
      }
    } catch (_) {
      // Keep existing queue if playlist hydration fails.
    }
  }

  @override
  Future<void> disconnect() async {
    _lastHydratedListId = null;
    await _closeTvHub();
    await _roomSync.stop();
    await _lounge.disconnect();
    if (!_disposed) {
      _activeTv.value = null;
      _connectionError.value = null;
      _connectionState.value = RemoteConnectionState.disconnected;
    }
  }

  @override
  Future<List<Song>> searchSongs(String keyword, {bool karaokeMode = true}) =>
      _search.search(keyword, karaokeMode: karaokeMode);

  @override
  Future<List<String>> getSuggestions(
    String query, {
    bool karaokeMode = true,
  }) =>
      _search.getSuggestions(query, karaokeMode: karaokeMode);

  @override
  Future<void> playNow(Song song) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'playNow',
        'song': song.toJson(),
      });
      return;
    }
    await _roomSync.submitPlayNow(song);
  }

  @override
  Future<void> addToQueue(Song song) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'add',
        'song': song.toJson(),
        'tvIsPlaying': _playbackSnapshot.value.isActivePlayback,
      });
      return;
    }
    await _roomSync.submitAddSong(
      song,
      tvIsPlaying: _playbackSnapshot.value.isActivePlayback,
    );
  }

  @override
  Future<void> playNext(Song song) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'playNext',
        'song': song.toJson(),
      });
      return;
    }
    await _roomSync.submitPlayNext(song);
  }

  @override
  Future<void> removeAt(int index) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'remove',
        'index': index,
      });
      return;
    }
    await _roomSync.submitRemoveAt(index);
  }

  @override
  Future<void> reorder(int oldIndex, int newIndex) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'reorder',
        'oldIndex': oldIndex,
        'newIndex': newIndex,
      });
      return;
    }
    await _roomSync.submitReorder(oldIndex, newIndex);
  }

  @override
  Future<void> jumpToIndex(int index) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'queue',
        'action': 'jump',
        'index': index,
      });
      return;
    }
    await _roomSync.submitJumpToIndex(index);
  }

  @override
  Future<void> play() async {
    if (_usingTvHub) {
      _sendHubJson({'type': 'command', 'action': 'play'});
      return;
    }
    await _lounge.play();
  }

  @override
  Future<void> pause() async {
    if (_usingTvHub) {
      _sendHubJson({'type': 'command', 'action': 'pause'});
      return;
    }
    await _lounge.pause();
  }

  @override
  Future<void> next() async {
    if (_usingTvHub) {
      _sendHubJson({'type': 'command', 'action': 'next'});
      return;
    }
    await _roomSync.submitNext();
  }

  @override
  Future<void> previous() async {
    if (_usingTvHub) {
      _sendHubJson({'type': 'command', 'action': 'previous'});
      return;
    }
    await _roomSync.submitPrevious();
  }

  @override
  Future<void> seekTo(double seconds) async {
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'command',
        'action': 'seekTo',
        'seconds': seconds,
      });
      return;
    }
    await _lounge.seekTo(seconds);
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
    if (_usingTvHub) {
      _sendHubJson({
        'type': 'command',
        'action': 'setVolume',
        'level': clamped,
      });
      return;
    }
    await _lounge.setVolume(clamped);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    await _closeTvHub();

    await _eventsSub?.cancel();
    await _playbackSub?.cancel();
    await _connSub?.cancel();
    await _queueSub?.cancel();

    _eventsSub = null;
    _playbackSub = null;
    _connSub = null;
    _queueSub = null;

    await _tvShareResponder.stop();
    await _roomSync.dispose();
    await _lounge.dispose();
    _queue.dispose();
    _search.dispose();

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
