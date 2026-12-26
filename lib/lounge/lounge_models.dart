import '../core/models/song.dart';

class PairedTv {
  final String screenId;
  final String loungeToken;
  final String name;
  final String? hubHost;
  final int? hubPort;
  final DateTime lastConnectedAt;

  const PairedTv({
    required this.screenId,
    required this.loungeToken,
    required this.name,
    this.hubHost,
    this.hubPort,
    required this.lastConnectedAt,
  });

  bool get hasHub =>
      hubHost != null &&
      hubHost!.isNotEmpty &&
      hubPort != null &&
      hubPort! > 0;

  PairedTv copyWith({
    String? screenId,
    String? loungeToken,
    String? name,
    String? hubHost,
    int? hubPort,
    bool clearHub = false,
    DateTime? lastConnectedAt,
  }) {
    return PairedTv(
      screenId: screenId ?? this.screenId,
      loungeToken: loungeToken ?? this.loungeToken,
      name: name ?? this.name,
      hubHost: clearHub ? null : (hubHost ?? this.hubHost),
      hubPort: clearHub ? null : (hubPort ?? this.hubPort),
      lastConnectedAt: lastConnectedAt ?? this.lastConnectedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'screenId': screenId,
        'loungeToken': loungeToken,
        'name': name,
        if (hubHost != null) 'hubHost': hubHost,
        if (hubPort != null) 'hubPort': hubPort,
        'lastConnectedAt': lastConnectedAt.toIso8601String(),
      };

  factory PairedTv.fromJson(Map<String, dynamic> json) {
    final rawDate = json['lastConnectedAt'];
    final rawHost = json['hubHost'];
    final rawPort = json['hubPort'];
    final parsedHost =
        rawHost is String && rawHost.trim().isNotEmpty ? rawHost.trim() : null;
    final parsedPort = rawPort is num
        ? rawPort.toInt()
        : (rawPort is String ? int.tryParse(rawPort) : null);
    return PairedTv(
      screenId: (json['screenId'] ?? '') as String,
      loungeToken: (json['loungeToken'] ?? '') as String,
      name: (json['name'] ?? 'SmartTube TV') as String,
      hubHost: parsedHost,
      hubPort: parsedPort,
      lastConnectedAt: rawDate is String
          ? (DateTime.tryParse(rawDate) ?? DateTime.now())
          : DateTime.now(),
    );
  }
}

enum RemoteConnectionState {
  disconnected,
  connecting,
  connected,
  tvOffline,
  error,
}

enum LoungePlaybackState {
  idle,
  playing,
  paused,
  buffering,
  ended,
}

LoungePlaybackState loungePlaybackStateFromCode(Object? raw) {
  final code = raw is int ? raw : int.tryParse(raw?.toString() ?? '');
  switch (code) {
    case 0:
      return LoungePlaybackState.ended;
    case 1:
      return LoungePlaybackState.playing;
    case 2:
      return LoungePlaybackState.paused;
    case 3:
      return LoungePlaybackState.buffering;
    default:
      return LoungePlaybackState.idle;
  }
}

LoungePlaybackState loungePlaybackStateFromName(String? name) {
  return LoungePlaybackState.values.firstWhere(
    (s) => s.name == name,
    orElse: () => LoungePlaybackState.idle,
  );
}

class PlaybackSnapshot {
  final String? videoId;
  final String? listId;
  final int? currentIndex;
  final LoungePlaybackState state;
  final double positionSeconds;
  final double durationSeconds;
  final int volume;
  final bool muted;
  final DateTime updatedAt;

  const PlaybackSnapshot({
    this.videoId,
    this.listId,
    this.currentIndex,
    this.state = LoungePlaybackState.idle,
    this.positionSeconds = 0,
    this.durationSeconds = 0,
    this.volume = 100,
    this.muted = false,
    required this.updatedAt,
  });

  factory PlaybackSnapshot.initial() => PlaybackSnapshot(
        updatedAt: DateTime.now(),
      );

  bool get isActivePlayback =>
      videoId != null &&
      videoId!.isNotEmpty &&
      (state == LoungePlaybackState.playing ||
          state == LoungePlaybackState.paused ||
          state == LoungePlaybackState.buffering);

  double interpolatedPosition(DateTime now) {
    if (state != LoungePlaybackState.playing) {
      return _clampPosition(positionSeconds);
    }
    final elapsedMs = now.difference(updatedAt).inMilliseconds;
    final elapsed = elapsedMs > 0 ? elapsedMs / 1000.0 : 0.0;
    return _clampPosition(positionSeconds + elapsed);
  }

  double _clampPosition(double pos) {
    if (pos.isNaN || pos.isInfinite || pos < 0) return 0;
    if (durationSeconds > 0 && pos > durationSeconds) return durationSeconds;
    return pos;
  }

  PlaybackSnapshot copyWith({
    String? videoId,
    bool clearVideoId = false,
    String? listId,
    bool clearListId = false,
    int? currentIndex,
    bool clearCurrentIndex = false,
    LoungePlaybackState? state,
    double? positionSeconds,
    double? durationSeconds,
    int? volume,
    bool? muted,
    DateTime? updatedAt,
  }) {
    return PlaybackSnapshot(
      videoId: clearVideoId ? null : (videoId ?? this.videoId),
      listId: clearListId ? null : (listId ?? this.listId),
      currentIndex:
          clearCurrentIndex ? null : (currentIndex ?? this.currentIndex),
      state: state ?? this.state,
      positionSeconds: positionSeconds ?? this.positionSeconds,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      volume: volume ?? this.volume,
      muted: muted ?? this.muted,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'listId': listId,
        'currentIndex': currentIndex,
        'state': state.name,
        'positionSeconds': positionSeconds,
        'durationSeconds': durationSeconds,
        'volume': volume,
        'muted': muted,
        'updatedAt': updatedAt.toIso8601String(),
        'snapshotAgeMs':
            DateTime.now().difference(updatedAt).inMilliseconds.clamp(0, 3600000),
      };

  factory PlaybackSnapshot.fromJson(Map<String, dynamic> json) {
    final pos = json['positionSeconds'];
    final dur = json['durationSeconds'];
    final vol = json['volume'];
    final rawDate = json['updatedAt'];
    final rawAge = json['snapshotAgeMs'];
    final resolvedUpdatedAt = rawAge is num
        ? DateTime.now().subtract(
            Duration(milliseconds: rawAge.toInt().clamp(0, 3600000)),
          )
        : (rawDate is String
            ? (DateTime.tryParse(rawDate) ?? DateTime.now())
            : DateTime.now());
    return PlaybackSnapshot(
      videoId: json['videoId'] as String?,
      listId: json['listId'] as String?,
      currentIndex: json['currentIndex'] is num
          ? (json['currentIndex'] as num).toInt()
          : null,
      state: loungePlaybackStateFromName(json['state'] as String?),
      positionSeconds: pos is num ? pos.toDouble() : 0,
      durationSeconds: dur is num ? dur.toDouble() : 0,
      volume: vol is num ? vol.toInt().clamp(0, 100) : 100,
      muted: json['muted'] == true,
      updatedAt: resolvedUpdatedAt,
    );
  }
}

class TvCapabilities {
  final bool canAddVideo;
  final bool canInsertVideo;
  final bool canRemoveVideo;
  final bool canSetVolume;
  final bool canHydrateListId;

  const TvCapabilities({
    this.canAddVideo = true,
    this.canInsertVideo = true,
    this.canRemoveVideo = true,
    this.canSetVolume = true,
    this.canHydrateListId = true,
  });

  TvCapabilities copyWith({
    bool? canAddVideo,
    bool? canInsertVideo,
    bool? canRemoveVideo,
    bool? canSetVolume,
    bool? canHydrateListId,
  }) {
    return TvCapabilities(
      canAddVideo: canAddVideo ?? this.canAddVideo,
      canInsertVideo: canInsertVideo ?? this.canInsertVideo,
      canRemoveVideo: canRemoveVideo ?? this.canRemoveVideo,
      canSetVolume: canSetVolume ?? this.canSetVolume,
      canHydrateListId: canHydrateListId ?? this.canHydrateListId,
    );
  }

  Map<String, dynamic> toJson() => {
        'canAddVideo': canAddVideo,
        'canInsertVideo': canInsertVideo,
        'canRemoveVideo': canRemoveVideo,
        'canSetVolume': canSetVolume,
        'canHydrateListId': canHydrateListId,
      };

  factory TvCapabilities.fromJson(Map<String, dynamic> json) => TvCapabilities(
        canAddVideo: json['canAddVideo'] != false,
        canInsertVideo: json['canInsertVideo'] != false,
        canRemoveVideo: json['canRemoveVideo'] != false,
        canSetVolume: json['canSetVolume'] != false,
        canHydrateListId: json['canHydrateListId'] != false,
      );
}

class QueueSnapshot {
  final List<Song> items;
  final int currentIndex;
  final int version;
  final bool hasDeferredReorder;
  final String syncMode;
  final int peerCount;
  final bool isHost;

  const QueueSnapshot({
    this.items = const [],
    this.currentIndex = -1,
    this.version = 0,
    this.hasDeferredReorder = false,
    this.syncMode = 'local',
    this.peerCount = 0,
    this.isHost = true,
  });

  factory QueueSnapshot.empty() => const QueueSnapshot();

  Song? get currentSong =>
      (currentIndex >= 0 && currentIndex < items.length)
          ? items[currentIndex]
          : null;

  bool get hasNext => currentIndex + 1 < items.length;
  bool get hasPrevious => currentIndex > 0;

  QueueSnapshot copyWith({
    List<Song>? items,
    int? currentIndex,
    int? version,
    bool? hasDeferredReorder,
    String? syncMode,
    int? peerCount,
    bool? isHost,
  }) {
    return QueueSnapshot(
      items: items ?? this.items,
      currentIndex: currentIndex ?? this.currentIndex,
      version: version ?? this.version,
      hasDeferredReorder: hasDeferredReorder ?? this.hasDeferredReorder,
      syncMode: syncMode ?? this.syncMode,
      peerCount: peerCount ?? this.peerCount,
      isHost: isHost ?? this.isHost,
    );
  }

  Map<String, dynamic> toJson() => {
        'items': items.map((s) => s.toJson()).toList(),
        'currentIndex': currentIndex,
        'version': version,
        'hasDeferredReorder': hasDeferredReorder,
        'syncMode': syncMode,
        'peerCount': peerCount,
        'isHost': isHost,
      };

  factory QueueSnapshot.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'];
    final parsedItems = <Song>[];
    if (rawItems is List) {
      for (final item in rawItems) {
        if (item is Map<String, dynamic>) {
          parsedItems.add(Song.fromJson(item));
        } else if (item is Map) {
          parsedItems.add(Song.fromJson(Map<String, dynamic>.from(item)));
        }
      }
    }
    return QueueSnapshot(
      items: List.unmodifiable(parsedItems),
      currentIndex: json['currentIndex'] is num
          ? (json['currentIndex'] as num).toInt()
          : -1,
      version: json['version'] is num ? (json['version'] as num).toInt() : 0,
      hasDeferredReorder: json['hasDeferredReorder'] == true,
      syncMode: (json['syncMode'] ?? 'local') as String,
      peerCount:
          json['peerCount'] is num ? (json['peerCount'] as num).toInt() : 0,
      isHost: json['isHost'] != false,
    );
  }
}

sealed class LoungeEvent {
  final int eventId;
  const LoungeEvent(this.eventId);
}

class SidAssignedEvent extends LoungeEvent {
  final String sid;
  const SidAssignedEvent(super.eventId, this.sid);
}

class GSessionAssignedEvent extends LoungeEvent {
  final String gsessionId;
  const GSessionAssignedEvent(super.eventId, this.gsessionId);
}

class LoungeStatusEvent extends LoungeEvent {
  final bool screenOnline;
  final String? screenName;
  const LoungeStatusEvent(super.eventId, this.screenOnline, {this.screenName});
}

class NowPlayingEvent extends LoungeEvent {
  final String? videoId;
  final String? listId;
  final int? currentIndex;
  final LoungePlaybackState state;
  final double currentTime;
  final double duration;

  const NowPlayingEvent(
    super.eventId, {
    this.videoId,
    this.listId,
    this.currentIndex,
    required this.state,
    required this.currentTime,
    required this.duration,
  });
}

class StateChangeEvent extends LoungeEvent {
  final LoungePlaybackState state;
  final double currentTime;
  final double duration;

  const StateChangeEvent(
    super.eventId, {
    required this.state,
    required this.currentTime,
    required this.duration,
  });
}

class VolumeChangedEvent extends LoungeEvent {
  final int volume;
  final bool muted;

  const VolumeChangedEvent(
    super.eventId, {
    required this.volume,
    required this.muted,
  });
}

class PlaylistModifiedEvent extends LoungeEvent {
  final String? videoId;
  final String? listId;

  const PlaylistModifiedEvent(
    super.eventId, {
    this.videoId,
    this.listId,
  });
}

class ScreenDisconnectedEvent extends LoungeEvent {
  const ScreenDisconnectedEvent(super.eventId);
}
