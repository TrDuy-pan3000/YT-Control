import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../core/models/song.dart';
import 'song_thumbnail.dart';

class QueueListWidget extends StatelessWidget {
  final List<Song> queue;
  final int currentIndex;
  final Function(int oldIndex, int newIndex) onReorder;
  final Function(int index) onRemove;
  final Function(int index)? onTapSong;

  const QueueListWidget({
    super.key,
    required this.queue,
    required this.currentIndex,
    required this.onReorder,
    required this.onRemove,
    this.onTapSong,
  });

  @override
  Widget build(BuildContext context) {
    if (queue.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  shape: BoxShape.circle,
                  border: Border.all(color: AppColors.border, width: 1),
                ),
                child: const Icon(
                  Icons.queue_music_rounded,
                  size: 30,
                  color: AppColors.textMuted,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                AppStrings.queueEmpty,
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      buildDefaultDragHandles: false,
      proxyDecorator: (child, index, animation) {
        return Material(
          color: Colors.transparent,
          elevation: 8,
          shadowColor: Colors.black.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(14),
          child: child,
        );
      },
      itemCount: queue.length,
      onReorder: onReorder,
      itemBuilder: (context, index) {
        final song = queue[index];
        final isCurrent = index == currentIndex;

        return Dismissible(
          key: ValueKey('dismiss_${song.videoId}_$index'),
          direction: DismissDirection.endToStart,
          onDismissed: (direction) => onRemove(index),
          background: Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(horizontal: 20),
            alignment: Alignment.centerRight,
            decoration: BoxDecoration(
              color: AppColors.error.withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(14),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Xóa',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(width: 6),
                Icon(Icons.delete_outline_rounded, color: Colors.white, size: 20),
              ],
            ),
          ),
          child: Container(
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: isCurrent ? AppColors.surfaceLight : AppColors.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isCurrent
                    ? AppColors.border
                    : AppColors.border.withValues(alpha: 0.85),
                width: 1,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13),
              child: Stack(
                children: [
                  Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: onTapSong != null ? () => onTapSong!(index) : null,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 10, 12, 10),
                        child: Row(
                          children: [
                            // Drag handle
                            ReorderableDragStartListener(
                              index: index,
                              child: const Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 8,
                                ),
                                child: Icon(
                                  Icons.drag_indicator_rounded,
                                  color: AppColors.textMuted,
                                  size: 20,
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),

                            // Index or active equalizer icon
                            SizedBox(
                              width: 22,
                              child: Center(
                                child: isCurrent
                                    ? const Icon(
                                        Icons.graphic_eq_rounded,
                                        color: AppColors.primary,
                                        size: 18,
                                      )
                                    : Text(
                                        '${index + 1}',
                                        style: const TextStyle(
                                          color: AppColors.textMuted,
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 8),

                            // Thumbnail
                            SongThumbnail(
                              imageUrl: song.thumbnailUrl,
                              width: 64,
                              height: 36,
                              borderRadius: 7,
                              iconSize: 16,
                            ),
                            const SizedBox(width: 12),

                            // Metadata
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    song.title,
                                    style: TextStyle(
                                      color: isCurrent
                                          ? AppColors.textPrimary
                                          : AppColors.textPrimary
                                              .withValues(alpha: 0.9),
                                      fontSize: 13.5,
                                      fontWeight: isCurrent
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                      letterSpacing: -0.1,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    song.channelName,
                                    style: const TextStyle(
                                      color: AppColors.textMuted,
                                      fontSize: 11.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),

                            // Duration & active badge
                            if (isCurrent)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: AppColors.accent.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                    color:
                                        AppColors.accent.withValues(alpha: 0.4),
                                    width: 1,
                                  ),
                                ),
                                child: const Text(
                                  'ĐANG PHÁT',
                                  style: TextStyle(
                                    color: AppColors.accent,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    letterSpacing: 0.4,
                                  ),
                                ),
                              )
                            else
                              Text(
                                song.duration,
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
                    ),
                  ),

                  // 3px coral left accent bar on current playing song
                  if (isCurrent)
                    const Positioned(
                      left: 0,
                      top: 0,
                      bottom: 0,
                      width: 3,
                      child: ColoredBox(color: AppColors.primary),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
