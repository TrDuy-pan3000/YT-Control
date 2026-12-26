import 'package:flutter/material.dart';
import 'song_thumbnail_web.dart' if (dart.library.io) 'song_thumbnail_io.dart'
    as impl;

class SongThumbnail extends StatelessWidget {
  final String imageUrl;
  final double width;
  final double height;
  final double borderRadius;
  final double iconSize;

  const SongThumbnail({
    super.key,
    required this.imageUrl,
    required this.width,
    required this.height,
    this.borderRadius = 8.0,
    this.iconSize = 24.0,
  });

  @override
  Widget build(BuildContext context) {
    return impl.buildSongThumbnail(
      imageUrl: imageUrl,
      width: width,
      height: height,
      borderRadius: borderRadius,
      iconSize: iconSize,
    );
  }
}
