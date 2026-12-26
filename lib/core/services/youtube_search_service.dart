import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';
import '../models/song.dart';

class _CacheEntry<T> {
  final T value;
  final DateTime cachedAt;

  const _CacheEntry(this.value, this.cachedAt);
}

class YouTubeSearchService {
  static const Duration _suggestionTimeout = Duration(milliseconds: 2500);
  static const Duration _requestTimeout = Duration(seconds: 10);
  static const Duration _cacheTtl = Duration(minutes: 5);
  static const int _maxCacheEntries = 24;
  static const int _maxSearchResults = 20;
  static const int _maxSuggestions = 8;
  static const String _innerTubeSearchUrl =
      'https://www.youtube.com/youtubei/v1/search?prettyPrint=false';
  static const String _innerTubeClientVersion = '2.20250101.00.00';
  static const String _innerTubeVideoFilterParams = 'EgIQAQ==';

  final Map<String, _CacheEntry<List<Song>>> _searchCache = {};
  final Map<String, _CacheEntry<List<String>>> _suggestCache = {};

  YoutubeExplode? _yt;
  http.Client? _httpClient;
  final bool _ownsHttpClient;
  final bool _enableExplodeFallback;

  YouTubeSearchService({
    http.Client? httpClient,
    bool enableExplodeFallback = true,
  })  : _httpClient = httpClient,
        _ownsHttpClient = httpClient == null,
        _enableExplodeFallback = enableExplodeFallback;

  YoutubeExplode get _client {
    _yt ??= YoutubeExplode();
    return _yt!;
  }

  http.Client get _http {
    _httpClient ??= http.Client();
    return _httpClient!;
  }

  T? _readCache<T>(Map<String, _CacheEntry<T>> cache, String key) {
    final entry = cache[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) > _cacheTtl) {
      cache.remove(key);
      return null;
    }
    return entry.value;
  }

  void _writeCache<T>(Map<String, _CacheEntry<T>> cache, String key, T value) {
    cache.remove(key);
    if (cache.length >= _maxCacheEntries) {
      cache.remove(cache.keys.first);
    }
    cache[key] = _CacheEntry(value, DateTime.now());
  }

  /// Tìm kiếm bài hát.
  /// [karaokeMode] = true → tự động append " karaoke" vào keyword.
  /// Ưu tiên YouTube InnerTube JSON API để tránh lỗi parse "Streamed ..." và
  /// hạn chế chặn HTML; fallback sang `searchContent` (không gọi `toDateTime()`).
  /// Trả về danh sách tối đa 20 kết quả.
  Future<List<Song>> search(String keyword, {bool karaokeMode = true}) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) return [];

    final cacheKey = '$karaokeMode:${trimmed.toLowerCase()}';
    final cached = _readCache(_searchCache, cacheKey);
    if (cached != null) return cached;

    final query = karaokeMode ? '$trimmed karaoke' : trimmed;

    var songs = await _searchInnerTube(query);
    if (songs.isEmpty && _enableExplodeFallback) {
      songs = await _searchExplodeContent(query);
    }

    if (songs.isNotEmpty) {
      _writeCache(_searchCache, cacheKey, songs);
    }
    return songs;
  }

  Future<List<Song>> _searchInnerTube(String query) async {
    try {
      final response = await _http
          .post(
            Uri.parse(_innerTubeSearchUrl),
            headers: const {
              'Content-Type': 'application/json',
              'Accept-Language': 'vi-VN,vi;q=0.9',
            },
            body: jsonEncode({
              'context': {
                'client': {
                  'clientName': 'WEB',
                  'clientVersion': _innerTubeClientVersion,
                  'hl': 'vi',
                  'gl': 'VN',
                },
              },
              'query': query,
              'params': _innerTubeVideoFilterParams,
            }),
          )
          .timeout(_requestTimeout);

      if (response.statusCode != 200) return const [];

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) return const [];
      return _parseInnerTubeSearchVideos(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return const [];
    }
  }

  List<Song> _parseInnerTubeSearchVideos(Map<String, dynamic> root) {
    final seenIds = <String>{};
    final songs = <Song>[];

    void walk(dynamic node) {
      if (songs.length >= _maxSearchResults) return;
      if (node is Map) {
        final renderer = node['videoRenderer'];
        if (renderer is Map) {
          final videoId = renderer['videoId'];
          final rawDuration = _readInnerTubeText(renderer['lengthText']).trim();
          final title = _readInnerTubeText(renderer['title']).trim();
          if (videoId is String &&
              videoId.isNotEmpty &&
              rawDuration.isNotEmpty &&
              title.isNotEmpty &&
              seenIds.add(videoId)) {
            final owner = _readInnerTubeText(renderer['ownerText']).trim();
            final longByline =
                _readInnerTubeText(renderer['longBylineText']).trim();
            final shortByline =
                _readInnerTubeText(renderer['shortBylineText']).trim();
            final channelName = owner.isNotEmpty
                ? owner
                : (longByline.isNotEmpty ? longByline : shortByline);
            songs.add(
              Song(
                videoId: videoId,
                title: title,
                thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/mqdefault.jpg',
                duration: _normalizeDurationText(rawDuration),
                channelName: channelName,
              ),
            );
          }
          return;
        }
        for (final value in node.values) {
          walk(value);
          if (songs.length >= _maxSearchResults) return;
        }
      } else if (node is List) {
        for (final item in node) {
          walk(item);
          if (songs.length >= _maxSearchResults) return;
        }
      }
    }

    walk(root['contents']);
    return songs;
  }

  Future<List<Song>> _searchExplodeContent(String query) async {
    try {
      final results = await _client.search
          .searchContent(query, filter: TypeFilters.video)
          .timeout(_requestTimeout);
      final seenIds = <String>{};
      final songs = <Song>[];
      for (final item in results) {
        if (item is! SearchVideo) continue;
        final durationText = item.duration.trim();
        if (item.isLive || durationText.isEmpty) continue;
        final videoId = item.id.value;
        if (videoId.isEmpty || !seenIds.add(videoId)) continue;
        songs.add(
          Song(
            videoId: videoId,
            title: item.title,
            thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/mqdefault.jpg',
            duration: _normalizeDurationText(durationText),
            channelName: item.author,
          ),
        );
        if (songs.length >= _maxSearchResults) break;
      }
      return songs;
    } catch (_) {
      return const [];
    }
  }

  String _readInnerTubeText(dynamic obj) {
    if (obj is Map) {
      final simple = obj['simpleText'];
      if (simple is String) return simple;
      final runs = obj['runs'];
      if (runs is List) {
        final buffer = StringBuffer();
        for (final run in runs) {
          if (run is Map && run['text'] != null) {
            buffer.write(run['text']);
          }
        }
        return buffer.toString();
      }
    }
    return '';
  }

  String _normalizeDurationText(String raw) {
    final parts = raw.trim().split(':').map((p) => p.trim()).toList();
    if (parts.length == 2) {
      final mins = int.tryParse(parts[0]);
      final secs = int.tryParse(parts[1]);
      if (mins != null && secs != null) {
        return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
      }
    } else if (parts.length == 3) {
      final hours = int.tryParse(parts[0]);
      final mins = int.tryParse(parts[1]);
      final secs = int.tryParse(parts[2]);
      if (hours != null && mins != null && secs != null) {
        return '$hours:${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
      }
    }
    return raw.trim();
  }

  /// Lấy thông tin một video theo [videoId].
  /// Trả về `null` nếu [videoId] rỗng hoặc có lỗi.
  Future<Song?> getVideoById(String videoId) async {
    final trimmed = videoId.trim();
    if (trimmed.isEmpty) return null;

    try {
      final video = await _client.videos.get(trimmed).timeout(_requestTimeout);
      return Song(
        videoId: video.id.value,
        title: video.title,
        thumbnailUrl: video.thumbnails.mediumResUrl,
        duration: formatDuration(video.duration ?? Duration.zero),
        channelName: video.author,
      );
    } catch (_) {
      return null;
    }
  }

  /// Lấy danh sách bài hát theo thứ tự trong playlist [listId].
  /// Trả về danh sách rỗng nếu [listId] rỗng, [limit] <= 0, hoặc có lỗi.
  Future<List<Song>> getPlaylistSongs(String listId, {int limit = 50}) async {
    final trimmed = listId.trim();
    if (trimmed.isEmpty || limit <= 0) return [];

    try {
      final videos = await _client.playlists
          .getVideos(trimmed)
          .take(limit)
          .toList()
          .timeout(_requestTimeout);

      return videos
          .map((video) => Song(
                videoId: video.id.value,
                title: video.title,
                thumbnailUrl: video.thumbnails.mediumResUrl,
                duration: formatDuration(video.duration ?? Duration.zero),
                channelName: video.author,
              ))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Gợi ý từ khóa tìm kiếm YouTube từ Google Suggest API.
  /// Trả về tối đa 8 gợi ý đã loại trùng (không phân biệt hoa/thường).
  Future<List<String>> getSuggestions(
    String query, {
    bool karaokeMode = true,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final cacheKey = '$karaokeMode:${trimmed.toLowerCase()}';
    final cached = _readCache(_suggestCache, cacheKey);
    if (cached != null) return cached;

    try {
      final uri = Uri.parse(
        'https://suggestqueries.google.com/complete/search'
        '?client=firefox&ds=yt&hl=vi&gl=VN&q=${Uri.encodeQueryComponent(trimmed)}',
      );
      final response = await _http.get(uri).timeout(_suggestionTimeout);
      if (response.statusCode != 200) return const [];

      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! List || decoded.length < 2 || decoded[1] is! List) {
        return const [];
      }

      final seen = <String>{};
      final suggestions = <String>[];
      for (final item in decoded[1] as List) {
        if (item is! String) continue;
        final cleaned = item.trim();
        if (cleaned.isEmpty) continue;
        final key = cleaned.toLowerCase();
        if (seen.add(key)) {
          suggestions.add(cleaned);
          if (suggestions.length >= _maxSuggestions) break;
        }
      }
      if (suggestions.isNotEmpty) {
        _writeCache(_suggestCache, cacheKey, suggestions);
      }
      return suggestions;
    } catch (_) {
      return const [];
    }
  }

  /// Format Duration thành "mm:ss" hoặc "h:mm:ss"
  String formatDuration(Duration d) {
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (d.inHours > 0) {
      final hours = d.inHours;
      return '$hours:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  void dispose() {
    _yt?.close();
    _yt = null;
    if (_ownsHttpClient) {
      _httpClient?.close();
      _httpClient = null;
    }
  }
}
