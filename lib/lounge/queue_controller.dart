import 'dart:async';

import '../core/models/song.dart';
import 'lounge_models.dart';

enum QueueActionKind {
  setPlaylist,
  addVideo,
  insertVideo,
  removeVideo,
  next,
  previous,
  none,
}

class QueueCommandPlan {
  final QueueActionKind kind;
  final String? videoId;
  final int currentIndex;
  final List<String> videoIds;

  const QueueCommandPlan({
    required this.kind,
    this.videoId,
    this.currentIndex = -1,
    this.videoIds = const [],
  });

  static const QueueCommandPlan none =
      QueueCommandPlan(kind: QueueActionKind.none);

  @override
  String toString() =>
      'QueueCommandPlan(kind: $kind, videoId: $videoId, currentIndex: $currentIndex, videoIds: ${videoIds.length})';
}

class QueueController {
  QueueSnapshot _snapshot;
  final StreamController<QueueSnapshot> _controller =
      StreamController<QueueSnapshot>.broadcast();
  bool _disposed = false;

  QueueController({QueueSnapshot? initialSnapshot})
      : _snapshot = initialSnapshot ?? QueueSnapshot.empty();

  QueueSnapshot get snapshot => _snapshot;

  Stream<QueueSnapshot> get stream => _controller.stream;

  static Song placeholderSong(String videoId) => Song(
        videoId: videoId,
        title: 'YouTube ($videoId)',
        thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
        duration: '--:--',
        channelName: 'SmartTube TV',
      );

  static bool _isPlaceholder(Song song) =>
      song.title.isEmpty ||
      song.title == 'YouTube (${song.videoId})' ||
      (song.duration == '--:--' && song.channelName == 'SmartTube TV');

  List<String> _videoIds(List<Song> items) =>
      List<String>.unmodifiable(items.map((s) => s.videoId));

  void _emit(QueueSnapshot next) {
    _snapshot = next;
    if (!_disposed && !_controller.isClosed) {
      _controller.add(next);
    }
  }

  QueueCommandPlan addSong(Song song, {required bool tvIsPlaying}) {
    if (_snapshot.items.isEmpty && !tvIsPlaying) {
      final nextItems = List<Song>.unmodifiable([song]);
      _emit(_snapshot.copyWith(
        items: nextItems,
        currentIndex: 0,
        version: _snapshot.version + 1,
        hasDeferredReorder: false,
      ));
      return QueueCommandPlan(
        kind: QueueActionKind.setPlaylist,
        videoId: song.videoId,
        currentIndex: 0,
        videoIds: [song.videoId],
      );
    }

    final nextItems = List<Song>.unmodifiable([..._snapshot.items, song]);
    _emit(_snapshot.copyWith(
      items: nextItems,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: QueueActionKind.addVideo,
      videoId: song.videoId,
      currentIndex: _snapshot.currentIndex,
      videoIds: _videoIds(nextItems),
    );
  }

  QueueCommandPlan playNow(Song song) {
    final items = List<Song>.from(_snapshot.items);
    final existingIdx = items.indexWhere((s) => s.videoId == song.videoId);
    final int newIdx;

    if (existingIdx != -1) {
      newIdx = existingIdx;
      if (_isPlaceholder(items[existingIdx]) && !_isPlaceholder(song)) {
        items[existingIdx] = song;
      }
    } else if (items.isEmpty) {
      items.add(song);
      newIdx = 0;
    } else {
      newIdx = (_snapshot.currentIndex + 1).clamp(0, items.length);
      items.insert(newIdx, song);
    }

    final nextItems = List<Song>.unmodifiable(items);
    final allIds = _videoIds(nextItems);
    _emit(_snapshot.copyWith(
      items: nextItems,
      currentIndex: newIdx,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: QueueActionKind.setPlaylist,
      videoId: song.videoId,
      currentIndex: newIdx,
      videoIds: allIds,
    );
  }

  QueueCommandPlan playNext(Song song) {
    if (_snapshot.items.isEmpty) {
      return addSong(song, tvIsPlaying: false);
    }

    final items = List<Song>.from(_snapshot.items);
    final insertIndex = (_snapshot.currentIndex + 1).clamp(0, items.length);
    final strictlyBeforeEnd = insertIndex < items.length;
    items.insert(insertIndex, song);

    final nextItems = List<Song>.unmodifiable(items);
    _emit(_snapshot.copyWith(
      items: nextItems,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: strictlyBeforeEnd
          ? QueueActionKind.insertVideo
          : QueueActionKind.addVideo,
      videoId: song.videoId,
      currentIndex: _snapshot.currentIndex,
      videoIds: _videoIds(nextItems),
    );
  }

  QueueCommandPlan removeAt(int index) {
    if (index < 0 || index >= _snapshot.items.length) {
      return QueueCommandPlan.none;
    }

    final items = List<Song>.from(_snapshot.items);
    final removed = items.removeAt(index);
    final nextItems = List<Song>.unmodifiable(items);

    if (index != _snapshot.currentIndex) {
      final nextCurrent = index < _snapshot.currentIndex
          ? _snapshot.currentIndex - 1
          : _snapshot.currentIndex;
      _emit(_snapshot.copyWith(
        items: nextItems,
        currentIndex: nextCurrent,
        version: _snapshot.version + 1,
      ));
      return QueueCommandPlan(
        kind: QueueActionKind.removeVideo,
        videoId: removed.videoId,
        currentIndex: nextCurrent,
        videoIds: _videoIds(nextItems),
      );
    }

    if (nextItems.isEmpty) {
      _emit(_snapshot.copyWith(
        items: const [],
        currentIndex: -1,
        hasDeferredReorder: false,
        version: _snapshot.version + 1,
      ));
      return QueueCommandPlan.none;
    }

    final nextCurrent = index.clamp(0, nextItems.length - 1);
    _emit(_snapshot.copyWith(
      items: nextItems,
      currentIndex: nextCurrent,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: QueueActionKind.setPlaylist,
      videoId: nextItems[nextCurrent].videoId,
      currentIndex: nextCurrent,
      videoIds: _videoIds(nextItems),
    );
  }

  QueueCommandPlan reorder(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _snapshot.items.length) {
      return QueueCommandPlan.none;
    }
    if (oldIndex < newIndex) {
      newIndex -= 1;
    }
    if (newIndex < 0 ||
        newIndex >= _snapshot.items.length ||
        newIndex == oldIndex) {
      return QueueCommandPlan.none;
    }

    final items = List<Song>.from(_snapshot.items);
    final moved = items.removeAt(oldIndex);
    items.insert(newIndex, moved);

    var nextCurrent = _snapshot.currentIndex;
    if (nextCurrent == oldIndex) {
      nextCurrent = newIndex;
    } else if (oldIndex < nextCurrent && newIndex >= nextCurrent) {
      nextCurrent -= 1;
    } else if (oldIndex > nextCurrent && newIndex <= nextCurrent) {
      nextCurrent += 1;
    }

    _emit(_snapshot.copyWith(
      items: List<Song>.unmodifiable(items),
      currentIndex: nextCurrent,
      hasDeferredReorder: true,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan.none;
  }

  QueueCommandPlan jumpToIndex(int index) {
    if (index < 0 || index >= _snapshot.items.length) {
      return QueueCommandPlan.none;
    }

    final allIds = _videoIds(_snapshot.items);
    _emit(_snapshot.copyWith(
      currentIndex: index,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: QueueActionKind.setPlaylist,
      videoId: _snapshot.items[index].videoId,
      currentIndex: index,
      videoIds: allIds,
    );
  }

  QueueCommandPlan next() {
    if (!_snapshot.hasNext) {
      return QueueCommandPlan.none;
    }

    final nextIndex = _snapshot.currentIndex + 1;
    final hadDeferred = _snapshot.hasDeferredReorder;
    final allIds = _videoIds(_snapshot.items);
    _emit(_snapshot.copyWith(
      currentIndex: nextIndex,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind: hadDeferred ? QueueActionKind.setPlaylist : QueueActionKind.next,
      videoId: _snapshot.items[nextIndex].videoId,
      currentIndex: nextIndex,
      videoIds: allIds,
    );
  }

  QueueCommandPlan previous() {
    if (!_snapshot.hasPrevious) {
      return QueueCommandPlan.none;
    }

    final prevIndex = _snapshot.currentIndex - 1;
    final hadDeferred = _snapshot.hasDeferredReorder;
    final allIds = _videoIds(_snapshot.items);
    _emit(_snapshot.copyWith(
      currentIndex: prevIndex,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
    return QueueCommandPlan(
      kind:
          hadDeferred ? QueueActionKind.setPlaylist : QueueActionKind.previous,
      videoId: _snapshot.items[prevIndex].videoId,
      currentIndex: prevIndex,
      videoIds: allIds,
    );
  }

  QueueCommandPlan? onTvNowPlaying(String videoId, {Song? hydratedSong}) {
    if (videoId.isEmpty) {
      return null;
    }

    if (_snapshot.items.isEmpty) {
      final seed = hydratedSong ?? placeholderSong(videoId);
      _emit(_snapshot.copyWith(
        items: List<Song>.unmodifiable([seed]),
        currentIndex: 0,
        hasDeferredReorder: false,
        version: _snapshot.version + 1,
      ));
      return null;
    }

    final matchedIndex =
        _snapshot.items.indexWhere((s) => s.videoId == videoId);
    if (matchedIndex != -1) {
      final existing = _snapshot.items[matchedIndex];
      final shouldReplace = hydratedSong != null &&
          _isPlaceholder(existing) &&
          !_isPlaceholder(hydratedSong);
      final movedTrack = _snapshot.currentIndex != matchedIndex;

      if (movedTrack || shouldReplace) {
        final nextItems = shouldReplace
            ? List<Song>.unmodifiable(
                List<Song>.from(_snapshot.items)..[matchedIndex] = hydratedSong)
            : _snapshot.items;
        _emit(_snapshot.copyWith(
          items: nextItems,
          currentIndex: matchedIndex,
          hasDeferredReorder: movedTrack ? false : _snapshot.hasDeferredReorder,
          version: _snapshot.version + 1,
        ));
      }
      return null;
    }

    return null;
  }

  void applyRemoteSnapshot(
    QueueSnapshot remote, {
    bool force = false,
    String? syncModeOverride,
    int? peerCountOverride,
    bool? isHostOverride,
  }) {
    if (!force && remote.version <= _snapshot.version) {
      return;
    }
    _emit(remote.copyWith(
      items: List<Song>.unmodifiable(remote.items),
      syncMode: syncModeOverride ?? remote.syncMode,
      peerCount: peerCountOverride ?? remote.peerCount,
      isHost: isHostOverride ?? remote.isHost,
    ));
  }

  void updateSyncMetadata({
    String? syncMode,
    int? peerCount,
    bool? isHost,
  }) {
    final nextSyncMode = syncMode ?? _snapshot.syncMode;
    final nextPeerCount = peerCount ?? _snapshot.peerCount;
    final nextIsHost = isHost ?? _snapshot.isHost;

    if (nextSyncMode == _snapshot.syncMode &&
        nextPeerCount == _snapshot.peerCount &&
        nextIsHost == _snapshot.isHost) {
      return;
    }
    _emit(_snapshot.copyWith(
      syncMode: nextSyncMode,
      peerCount: nextPeerCount,
      isHost: nextIsHost,
    ));
  }

  void hydratePlaylist(List<Song> songs, {String? activeVideoId}) {
    if (songs.isEmpty) {
      _emit(_snapshot.copyWith(
        items: const [],
        currentIndex: -1,
        hasDeferredReorder: false,
        version: _snapshot.version + 1,
      ));
      return;
    }

    final nextItems = List<Song>.unmodifiable(songs);
    var nextIndex = 0;
    if (activeVideoId != null && activeVideoId.isNotEmpty) {
      final found = nextItems.indexWhere((s) => s.videoId == activeVideoId);
      if (found != -1) {
        nextIndex = found;
      }
    }

    _emit(_snapshot.copyWith(
      items: nextItems,
      currentIndex: nextIndex,
      hasDeferredReorder: false,
      version: _snapshot.version + 1,
    ));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _controller.close();
  }
}
