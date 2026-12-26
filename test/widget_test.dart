import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:yt_control/app.dart';
import 'package:yt_control/core/models/song.dart';
import 'package:yt_control/core/services/network_info_service.dart';
import 'package:yt_control/core/services/youtube_search_service.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/remote/services/discovery_service.dart';
import 'package:yt_control/remote/services/queue_manager.dart';
import 'package:yt_control/remote/services/remote_transport.dart';
import 'package:yt_control/remote/services/ws_client_service.dart';
import 'package:yt_control/remote/widgets/search_results_widget.dart';
import 'package:yt_control/remote/widgets/song_thumbnail.dart';
import 'package:yt_control/tv/services/tv_player_controller.dart';
import 'package:yt_control/tv/services/tv_wakelock_service.dart';
import 'package:yt_control/tv/services/ws_server_service.dart';

class _FakeRemoteTransport implements RemoteTransport {
  final _connectionState =
      ValueNotifier<RemoteConnectionState>(RemoteConnectionState.disconnected);
  final _connectionError = ValueNotifier<String?>(null);
  final _playbackSnapshot =
      ValueNotifier<PlaybackSnapshot>(PlaybackSnapshot.initial());
  final _queueSnapshot = ValueNotifier<QueueSnapshot>(QueueSnapshot.empty());
  final _capabilities = ValueNotifier<TvCapabilities>(const TvCapabilities());
  final _savedTvs = ValueNotifier<List<PairedTv>>(const []);
  final _discoveredTvs = ValueNotifier<List<PairedTv>>(const []);
  final _activeTv = ValueNotifier<PairedTv?>(null);

  @override
  ValueListenable<RemoteConnectionState> get connectionState => _connectionState;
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
  Future<void> init() async {}
  @override
  Future<List<PairedTv>> loadSavedTvs() async => const [];
  @override
  Future<List<PairedTv>> scanNearbyTvs() async => const [];
  @override
  Future<bool> connectDiscoveredTv(PairedTv tv) async => false;
  @override
  Future<PairedTv> pairWithCode(String code) => throw UnimplementedError();
  @override
  Future<void> removeSavedTv(String screenId) async {}
  @override
  Future<bool> checkTvOnline(PairedTv tv) async => false;
  @override
  Future<bool> connect(PairedTv tv) async => false;
  @override
  Future<void> ensureConnected() async {}
  @override
  Future<void> disconnect() async {}
  @override
  Future<List<Song>> searchSongs(String keyword, {bool karaokeMode = true}) async =>
      const [];
  @override
  Future<List<String>> getSuggestions(String query, {bool karaokeMode = true}) async =>
      const [];
  @override
  Future<void> playNow(Song song) async {}
  @override
  Future<void> addToQueue(Song song) async {}
  @override
  Future<void> playNext(Song song) async {}
  @override
  Future<void> removeAt(int index) async {}
  @override
  Future<void> reorder(int oldIndex, int newIndex) async {}
  @override
  Future<void> jumpToIndex(int index) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> next() async {}
  @override
  Future<void> previous() async {}
  @override
  Future<void> seekTo(double seconds) async {}
  @override
  Future<void> setVolume(int level) async {}
  @override
  Future<void> dispose() async {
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

void main() {
  testWidgets('App launches and displays Obsidian LoungeConnectScreen', (WidgetTester tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('yt_control/device');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'isAndroidTv') return false;
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<RemoteTransport>(
            create: (_) => _FakeRemoteTransport(),
            dispose: (_, t) => t.dispose(),
          ),
          ChangeNotifierProvider(create: (_) => WsServerService()),
          ChangeNotifierProvider(create: (_) => WsClientService()),
          ChangeNotifierProvider(create: (_) => TvPlayerController()),
          ChangeNotifierProvider(create: (_) => QueueManager()),
          Provider(create: (_) => YouTubeSearchService()),
          Provider(create: (_) => DiscoveryService()),
          Provider(create: (_) => NetworkInfoService()),
          Provider(create: (_) => TvWakelockService()),
        ],
        child: const KaraokeApp(),
      ),
    );

    await tester.pumpAndSettle();
    expect(find.text('KaraHome'), findsOneWidget);
    expect(find.text('Kết nối SmartTube TV'), findsOneWidget);
  });

  testWidgets('Tapping song thumbnail opens action pop-up menu and dispatches callbacks', (WidgetTester tester) async {
    const sampleSong = Song(
      videoId: 'abc123',
      title: 'Mưa Đêm Tỉnh Nhỏ Karaoke',
      thumbnailUrl: '',
      duration: '04:20',
      channelName: 'Karaoke Beat',
    );
    Song? added;
    Song? playedNext;
    Song? playedNow;

    Widget buildWidget() => MaterialApp(
          home: Scaffold(
            body: SearchResultsWidget(
              results: const [sampleSong],
              state: SearchResultsState.success,
              onAddToQueue: (s) => added = s,
              onPlayNext: (s) => playedNext = s,
              onPlayNow: (s) => playedNow = s,
            ),
          ),
        );

    await tester.pumpWidget(buildWidget());
    await tester.pumpAndSettle();

    // Tap thumbnail -> menu shows all 3 actions -> pick Phát ngay.
    await tester.tap(find.byType(SongThumbnail));
    await tester.pumpAndSettle();
    expect(find.text('Phát ngay'), findsOneWidget);
    expect(find.text('Phát kế tiếp'), findsOneWidget);
    expect(find.text('Thêm vào hàng đợi'), findsOneWidget);
    await tester.tap(find.text('Phát ngay'));
    await tester.pumpAndSettle();
    expect(playedNow?.videoId, 'abc123');

    // Tap thumbnail again -> pick Phát kế tiếp.
    await tester.tap(find.byType(SongThumbnail));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Phát kế tiếp'));
    await tester.pumpAndSettle();
    expect(playedNext?.videoId, 'abc123');

    // Tap thumbnail again -> pick Thêm vào hàng đợi.
    await tester.tap(find.byType(SongThumbnail));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Thêm vào hàng đợi'));
    await tester.pumpAndSettle();
    expect(added?.videoId, 'abc123');
  });
}
