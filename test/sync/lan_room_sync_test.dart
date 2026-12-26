import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yt_control/core/models/song.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/queue_controller.dart';
import 'package:yt_control/sync/lan_room_sync.dart';

Song _song(String id) => Song(
      videoId: id,
      title: 'Track $id',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      duration: '04:00',
      channelName: 'Artist $id',
    );

Future<void> _waitFor(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  late QueueController hostQueue;
  late QueueController peer1Queue;
  late QueueController peer2Queue;

  late LanRoomSync host;
  late LanRoomSync peer1;
  late LanRoomSync peer2;

  late List<QueueCommandPlan> hostPlans;
  late List<QueueCommandPlan> peer1Plans;
  late List<QueueCommandPlan> peer2Plans;

  setUp(() async {
    hostQueue = QueueController();
    peer1Queue = QueueController();
    peer2Queue = QueueController();

    hostPlans = [];
    peer1Plans = [];
    peer2Plans = [];

    host = LanRoomSync(
      queueController: hostQueue,
      onExecutePlan: (plan) async {
        hostPlans.add(plan);
        await Future<void>.delayed(const Duration(milliseconds: 10));
      },
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      clientId: 'host-1',
    );
    peer1 = LanRoomSync(
      queueController: peer1Queue,
      onExecutePlan: (plan) async => peer1Plans.add(plan),
      enableUdp: false,
      clientId: 'peer-1',
    );
    peer2 = LanRoomSync(
      queueController: peer2Queue,
      onExecutePlan: (plan) async => peer2Plans.add(plan),
      enableUdp: false,
      clientId: 'peer-2',
    );

    await host.start(screenId: 'screen-test');
    final port = host.hostPort!;

    await peer1.start(
      screenId: 'screen-test',
      directHostAddress: '127.0.0.1',
      directHostPort: port,
    );
    await peer2.start(
      screenId: 'screen-test',
      directHostAddress: '127.0.0.1',
      directHostPort: port,
    );

    await _waitFor(() =>
        host.peerCount == 2 &&
        peer1Queue.snapshot.peerCount == 2 &&
        peer2Queue.snapshot.peerCount == 2);
  });

  tearDown(() async {
    await peer2.dispose();
    await peer1.dispose();
    await host.dispose();
    peer2Queue.dispose();
    peer1Queue.dispose();
    hostQueue.dispose();
  });

  test('Peer 1 adds song -> Host executes once -> Peer 2 receives snapshot', () async {
    await peer1.submitAddSong(_song('s1'), tvIsPlaying: false);

    await _waitFor(() =>
        hostPlans.length == 1 &&
        peer2Queue.snapshot.items.length == 1 &&
        peer1Queue.snapshot.items.length == 1);

    expect(hostPlans.single.kind, QueueActionKind.setPlaylist);
    expect(hostPlans.single.videoId, 's1');
    expect(peer1Plans, isEmpty);
    expect(peer2Plans, isEmpty);

    expect(peer2Queue.snapshot.items.map((s) => s.videoId), ['s1']);
    expect(peer2Queue.snapshot.syncMode, 'lan_peer');
    expect(peer2Queue.snapshot.isHost, isFalse);
    expect(hostQueue.snapshot.syncMode, 'lan_host');
    expect(hostQueue.snapshot.isHost, isTrue);
  });

  test('Concurrent adds from Peer 1 and Peer 2 both survive with monotonic version', () async {
    final seenVersions = <int>[];
    final sub = peer2Queue.stream.listen((snap) {
      seenVersions.add(snap.version);
    });

    await Future.wait([
      peer1.submitAddSong(_song('p1-a'), tvIsPlaying: false),
      peer2.submitAddSong(_song('p2-a'), tvIsPlaying: false),
    ]);

    await _waitFor(() =>
        hostPlans.length == 2 &&
        hostQueue.snapshot.items.length == 2 &&
        peer1Queue.snapshot.items.length == 2 &&
        peer2Queue.snapshot.items.length == 2);

    await sub.cancel();

    final hostIds = hostQueue.snapshot.items.map((s) => s.videoId).toSet();
    final peer1Ids = peer1Queue.snapshot.items.map((s) => s.videoId).toSet();
    final peer2Ids = peer2Queue.snapshot.items.map((s) => s.videoId).toSet();

    expect(hostIds, {'p1-a', 'p2-a'});
    expect(peer1Ids, {'p1-a', 'p2-a'});
    expect(peer2Ids, {'p1-a', 'p2-a'});
    expect(hostPlans.map((p) => p.videoId).toSet(), {'p1-a', 'p2-a'});
    expect(
      hostPlans.map((p) => p.kind).toList(),
      [QueueActionKind.setPlaylist, QueueActionKind.addVideo],
    );
    expect(peer1Plans, isEmpty);
    expect(peer2Plans, isEmpty);

    for (var i = 1; i < seenVersions.length; i++) {
      expect(seenVersions[i], greaterThanOrEqualTo(seenVersions[i - 1]));
    }
  });

  test('Peer 1 triggers next -> Host executes next exactly once', () async {
    await peer1.submitAddSong(_song('s1'), tvIsPlaying: false);
    await peer2.submitAddSong(_song('s2'), tvIsPlaying: true);

    await _waitFor(() =>
        hostQueue.snapshot.items.length == 2 &&
        peer1Queue.snapshot.items.length == 2 &&
        peer2Queue.snapshot.items.length == 2);

    hostPlans.clear();

    await peer1.submitNext();

    await _waitFor(() =>
        hostPlans.length == 1 &&
        hostQueue.snapshot.currentIndex == 1 &&
        peer1Queue.snapshot.currentIndex == 1 &&
        peer2Queue.snapshot.currentIndex == 1);

    // Give a short window to ensure no duplicate execution occurs.
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(hostPlans.length, 1);
    expect(hostPlans.single.kind, QueueActionKind.next);
    expect(hostPlans.single.videoId, 's2');
    expect(peer1Plans, isEmpty);
    expect(peer2Plans, isEmpty);
  });

  test('LanTvShareResponder advertises Vietnamese TV name over UDP with zero token leak', () async {
    // Pick an ephemeral UDP port cleanly.
    final probeTemp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final udpPort = probeTemp.port;
    probeTemp.close();

    final responder = LanTvShareResponder(
      discoveryPort: udpPort,
      bindAddress: InternetAddress.loopbackIPv4,
      getSharedTvs: () => [
        PairedTv(
          screenId: 'scr_viet_01',
          loungeToken: 'SECRET_TOKEN_MUST_NOT_LEAK',
          name: 'TV-SP01A (SmartTube beta) · Phòng khách',
          lastConnectedAt: DateTime.now(),
        ),
      ],
    );

    await responder.start();
    try {
      final found = await LanRoomSync.discoverNearbyTvs(
        timeout: const Duration(milliseconds: 500),
        discoveryPort: udpPort,
        probeAddress: InternetAddress.loopbackIPv4,
      );

      expect(found.length, 1);
      expect(found.single.screenId, 'scr_viet_01');
      expect(found.single.name, 'TV-SP01A (SmartTube beta) · Phòng khách');
      expect(found.single.loungeToken, isEmpty);
    } finally {
      await responder.stop();
    }
  });

  test('discoverNearbyTvs early-exits promptly once a TV Hub responds', () async {
    final probeTemp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final udpPort = probeTemp.port;
    probeTemp.close();

    final responder = await RawDatagramSocket.bind(
      InternetAddress.loopbackIPv4,
      udpPort,
      reuseAddress: true,
    );
    final sub = responder.listen((event) {
      if (event != RawSocketEvent.read) return;
      final d = responder.receive();
      if (d == null) return;
      responder.send(
        'YT_CONTROL_TV_HUB_V3:scr_fast:48723:VFYtRmFzdA=='.codeUnits,
        d.address,
        d.port,
      );
    });

    try {
      final sw = Stopwatch()..start();
      final found = await LanRoomSync.discoverNearbyTvs(
        timeout: const Duration(milliseconds: 1600),
        discoveryPort: udpPort,
        probeAddress: InternetAddress.loopbackIPv4,
      );
      sw.stop();

      expect(found.length, 1);
      expect(found.single.hasHub, isTrue);
      expect(sw.elapsedMilliseconds, lessThan(550));
    } finally {
      await sub.cancel();
      responder.close();
    }
  });
}
