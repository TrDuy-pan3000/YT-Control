import 'package:flutter_test/flutter_test.dart';
import 'package:yt_control/core/models/song.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/queue_controller.dart';

Song _song(String id, {String? title, String duration = '03:30'}) => Song(
      videoId: id,
      title: title ?? 'Song $id',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      duration: duration,
      channelName: 'Channel $id',
    );

void main() {
  late QueueController controller;

  setUp(() {
    controller = QueueController();
  });

  tearDown(() {
    controller.dispose();
  });

  group('addSong', () {
    test('starts playback with setPlaylist when empty and TV is idle', () {
      final plan = controller.addSong(_song('v1'), tvIsPlaying: false);

      expect(plan.kind, QueueActionKind.setPlaylist);
      expect(plan.videoId, 'v1');
      expect(plan.currentIndex, 0);
      expect(plan.videoIds, ['v1']);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1']);
      expect(controller.snapshot.currentIndex, 0);
      expect(controller.snapshot.version, 1);
    });

    test('appends without interrupting when empty and TV is already playing', () {
      final plan = controller.addSong(_song('v1'), tvIsPlaying: true);

      expect(plan.kind, QueueActionKind.addVideo);
      expect(plan.videoId, 'v1');
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1']);
      expect(controller.snapshot.currentIndex, -1);
      expect(controller.snapshot.version, 1);
    });

    test('appends without interrupting when queue already has items', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      final plan = controller.addSong(_song('v2'), tvIsPlaying: false);

      expect(plan.kind, QueueActionKind.addVideo);
      expect(plan.videoId, 'v2');
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1', 'v2']);
      expect(controller.snapshot.currentIndex, 0);
      expect(controller.snapshot.version, 2);
    });
  });

  group('onTvNowPlaying', () {
    test('seeds empty queue with external TV track so next addSong appends', () {
      final plan = controller.onTvNowPlaying('ext1');

      expect(plan, isNull);
      expect(controller.snapshot.items.map((s) => s.videoId), ['ext1']);
      expect(controller.snapshot.currentIndex, 0);

      final addPlan = controller.addSong(_song('v2'), tvIsPlaying: false);
      expect(addPlan.kind, QueueActionKind.addVideo);
      expect(controller.snapshot.items.map((s) => s.videoId), ['ext1', 'v2']);
      expect(controller.snapshot.currentIndex, 0);
    });

    test('enriches placeholder metadata without interrupting playback', () {
      controller.onTvNowPlaying('ext1');
      final plan = controller.onTvNowPlaying(
        'ext1',
        hydratedSong: _song('ext1', title: 'Real Title'),
      );

      expect(plan, isNull);
      expect(controller.snapshot.currentSong?.title, 'Real Title');
      expect(controller.snapshot.currentIndex, 0);
    });

    test('tracks natural TV transition and clears deferred reorder without interrupting', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      controller.addSong(_song('v3'), tvIsPlaying: true);
      controller.reorder(2, 1);
      expect(controller.snapshot.hasDeferredReorder, isTrue);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1', 'v3', 'v2']);

      final plan = controller.onTvNowPlaying('v3');
      expect(plan, isNull);
      expect(controller.snapshot.currentIndex, 1);
      expect(controller.snapshot.hasDeferredReorder, isFalse);
    });

    test('does not wipe existing queue when TV reports unknown videoId', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      final plan = controller.onTvNowPlaying(
        'unknown',
        hydratedSong: _song('unknown'),
      );

      expect(plan, isNull);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1']);
      expect(controller.snapshot.currentIndex, 0);
    });
  });

  group('playNow, playNext, jumpToIndex', () {
    test('playNow selects existing item or inserts after current', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);

      final existingPlan = controller.playNow(_song('v2'));
      expect(existingPlan.kind, QueueActionKind.setPlaylist);
      expect(existingPlan.currentIndex, 1);
      expect(existingPlan.videoIds, ['v1', 'v2']);

      controller.jumpToIndex(0);
      final insertPlan = controller.playNow(_song('v3'));
      expect(insertPlan.kind, QueueActionKind.setPlaylist);
      expect(insertPlan.videoId, 'v3');
      expect(insertPlan.currentIndex, 1);
      expect(insertPlan.videoIds, ['v1', 'v3', 'v2']);
      expect(controller.snapshot.hasDeferredReorder, isFalse);
    });

    test('playNext inserts strictly before end with insertVideo, else addVideo', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      final appendPlan = controller.playNext(_song('v2'));
      expect(appendPlan.kind, QueueActionKind.addVideo);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1', 'v2']);

      final insertPlan = controller.playNext(_song('v3'));
      expect(insertPlan.kind, QueueActionKind.insertVideo);
      expect(insertPlan.videoId, 'v3');
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1', 'v3', 'v2']);
    });

    test('playNext on empty queue starts playback with setPlaylist', () {
      final plan = controller.playNext(_song('v1'));
      expect(plan.kind, QueueActionKind.setPlaylist);
      expect(controller.snapshot.currentIndex, 0);
    });

    test('jumpToIndex bounds checks and clears deferred reorder', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      controller.reorder(1, 0);
      expect(controller.snapshot.hasDeferredReorder, isTrue);

      expect(controller.jumpToIndex(-1).kind, QueueActionKind.none);
      expect(controller.jumpToIndex(5).kind, QueueActionKind.none);

      final plan = controller.jumpToIndex(1);
      expect(plan.kind, QueueActionKind.setPlaylist);
      expect(plan.videoId, 'v1');
      expect(controller.snapshot.hasDeferredReorder, isFalse);
    });
  });

  group('removeAt and reorder (zero-interruption)', () {
    test('removeAt non-current before current decrements currentIndex and uses removeVideo', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      controller.addSong(_song('v3'), tvIsPlaying: true);
      controller.jumpToIndex(1);

      final plan = controller.removeAt(0);
      expect(plan.kind, QueueActionKind.removeVideo);
      expect(plan.videoId, 'v1');
      expect(controller.snapshot.currentIndex, 0);
      expect(controller.snapshot.currentSong?.videoId, 'v2');
      expect(controller.snapshot.items.map((s) => s.videoId), ['v2', 'v3']);
    });

    test('removeAt current item returns setPlaylist for replacement or none if empty', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);

      final plan = controller.removeAt(0);
      expect(plan.kind, QueueActionKind.setPlaylist);
      expect(plan.videoId, 'v2');
      expect(plan.currentIndex, 0);

      final lastPlan = controller.removeAt(0);
      expect(lastPlan.kind, QueueActionKind.none);
      expect(controller.snapshot.items, isEmpty);
      expect(controller.snapshot.currentIndex, -1);
    });

    test('reorder uses ReorderableListView semantics, never interrupts, and syncs on next/previous', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      controller.addSong(_song('v3'), tvIsPlaying: true);

      // Drag v3 (index 2) to index 0 -> [v3, v1, v2], current follows v1 to index 1
      final reorderPlan = controller.reorder(2, 0);
      expect(reorderPlan.kind, QueueActionKind.none);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v3', 'v1', 'v2']);
      expect(controller.snapshot.currentIndex, 1);
      expect(controller.snapshot.hasDeferredReorder, isTrue);

      // Manual next flushes deferred reorder via setPlaylist
      final nextPlan = controller.next();
      expect(nextPlan.kind, QueueActionKind.setPlaylist);
      expect(nextPlan.videoId, 'v2');
      expect(nextPlan.currentIndex, 2);
      expect(nextPlan.videoIds, ['v3', 'v1', 'v2']);
      expect(controller.snapshot.hasDeferredReorder, isFalse);

      // Subsequent previous uses lightweight previous command
      final prevPlan = controller.previous();
      expect(prevPlan.kind, QueueActionKind.previous);
      expect(prevPlan.videoId, 'v1');
      expect(prevPlan.currentIndex, 1);
    });

    test('reorder dragging downward subtracts 1 from newIndex', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      controller.addSong(_song('v3'), tvIsPlaying: true);

      // Drag v1 (index 0) to end (newIndex = 3 -> 2)
      final plan = controller.reorder(0, 3);
      expect(plan.kind, QueueActionKind.none);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v2', 'v3', 'v1']);
      expect(controller.snapshot.currentIndex, 2);
    });
  });

  group('applyRemoteSnapshot and hydratePlaylist', () {
    test('applyRemoteSnapshot enforces monotonic version unless force is true', () {
      controller.addSong(_song('v1'), tvIsPlaying: false);
      controller.addSong(_song('v2'), tvIsPlaying: true);
      expect(controller.snapshot.version, 2);

      final stale = QueueSnapshot(
        items: [_song('stale')],
        currentIndex: 0,
        version: 2,
      );
      controller.applyRemoteSnapshot(stale);
      expect(controller.snapshot.items.map((s) => s.videoId), ['v1', 'v2']);

      final newer = QueueSnapshot(
        items: [_song('r1'), _song('r2')],
        currentIndex: 1,
        version: 5,
        syncMode: 'lan_host',
        peerCount: 2,
        isHost: true,
      );
      controller.applyRemoteSnapshot(
        newer,
        syncModeOverride: 'lan_peer',
        isHostOverride: false,
      );
      expect(controller.snapshot.version, 5);
      expect(controller.snapshot.items.map((s) => s.videoId), ['r1', 'r2']);
      expect(controller.snapshot.syncMode, 'lan_peer');
      expect(controller.snapshot.isHost, isFalse);

      controller.applyRemoteSnapshot(stale, force: true);
      expect(controller.snapshot.version, 2);
      expect(controller.snapshot.items.map((s) => s.videoId), ['stale']);
    });

    test('hydratePlaylist replaces queue and matches activeVideoId', () {
      controller.addSong(_song('old'), tvIsPlaying: false);
      controller.hydratePlaylist(
        [_song('h1'), _song('h2'), _song('h3')],
        activeVideoId: 'h2',
      );

      expect(controller.snapshot.items.map((s) => s.videoId), ['h1', 'h2', 'h3']);
      expect(controller.snapshot.currentIndex, 1);
      expect(controller.snapshot.hasDeferredReorder, isFalse);
      expect(controller.snapshot.version, 2);
    });
  });
}
