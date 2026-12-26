import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/song.dart';
import 'song_thumbnail.dart';

class NowPlayingSheet extends StatefulWidget {
  final Song? currentSong;
  final Song? nextSong;
  final String tvName;
  final bool isPlaying;
  final bool isConnected;
  final bool canSetVolume;
  final ValueListenable<double> positionListenable;
  final double duration;
  final int volume;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onSeekForward;
  final VoidCallback onSeekBackward;
  final ValueChanged<double> onSeekTo;
  final ValueChanged<int> onVolumeChanged;

  const NowPlayingSheet({
    super.key,
    required this.currentSong,
    this.nextSong,
    required this.tvName,
    required this.isPlaying,
    required this.isConnected,
    required this.canSetVolume,
    required this.positionListenable,
    required this.duration,
    required this.volume,
    required this.onPlayPause,
    required this.onNext,
    required this.onPrevious,
    required this.onSeekForward,
    required this.onSeekBackward,
    required this.onSeekTo,
    required this.onVolumeChanged,
  });

  static Future<void> show(
    BuildContext context, {
    required WidgetBuilder builder,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.68),
      builder: builder,
    );
  }

  @override
  State<NowPlayingSheet> createState() => _NowPlayingSheetState();
}

class _NowPlayingSheetState extends State<NowPlayingSheet> {
  bool _isDraggingSeek = false;
  double _dragSeekValue = 0.0;

  bool _isDraggingVolume = false;
  double _dragVolumeValue = 0.0;
  double? _optimisticVolume;
  Timer? _optimisticHoldTimer;
  Timer? _volumeThrottleTimer;
  int? _pendingThrottledVolume;
  int? _lastSentVolume;
  DateTime _lastVolumeSentAt = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastNonZeroVolume = 70;

  @override
  void initState() {
    super.initState();
    if (widget.volume > 0) {
      _lastNonZeroVolume = widget.volume;
    }
  }

  @override
  void didUpdateWidget(covariant NowPlayingSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.volume > 0 && !_isDraggingVolume) {
      _lastNonZeroVolume = widget.volume;
    }
    if (_optimisticVolume != null &&
        !_isDraggingVolume &&
        (widget.volume - _optimisticVolume!).abs() <= 2) {
      _optimisticHoldTimer?.cancel();
      _optimisticHoldTimer = null;
      _optimisticVolume = null;
    }
  }

  @override
  void dispose() {
    _optimisticHoldTimer?.cancel();
    _volumeThrottleTimer?.cancel();
    super.dispose();
  }

  void _holdOptimisticVolume(int level) {
    _optimisticHoldTimer?.cancel();
    _optimisticVolume = level.toDouble();
    if (level > 0) {
      _lastNonZeroVolume = level;
    }
    _optimisticHoldTimer = Timer(const Duration(milliseconds: 1000), () {
      if (!mounted) return;
      setState(() {
        _optimisticVolume = null;
      });
    });
  }

  void _sendVolumeThrottled(int level, {bool immediate = false}) {
    final clamped = level.clamp(0, 100);
    if (!immediate && _lastSentVolume == clamped) return;

    if (immediate) {
      _volumeThrottleTimer?.cancel();
      _volumeThrottleTimer = null;
      _pendingThrottledVolume = null;
      _lastSentVolume = clamped;
      _lastVolumeSentAt = DateTime.now();
      widget.onVolumeChanged(clamped);
      return;
    }

    final elapsedMs =
        DateTime.now().difference(_lastVolumeSentAt).inMilliseconds;
    if (elapsedMs >= 80) {
      _volumeThrottleTimer?.cancel();
      _volumeThrottleTimer = null;
      _pendingThrottledVolume = null;
      _lastSentVolume = clamped;
      _lastVolumeSentAt = DateTime.now();
      widget.onVolumeChanged(clamped);
      return;
    }

    _pendingThrottledVolume = clamped;
    if (_volumeThrottleTimer != null) return;
    final waitMs = (80 - elapsedMs).clamp(1, 80);
    _volumeThrottleTimer = Timer(Duration(milliseconds: waitMs), () {
      _volumeThrottleTimer = null;
      final pending = _pendingThrottledVolume;
      _pendingThrottledVolume = null;
      if (pending == null || !mounted || pending == _lastSentVolume) return;
      _lastSentVolume = pending;
      _lastVolumeSentAt = DateTime.now();
      widget.onVolumeChanged(pending);
    });
  }

  void _stepVolume(int delta, int currentVolume) {
    final next = (currentVolume + delta).clamp(0, 100);
    setState(() {
      _isDraggingVolume = false;
      _holdOptimisticVolume(next);
    });
    _sendVolumeThrottled(next, immediate: true);
  }

  String _formatTime(double seconds) {
    if (seconds.isNaN || seconds.isInfinite || seconds < 0) return '00:00';
    final int sec = seconds.round();
    final int min = sec ~/ 60;
    final int rem = sec % 60;
    return '${min.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
  }

  void _toggleMute(int currentVolume) {
    final int target;
    if (currentVolume > 0) {
      _lastNonZeroVolume = currentVolume;
      target = 0;
    } else {
      target = _lastNonZeroVolume.clamp(1, 100);
    }
    setState(() {
      _isDraggingVolume = false;
      _holdOptimisticVolume(target);
    });
    _sendVolumeThrottled(target, immediate: true);
  }

  @override
  Widget build(BuildContext context) {
    final bool hasSong = widget.currentSong != null;
    final bool active = widget.isConnected && hasSong;
    final double displayVolume = (_isDraggingVolume
            ? _dragVolumeValue
            : (_optimisticVolume ?? widget.volume.toDouble()))
        .clamp(0.0, 100.0);
    final int displayVolumeInt = displayVolume.round();

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        border: Border.all(color: AppColors.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.6),
            blurRadius: 32,
            offset: const Offset(0, -8),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Drag handle
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.border,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 14),

                // Header
                Row(
                  children: [
                    const SizedBox(width: 36),
                    Expanded(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: widget.isConnected
                                  ? AppColors.success
                                  : AppColors.textMuted,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              'Đang phát trên ${widget.tvName}',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.2,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: AppColors.textSecondary,
                        size: 26,
                      ),
                      onPressed: () => Navigator.of(context).maybePop(),
                      splashRadius: 20,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 36, minHeight: 36),
                    ),
                  ],
                ),
                const SizedBox(height: 20),

                // Large 16:9 Thumbnail
                LayoutBuilder(
                  builder: (context, constraints) {
                    final double width = constraints.maxWidth;
                    final double height = width * 9 / 16;
                    return Container(
                      width: width,
                      height: height,
                      decoration: BoxDecoration(
                        color: AppColors.surfaceElevated,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: AppColors.border, width: 1),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.45),
                            blurRadius: 24,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(15),
                        child: hasSong
                            ? SongThumbnail(
                                imageUrl: widget.currentSong!.thumbnailUrl,
                                width: width,
                                height: height,
                                borderRadius: 0,
                                iconSize: 44,
                              )
                            : const Center(
                                child: Icon(
                                  Icons.mic_none_rounded,
                                  color: AppColors.textMuted,
                                  size: 48,
                                ),
                              ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 22),

                // Song title & channel
                Text(
                  widget.currentSong?.title ?? 'Chưa phát bài hát nào',
                  style: TextStyle(
                    color: hasSong
                        ? AppColors.textPrimary
                        : AppColors.textSecondary,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.4,
                    height: 1.25,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  widget.currentSong?.channelName ??
                      (widget.isConnected
                          ? 'Chọn bài để bắt đầu hát'
                          : 'Đang chờ kết nối Tivi...'),
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 22),

                // Coral scrubber (live position listenable)
                ValueListenableBuilder<double>(
                  valueListenable: widget.positionListenable,
                  builder: (context, pos, _) {
                    final double maxDur =
                        widget.duration > 0 ? widget.duration : 0.0;
                    final double rawPos = _isDraggingSeek ? _dragSeekValue : pos;
                    final double clampedPos =
                        maxDur > 0 ? rawPos.clamp(0.0, maxDur) : 0.0;

                    return Column(
                      children: [
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 4,
                            activeTrackColor: AppColors.primary,
                            inactiveTrackColor: AppColors.border,
                            thumbColor: AppColors.primaryLight,
                            overlayColor:
                                AppColors.primary.withValues(alpha: 0.18),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 7,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 15,
                            ),
                            disabledActiveTrackColor: AppColors.border,
                            disabledInactiveTrackColor:
                                AppColors.surfaceLight,
                            disabledThumbColor: AppColors.textMuted,
                          ),
                          child: Slider(
                            value: clampedPos,
                            min: 0.0,
                            max: maxDur > 0 ? maxDur : 1.0,
                            onChanged: (active && maxDur > 0)
                                ? (val) {
                                    setState(() {
                                      _isDraggingSeek = true;
                                      _dragSeekValue = val;
                                    });
                                  }
                                : null,
                            onChangeEnd: (active && maxDur > 0)
                                ? (val) {
                                    widget.onSeekTo(val);
                                    setState(() {
                                      _isDraggingSeek = false;
                                    });
                                  }
                                : null,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _formatTime(clampedPos),
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              Text(
                                _formatTime(widget.duration),
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 18),

                // Tactile Transport Row
                Opacity(
                  opacity: active ? 1.0 : 0.45,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      IconButton(
                        icon: const Icon(Icons.skip_previous_rounded, size: 30),
                        color: AppColors.textPrimary,
                        onPressed: active ? widget.onPrevious : null,
                        splashRadius: 24,
                      ),
                      IconButton(
                        icon: const Icon(Icons.replay_10_rounded, size: 28),
                        color: AppColors.textSecondary,
                        onPressed: active ? widget.onSeekBackward : null,
                        splashRadius: 24,
                      ),
                      Material(
                        color: active
                            ? AppColors.primary
                            : AppColors.surfaceLight,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: active ? widget.onPlayPause : null,
                          child: Container(
                            width: 64,
                            height: 64,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              boxShadow: active
                                  ? [
                                      BoxShadow(
                                        color: AppColors.primary
                                            .withValues(alpha: 0.35),
                                        blurRadius: 18,
                                        offset: const Offset(0, 6),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Icon(
                              widget.isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 34,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.forward_10_rounded, size: 28),
                        color: AppColors.textSecondary,
                        onPressed: active ? widget.onSeekForward : null,
                        splashRadius: 24,
                      ),
                      IconButton(
                        icon: const Icon(Icons.skip_next_rounded, size: 30),
                        color: AppColors.textPrimary,
                        onPressed: active ? widget.onNext : null,
                        splashRadius: 24,
                      ),
                    ],
                  ),
                ),

                // Smooth 1% Volume Slider + +/- 5% Step Buttons (hidden cleanly if !canSetVolume)
                if (widget.canSetVolume) ...[
                  const SizedBox(height: 22),
                  Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          displayVolumeInt == 0
                              ? Icons.volume_off_rounded
                              : displayVolumeInt < 50
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded,
                          color: displayVolumeInt == 0
                              ? AppColors.textMuted
                              : AppColors.accent,
                          size: 21,
                        ),
                        onPressed: widget.isConnected
                            ? () => _toggleMute(displayVolumeInt)
                            : null,
                        splashRadius: 19,
                        constraints:
                            const BoxConstraints(minWidth: 34, minHeight: 34),
                        padding: EdgeInsets.zero,
                        tooltip: displayVolumeInt == 0 ? 'Bật tiếng' : 'Tắt tiếng',
                      ),
                      const SizedBox(width: 4),
                      _VolumeStepButton(
                        icon: Icons.remove_rounded,
                        enabled: widget.isConnected,
                        tooltip: 'Giảm 5%',
                        onTap: () => _stepVolume(-5, displayVolumeInt),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 4,
                            activeTrackColor: AppColors.accent,
                            inactiveTrackColor: AppColors.border,
                            thumbColor: AppColors.accent,
                            overlayColor:
                                AppColors.accent.withValues(alpha: 0.16),
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6.5,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                          ),
                          child: Slider(
                            value: displayVolume,
                            min: 0,
                            max: 100,
                            onChanged: widget.isConnected
                                ? (val) {
                                    setState(() {
                                      _isDraggingVolume = true;
                                      _dragVolumeValue = val;
                                    });
                                    _sendVolumeThrottled(val.round());
                                  }
                                : null,
                            onChangeEnd: widget.isConnected
                                ? (val) {
                                    final target = val.round();
                                    setState(() {
                                      _isDraggingVolume = false;
                                      _holdOptimisticVolume(target);
                                    });
                                    _sendVolumeThrottled(
                                      target,
                                      immediate: true,
                                    );
                                  }
                                : null,
                          ),
                        ),
                      ),
                      _VolumeStepButton(
                        icon: Icons.add_rounded,
                        enabled: widget.isConnected,
                        tooltip: 'Tăng 5%',
                        onTap: () => _stepVolume(5, displayVolumeInt),
                      ),
                      const SizedBox(width: 6),
                      SizedBox(
                        width: 38,
                        child: Text(
                          '$displayVolumeInt%',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                          textAlign: TextAlign.right,
                        ),
                      ),
                    ],
                  ),
                ],

                // Upcoming Next Song Chip
                if (widget.nextSong != null) ...[
                  const SizedBox(height: 18),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.border, width: 1),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.queue_music_rounded,
                          color: AppColors.accent,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text.rich(
                            TextSpan(
                              children: [
                                const TextSpan(
                                  text: 'Tiếp theo: ',
                                  style: TextStyle(
                                    color: AppColors.textMuted,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                TextSpan(
                                  text: widget.nextSong!.title,
                                  style: const TextStyle(
                                    color: AppColors.textPrimary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            style: const TextStyle(fontSize: 12.5),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _VolumeStepButton extends StatelessWidget {
  final IconData icon;
  final bool enabled;
  final String tooltip;
  final VoidCallback onTap;

  const _VolumeStepButton({
    required this.icon,
    required this.enabled,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: enabled ? onTap : null,
          child: Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: AppColors.border, width: 1),
            ),
            child: Icon(
              icon,
              size: 18,
              color: enabled ? AppColors.accent : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}
