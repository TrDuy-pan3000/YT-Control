import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../core/constants/app_colors.dart';
import '../core/services/network_info_service.dart';
import '../core/services/youtube_search_service.dart';
import '../mode_selection/mode_selection_screen.dart';
import '../remote/screens/lounge_connect_screen.dart';
import '../remote/screens/remote_connect_screen.dart';
import '../remote/services/direct_lounge_transport.dart';
import '../remote/services/discovery_service.dart';
import '../remote/services/queue_manager.dart';
import '../remote/services/remote_transport.dart';
import '../remote/services/ws_client_service.dart';
import '../tv/screens/tv_hub_screen.dart';
import '../tv/services/tv_player_controller.dart';
import '../tv/services/tv_wakelock_service.dart';
import '../tv/services/ws_server_service.dart';
import 'tv_device_channel.dart';

List<SingleChildWidget> buildAppProviders() {
  return [
    Provider<RemoteTransport>(
      create: (_) {
        final transport = DirectLoungeTransport();
        transport.init();
        return transport;
      },
      dispose: (_, transport) => transport.dispose(),
    ),
    ChangeNotifierProvider(create: (_) => WsServerService()),
    ChangeNotifierProvider(create: (_) => WsClientService()),
    ChangeNotifierProvider(create: (_) => TvPlayerController()),
    ChangeNotifierProvider(create: (_) => QueueManager()),
    Provider(create: (_) => YouTubeSearchService()),
    Provider(create: (_) => DiscoveryService()),
    Provider(create: (_) => NetworkInfoService()),
    Provider(create: (_) => TvWakelockService()),
  ];
}

Widget buildInitialScreen() => const _AutoPlatformEntryScreen();

class _AutoPlatformEntryScreen extends StatefulWidget {
  const _AutoPlatformEntryScreen();

  @override
  State<_AutoPlatformEntryScreen> createState() =>
      _AutoPlatformEntryScreenState();
}

class _AutoPlatformEntryScreenState extends State<_AutoPlatformEntryScreen> {
  bool _checking = true;
  bool _isTv = false;
  bool _forcePhoneMode = false;
  bool _forceTvHub = false;

  @override
  void initState() {
    super.initState();
    _detectPlatform();
  }

  Future<void> _detectPlatform() async {
    final isTv = await TvDeviceChannel.isAndroidTv();
    if (!mounted) return;
    setState(() {
      _isTv = isTv;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: SizedBox.shrink(),
      );
    }

    final showTvHub = (_isTv && !_forcePhoneMode) || _forceTvHub;
    if (showTvHub) {
      return TvHubScreen(
        onSwitchToPhoneMode: () => setState(() {
          _forcePhoneMode = true;
          _forceTvHub = false;
        }),
      );
    }

    return LoungeConnectScreen(
      autoConnectLastTv: true,
      onLegacyLanConnect: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const RemoteConnectScreen()),
      ),
      onOpenLegacyModes: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ModeSelectionScreen()),
      ),
      onOpenTvHub: () => setState(() {
        _forcePhoneMode = false;
        _forceTvHub = true;
      }),
    );
  }
}
