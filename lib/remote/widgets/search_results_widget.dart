import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';
import '../../core/models/song.dart';
import 'song_thumbnail.dart';

enum SearchResultsState { idle, loading, success, empty, error }

class SearchResultsWidget extends StatelessWidget {
  static const List<String> _karaokeGenres = [
    'Bolero',
    'Nhạc trẻ',
    'Trữ tình',
    'Song ca',
    'Tone nam',
    'Tone nữ',
  ];

  final List<Song> results;
  final SearchResultsState state;
  final Function(Song song) onAddToQueue;
  final Function(Song song)? onPlayNext;
  final Function(Song song)? onPlayNow;
  final List<String> recentSearches;
  final ValueChanged<String>? onTapSuggestion;

  const SearchResultsWidget({
    super.key,
    required this.results,
    required this.state,
    required this.onAddToQueue,
    this.onPlayNext,
    this.onPlayNow,
    this.recentSearches = const [],
    this.onTapSuggestion,
  });

  @override
  Widget build(BuildContext context) {
    switch (state) {
      case SearchResultsState.idle:
        return _buildIdleView();
      case SearchResultsState.loading:
        return _buildShimmerLoading();
      case SearchResultsState.empty:
        return _buildStatusView(
          icon: Icons.search_off_rounded,
          message: AppStrings.noResults,
        );
      case SearchResultsState.error:
        return _buildStatusView(
          icon: Icons.error_outline_rounded,
          message: AppStrings.retrySearch,
          color: AppColors.error,
        );
      case SearchResultsState.success:
        return ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
          itemCount: results.length,
          separatorBuilder: (context, index) => const SizedBox(height: 10),
          itemBuilder: (context, index) {
            return _buildSongItem(context, results[index]);
          },
        );
    }
  }

  Widget _buildIdleView() {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Gợi ý thể loại',
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _karaokeGenres.map((genre) {
              return _buildSuggestionChip(
                label: genre,
                icon: Icons.mic_none_rounded,
                iconColor: AppColors.primaryLight,
              );
            }).toList(),
          ),
          if (recentSearches.isNotEmpty) ...[
            const SizedBox(height: 26),
            const Text(
              'Tìm gần đây',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: recentSearches.map((query) {
                return _buildSuggestionChip(
                  label: query,
                  icon: Icons.history_rounded,
                  iconColor: AppColors.textMuted,
                );
              }).toList(),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSuggestionChip({
    required String label,
    required IconData icon,
    required Color iconColor,
  }) {
    return Material(
      color: AppColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTapSuggestion != null ? () => onTapSuggestion!(label) : null,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border, width: 1),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: iconColor),
              const SizedBox(width: 6),
              Text(
                label,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSongActionMenu(BuildContext anchorContext, Song song) async {
    final RenderBox? itemBox = anchorContext.findRenderObject() as RenderBox?;
    final RenderBox? overlayBox =
        Overlay.of(anchorContext).context.findRenderObject() as RenderBox?;
    if (itemBox == null || overlayBox == null) return;

    final Offset topLeft =
        itemBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final Offset bottomRight = itemBox.localToGlobal(
      itemBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );
    final RelativeRect position = RelativeRect.fromRect(
      Rect.fromPoints(
        Offset(topLeft.dx + 8, topLeft.dy + itemBox.size.height * 0.5),
        Offset(bottomRight.dx, bottomRight.dy),
      ),
      Offset.zero & overlayBox.size,
    );

    final selected = await showMenu<String>(
      context: anchorContext,
      position: position,
      color: AppColors.surfaceElevated,
      elevation: 10,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: AppColors.border, width: 1),
      ),
      items: [
        if (onPlayNow != null)
          const PopupMenuItem<String>(
            value: 'now',
            child: Row(
              children: [
                Icon(
                  Icons.play_arrow_rounded,
                  color: AppColors.primaryLight,
                  size: 20,
                ),
                SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Phát ngay',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (onPlayNext != null)
          const PopupMenuItem<String>(
            value: 'next',
            child: Row(
              children: [
                Icon(
                  Icons.playlist_play_rounded,
                  color: AppColors.accent,
                  size: 20,
                ),
                SizedBox(width: 10),
                Flexible(
                  child: Text(
                    'Phát kế tiếp',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        const PopupMenuItem<String>(
          value: 'add',
          child: Row(
            children: [
              Icon(
                Icons.add_to_queue_rounded,
                color: AppColors.textPrimary,
                size: 19,
              ),
              SizedBox(width: 10),
              Flexible(
                child: Text(
                  'Thêm vào hàng đợi',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    if (selected == 'now') {
      onPlayNow?.call(song);
    } else if (selected == 'next') {
      onPlayNext?.call(song);
    } else if (selected == 'add') {
      onAddToQueue(song);
    }
  }

  Widget _buildSongItem(BuildContext context, Song song) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border, width: 1),
      ),
      padding: const EdgeInsets.all(10),
      child: Row(
        children: [
          // Tap thumbnail or title/channel to open action pop-up menu
          Expanded(
            child: Builder(
              builder: (itemContext) => Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => _showSongActionMenu(itemContext, song),
                  child: Row(
                    children: [
                      // 16:9 Thumbnail with subtle duration pill
                      SizedBox(
                        width: 108,
                        height: 61,
                        child: Stack(
                          children: [
                            SongThumbnail(
                              imageUrl: song.thumbnailUrl,
                              width: 108,
                              height: 61,
                              borderRadius: 10,
                              iconSize: 22,
                            ),
                            if (song.duration.trim().isNotEmpty)
                              Positioned(
                                right: 4,
                                bottom: 4,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.78),
                                    borderRadius: BorderRadius.circular(5),
                                  ),
                                  child: Text(
                                    song.duration,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      height: 1.1,
                                      fontFeatures: [
                                        FontFeature.tabularFigures()
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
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
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: -0.15,
                                height: 1.25,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              song.channelName,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w400,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),

          // Primary 1-tap CTA
          Material(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              onTap: () => onAddToQueue(song),
              borderRadius: BorderRadius.circular(20),
              child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Text(
                  '+ Chọn',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.1,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShimmerLoading() {
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 24),
      itemCount: 6,
      separatorBuilder: (context, index) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        return Container(
          height: 83,
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border, width: 1),
          ),
          child: Shimmer.fromColors(
            baseColor: AppColors.surfaceElevated,
            highlightColor: AppColors.border,
            child: Row(
              children: [
                Container(
                  width: 108,
                  height: 61,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        height: 13,
                        width: double.infinity,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        height: 11,
                        width: 130,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(6),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  width: 62,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildStatusView({
    required IconData icon,
    required String message,
    Color color = AppColors.textSecondary,
  }) {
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
              child: Icon(
                icon,
                size: 30,
                color: color.withValues(alpha: 0.75),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              message,
              style: TextStyle(
                color: color,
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
}
