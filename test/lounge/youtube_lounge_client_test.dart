import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/youtube_lounge_client.dart';

String _bindFrame(Object payload) {
  final str = jsonEncode(payload);
  return '${str.length}\n$str';
}

void main() {
  group('YouTubeLoungeClient', () {
    test('pairWithCode parses screen metadata', () async {
      final mock = MockClient((req) async {
        expect(req.url.path, contains('/pairing/get_screen'));
        expect(req.bodyFields['pairing_code'], equals('123456789012'));
        return http.Response(
          jsonEncode({
            'screen': {
              'screenId': 'scr_001',
              'loungeToken': 'tok_old',
              'name': 'SmartTube Living Room',
            }
          }),
          200,
        );
      });

      final client = YouTubeLoungeClient(httpClient: mock, clientId: 'cid-1');
      final tv = await client.pairWithCode('123-456-789-012');
      expect(tv.screenId, equals('scr_001'));
      expect(tv.loungeToken, equals('tok_old'));
      expect(tv.name, equals('SmartTube Living Room'));
      await client.dispose();
    });

    test('connect and sendCommand auto-refresh expired token on 401/Unknown SID', () async {
      var refreshCalls = 0;
      var commandAttempts = 0;
      Map<String, String>? lastCommandBody;

      final mock = MockClient((req) async {
        if (req.url.path.contains('/pairing/get_lounge_token_batch')) {
          refreshCalls++;
          expect(req.bodyFields['screen_ids'], equals('scr_001'));
          return http.Response(
            jsonEncode({
              'screens': [
                {'screenId': 'scr_001', 'loungeToken': 'tok_fresh'}
              ]
            }),
            200,
          );
        }

        if (req.url.path.contains('/pairing/get_screen_availability')) {
          return http.Response(
            jsonEncode({
              'screens': [
                {'status': 'online'}
              ]
            }),
            200,
          );
        }

        if (req.url.path.contains('/bc/bind') && req.method == 'POST') {
          final isCommand =
              req.body.isNotEmpty && req.bodyFields.containsKey('req0__sc');
          if (!isCommand) {
            // Initial bind request
            final token = req.url.queryParameters['loungeIdToken'];
            if (token == 'tok_expired') {
              return http.Response('Unauthorized', 401);
            }
            return http.Response(
              _bindFrame([
                [0, ['c', 'SID_NEW']],
                [1, ['S', 'GSESS_NEW']],
                [
                  2,
                  [
                    'loungeStatus',
                    {
                      'devices': jsonEncode([
                        {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube TV'}
                      ])
                    }
                  ]
                ],
              ]),
              200,
            );
          }

          final sc = req.bodyFields['req0__sc'];
          if (sc == 'getNowPlaying') {
            return http.Response('ok', 200);
          }

          commandAttempts++;
          if (commandAttempts == 1) {
            // Simulate stale SID on first command attempt.
            return http.Response('Unknown SID', 400);
          }
          lastCommandBody = req.bodyFields;
          return http.Response('ok', 200);
        }

        return http.Response('not found', 404);
      });

      PairedTv? savedUpdatedTv;
      final client = YouTubeLoungeClient(httpClient: mock, clientId: 'cid-2');

      final online = await client.isScreenOnline('tok_fresh');
      expect(online, isTrue);

      final connected = await client.connect(
        PairedTv(
          screenId: 'scr_001',
          loungeToken: 'tok_expired',
          name: 'SmartTube TV',
          lastConnectedAt: DateTime.now(),
        ),
        onTokenRefreshed: (updated) => savedUpdatedTv = updated,
        startPolling: false,
      );

      expect(connected, isTrue);
      expect(refreshCalls, equals(1));
      expect(savedUpdatedTv?.loungeToken, equals('tok_fresh'));

      final sent = await client.addVideo('dQw4w9WgXcQ');
      expect(sent, isTrue);
      expect(refreshCalls, equals(2));
      expect(commandAttempts, equals(2));
      expect(lastCommandBody?['req0__sc'], equals('addVideo'));
      expect(lastCommandBody?['req0_videoId'], equals('dQw4w9WgXcQ'));
      expect(lastCommandBody?['count'], equals('1'));

      await client.dispose();
    });
  });
}
