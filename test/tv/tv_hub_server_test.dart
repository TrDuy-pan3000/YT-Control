import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:yt_control/core/models/song.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/queue_controller.dart';
import 'package:yt_control/lounge/youtube_lounge_client.dart';
import 'package:yt_control/sync/lan_room_sync.dart';
import 'package:yt_control/tv/services/tv_hub_server.dart';

class _RecordedLoungeCommand {
  final String sc;
  final Map<String, String> params;

  const _RecordedLoungeCommand(this.sc, this.params);
}

class _FakeLoungeHttpClient extends http.BaseClient {
  final bool startScreenOnline;
  final List<_RecordedLoungeCommand> commands = [];
  final List<StreamController<List<int>>> _pollControllers = [];

  _FakeLoungeHttpClient({this.startScreenOnline = true});

  String _frame(List<dynamic> events) {
    final json = jsonEncode(events);
    return '${json.length}\n$json';
  }

  void pushPollEvents(List<dynamic> events) {
    final encoded = utf8.encode(_frame(events));
    for (final ctrl in List<StreamController<List<int>>>.from(_pollControllers)) {
      if (!ctrl.isClosed) {
        ctrl.add(encoded);
      }
    }
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final method = request.method;
    final path = request.url.path;

    if (method == 'GET' && path.endsWith('/bc/bind')) {
      final ctrl = StreamController<List<int>>();
      _pollControllers.add(ctrl);
      return http.StreamedResponse(ctrl.stream, 200);
    }

    if (method == 'POST' && path.endsWith('/bc/bind')) {
      final bodyText =
          request is http.Request ? request.body : await request.finalize().bytesToString();
      final params = Uri.splitQueryString(bodyText);
      final sc = params['req0__sc'];

      if (sc == null) {
        final bindPayload = _frame([
          [0, ['c', 'SID-TEST-1']],
          [1, ['S', 'GSID-TEST-1']],
          [
            2,
            [
              'loungeStatus',
              {
                'devices': jsonEncode(
                  startScreenOnline
                      ? [
                          {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube Box'}
                        ]
                      : [],
                ),
              }
            ]
          ],
        ]);
        return http.StreamedResponse(
          Stream.value(utf8.encode(bindPayload)),
          200,
        );
      }

      final reqParams = <String, String>{};
      for (final entry in params.entries) {
        if (entry.key.startsWith('req0_') && entry.key != 'req0__sc') {
          reqParams[entry.key.substring(5)] = entry.value;
        }
      }
      commands.add(_RecordedLoungeCommand(sc, reqParams));
      return http.StreamedResponse(Stream.value(utf8.encode('')), 200);
    }

    return http.StreamedResponse(Stream.value(utf8.encode('not found')), 404);
  }

  Future<void> closePolls() async {
    for (final ctrl in _pollControllers) {
      if (!ctrl.isClosed) {
        await ctrl.close();
      }
    }
    _pollControllers.clear();
  }
}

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
  test('UDP discovery finds TvHubServer and prefers Hub beacon over peer share beacon', () async {
    final probeTemp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    final udpPort = probeTemp.port;
    probeTemp.close();

    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      discoveryPort: udpPort,
      enableUdp: true,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
    );

    final shareResponder = LanTvShareResponder(
      discoveryPort: udpPort,
      bindAddress: InternetAddress.loopbackIPv4,
      getSharedTvs: () => [
        PairedTv(
          screenId: 'scr_living_01',
          loungeToken: 'SECRET_TOKEN',
          name: 'Peer Share Copy',
          lastConnectedAt: DateTime.now(),
        ),
      ],
    );

    try {
      final wsPort = await server.start();
      final connected = await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_living_01',
          loungeToken: 'tok-123',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      expect(connected, isTrue);

      await shareResponder.start();

      final found = await LanRoomSync.discoverNearbyTvs(
        timeout: const Duration(milliseconds: 500),
        discoveryPort: udpPort,
        probeAddress: InternetAddress.loopbackIPv4,
      );

      expect(found.length, 1);
      final tv = found.single;
      expect(tv.screenId, 'scr_living_01');
      expect(tv.name, 'TV Phòng Khách');
      expect(tv.hasHub, isTrue);
      expect(tv.hubHost, '127.0.0.1');
      expect(tv.hubPort, wsPort);
      expect(tv.loungeToken, isEmpty);
    } finally {
      await shareResponder.stop();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('GET /api/health returns ok: true and mode: tv_hub', () async {
    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
    );

    final httpClient = HttpClient();
    try {
      final wsPort = await server.start();
      final req = await httpClient.getUrl(Uri.parse('http://127.0.0.1:$wsPort/api/health'));
      final res = await req.close();
      final body = await utf8.decodeStream(res);
      final decoded = jsonDecode(body) as Map<String, dynamic>;

      expect(res.statusCode, HttpStatus.ok);
      expect(decoded['ok'], isTrue);
      expect(decoded['mode'], 'tv_hub');
      expect(decoded['tvName'], 'TV Phòng Khách');
      expect(decoded['clients'], 0);
    } finally {
      httpClient.close(force: true);
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('2 concurrent WS clients sync queue mutations once and forward commands', () async {
    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
    );

    WebSocket? ws1;
    WebSocket? ws2;
    StreamSubscription<dynamic>? sub1;
    StreamSubscription<dynamic>? sub2;

    try {
      final wsPort = await server.start();
      final connected = await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_hub_01',
          loungeToken: 'tok-abc',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      expect(connected, isTrue);

      // Clear initial getNowPlaying recorded during connect.
      fakeHttp.commands.clear();

      final c1States = <Map<String, dynamic>>[];
      final c2States = <Map<String, dynamic>>[];

      ws1 = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      ws2 = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');

      sub1 = ws1.listen((data) {
        if (data is String) {
          c1States.add(jsonDecode(data) as Map<String, dynamic>);
        }
      });
      sub2 = ws2.listen((data) {
        if (data is String) {
          c2States.add(jsonDecode(data) as Map<String, dynamic>);
        }
      });

      await _waitFor(() =>
          server.clientCount == 2 &&
          c2States.isNotEmpty &&
          c2States.last['clientCount'] == 2);

      // Client 1 adds a song -> executed exactly once on Lounge -> Client 2 receives synced queueSnapshot.
      ws1.add(jsonEncode({
        'type': 'queue',
        'action': 'add',
        'song': {
          'videoId': 'vid_001',
          'title': 'Biển Tình Karaoke',
          'thumbnailUrl': 'https://i.ytimg.com/vi/vid_001/hqdefault.jpg',
          'duration': '04:15',
          'channelName': 'Karaoke VN',
        },
      }));

      await _waitFor(() =>
          fakeHttp.commands.isNotEmpty &&
          c2States.any((s) {
            final q = s['queueSnapshot'] as Map<String, dynamic>?;
            final items = q?['items'] as List?;
            return items != null && items.length == 1;
          }));

      // Give a small window to ensure no duplicate Lounge command is sent.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final queueCommands = fakeHttp.commands
          .where((c) => c.sc == 'setPlaylist' || c.sc == 'addVideo')
          .toList();
      expect(queueCommands.length, 1);
      expect(queueCommands.single.sc, 'setPlaylist');
      expect(queueCommands.single.params['videoId'], 'vid_001');

      final latestC2 = c2States.last;
      expect(latestC2['clientCount'], 2);
      final qSnap = QueueSnapshot.fromJson(
        Map<String, dynamic>.from(latestC2['queueSnapshot'] as Map),
      );
      expect(qSnap.items.length, 1);
      expect(qSnap.items.single.videoId, 'vid_001');
      expect(qSnap.syncMode, 'tv_hub');

      // Client 1 sends pause and seekTo -> forwarded to mock Lounge client.
      ws1.add(jsonEncode({'type': 'command', 'action': 'pause'}));
      ws1.add(jsonEncode({'type': 'command', 'action': 'seekTo', 'seconds': 42.5}));

      await _waitFor(() =>
          fakeHttp.commands.any((c) => c.sc == 'pause') &&
          fakeHttp.commands.any((c) => c.sc == 'seekTo'));

      final seekCmd = fakeHttp.commands.firstWhere((c) => c.sc == 'seekTo');
      expect(seekCmd.params['newTime'], '42.5');
    } finally {
      await sub1?.cancel();
      await sub2?.cancel();
      await ws1?.close();
      await ws2?.close();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('stop() closes connected WebSockets cleanly without hanging', () async {
    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
    );

    final wsPort = await server.start();
    final ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
    final doneCompleter = Completer<void>();
    final sub = ws.listen((_) {}, onDone: () {
      if (!doneCompleter.isCompleted) doneCompleter.complete();
    });

    await _waitFor(() => server.clientCount == 1);

    await server.stop().timeout(const Duration(seconds: 3));
    await doneCompleter.future.timeout(const Duration(seconds: 3));
    expect(server.clientCount, 0);

    await sub.cancel();
    await lounge.dispose();
    await fakeHttp.closePolls();
  });

  test('setVolume uses onSetLocalVolume directly, coalesces bursts, and skips cloud Lounge', () async {
    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final appliedVolumes = <int>[];
    final firstSetterStarted = Completer<void>();
    final releaseFirstSetter = Completer<void>();

    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
      onGetLocalVolume: () async => 20,
      onSetLocalVolume: (level) async {
        appliedVolumes.add(level);
        if (appliedVolumes.length == 1) {
          if (!firstSetterStarted.isCompleted) firstSetterStarted.complete();
          await releaseFirstSetter.future;
        }
        return level;
      },
    );

    WebSocket? ws;
    StreamSubscription<dynamic>? sub;
    try {
      final wsPort = await server.start();
      await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_vol_01',
          loungeToken: 'tok-vol',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      fakeHttp.commands.clear();

      final states = <Map<String, dynamic>>[];
      ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      sub = ws.listen((data) {
        if (data is String) {
          states.add(jsonDecode(data) as Map<String, dynamic>);
        }
      });

      await _waitFor(() => server.clientCount == 1);

      // Send rapid burst while first local volume call is in flight.
      ws.add(jsonEncode({'type': 'command', 'action': 'setVolume', 'level': 15}));
      await firstSetterStarted.future.timeout(const Duration(seconds: 2));
      for (final level in [25, 35, 45, 55]) {
        ws.add(jsonEncode({
          'type': 'command',
          'action': 'setVolume',
          'level': level,
        }));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      releaseFirstSetter.complete();

      await _waitFor(
        () => appliedVolumes.isNotEmpty && appliedVolumes.last == 55,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Latest-wins coalescing skipped intermediate stale values.
      expect(appliedVolumes, equals([15, 55]));
      expect(server.playbackSnapshot.volume, 55);
      expect(
        fakeHttp.commands.where((c) => c.sc == 'setVolume'),
        isEmpty,
      );
      expect(
        states.any((s) {
          final p = s['playbackSnapshot'] as Map<String, dynamic>?;
          return p?['volume'] == 55;
        }),
        isTrue,
      );
    } finally {
      if (!releaseFirstSetter.isCompleted) releaseFirstSetter.complete();
      await sub?.cancel();
      await ws?.close();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('playNow wakes offline SmartTube and waits for online before sending setPlaylist', () async {
    final fakeHttp = _FakeLoungeHttpClient(startScreenOnline: false);
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    var wakeCalls = 0;

    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
      postWakeSettle: const Duration(milliseconds: 50),
      maxColdPlayRetries: 0,
      onWakeSmartTube: () async {
        wakeCalls++;
      },
    );

    WebSocket? ws;
    try {
      final wsPort = await server.start();
      await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_wake_01',
          loungeToken: 'tok-wake',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      expect(server.loungeState, RemoteConnectionState.tvOffline);
      fakeHttp.commands.clear();

      ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      await _waitFor(() => server.clientCount == 1);

      ws.add(jsonEncode({
        'type': 'queue',
        'action': 'playNow',
        'song': {
          'videoId': 'vid_wake_01',
          'title': 'Bài Ca Kỷ Niệm Karaoke',
          'thumbnailUrl': 'https://i.ytimg.com/vi/vid_wake_01/hqdefault.jpg',
          'duration': '04:13',
          'channelName': 'Karaoke VN',
        },
      }));

      await _waitFor(() => wakeCalls == 1);
      // Wait briefly while still offline: setPlaylist MUST NOT be dropped yet.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        fakeHttp.commands.where((c) => c.sc == 'setPlaylist'),
        isEmpty,
      );

      // Simulate SmartTube finishing boot and registering as LOUNGE_SCREEN online.
      fakeHttp.pushPollEvents([
        [
          3,
          [
            'loungeStatus',
            {
              'devices': jsonEncode([
                {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube Box'}
              ]),
            }
          ]
        ]
      ]);

      await _waitFor(
        () => fakeHttp.commands.any((c) => c.sc == 'setPlaylist'),
      );
      final cmd = fakeHttp.commands.firstWhere((c) => c.sc == 'setPlaylist');
      expect(cmd.params['videoId'], 'vid_wake_01');
    } finally {
      await ws?.close();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('command play wakes offline SmartTube and sends setPlaylist for queued song', () async {
    final fakeHttp = _FakeLoungeHttpClient(startScreenOnline: false);
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final seededQueue = QueueController(
      initialSnapshot: const QueueSnapshot(
        items: [
          Song(
            videoId: 'vid_queued_01',
            title: 'Mười Năm Tình Cũ Karaoke',
            thumbnailUrl: 'https://i.ytimg.com/vi/vid_queued_01/hqdefault.jpg',
            duration: '06:56',
            channelName: 'Karaoke VN',
          ),
        ],
        currentIndex: 0,
        version: 1,
      ),
    );
    var wakeCalls = 0;

    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
      queueController: seededQueue,
      postWakeSettle: const Duration(milliseconds: 50),
      maxColdPlayRetries: 0,
      onWakeSmartTube: () async {
        wakeCalls++;
      },
    );

    WebSocket? ws;
    try {
      final wsPort = await server.start();
      await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_wake_02',
          loungeToken: 'tok-wake-2',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      expect(server.loungeState, RemoteConnectionState.tvOffline);
      fakeHttp.commands.clear();

      ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      await _waitFor(() => server.clientCount == 1);

      ws.add(jsonEncode({'type': 'command', 'action': 'play'}));
      await _waitFor(() => wakeCalls == 1);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(
        fakeHttp.commands.where((c) => c.sc == 'play'),
        isEmpty,
      );

      fakeHttp.pushPollEvents([
        [
          3,
          [
            'loungeStatus',
            {
              'devices': jsonEncode([
                {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube Box'}
              ]),
            }
          ]
        ]
      ]);

      await _waitFor(
        () => fakeHttp.commands.any((c) => c.sc == 'setPlaylist'),
      );
      final cmd = fakeHttp.commands.firstWhere((c) => c.sc == 'setPlaylist');
      expect(cmd.params['videoId'], 'vid_queued_01');
      expect(fakeHttp.commands.where((c) => c.sc == 'play'), isEmpty);
    } finally {
      await ws?.close();
      await server.stop();
      seededQueue.dispose();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('playNow retries setPlaylist if cold-woken SmartTube stays idle past confirm timeout, and stops retrying once playing', () async {
    final fakeHttp = _FakeLoungeHttpClient(startScreenOnline: false);
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
      postWakeSettle: const Duration(milliseconds: 20),
      playConfirmTimeout: const Duration(milliseconds: 120),
      maxColdPlayRetries: 2,
      onWakeSmartTube: () async {},
    );

    WebSocket? ws;
    try {
      final wsPort = await server.start();
      await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_retry_01',
          loungeToken: 'tok-retry',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      fakeHttp.commands.clear();

      ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      await _waitFor(() => server.clientCount == 1);

      ws.add(jsonEncode({
        'type': 'queue',
        'action': 'playNow',
        'song': {
          'videoId': 'vid_retry_01',
          'title': 'Bài Ca Kỷ Niệm Karaoke',
          'thumbnailUrl': 'https://i.ytimg.com/vi/vid_retry_01/hqdefault.jpg',
          'duration': '04:13',
          'channelName': 'Karaoke VN',
        },
      }));

      // Bring SmartTube online so first setPlaylist fires, but keep it idle.
      fakeHttp.pushPollEvents([
        [
          3,
          [
            'loungeStatus',
            {
              'devices': jsonEncode([
                {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube Box'}
              ]),
            }
          ]
        ]
      ]);

      // Wait for 1st setPlaylist and automatic retry (2nd setPlaylist).
      await _waitFor(
        () => fakeHttp.commands.where((c) => c.sc == 'setPlaylist').length >= 2,
      );

      // Now confirm target video entered playing state -> retries MUST stop (no 3rd send).
      fakeHttp.pushPollEvents([
        [
          4,
          [
            'nowPlaying',
            {
              'videoId': 'vid_retry_01',
              'state': '1',
              'currentTime': '0.5',
              'duration': '253',
            }
          ]
        ]
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(
        fakeHttp.commands.where((c) => c.sc == 'setPlaylist').length,
        2,
      );
    } finally {
      await ws?.close();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });

  test('WS ping gets pong, seekTo broadcasts optimistically, and periodic getNowPlaying syncs', () async {
    final fakeHttp = _FakeLoungeHttpClient();
    final lounge = YouTubeLoungeClient(httpClient: fakeHttp);
    final server = TvHubServer(
      tvName: 'TV Phòng Khách',
      port: 0,
      enableUdp: false,
      bindAddress: InternetAddress.loopbackIPv4,
      loungeClient: lounge,
      positionSyncInterval: const Duration(milliseconds: 150),
    );

    WebSocket? ws;
    StreamSubscription<dynamic>? sub;
    try {
      final wsPort = await server.start();
      await server.connectSmartTube(
        PairedTv(
          screenId: 'scr_sync_01',
          loungeToken: 'tok-sync',
          name: 'TV Phòng Khách',
          lastConnectedAt: DateTime.now(),
        ),
      );
      fakeHttp.commands.clear();

      final rawMessages = <Map<String, dynamic>>[];
      ws = await WebSocket.connect('ws://127.0.0.1:$wsPort/hub');
      sub = ws.listen((data) {
        if (data is String) {
          rawMessages.add(jsonDecode(data) as Map<String, dynamic>);
        }
      });

      await _waitFor(() => server.clientCount == 1);

      // 1. Ping -> Pong
      ws.add(jsonEncode({'type': 'ping'}));
      await _waitFor(() => rawMessages.any((m) => m['type'] == 'pong'));

      // 2. Playing triggers periodic getNowPlaying
      fakeHttp.pushPollEvents([
        [
          3,
          [
            'nowPlaying',
            {
              'videoId': 'vid_sync_01',
              'state': '1',
              'currentTime': '10.0',
              'duration': '200',
            }
          ]
        ]
      ]);
      await _waitFor(
        () => fakeHttp.commands.any((c) => c.sc == 'getNowPlaying'),
      );

      // 3. seekTo broadcasts optimistically immediately before Lounge echoes back
      ws.add(jsonEncode({
        'type': 'command',
        'action': 'seekTo',
        'seconds': 75.0,
      }));
      await _waitFor(() => rawMessages.any((m) {
            if (m['type'] != 'state') return false;
            final p = m['playbackSnapshot'] as Map<String, dynamic>?;
            final pos = p?['positionSeconds'];
            return pos is num && (pos - 75.0).abs() <= 1.0;
          }));
      expect(
        fakeHttp.commands.any((c) => c.sc == 'seekTo' && c.params['newTime'] == '75.0'),
        isTrue,
      );
    } finally {
      await sub?.cancel();
      await ws?.close();
      await server.stop();
      await lounge.dispose();
      await fakeHttp.closePolls();
    }
  });
}
