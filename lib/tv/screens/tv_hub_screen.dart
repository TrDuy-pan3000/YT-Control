import 'dart:async';
import 'dart:convert';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/constants/app_colors.dart';
import '../../core/models/song.dart';
import '../../core/services/network_info_service.dart';
import '../../lounge/lounge_models.dart';
import '../../lounge/lounge_parser.dart';
import '../../platform/tv_device_channel.dart';
import '../../sync/room_sync_protocol.dart';
import '../services/tv_hub_server.dart';
import '../services/tv_wakelock_service.dart';

/// 10-foot Obsidian Stage waiting hub screen for Android TV / TV Box.
///
/// Hosts [TvHubServer] locally with a warm persistent YouTube Lounge session
/// so phones/PCs on the same Wi-Fi can discover and control SmartTube directly.
class TvHubScreen extends StatefulWidget {
  const TvHubScreen({
    super.key,
    this.onSwitchToPhoneMode,
  });

  final VoidCallback? onSwitchToPhoneMode;

  @override
  State<TvHubScreen> createState() => _TvHubScreenState();
}

class _TvHubScreenState extends State<TvHubScreen>
    with SingleTickerProviderStateMixin {
  static const String _prefsSmartTubeKey = 'tv_hub_smarttube_v1';

  final TvWakelockService _wakelock = TvWakelockService();
  final NetworkInfoService _networkInfo = NetworkInfoService();

  late final AnimationController _pulseController;
  late final Animation<double> _pulseOpacity;

  TvHubServer? _hubServer;
  StreamSubscription<Map<String, dynamic>>? _stateSub;

  String _tvName = 'Android TV';
  String _localIp = '—';
  int? _boundPort;
  int _clientCount = 0;
  RemoteConnectionState _loungeState = RemoteConnectionState.disconnected;
  PairedTv? _linkedTv;
  PlaybackSnapshot _playback = PlaybackSnapshot.initial();
  QueueSnapshot _queue = QueueSnapshot.empty();

  bool _starting = true;
  bool _shuttingDown = false;
  bool _switchingToPhone = false;
  bool _shutdownStarted = false;
  Future<void>? _shutdownFuture;
  String? _startupError;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat(reverse: true);
    _pulseOpacity = Tween<double>(begin: 0.45, end: 1.0).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _shuttingDown = true;
    _pulseController.dispose();
    unawaited(_stateSub?.cancel());
    _stateSub = null;
    unawaited(_shutdownHub());
    super.dispose();
  }

  Future<void> _bootstrap() async {
    if (mounted) {
      setState(() {
        _starting = true;
        _startupError = null;
      });
    }

    unawaited(_wakelock.enable());
    unawaited(TvDeviceChannel.startHubService());

    try {
      final results = await Future.wait<dynamic>([
        TvDeviceChannel.getDeviceName(),
        _networkInfo.getLocalIp(),
      ]);

      final rawName = results[0] as String?;
      final tvName =
          (rawName != null && rawName.trim().isNotEmpty) ? rawName.trim() : 'Android TV';
      final rawIp = results[1] as String?;
      final localIp =
          (rawIp != null && rawIp.trim().isNotEmpty) ? rawIp.trim() : 'Chưa có IP';

      if (!mounted || _shuttingDown) return;

      final server = TvHubServer(
        tvName: tvName,
        port: defaultTvHubPort,
        discoveryPort: defaultRoomDiscoveryPort,
        onWakeSmartTube: () async {
          await TvDeviceChannel.launchSmartTube();
        },
        onSetLocalVolume: TvDeviceChannel.setSystemVolume,
        onGetLocalVolume: TvDeviceChannel.getSystemVolume,
        onSmartTubeUpdated: (updated) {
          unawaited(_saveSmartTube(updated));
        },
      );

      _hubServer = server;
      _stateSub = server.stateStream.listen(_handleServerState);

      final port = await server.start();
      if (!mounted || _shuttingDown) {
        await server.stop();
        return;
      }

      setState(() {
        _tvName = tvName;
        _localIp = localIp;
        _boundPort = port;
        _starting = false;
      });

      final saved = await _loadSmartTube();
      if (saved != null && mounted && !_shuttingDown) {
        setState(() => _linkedTv = saved);
        unawaited(server.connectSmartTube(saved));
      }
    } catch (e) {
      if (!mounted || _shuttingDown) return;
      setState(() {
        _starting = false;
        _startupError = 'Không thể khởi động TV Hub: $e';
      });
    }
  }

  Future<void> _saveSmartTube(PairedTv tv) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsSmartTubeKey, jsonEncode(tv.toJson()));
    } catch (_) {
      // Non-fatal persistence error.
    }
  }

  Future<PairedTv?> _loadSmartTube() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsSmartTubeKey);
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final tv = PairedTv.fromJson(Map<String, dynamic>.from(decoded));
        if (tv.screenId.isNotEmpty) return tv;
      }
    } catch (_) {
      // Ignore corrupt cache.
    }
    return null;
  }

  void _handleServerState(Map<String, dynamic> state) {
    if (!mounted || _shuttingDown) return;

    final rawName = state['tvName'];
    final nextName =
        (rawName is String && rawName.trim().isNotEmpty) ? rawName.trim() : _tvName;

    final rawClients = state['clientCount'];
    final nextClients = rawClients is num ? rawClients.toInt() : _clientCount;

    final rawConn = state['connectionState'];
    final nextConn = rawConn is String
        ? RemoteConnectionState.values.firstWhere(
            (v) => v.name == rawConn,
            orElse: () => _loungeState,
          )
        : _loungeState;

    PlaybackSnapshot nextPlayback = _playback;
    final rawPlayback = state['playbackSnapshot'];
    if (rawPlayback is Map) {
      nextPlayback =
          PlaybackSnapshot.fromJson(Map<String, dynamic>.from(rawPlayback));
    }

    QueueSnapshot nextQueue = _queue;
    final rawQueue = state['queueSnapshot'];
    if (rawQueue is Map) {
      nextQueue = QueueSnapshot.fromJson(Map<String, dynamic>.from(rawQueue));
    }

    PairedTv? nextLinked = _linkedTv;
    final rawActive = state['activeTv'];
    if (rawActive is Map) {
      nextLinked = PairedTv.fromJson(Map<String, dynamic>.from(rawActive));
    }

    setState(() {
      _tvName = nextName;
      _clientCount = nextClients;
      _loungeState = nextConn;
      _playback = nextPlayback;
      _queue = nextQueue;
      _linkedTv = nextLinked;
    });
  }

  Future<void> _shutdownHub() {
    if (_shutdownStarted) {
      return _shutdownFuture ?? Future<void>.value();
    }
    _shutdownStarted = true;
    _shuttingDown = true;

    final future = () async {
      await _stateSub?.cancel();
      _stateSub = null;
      final server = _hubServer;
      _hubServer = null;
      if (server != null) {
        await server.stop();
      }
      await TvDeviceChannel.stopHubService();
      await _wakelock.disable();
    }();

    _shutdownFuture = future;
    return future;
  }

  Future<void> _handleLaunchSmartTube() async {
    final ok = await TvDeviceChannel.launchSmartTube();
    if (!mounted) return;
    if (!ok) {
      _showSnack(
        'Không tìm thấy SmartTube trên TV này.',
        isError: true,
      );
    }
  }

  Future<void> _handleSwitchToPhoneMode() async {
    final callback = widget.onSwitchToPhoneMode;
    if (callback == null || _switchingToPhone) return;
    setState(() => _switchingToPhone = true);
    await _shutdownHub();
    if (!mounted) return;
    callback();
  }

  Future<void> _showLinkSmartTubeDialog() async {
    final server = _hubServer;
    if (server == null) {
      _showSnack('TV Hub chưa sẵn sàng. Vui lòng thử lại.', isError: true);
      return;
    }

    final linked = await showDialog<PairedTv>(
      context: context,
      barrierDismissible: true,
      builder: (_) => _LinkSmartTubeDialog(server: server),
    );

    if (linked == null || !mounted) return;
    await _saveSmartTube(linked);
    if (!mounted) return;
    setState(() => _linkedTv = linked);
    _showSnack('Đã liên kết SmartTube: ${linked.name}');
  }

  void _showSnack(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Row(
            children: [
              Icon(
                isError ? Icons.error_outline_rounded : Icons.check_circle_rounded,
                size: 18,
                color: isError ? AppColors.error : AppColors.success,
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      );
  }

  _StatusMeta _resolveStatus() {
    if (_startupError != null) {
      return _StatusMeta(
        label: _startupError!,
        color: AppColors.error,
        shouldPulse: false,
      );
    }
    if (_starting) {
      return const _StatusMeta(
        label: 'Đang khởi động TV Hub...',
        color: AppColors.accent,
        shouldPulse: false,
      );
    }
    if (_loungeState == RemoteConnectionState.connected) {
      return const _StatusMeta(
        label: 'Sẵn sàng · Mở YT Karaoke trên điện thoại cùng Wi-Fi',
        color: AppColors.success,
        shouldPulse: true,
      );
    }
    if (_loungeState == RemoteConnectionState.connecting) {
      return const _StatusMeta(
        label: 'Đang kết nối SmartTube...',
        color: AppColors.accent,
        shouldPulse: true,
      );
    }
    if (_linkedTv != null && _loungeState == RemoteConnectionState.tvOffline) {
      return const _StatusMeta(
        label: 'SmartTube đang chờ · Sẽ tự mở khi điện thoại chọn bài',
        color: AppColors.warning,
        shouldPulse: false,
      );
    }
    if (_linkedTv != null && _loungeState == RemoteConnectionState.error) {
      return const _StatusMeta(
        label: 'Chưa liên kết được SmartTube · Kiểm tra mã hoặc mở SmartTube',
        color: AppColors.error,
        shouldPulse: false,
      );
    }
    return const _StatusMeta(
      label: 'Chưa liên kết SmartTube',
      color: AppColors.warning,
      shouldPulse: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _resolveStatus();
    final isLinked = _linkedTv != null;
    final smartTubeValue = _loungeState == RemoteConnectionState.connected
        ? 'Sẵn sàng'
        : _loungeState == RemoteConnectionState.connecting
            ? 'Đang kết nối'
            : isLinked
                ? 'Chờ SmartTube'
                : 'Chờ liên kết';
    final smartTubeColor = _loungeState == RemoteConnectionState.connected
        ? AppColors.success
        : AppColors.warning;

    final currentSong = _queue.currentSong;
    final nextSong = (_queue.currentIndex >= 0 &&
            _queue.currentIndex + 1 < _queue.items.length)
        ? _queue.items[_queue.currentIndex + 1]
        : (_queue.currentIndex < 0 && _queue.items.isNotEmpty
            ? _queue.items.first
            : null);
    final showNowPlaying =
        currentSong != null || nextSong != null || _playback.isActivePlayback;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: Stack(
        children: [
          // Subtle radial stage spotlight — zero blur filters for 1 GB RAM TVs.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.35),
                  radius: 0.9,
                  colors: [
                    AppColors.primary.withValues(alpha: 0.12),
                    AppColors.background,
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 920),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildHeader(),
                      const SizedBox(height: 24),
                      _buildStatusPill(status),
                      const SizedBox(height: 28),
                      _buildStatsStrip(
                        smartTubeValue: smartTubeValue,
                        smartTubeColor: smartTubeColor,
                      ),
                      if (showNowPlaying) ...[
                        const SizedBox(height: 22),
                        _NowPlayingPreviewCard(
                          currentSong: currentSong,
                          nextSong: nextSong,
                          playbackState: _playback.state,
                        ),
                      ],
                      const SizedBox(height: 30),
                      _buildActions(isLinked: isLinked),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                AppColors.primaryLight,
                AppColors.primary,
              ],
            ),
            boxShadow: const [
              BoxShadow(
                color: AppColors.tvFocusGlow,
                blurRadius: 28,
                spreadRadius: 2,
                offset: Offset(0, 8),
              ),
            ],
          ),
          child: const Icon(
            Icons.mic_rounded,
            size: 38,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'YT Karaoke',
          textAlign: TextAlign.center,
          style: GoogleFonts.spaceGrotesk(
            fontSize: 44,
            fontWeight: FontWeight.w700,
            letterSpacing: -1.1,
            height: 1.05,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.tv_rounded,
              size: 16,
              color: AppColors.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                _tvName,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.spaceGrotesk(
                  fontSize: 16,
                  fontWeight: FontWeight.w500,
                  letterSpacing: 0.2,
                  color: AppColors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildStatusPill(_StatusMeta status) {
    final dot = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: status.color,
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: status.color.withValues(alpha: 0.55),
            blurRadius: 8,
            spreadRadius: 1,
          ),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
      decoration: BoxDecoration(
        color: status.color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: status.color.withValues(alpha: 0.34),
          width: 1,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RepaintBoundary(
            child: status.shouldPulse
                ? FadeTransition(opacity: _pulseOpacity, child: dot)
                : dot,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              status.label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textPrimary,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatsStrip({
    required String smartTubeValue,
    required Color smartTubeColor,
  }) {
    final cards = [
      _StatPill(
        icon: Icons.wifi_rounded,
        label: 'IP TV',
        value: _localIp,
        subtitle: _boundPort != null ? 'Cổng $_boundPort' : 'Cổng $defaultTvHubPort',
        valueColor: AppColors.textPrimary,
      ),
      _StatPill(
        icon: Icons.devices_rounded,
        label: 'Điện thoại kết nối',
        value: '$_clientCount',
        subtitle: _clientCount > 0 ? 'Đang điều khiển' : 'Đang chờ quét',
        valueColor: _clientCount > 0 ? AppColors.accent : AppColors.textPrimary,
      ),
      _StatPill(
        icon: Icons.smart_display_rounded,
        label: 'SmartTube',
        value: smartTubeValue,
        subtitle: _linkedTv?.name ?? 'Cần mã liên kết 12 số',
        valueColor: smartTubeColor,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 600) {
          return Column(
            children: [
              for (var i = 0; i < cards.length; i++) ...[
                SizedBox(width: double.infinity, child: cards[i]),
                if (i < cards.length - 1) const SizedBox(height: 12),
              ],
            ],
          );
        }
        return Row(
          children: [
            for (var i = 0; i < cards.length; i++) ...[
              Expanded(child: cards[i]),
              if (i < cards.length - 1) const SizedBox(width: 14),
            ],
          ],
        );
      },
    );
  }

  Widget _buildActions({required bool isLinked}) {
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 14,
      runSpacing: 14,
      children: [
        _TvActionButton(
          autofocus: isLinked,
          icon: Icons.play_arrow_rounded,
          label: 'Mở SmartTube',
          isPrimary: isLinked,
          onPressed: _handleLaunchSmartTube,
        ),
        _TvActionButton(
          autofocus: !isLinked,
          icon: Icons.link_rounded,
          label: isLinked ? 'Liên kết lại SmartTube' : 'Liên kết SmartTube',
          isPrimary: !isLinked,
          onPressed: _showLinkSmartTubeDialog,
        ),
        if (_startupError != null)
          _TvActionButton(
            icon: Icons.refresh_rounded,
            label: 'Thử lại',
            onPressed: _bootstrap,
          ),
        if (widget.onSwitchToPhoneMode != null)
          _TvActionButton(
            icon: Icons.smartphone_rounded,
            label: _switchingToPhone ? 'Đang chuyển...' : 'Chế độ Điện thoại',
            onPressed: _switchingToPhone ? null : _handleSwitchToPhoneMode,
          ),
      ],
    );
  }
}

class _StatusMeta {
  const _StatusMeta({
    required this.label,
    required this.color,
    required this.shouldPulse,
  });

  final String label;
  final Color color;
  final bool shouldPulse;
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.label,
    required this.value,
    required this.subtitle,
    required this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final String subtitle;
  final Color valueColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(icon, size: 15, color: AppColors.textMuted),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  label.toUpperCase(),
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.spaceGrotesk(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.9,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.spaceGrotesk(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.3,
              color: valueColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 12.5,
              color: AppColors.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}

class _NowPlayingPreviewCard extends StatelessWidget {
  const _NowPlayingPreviewCard({
    required this.currentSong,
    required this.nextSong,
    required this.playbackState,
  });

  final Song? currentSong;
  final Song? nextSong;
  final LoungePlaybackState playbackState;

  @override
  Widget build(BuildContext context) {
    final featured = currentSong ?? nextSong;
    if (featured == null) return const SizedBox.shrink();

    final isPlaying =
        currentSong != null && playbackState == LoungePlaybackState.playing;
    final isPaused =
        currentSong != null && playbackState == LoungePlaybackState.paused;
    final badgeText = currentSong == null
        ? 'TIẾP THEO'
        : isPlaying
            ? 'ĐANG PHÁT'
            : isPaused
                ? 'TẠM DỪNG'
                : 'SẮP PHÁT';
    final badgeColor =
        isPlaying ? AppColors.primary : (isPaused ? AppColors.accent : AppColors.textSecondary);

    final secondaryNext = currentSong != null ? nextSong : null;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isPlaying
              ? AppColors.primary.withValues(alpha: 0.45)
              : AppColors.border,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: 112,
              height: 64,
              child: featured.thumbnailUrl.isNotEmpty
                  ? CachedNetworkImage(
                      imageUrl: featured.thumbnailUrl,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => _thumbFallback(),
                      errorWidget: (_, __, ___) => _thumbFallback(),
                    )
                  : _thumbFallback(),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: badgeColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    badgeText,
                    style: GoogleFonts.spaceGrotesk(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.9,
                      color: badgeColor,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  featured.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  featured.duration.isNotEmpty
                      ? '${featured.channelName} · ${featured.duration}'
                      : featured.channelName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (secondaryNext != null) ...[
            const SizedBox(width: 18),
            Container(
              width: 1,
              height: 44,
              color: AppColors.border,
            ),
            const SizedBox(width: 18),
            Flexible(
              flex: 0,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 210),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'TIẾP THEO',
                      style: GoogleFonts.spaceGrotesk(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.9,
                        color: AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      secondaryNext.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _thumbFallback() {
    return Container(
      color: AppColors.surfaceLight,
      alignment: Alignment.center,
      child: const Icon(
        Icons.music_note_rounded,
        color: AppColors.textMuted,
        size: 26,
      ),
    );
  }
}

class _TvActionButton extends StatefulWidget {
  const _TvActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isPrimary = false,
    this.autofocus = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;
  final bool isPrimary;
  final bool autofocus;

  @override
  State<_TvActionButton> createState() => _TvActionButtonState();
}

class _TvActionButtonState extends State<_TvActionButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final bgColor = widget.isPrimary
        ? (_focused ? AppColors.primaryLight : AppColors.primary)
        : (_focused ? AppColors.surfaceLight : AppColors.surface);
    final borderColor = _focused
        ? AppColors.tvFocusBorder
        : (widget.isPrimary ? AppColors.primary : AppColors.border);
    final fgColor = widget.isPrimary ? Colors.white : AppColors.textPrimary;

    return AnimatedScale(
      scale: _focused ? 1.03 : 1.0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          boxShadow: _focused
              ? const [
                  BoxShadow(
                    color: AppColors.tvFocusGlow,
                    blurRadius: 20,
                    spreadRadius: 1,
                  ),
                ]
              : null,
        ),
        child: Material(
          color: enabled ? bgColor : AppColors.surface,
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            autofocus: widget.autofocus,
            onFocusChange: (val) => setState(() => _focused = val),
            onTap: widget.onPressed,
            borderRadius: BorderRadius.circular(14),
            splashColor: AppColors.primary.withValues(alpha: 0.22),
            highlightColor: Colors.transparent,
            focusColor: Colors.transparent,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: borderColor,
                  width: _focused ? 2.2 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    widget.icon,
                    size: 20,
                    color: enabled ? fgColor : AppColors.textMuted,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    widget.label,
                    style: GoogleFonts.spaceGrotesk(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: enabled ? fgColor : AppColors.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LinkSmartTubeDialog extends StatefulWidget {
  const _LinkSmartTubeDialog({required this.server});

  final TvHubServer server;

  @override
  State<_LinkSmartTubeDialog> createState() => _LinkSmartTubeDialogState();
}

class _LinkSmartTubeDialogState extends State<_LinkSmartTubeDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final sanitized = sanitizeTvCode(_controller.text);
    if (sanitized == null) {
      setState(() => _error = 'Vui lòng nhập đủ 12 chữ số từ SmartTube.');
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });

    try {
      final linked = await widget.server.linkSmartTubeWithCode(sanitized);
      if (!mounted) return;
      Navigator.of(context).pop(linked);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Liên kết thất bại. Kiểm tra lại mã TV và thử lại.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: AppColors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.link_rounded,
                      color: AppColors.primary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Liên kết SmartTube',
                      style: GoogleFonts.spaceGrotesk(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Text(
                'Mở SmartTube → Cài đặt → Liên kết bằng mã TV để lấy mã 12 số.',
                style: TextStyle(
                  fontSize: 13.5,
                  color: AppColors.textSecondary,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _controller,
                autofocus: true,
                enabled: !_submitting,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d\s-]')),
                  LengthLimitingTextInputFormatter(16),
                ],
                textAlign: TextAlign.center,
                style: GoogleFonts.spaceGrotesk(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 3.0,
                  color: AppColors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: '000 000 000 000',
                  hintStyle: GoogleFonts.spaceGrotesk(
                    fontSize: 20,
                    letterSpacing: 2.5,
                    color: AppColors.textMuted,
                  ),
                  filled: true,
                  fillColor: AppColors.background,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(color: AppColors.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: const BorderSide(
                      color: AppColors.tvFocusBorder,
                      width: 2,
                    ),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.error,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              const SizedBox(height: 22),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _TvActionButton(
                    icon: Icons.close_rounded,
                    label: 'Hủy',
                    onPressed: _submitting
                        ? null
                        : () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  _TvActionButton(
                    icon: _submitting
                        ? Icons.hourglass_top_rounded
                        : Icons.check_rounded,
                    label: _submitting ? 'Đang liên kết...' : 'Liên kết',
                    isPrimary: true,
                    onPressed: _submitting ? null : _submit,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
