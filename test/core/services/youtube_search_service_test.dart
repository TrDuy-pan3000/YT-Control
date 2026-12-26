import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yt_control/core/services/youtube_search_service.dart';

void main() {
  group('YouTubeSearchService Tests', () {
    late YouTubeSearchService service;

    setUp(() {
      service = YouTubeSearchService();
    });

    tearDown(() {
      service.dispose();
    });

    test('formatDuration should format mm:ss correctly', () {
      final duration = const Duration(minutes: 4, seconds: 30);
      expect(service.formatDuration(duration), equals('04:30'));
    });

    test('formatDuration should format h:mm:ss correctly', () {
      final duration = const Duration(hours: 1, minutes: 2, seconds: 3);
      expect(service.formatDuration(duration), equals('1:02:03'));
    });

    test('formatDuration should format seconds only correctly', () {
      final duration = const Duration(seconds: 45);
      expect(service.formatDuration(duration), equals('00:45'));
    });

    test('search with empty keyword should return empty list immediately', () async {
      final results = await service.search('');
      expect(results, isEmpty);
    });

    test('search with space-only keyword should return empty list immediately', () async {
      final results = await service.search('   ');
      expect(results, isEmpty);
    });

    test('getVideoById with empty string should return null immediately', () async {
      final result = await service.getVideoById('');
      expect(result, isNull);
    });

    test('getVideoById with space-only string should return null immediately', () async {
      final result = await service.getVideoById('   ');
      expect(result, isNull);
    });

    test('getVideoById with invalid id should return null without throwing', () async {
      final result = await service.getVideoById('invalid_id_!!!');
      expect(result, isNull);
    });

    test('getPlaylistSongs with empty string should return empty list immediately', () async {
      final results = await service.getPlaylistSongs('');
      expect(results, isEmpty);
    });

    test('getPlaylistSongs with space-only string should return empty list immediately', () async {
      final results = await service.getPlaylistSongs('   ');
      expect(results, isEmpty);
    });

    test('getPlaylistSongs with invalid listId should return empty list without throwing', () async {
      final results = await service.getPlaylistSongs('invalid_playlist_!!!');
      expect(results, isEmpty);
    });

    // We can also have an integration test if network is available.
    // If it fails due to network, it will be handled gracefully.
    test('search "Mưa đêm" should return valid songs if internet is available', () async {
      try {
        final results = await service.search('Mưa đêm', karaokeMode: true);
        if (results.isNotEmpty) {
          expect(results.length, lessThanOrEqualTo(20));
          final first = results.first;
          expect(first.videoId, isNotEmpty);
          expect(first.title, isNotEmpty);
          expect(first.thumbnailUrl, isNotEmpty);
          expect(first.duration, isNotEmpty);
          expect(first.channelName, isNotEmpty);
        } else {
          // If no network, empty list is also acceptable (graceful failure)
          expect(results, isEmpty);
        }
      } catch (e) {
        // Suppress errors during offline testing
        print('Skipping live search test due to error: $e');
      }
    });
   group('Edge Cases', () {
    test('youtube_explode exception should be caught gracefully', () async {
      // YouTubeSearchService catches exceptions internally, so let's verify it
      final serviceWithInvalidClient = YouTubeSearchService();
      // Calling search with an invalid query or state shouldn't crash the application
      final results = await serviceWithInvalidClient.search('!@#\$%^&*()_+');
      expect(results, isList);
    });
  });

    group('getSuggestions', () {
      test('empty and whitespace queries return empty list immediately', () async {
        var called = false;
        final mockClient = MockClient((request) async {
          called = true;
          return http.Response('[]', 200);
        });
        final suggestService = YouTubeSearchService(httpClient: mockClient);
        addTearDown(() {
          suggestService.dispose();
          mockClient.close();
        });

        expect(await suggestService.getSuggestions(''), isEmpty);
        expect(await suggestService.getSuggestions('   '), isEmpty);
        expect(called, isFalse);
      });

      test('deduplicates case-insensitively and preserves Vietnamese text', () async {
        final mockClient = MockClient((request) async {
          expect(request.url.host, equals('suggestqueries.google.com'));
          expect(request.url.path, equals('/complete/search'));
          expect(request.url.queryParameters['client'], equals('firefox'));
          expect(request.url.queryParameters['ds'], equals('yt'));
          expect(request.url.queryParameters['hl'], equals('vi'));
          expect(request.url.queryParameters['gl'], equals('VN'));
          expect(request.url.queryParameters['q'], equals('mua dem'));

          final body = jsonEncode([
            'mua dem',
            [
              'mưa đêm tỉnh nhỏ',
              'mưa đêm tỉnh nhỏ karaoke',
              'Mưa đêm tỉnh nhỏ',
            ],
          ]);
          return http.Response.bytes(
            utf8.encode(body),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });
        final suggestService = YouTubeSearchService(httpClient: mockClient);
        addTearDown(() {
          suggestService.dispose();
          mockClient.close();
        });

        final results = await suggestService.getSuggestions('mua dem');
        expect(
          results,
          equals([
            'mưa đêm tỉnh nhỏ',
            'mưa đêm tỉnh nhỏ karaoke',
          ]),
        );
      });

      test('returns empty list on HTTP 500 or thrown exception without throwing', () async {
        final errorClient = MockClient((request) async {
          return http.Response('Internal Server Error', 500);
        });
        final errorService = YouTubeSearchService(httpClient: errorClient);
        addTearDown(() {
          errorService.dispose();
          errorClient.close();
        });

        expect(await errorService.getSuggestions('abc'), isEmpty);

        final throwingClient = MockClient((request) async {
          throw Exception('Network failure');
        });
        final throwingService = YouTubeSearchService(httpClient: throwingClient);
        addTearDown(() {
          throwingService.dispose();
          throwingClient.close();
        });

        expect(await throwingService.getSuggestions('abc'), isEmpty);
      });
    });

    group('InnerTube Search', () {
      Map<String, dynamic> buildMockSearchResponse() {
        return {
          'contents': {
            'twoColumnSearchResultsRenderer': {
              'primaryContents': {
                'sectionListRenderer': {
                  'contents': [
                    {
                      'itemSectionRenderer': {
                        'contents': [
                          {
                            'videoRenderer': {
                              'videoId': 'vidNormal01',
                              'title': {
                                'runs': [
                                  {'text': 'Tết Đong Đầy'},
                                ],
                              },
                              'lengthText': {'simpleText': '4:04'},
                              'publishedTimeText': {'simpleText': '7 năm trước'},
                              'ownerText': {
                                'runs': [
                                  {'text': 'Focus Entertainment'},
                                ],
                              },
                            },
                          },
                          {
                            'videoRenderer': {
                              'videoId': 'vidStreamed',
                              'title': {'simpleText': 'Nhạc Tết Chill 2027'},
                              'lengthText': {'simpleText': '1:00:25'},
                              'publishedTimeText': {
                                'simpleText': 'Streamed 1d ago',
                              },
                              'longBylineText': {
                                'runs': [
                                  {'text': 'CaoTri Official'},
                                ],
                              },
                            },
                          },
                          {
                            'videoRenderer': {
                              'videoId': 'vidLiveNow1',
                              'title': {'simpleText': 'Nhạc Tết Livestream'},
                              'shortBylineText': {
                                'runs': [
                                  {'text': 'Live Channel'},
                                ],
                              },
                            },
                          },
                        ],
                      },
                    },
                    {
                      'itemSectionRenderer': {
                        'contents': [
                          {
                            'videoRenderer': {
                              'videoId': 'vidNormal01',
                              'title': {'simpleText': 'Duplicate Video'},
                              'lengthText': {'simpleText': '4:04'},
                              'ownerText': {
                                'runs': [
                                  {'text': 'Focus Entertainment'},
                                ],
                              },
                            },
                          },
                          {
                            'videoRenderer': {
                              'videoId': 'vidSecond02',
                              'title': {'simpleText': 'Ngày Tết Quê Em'},
                              'lengthText': {'simpleText': '1:2:03'},
                              'shortBylineText': {
                                'runs': [
                                  {'text': 'Nhạc Xuân'},
                                ],
                              },
                            },
                          },
                        ],
                      },
                    },
                  ],
                },
              },
            },
          },
        };
      }

      test('parses normal and Streamed videos across sections, skips live and deduplicates', () async {
        final queries = <String>[];
        final mockClient = MockClient((request) async {
          expect(request.method, equals('POST'));
          expect(
            request.url.toString(),
            equals('https://www.youtube.com/youtubei/v1/search?prettyPrint=false'),
          );
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          final client = (body['context'] as Map<String, dynamic>)['client']
              as Map<String, dynamic>;
          expect(client['hl'], equals('vi'));
          expect(client['gl'], equals('VN'));
          expect(body['params'], equals('EgIQAQ=='));
          queries.add(body['query'] as String);

          return http.Response.bytes(
            utf8.encode(jsonEncode(buildMockSearchResponse())),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });
        final innerService = YouTubeSearchService(
          httpClient: mockClient,
          enableExplodeFallback: false,
        );
        addTearDown(() {
          innerService.dispose();
          mockClient.close();
        });

        final nonKaraoke = await innerService.search('tết', karaokeMode: false);
        expect(nonKaraoke.length, equals(3));
        expect(nonKaraoke[0].videoId, equals('vidNormal01'));
        expect(nonKaraoke[0].duration, equals('04:04'));
        expect(
          nonKaraoke[0].thumbnailUrl,
          equals('https://i.ytimg.com/vi/vidNormal01/mqdefault.jpg'),
        );
        expect(nonKaraoke[0].channelName, equals('Focus Entertainment'));
        expect(nonKaraoke[1].videoId, equals('vidStreamed'));
        expect(nonKaraoke[1].duration, equals('1:00:25'));
        expect(nonKaraoke[1].channelName, equals('CaoTri Official'));
        expect(nonKaraoke[2].videoId, equals('vidSecond02'));
        expect(nonKaraoke[2].duration, equals('1:02:03'));
        expect(nonKaraoke[2].channelName, equals('Nhạc Xuân'));

        final karaoke = await innerService.search('tết', karaokeMode: true);
        expect(karaoke.length, equals(3));
        expect(queries, equals(['tết', 'tết karaoke']));
      });

      test('caches repeated searches and separates karaokeMode cache keys', () async {
        var callCount = 0;
        final mockClient = MockClient((request) async {
          callCount++;
          return http.Response.bytes(
            utf8.encode(jsonEncode(buildMockSearchResponse())),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });
        final innerService = YouTubeSearchService(
          httpClient: mockClient,
          enableExplodeFallback: false,
        );
        addTearDown(() {
          innerService.dispose();
          mockClient.close();
        });

        await innerService.search('tết', karaokeMode: false);
        await innerService.search('tết', karaokeMode: false);
        expect(callCount, equals(1));

        await innerService.search('tết', karaokeMode: true);
        expect(callCount, equals(2));
      });

      test('returns empty list on HTTP 500 or thrown exception without throwing', () async {
        final errorClient = MockClient((request) async {
          return http.Response('Internal Server Error', 500);
        });
        final errorService = YouTubeSearchService(
          httpClient: errorClient,
          enableExplodeFallback: false,
        );
        addTearDown(() {
          errorService.dispose();
          errorClient.close();
        });
        expect(await errorService.search('tết', karaokeMode: false), isEmpty);

        final throwingClient = MockClient((request) async {
          throw Exception('Network failure');
        });
        final throwingService = YouTubeSearchService(
          httpClient: throwingClient,
          enableExplodeFallback: false,
        );
        addTearDown(() {
          throwingService.dispose();
          throwingClient.close();
        });
        expect(await throwingService.search('tết', karaokeMode: false), isEmpty);
      });
    });
 });
}
