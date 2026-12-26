import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';
import '../../core/constants/app_colors.dart';

Widget buildSongThumbnail({
  required String imageUrl,
  required double width,
  required double height,
  double borderRadius = 8.0,
  double iconSize = 24.0,
}) {
  Widget fallback() => Container(
        color: AppColors.surfaceLight,
        width: width,
        height: height,
        alignment: Alignment.center,
        child: Icon(
          Icons.music_video,
          color: AppColors.textMuted,
          size: iconSize,
        ),
      );

  if (imageUrl.isEmpty) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: fallback(),
    );
  }

  return ClipRRect(
    borderRadius: BorderRadius.circular(borderRadius),
    child: Image.network(
      imageUrl,
      width: width,
      height: height,
      fit: BoxFit.cover,
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) {
          return child;
        }
        return Shimmer.fromColors(
          baseColor: AppColors.surfaceLight,
          highlightColor: AppColors.surface,
          child: Container(
            color: Colors.white,
            width: width,
            height: height,
          ),
        );
      },
      errorBuilder: (context, error, stackTrace) => fallback(),
    ),
  );
}
