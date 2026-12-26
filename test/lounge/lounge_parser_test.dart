import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/lounge_parser.dart';

String _frame(Object payload) {
  final jsonStr = jsonEncode(payload);
  return '${jsonStr.length}\n$jsonStr';
}

void main() {
  group('sanitizeTvCode', () {
    test('normalizes formatted 12-digit code', () {
      expect(sanitizeTvCode('123-456 789 012'), equals('123456789012'));
      expect(sanitizeTvCode('123456789012'), equals('123456789012'));
    });

    test('rejects codes that are not 12 digits', () {
      expect(sanitizeTvCode(''), isNull);
      expect(sanitizeTvCode('12345'), isNull);
      expect(sanitizeTvCode('1234567890123'), isNull);
      expect(sanitizeTvCode('abc-def-ghi-jkl'), isNull);
    });
  });

  group('LoungeChunkParser', () {
    test('parses frames split across arbitrary chunk boundaries', () {
      final parser = LoungeChunkParser();
      final raw = _frame([
            [0, ['c', 'SID_ABC123']],
            [1, ['S', 'GSESS_XYZ']],
          ]) +
          _frame([
            [
              2,
              [
                'loungeStatus',
                {
                  'devices': jsonEncode([
                    {'type': 'REMOTE_CONTROL', 'name': 'YT-Control'},
                    {'type': 'LOUNGE_SCREEN', 'name': 'SmartTube TV'},
                  ])
                }
              ]
            ],
            [
              3,
              [
                'nowPlaying',
                {
                  'videoId': 'vid123',
                  'listId': 'PL_TEST',
                  'currentIndex': '0',
                  'state': '1',
                  'currentTime': '42.5',
                  'duration': '240',
                }
              ]
            ],
          ]);

      final collected = <LoungeEvent>[];
      // Feed 5 characters at a time to simulate mid-line & mid-JSON splits.
      for (var i = 0; i < raw.length; i += 5) {
        final end = (i + 5 < raw.length) ? i + 5 : raw.length;
        collected.addAll(parser.addChunk(raw.substring(i, end)));
      }

      expect(parser.lastEventId, equals(3));
      expect(collected.length, equals(4));
      expect(collected[0], isA<SidAssignedEvent>());
      expect((collected[0] as SidAssignedEvent).sid, equals('SID_ABC123'));
      expect(collected[1], isA<GSessionAssignedEvent>());
      expect((collected[1] as GSessionAssignedEvent).gsessionId, equals('GSESS_XYZ'));
      expect(collected[2], isA<LoungeStatusEvent>());
      expect((collected[2] as LoungeStatusEvent).screenOnline, isTrue);
      expect((collected[2] as LoungeStatusEvent).screenName, equals('SmartTube TV'));
      expect(collected[3], isA<NowPlayingEvent>());
      final np = collected[3] as NowPlayingEvent;
      expect(np.videoId, equals('vid123'));
      expect(np.listId, equals('PL_TEST'));
      expect(np.currentIndex, equals(0));
      expect(np.state, equals(LoungePlaybackState.playing));
      expect(np.currentTime, equals(42.5));
      expect(np.duration, equals(240.0));
    });

    test('parses state change, volume, playlistModified, and disconnect', () {
      final parser = LoungeChunkParser();
      final raw = _frame([
        [
          10,
          [
            'onStateChange',
            {'state': '2', 'currentTime': '12.3', 'duration': '100'}
          ]
        ],
        [
          11,
          [
            'onVolumeChanged',
            {'volume': '65', 'muted': 'false'}
          ]
        ],
        [
          12,
          [
            'playlistModified',
            {'videoId': 'vid999', 'listId': 'PL_MOD'}
          ]
        ],
        [
          13,
          ['loungeScreenDisconnected']
        ],
        [
          14,
          ['unknownFutureEvent', {'foo': 'bar'}]
        ],
      ]);

      final events = parser.addChunk(raw);
      expect(events.length, equals(4));
      expect((events[0] as StateChangeEvent).state, equals(LoungePlaybackState.paused));
      expect((events[1] as VolumeChangedEvent).volume, equals(65));
      expect((events[1] as VolumeChangedEvent).muted, isFalse);
      expect((events[2] as PlaylistModifiedEvent).listId, equals('PL_MOD'));
      expect(events[3], isA<ScreenDisconnectedEvent>());
      expect(parser.lastEventId, equals(14));
    });
  });

  group('PlaybackSnapshot clock-skew immunity', () {
    test('fromJson uses snapshotAgeMs relative to local clock', () {
      final before = DateTime.now();
      final snap = PlaybackSnapshot.fromJson({
        'videoId': 'v1',
        'state': 'playing',
        'positionSeconds': 50.0,
        'durationSeconds': 200.0,
        // Deliberately bogus remote timestamp far in the past (clock skew).
        'updatedAt': '2020-01-01T00:00:00.000Z',
        'snapshotAgeMs': 500,
      });
      final interp = snap.interpolatedPosition(before.add(const Duration(milliseconds: 500)));
      expect(interp, inInclusiveRange(50.3, 52.0));
    });
  });
}
