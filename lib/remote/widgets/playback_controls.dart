import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/song.dart';

class PlaybackControls extends StatefulWidget {
  final Song? currentSong;
  final bool isPlaying;
  final bool isConnected;
  final double position;    // in seconds
  final double duration;    // in seconds
  final int volume;         // 0-100
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onPrevious;
  final VoidCallback onSeekForward;
  final VoidCallback onSeekBackward;
  final VoidCallback onVolumeUp;
  final VoidCallback onVolumeDown;
  final ValueChanged<double> onVolumeChanged;
  final ValueChanged<double>? onSeekTo;

  const PlaybackControls({
    super.key,
    required this.currentSong,
    required this.isPlaying,
    required this.isConnected,
    required this.position,
    required this.duration,
    required this.volume,
    required this.onPlayPause,
    required this.onNext,
    required this.onPrevious,
    required this.onSeekForward,
    required this.onSeekBackward,
    required this.onVolumeUp,
    required this.onVolumeDown,
    required this.onVolumeChanged,
    this.onSeekTo,
  });

  @override
  State<PlaybackControls> createState() => _PlaybackControlsState();
}

class _PlaybackControlsState extends State<PlaybackControls> {
  bool _isDragging = false;
  double _dragValue = 0.0;

  bool _isDraggingVolume = false;
  double _dragVolumeValue = 0.0;
  double? _optimisticVolume;
  Timer? _optimisticHoldTimer;
  Timer? _volumeThrottleTimer;
  int? _pendingThrottledVolume;
  int? _lastSentVolume;
  DateTime _lastVolumeSentAt = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  void didUpdateWidget(covariant PlaybackControls oldWidget) {
    super.didUpdateWidget(oldWidget);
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
      widget.onVolumeChanged(clamped.toDouble());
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
      widget.onVolumeChanged(clamped.toDouble());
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
      widget.onVolumeChanged(pending.toDouble());
    });
  }

  void _stepVolume(int delta, int currentVolume, VoidCallback fallback) {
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
    final int remainingSec = sec % 60;
    return '${min.toString().padLeft(2, '0')}:${remainingSec.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final bool active = widget.isConnected && widget.currentSong != null;
    final double duration = widget.duration;
    final double displayPos = _isDragging ? _dragValue : widget.position;
    final double clampedPos =
        duration > 0 ? displayPos.clamp(0.0, duration) : 0.0;
    final double displayVolume = (_isDraggingVolume
            ? _dragVolumeValue
            : (_optimisticVolume ?? widget.volume.toDouble()))
        .clamp(0.0, 100.0);
    final int displayVolumeInt = displayVolume.round();

    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.48),
            blurRadius: 20,
            offset: const Offset(0, -6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Top hairline border
            const ColoredBox(
              color: AppColors.border,
              child: SizedBox(width: double.infinity, height: 1),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
              child: Opacity(
                opacity: active ? 1.0 : 0.48,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Track Info
                    Text(
                      widget.currentSong?.title ?? 'Chưa phát bài hát nào',
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                      ),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      widget.currentSong?.channelName ??
                          'Đang chờ kết nối Tivi...',
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 12),

                    // Smooth 1% Volume Control Row
                    Row(
                      children: [
                        Material(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap: active
                                ? () => _stepVolume(
                                      -5,
                                      displayVolumeInt,
                                      widget.onVolumeDown,
                                    )
                                : null,
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(
                                  color: AppColors.border,
                                  width: 1,
                                ),
                              ),
                              child: Icon(
                                Icons.remove_rounded,
                                color: active
                                    ? AppColors.accent
                                    : AppColors.textMuted,
                                size: 19,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 6.5,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 14,
                              ),
                              trackHeight: 4,
                              activeTrackColor: AppColors.accent,
                              inactiveTrackColor: AppColors.border,
                              thumbColor: AppColors.accent,
                              overlayColor:
                                  AppColors.accent.withValues(alpha: 0.16),
                            ),
                            child: Slider(
                              value: displayVolume,
                              min: 0,
                              max: 100,
                              onChanged: active
                                  ? (val) {
                                      setState(() {
                                        _isDraggingVolume = true;
                                        _dragVolumeValue = val;
                                      });
                                      _sendVolumeThrottled(val.round());
                                    }
                                  : null,
                              onChangeEnd: active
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
                        const SizedBox(width: 8),
                        Material(
                          color: AppColors.surfaceElevated,
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap: active
                                ? () => _stepVolume(
                                      5,
                                      displayVolumeInt,
                                      widget.onVolumeUp,
                                    )
                                : null,
                            child: Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(9),
                                border: Border.all(
                                  color: AppColors.border,
                                  width: 1,
                                ),
                              ),
                              child: Icon(
                                Icons.add_rounded,
                                color: active
                                    ? AppColors.accent
                                    : AppColors.textMuted,
                                size: 19,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 36,
                          child: Text(
                            '$displayVolumeInt%',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                            textAlign: TextAlign.right,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Progress Bar (Interactive Slider)
                    Column(
                      children: [
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 13,
                            ),
                            trackHeight: 4,
                            activeTrackColor: AppColors.primary,
                            inactiveTrackColor: AppColors.border,
                            thumbColor: AppColors.primaryLight,
                            overlayColor:
                                AppColors.primary.withValues(alpha: 0.18),
                          ),
                          child: Slider(
                            value: clampedPos,
                            min: 0.0,
                            max: duration > 0 ? duration : 1.0,
                            onChanged: (active && duration > 0)
                                ? (val) {
                                    setState(() {
                                      _isDragging = true;
                                      _dragValue = val;
                                    });
                                  }
                                : null,
                            onChangeEnd: (active && duration > 0)
                                ? (val) {
                                    widget.onSeekTo?.call(val);
                                    setState(() {
                                      _isDragging = false;
                                    });
                                  }
                                : null,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                _formatTime(clampedPos),
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                              Text(
                                _formatTime(duration),
                                style: const TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Playback Controls
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                      children: [
                        IconButton(
                          icon: const Icon(
                            Icons.skip_previous_rounded,
                            size: 28,
                            color: AppColors.textPrimary,
                          ),
                          onPressed: active ? widget.onPrevious : null,
                          splashRadius: 24,
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.replay_10_rounded,
                            size: 28,
                            color: AppColors.textSecondary,
                          ),
                          onPressed: active ? widget.onSeekBackward : null,
                          splashRadius: 24,
                        ),

                        // Large coral Play/Pause button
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
                                          blurRadius: 16,
                                          offset: const Offset(0, 5),
                                        ),
                                      ]
                                    : null,
                              ),
                              child: Icon(
                                widget.isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 35,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),

                        IconButton(
                          icon: const Icon(
                            Icons.forward_10_rounded,
                            size: 28,
                            color: AppColors.textSecondary,
                          ),
                          onPressed: active ? widget.onSeekForward : null,
                          splashRadius: 24,
                        ),
                        IconButton(
                          icon: const Icon(
                            Icons.skip_next_rounded,
                            size: 28,
                            color: AppColors.textPrimary,
                          ),
                          onPressed: active ? widget.onNext : null,
                          splashRadius: 24,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
