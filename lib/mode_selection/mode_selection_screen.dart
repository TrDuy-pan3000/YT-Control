import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../lounge/lounge_models.dart';
import '../tv/screens/tv_waiting_screen.dart';
import '../remote/screens/lounge_connect_screen.dart';
import '../remote/screens/lounge_control_screen.dart';
import '../remote/screens/remote_connect_screen.dart';
import '../remote/services/remote_transport.dart';

class ModeSelectionScreen extends StatefulWidget {
  const ModeSelectionScreen({super.key});

  @override
  State<ModeSelectionScreen> createState() => _ModeSelectionScreenState();
}

class _ModeSelectionScreenState extends State<ModeSelectionScreen> {
  bool _isReconnecting = false;

  PairedTv _latestTv(List<PairedTv> tvs) {
    final sorted = List<PairedTv>.from(tvs)
      ..sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    return sorted.first;
  }

  void _openLoungeConnect() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => LoungeConnectScreen(
          onLegacyLanConnect: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const RemoteConnectScreen()),
          ),
        ),
      ),
    );
  }

  void _openLegacyTv() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const TvWaitingScreen()),
    );
  }

  Future<void> _quickReconnect(RemoteTransport transport, PairedTv tv) async {
    if (_isReconnecting) return;
    setState(() => _isReconnecting = true);

    bool ok = false;
    try {
      ok = await transport.connect(tv);
    } catch (_) {
      ok = false;
    }

    if (!mounted) return;
    setState(() => _isReconnecting = false);

    if (ok) {
      Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const LoungeControlScreen()),
      );
      return;
    }

    final error = transport.connectionError.value;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            error != null && error.trim().isNotEmpty
                ? error
                : 'Không thể kết nối tới "${tv.name}". Hãy mở SmartTube/YouTube trên TV.',
          ),
          backgroundColor: AppColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final transport = Provider.of<RemoteTransport>(context, listen: false);

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppColors.background,
              Color(0xFF130F26),
              AppColors.surface,
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 20.0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // App Title
                    const Icon(
                      Icons.mic_external_on,
                      size: 72,
                      color: AppColors.accent,
                    ),
                    const SizedBox(height: 14.0),
                    const Text(
                      AppStrings.appName,
                      style: TextStyle(
                        fontSize: 44,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.5,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8.0),
                    const Text(
                      'Điều khiển Karaoke thông minh cho TV & nhiều điện thoại',
                      style: TextStyle(
                        fontSize: 15,
                        color: AppColors.textSecondary,
                        letterSpacing: 0.3,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 36.0),

                    // Quick 1-tap reconnect chip when saved TVs exist
                    ValueListenableBuilder<List<PairedTv>>(
                      valueListenable: transport.savedTvs,
                      builder: (context, savedTvs, _) {
                        if (savedTvs.isEmpty) return const SizedBox.shrink();
                        final lastTv = _latestTv(savedTvs);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 16.0),
                          child: _buildQuickReconnectCard(transport, lastTv),
                        );
                      },
                    ),

                    // Prominent primary card: SmartTube / YouTube TV Remote
                    _buildPrimaryCard(
                      icon: Icons.cast_connected_rounded,
                      title: 'ĐIỀU KHIỂN SMARTTUBE / YOUTUBE TV',
                      desc: 'Phát mượt trên TV · Đồng bộ nhiều điện thoại',
                      onTap: _openLoungeConnect,
                    ),
                    const SizedBox(height: 16.0),

                    // Compact secondary card: Legacy WebView TV
                    _buildSecondaryCard(
                      icon: Icons.tv,
                      title: 'CHẾ ĐỘ TV CŨ (WebView LAN)',
                      desc: 'Dùng thiết bị này làm màn hình chờ TV cũ',
                      onTap: _openLegacyTv,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickReconnectCard(RemoteTransport transport, PairedTv tv) {
    return _TVFocusableWrapper(
      onTap: () => _quickReconnect(transport, tv),
      glowColor: AppColors.success,
      borderRadius: 14.0,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(
                color: AppColors.success,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 12.0),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Kết nối nhanh TV gần nhất',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                  Text(
                    tv.name,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (_isReconnecting)
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2.2,
                  color: AppColors.success,
                ),
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12.0, vertical: 6.0),
                decoration: BoxDecoration(
                  color: AppColors.success.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(10.0),
                ),
                child: const Text(
                  'Kết nối',
                  style: TextStyle(
                    color: AppColors.success,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildPrimaryCard({
    required IconData icon,
    required String title,
    required String desc,
    required VoidCallback onTap,
  }) {
    return _TVFocusableWrapper(
      onTap: onTap,
      glowColor: AppColors.primary,
      borderColor: AppColors.primary.withValues(alpha: 0.55),
      backgroundColor: AppColors.primary.withValues(alpha: 0.18),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 28.0),
        child: Row(
          children: [
            Container(
              width: 60,
              height: 60,
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(16.0),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.4),
                    blurRadius: 12.0,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Icon(icon, size: 32, color: Colors.white),
            ),
            const SizedBox(width: 18.0),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 16.5,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.4,
                    ),
                  ),
                  const SizedBox(height: 6.0),
                  Text(
                    desc,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13.0,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8.0),
            const Icon(
              Icons.arrow_forward_ios_rounded,
              color: AppColors.primaryLight,
              size: 18,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSecondaryCard({
    required IconData icon,
    required String title,
    required String desc,
    required VoidCallback onTap,
  }) {
    return _TVFocusableWrapper(
      onTap: onTap,
      glowColor: AppColors.accent,
      borderRadius: 14.0,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 18.0, vertical: 16.0),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(12.0),
              ),
              child: Icon(icon, size: 24, color: AppColors.textSecondary),
            ),
            const SizedBox(width: 14.0),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14.0,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3.0),
                  Text(
                    desc,
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12.0,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              Icons.chevron_right_rounded,
              color: AppColors.textMuted,
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

/// A wrapper class that handles TV D-pad focus and Phone touch effects elegantly.
class _TVFocusableWrapper extends StatefulWidget {
  final Widget child;
  final VoidCallback onTap;
  final Color glowColor;
  final Color? borderColor;
  final Color? backgroundColor;
  final double borderRadius;

  const _TVFocusableWrapper({
    required this.child,
    required this.onTap,
    required this.glowColor,
    this.borderColor,
    this.backgroundColor,
    this.borderRadius = 16.0,
  });

  @override
  State<_TVFocusableWrapper> createState() => _TVFocusableWrapperState();
}

class _TVFocusableWrapperState extends State<_TVFocusableWrapper> {
  bool _isFocused = false;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: widget.onTap,
      onFocusChange: (hasFocus) {
        setState(() {
          _isFocused = hasFocus;
        });
      },
      borderRadius: BorderRadius.circular(widget.borderRadius),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeInOut,
        decoration: BoxDecoration(
          color: _isFocused
              ? AppColors.surfaceLight
              : (widget.backgroundColor ?? AppColors.surface),
          borderRadius: BorderRadius.circular(widget.borderRadius),
          border: Border.all(
            color: _isFocused
                ? AppColors.tvFocusBorder
                : (widget.borderColor ??
                    AppColors.surfaceLight.withValues(alpha: 0.35)),
            width: _isFocused ? 2.5 : 1.0,
          ),
          boxShadow: _isFocused
              ? [
                  BoxShadow(
                    color: widget.glowColor.withValues(alpha: 0.4),
                    blurRadius: 16.0,
                    spreadRadius: 2.0,
                  )
                ]
              : [],
        ),
        child: widget.child,
      ),
    );
  }
}
