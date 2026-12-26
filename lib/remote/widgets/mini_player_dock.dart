import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/song.dart';
import 'song_thumbnail.dart';

class MiniPlayerDock extends StatelessWidget {
  final Song? currentSong;
  final bool isPlaying;
  final bool isConnected;
  final double position;
  final double duration;
  final VoidCallback onPlayPause;
  final VoidCallback onNext;
  final VoidCallback onTapExpand;

  const MiniPlayerDock({
    super.key,
    required this.currentSong,
    required this.isPlaying,
    required this.isConnected,
    required this.position,
    required this.duration,
    required this.onPlayPause,
    required this.onNext,
    required this.onTapExpand,
  });

  String _formatTime(double seconds) {
    if (seconds.isNaN || seconds.isInfinite || seconds < 0) return '00:00';
    final int sec = seconds.round();
    final int min = sec ~/ 60;
    final int rem = sec % 60;
    return '${min.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final bool hasSong = currentSong != null;
    final bool active = isConnected && hasSong;
    final double progress = (hasSong && duration > 0)
        ? (position / duration).clamp(0.0, 1.0)
        : 0.0;

    final String titleText = currentSong?.title ?? 'Chưa phát bài nào';

    return Container(
      height: 72,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border, width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.48),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Stack(
          children: [
            // Interactive dock body
            Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTapExpand,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 8, 10),
                  child: Row(
                    children: [
                      // Thumbnail or idle tile
                      if (hasSong)
                        SongThumbnail(
                          imageUrl: currentSong!.thumbnailUrl,
                          width: 48,
                          height: 48,
                          borderRadius: 10,
                          iconSize: 20,
                        )
                      else
                        Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: AppColors.surfaceLight,
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: AppColors.border,
                              width: 1,
                            ),
                          ),
                          child: Icon(
                            Icons.music_note_rounded,
                            color: isConnected
                                ? AppColors.primary.withValues(alpha: 0.75)
                                : AppColors.textMuted,
                            size: 22,
                          ),
                        ),
                      const SizedBox(width: 12),

                      // Title & subtitle
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              titleText,
                              style: TextStyle(
                                color: hasSong
                                    ? AppColors.textPrimary
                                    : AppColors.textSecondary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.2,
                                height: 1.2,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            if (hasSong)
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      currentSong!.channelName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        color: AppColors.textMuted,
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                  Text(
                                    ' · ${_formatTime(position)} / ${_formatTime(duration)}',
                                    maxLines: 1,
                                    style: const TextStyle(
                                      color: AppColors.textMuted,
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w500,
                                      fontFeatures: [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ],
                              )
                            else
                              const Text(
                                'Chọn bài để bắt đầu hát',
                                style: TextStyle(
                                  color: AppColors.textMuted,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),

                      // Coral circular Play/Pause
                      Opacity(
                        opacity: active ? 1.0 : 0.45,
                        child: Material(
                          color: AppColors.primary,
                          shape: const CircleBorder(),
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: active ? onPlayPause : null,
                            child: SizedBox(
                              width: 42,
                              height: 42,
                              child: Icon(
                                isPlaying
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                color: Colors.white,
                                size: 24,
                              ),
                            ),
                          ),
                        ),
                      ),

                      // Skip Next
                      IconButton(
                        icon: const Icon(Icons.skip_next_rounded, size: 24),
                        color: active
                            ? AppColors.textPrimary
                            : AppColors.textMuted.withValues(alpha: 0.5),
                        onPressed: active ? onNext : null,
                        tooltip: 'Bài tiếp theo',
                        visualDensity: VisualDensity.compact,
                        splashRadius: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),

            // Razor-thin 2.5px coral progress hairline across top edge
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: 2.5,
              child: ColoredBox(
                color: AppColors.border.withValues(alpha: 0.5),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: progress,
                    child: const ColoredBox(
                      color: AppColors.primary,
                      child: SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
