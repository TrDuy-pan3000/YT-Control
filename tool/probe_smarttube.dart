import 'dart:async';
import 'dart:io';

import 'package:yt_control/core/models/song.dart';
import 'package:yt_control/core/services/youtube_search_service.dart';
import 'package:yt_control/lounge/lounge_models.dart';
import 'package:yt_control/lounge/lounge_parser.dart';
import 'package:yt_control/lounge/youtube_lounge_client.dart';

enum ProbeStatus {
  pass('PASS'),
  fail('FAIL'),
  unsupported('UNSUPPORTED');

  final String label;
  const ProbeStatus(this.label);
}

class ProbeResult {
  final String name;
  final ProbeStatus status;
  final String detail;

  const ProbeResult(this.name, this.status, this.detail);
}

void _printUsage() {
  stderr.writeln('''
YT-Control SmartTube Lounge Probe CLI

Cách dùng / Usage:
  dart run tool/probe_smarttube.dart <12-digit-tv-code> [--v1=<id>] [--v2=<id>] [--v3=<id>]

Ví dụ / Example:
  dart run tool/probe_smarttube.dart 123-456-789-012
  dart run tool/probe_smarttube.dart 123456789012 --v1=abc --v2=def --v3=ghi

Ghi chú:
  - Mở SmartTube / YouTube TV -> Cài đặt -> Liên kết bằng mã TV để lấy mã 12 chữ số.
  - Nếu không truyền --v1/--v2/--v3, công cụ sẽ tự tìm 3 bài karaoke ngắn qua YouTubeSearchService.
''');
}

int _parseDurationSeconds(String formatted) {
  final parts = formatted.split(':').map((p) => int.tryParse(p) ?? 0).toList();
  if (parts.length == 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
  if (parts.length == 2) return parts[0] * 60 + parts[1];
  if (parts.length == 1) return parts[0];
  return 999999;
}

Future<T?> _waitForEvent<T>(
  Stream<T> stream,
  bool Function(T event) predicate, {
  Duration timeout = const Duration(seconds: 6),
}) async {
  final completer = Completer<T?>();
  late final StreamSubscription<T> sub;
  final timer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.complete(null);
    }
  });

  sub = stream.listen(
    (event) {
      if (!completer.isCompleted && predicate(event)) {
        completer.complete(event);
      }
    },
    onError: (_) {},
    onDone: () {
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    },
  );

  try {
    return await completer.future;
  } finally {
    timer.cancel();
    await sub.cancel();
  }
}

void _printSummaryTable(List<ProbeResult> results) {
  const nameHeader = 'Capability';
  const statusHeader = 'Status';
  const detailHeader = 'Details';

  var nameWidth = nameHeader.length;
  var statusWidth = statusHeader.length;
  var detailWidth = detailHeader.length;

  for (final r in results) {
    if (r.name.length > nameWidth) nameWidth = r.name.length;
    if (r.status.label.length > statusWidth) {
      statusWidth = r.status.label.length;
    }
    if (r.detail.length > detailWidth) detailWidth = r.detail.length;
  }
  if (detailWidth > 68) detailWidth = 68;

  String pad(String value, int width) {
    if (value.length > width) {
      return '${value.substring(0, width - 3)}...';
    }
    return value.padRight(width);
  }

  final sep =
      '+-${'-' * nameWidth}-+-${'-' * statusWidth}-+-${'-' * detailWidth}-+';

  stdout.writeln();
  stdout.writeln('=== SMARTTUBE PROBE SUMMARY ===');
  stdout.writeln(sep);
  stdout.writeln(
    '| ${pad(nameHeader, nameWidth)} | ${pad(statusHeader, statusWidth)} | ${pad(detailHeader, detailWidth)} |',
  );
  stdout.writeln(sep);
  for (final r in results) {
    stdout.writeln(
      '| ${pad(r.name, nameWidth)} | ${pad(r.status.label, statusWidth)} | ${pad(r.detail, detailWidth)} |',
    );
  }
  stdout.writeln(sep);
}

void _printRecommendations(List<ProbeResult> results) {
  ProbeStatus statusOf(String name) =>
      results
          .firstWhere(
            (r) => r.name == name,
            orElse: () => const ProbeResult('', ProbeStatus.unsupported, ''),
          )
          .status;

  final canAddVideo = statusOf('addVideo') == ProbeStatus.pass;
  final canInsertVideo = statusOf('insertVideo') == ProbeStatus.pass;
  final canRemoveVideo = statusOf('removeVideo') == ProbeStatus.pass;
  final canSetVolume = statusOf('setVolume') == ProbeStatus.pass;
  final canHydrateListId =
      statusOf('client2 listId hydration') == ProbeStatus.pass;

  final needsLanSync =
      !canHydrateListId || !canAddVideo || !canInsertVideo || !canRemoveVideo;

  stdout.writeln();
  stdout.writeln('=== RECOMMENDATIONS ===');
  stdout.writeln('TvCapabilities(');
  stdout.writeln('  canAddVideo: $canAddVideo,');
  stdout.writeln('  canInsertVideo: $canInsertVideo,');
  stdout.writeln('  canRemoveVideo: $canRemoveVideo,');
  stdout.writeln('  canSetVolume: $canSetVolume,');
  stdout.writeln('  canHydrateListId: $canHydrateListId,');
  stdout.writeln(')');
  if (needsLanSync) {
    stdout.writeln(
      'LanRoomSync: RECOMMENDED (Lounge alone lacks full shared-queue broadcast/mutation support).',
    );
  } else {
    stdout.writeln(
      'LanRoomSync: OPTIONAL (TV supports Lounge queue mutations and listId hydration across clients).',
    );
  }
  stdout.writeln();
}

Future<List<String>> _resolveTestVideoIds(
  YouTubeSearchService searchService, {
  String? v1,
  String? v2,
  String? v3,
}) async {
  final chosen = <String>[
    if (v1 != null && v1.isNotEmpty) v1,
    if (v2 != null && v2.isNotEmpty) v2,
    if (v3 != null && v3.isNotEmpty) v3,
  ];

  final needed = 3 - chosen.length;
  if (needed <= 0) return chosen.take(3).toList();

  stdout.writeln('Searching short karaoke videos via YouTubeSearchService...');
  final found = await searchService.search('short karaoke', karaokeMode: false);
  final fallbackSearch = found.length < needed
      ? await searchService.search('karaoke', karaokeMode: false)
      : const <Song>[];

  final pool = <Song>[...found, ...fallbackSearch];
  final seen = chosen.toSet();
  final unique = <Song>[];
  for (final song in pool) {
    if (song.videoId.isNotEmpty && seen.add(song.videoId)) {
      unique.add(song);
    }
  }
  unique.sort(
    (a, b) =>
        _parseDurationSeconds(a.duration).compareTo(_parseDurationSeconds(b.duration)),
  );

  for (final song in unique) {
    if (chosen.length >= 3) break;
    chosen.add(song.videoId);
    stdout.writeln('  - Selected ${song.videoId} (${song.duration}) ${song.title}');
  }

  return chosen;
}

Future<void> main(List<String> args) async {
  String? v1;
  String? v2;
  String? v3;
  final positional = <String>[];

  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      exit(0);
    } else if (arg.startsWith('--v1=')) {
      v1 = arg.substring(5).trim();
    } else if (arg.startsWith('--v2=')) {
      v2 = arg.substring(5).trim();
    } else if (arg.startsWith('--v3=')) {
      v3 = arg.substring(5).trim();
    } else {
      positional.add(arg);
    }
  }

  final rawCode = positional.join(' ');
  final code = sanitizeTvCode(rawCode);
  if (code == null) {
    stderr.writeln('Lỗi / Error: Mã TV không hợp lệ hoặc bị thiếu (phải gồm đúng 12 chữ số).');
    _printUsage();
    exit(2);
  }

  final searchService = YouTubeSearchService();
  final client1 = YouTubeLoungeClient(clientName: 'YT-Control-Probe-1');
  final client2 = YouTubeLoungeClient(clientName: 'YT-Control-Probe-2');
  final results = <ProbeResult>[];

  String? observedListIdOnClient2;
  final listIdSub = client2.events.listen((event) {
    if (event is NowPlayingEvent &&
        event.listId != null &&
        event.listId!.isNotEmpty) {
      observedListIdOnClient2 = event.listId;
    } else if (event is PlaylistModifiedEvent &&
        event.listId != null &&
        event.listId!.isNotEmpty) {
      observedListIdOnClient2 = event.listId;
    }
  });

  try {
    stdout.writeln('Probing TV with pairing code $code...');

    // 1. pairWithCode
    PairedTv tv;
    try {
      tv = await client1.pairWithCode(code);
      results.add(ProbeResult(
        'pairWithCode',
        ProbeStatus.pass,
        'Paired "${tv.name}" (screenId=${tv.screenId})',
      ));
    } catch (e) {
      results.add(ProbeResult('pairWithCode', ProbeStatus.fail, '$e'));
      _printSummaryTable(results);
      _printRecommendations(results);
      return;
    }

    // 2. refreshLoungeToken
    try {
      final refreshed = await client1.refreshLoungeToken(tv.screenId);
      tv = tv.copyWith(loungeToken: refreshed);
      results.add(const ProbeResult(
        'refreshLoungeToken',
        ProbeStatus.pass,
        'Received refreshed loungeToken',
      ));
    } catch (e) {
      results.add(ProbeResult('refreshLoungeToken', ProbeStatus.fail, '$e'));
    }

    // 3. isScreenOnline
    final online = await client1.isScreenOnline(tv.loungeToken);
    results.add(ProbeResult(
      'isScreenOnline',
      online ? ProbeStatus.pass : ProbeStatus.fail,
      online ? 'TV reports online' : 'TV reports offline/unreachable',
    ));

    // Resolve test videos
    final videos = await _resolveTestVideoIds(
      searchService,
      v1: v1,
      v2: v2,
      v3: v3,
    );
    if (videos.length < 3) {
      stdout.writeln(
        'Warning: Only ${videos.length} test video(s) resolved. Pass --v1/--v2/--v3 to test offline.',
      );
    }

    // 4. Connect client1 & client2 concurrently
    final c1Connected = await client1.connect(tv);
    final c2Connected = await client2.connect(tv);
    final bothConnected = c1Connected && c2Connected;
    results.add(ProbeResult(
      'concurrent connect',
      bothConnected ? ProbeStatus.pass : ProbeStatus.fail,
      'client1=$c1Connected, client2=$c2Connected',
    ));
    if (!c1Connected) {
      _printSummaryTable(results);
      _printRecommendations(results);
      return;
    }

    await Future.delayed(const Duration(seconds: 2));

    // 5. setPlaylist (2 test videoIds)
    if (videos.length >= 2) {
      final firstId = videos[0];
      final secondId = videos[1];
      final waitNp = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) =>
            (e is NowPlayingEvent && e.videoId == firstId) ||
            (e is PlaylistModifiedEvent && e.videoId == firstId),
        timeout: const Duration(seconds: 10),
      );
      final ack = await client1.setPlaylist(
        videoId: firstId,
        currentIndex: 0,
        videoIds: [firstId, secondId],
      );
      final ev = ack ? await waitNp : null;
      if (!ack) {
        results.add(const ProbeResult(
          'setPlaylist',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev != null) {
        final listIdInfo = ev is NowPlayingEvent && ev.listId != null
            ? ', listId=${ev.listId}'
            : (ev is PlaylistModifiedEvent && ev.listId != null
                ? ', listId=${ev.listId}'
                : '');
        results.add(ProbeResult(
          'setPlaylist',
          ProbeStatus.pass,
          'Confirmed videoId=$firstId$listIdInfo',
        ));
      } else {
        results.add(ProbeResult(
          'setPlaylist',
          ProbeStatus.unsupported,
          'Ack=true but no confirming event for $firstId',
        ));
      }
      await Future.delayed(const Duration(seconds: 2));
    } else {
      results.add(const ProbeResult(
        'setPlaylist',
        ProbeStatus.unsupported,
        'Skipped (fewer than 2 test videoIds)',
      ));
    }

    // 6. addVideo (3rd video)
    if (videos.length >= 3) {
      final thirdId = videos[2];
      final waitMod = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) => e is PlaylistModifiedEvent,
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.addVideo(thirdId);
      final ev = ack ? await waitMod : null;
      if (!ack) {
        results.add(const ProbeResult(
          'addVideo',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev is PlaylistModifiedEvent) {
        results.add(ProbeResult(
          'addVideo',
          ProbeStatus.pass,
          'Confirmed playlistModified (listId=${ev.listId ?? "null"})',
        ));
      } else {
        results.add(const ProbeResult(
          'addVideo',
          ProbeStatus.unsupported,
          'Ack=true but no playlistModified event received',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    } else {
      results.add(const ProbeResult(
        'addVideo',
        ProbeStatus.unsupported,
        'Skipped (no 3rd test videoId)',
      ));
    }

    // 7. insertVideo
    if (videos.length >= 3) {
      final insertId = videos[2];
      final waitMod = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) => e is PlaylistModifiedEvent,
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.insertVideo(insertId);
      final ev = ack ? await waitMod : null;
      if (!ack) {
        results.add(const ProbeResult(
          'insertVideo',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev is PlaylistModifiedEvent) {
        results.add(ProbeResult(
          'insertVideo',
          ProbeStatus.pass,
          'Confirmed playlistModified (listId=${ev.listId ?? "null"})',
        ));
      } else {
        results.add(const ProbeResult(
          'insertVideo',
          ProbeStatus.unsupported,
          'Ack=true but no playlistModified event received',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    } else {
      results.add(const ProbeResult(
        'insertVideo',
        ProbeStatus.unsupported,
        'Skipped (no 3rd test videoId)',
      ));
    }

    // 8. pause
    {
      final waitPause = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) =>
            (e is StateChangeEvent && e.state == LoungePlaybackState.paused) ||
            (e is NowPlayingEvent && e.state == LoungePlaybackState.paused),
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.pause();
      final ev = ack ? await waitPause : null;
      if (!ack) {
        results.add(const ProbeResult(
          'pause',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev != null) {
        results.add(const ProbeResult(
          'pause',
          ProbeStatus.pass,
          'TV entered paused state',
        ));
      } else {
        results.add(const ProbeResult(
          'pause',
          ProbeStatus.unsupported,
          'Ack=true but no paused state event',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    }

    // 9. play
    {
      final waitPlay = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) =>
            (e is StateChangeEvent && e.state == LoungePlaybackState.playing) ||
            (e is NowPlayingEvent && e.state == LoungePlaybackState.playing),
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.play();
      final ev = ack ? await waitPlay : null;
      if (!ack) {
        results.add(const ProbeResult(
          'play',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev != null) {
        results.add(const ProbeResult(
          'play',
          ProbeStatus.pass,
          'TV entered playing state',
        ));
      } else {
        results.add(const ProbeResult(
          'play',
          ProbeStatus.unsupported,
          'Ack=true but no playing state event',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    }

    // 10. seekTo
    {
      const target = 15.0;
      final waitSeek = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) =>
            (e is StateChangeEvent && (e.currentTime - target).abs() <= 5.0) ||
            (e is NowPlayingEvent && (e.currentTime - target).abs() <= 5.0),
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.seekTo(target);
      final ev = ack ? await waitSeek : null;
      if (!ack) {
        results.add(const ProbeResult(
          'seekTo',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev is StateChangeEvent) {
        results.add(ProbeResult(
          'seekTo',
          ProbeStatus.pass,
          'Position=${ev.currentTime.toStringAsFixed(1)}s (target=${target.toInt()}s)',
        ));
      } else if (ev is NowPlayingEvent) {
        results.add(ProbeResult(
          'seekTo',
          ProbeStatus.pass,
          'Position=${ev.currentTime.toStringAsFixed(1)}s (target=${target.toInt()}s)',
        ));
      } else {
        results.add(const ProbeResult(
          'seekTo',
          ProbeStatus.unsupported,
          'Ack=true but no seek position update within +/-5s',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    }

    // 11. setVolume
    {
      final originalVol = client1.playbackSnapshot.volume;
      final targetVol = originalVol > 20 ? originalVol - 10 : originalVol + 10;
      final waitVol = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) => e is VolumeChangedEvent && (e.volume - targetVol).abs() <= 2,
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.setVolume(targetVol);
      final ev = ack ? await waitVol : null;
      if (!ack) {
        results.add(const ProbeResult(
          'setVolume',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev is VolumeChangedEvent) {
        results.add(ProbeResult(
          'setVolume',
          ProbeStatus.pass,
          'Volume changed $originalVol -> ${ev.volume}',
        ));
        await client1.setVolume(originalVol);
      } else {
        results.add(ProbeResult(
          'setVolume',
          ProbeStatus.unsupported,
          'Ack=true (target=$targetVol) but no onVolumeChanged event',
        ));
      }
      await Future.delayed(const Duration(seconds: 1));
    }

    // 12. removeVideo
    if (videos.length >= 3) {
      final thirdId = videos[2];
      final waitMod = _waitForEvent<LoungeEvent>(
        client1.events,
        (e) => e is PlaylistModifiedEvent,
        timeout: const Duration(seconds: 6),
      );
      final ack = await client1.removeVideo(thirdId);
      final ev = ack ? await waitMod : null;
      if (!ack) {
        results.add(const ProbeResult(
          'removeVideo',
          ProbeStatus.fail,
          'HTTP command failed',
        ));
      } else if (ev is PlaylistModifiedEvent) {
        results.add(ProbeResult(
          'removeVideo',
          ProbeStatus.pass,
          'Confirmed playlistModified (listId=${ev.listId ?? "null"})',
        ));
      } else {
        results.add(const ProbeResult(
          'removeVideo',
          ProbeStatus.unsupported,
          'Ack=true but no playlistModified event received',
        ));
      }
    } else {
      results.add(const ProbeResult(
        'removeVideo',
        ProbeStatus.unsupported,
        'Skipped (no 3rd test videoId)',
      ));
    }

    // 13. listId broadcast & client2 hydration
    if (c2Connected) {
      if (observedListIdOnClient2 == null) {
        await client2.getNowPlaying();
        final np = await _waitForEvent<LoungeEvent>(
          client2.events,
          (e) =>
              (e is NowPlayingEvent &&
                  e.listId != null &&
                  e.listId!.isNotEmpty) ||
              (e is PlaylistModifiedEvent &&
                  e.listId != null &&
                  e.listId!.isNotEmpty),
          timeout: const Duration(seconds: 4),
        );
        if (np is NowPlayingEvent) {
          observedListIdOnClient2 = np.listId;
        } else if (np is PlaylistModifiedEvent) {
          observedListIdOnClient2 = np.listId;
        }
      }

      if (observedListIdOnClient2 != null &&
          observedListIdOnClient2!.isNotEmpty) {
        results.add(ProbeResult(
          'listId broadcast',
          ProbeStatus.pass,
          'client2 received listId=$observedListIdOnClient2',
        ));
        final hydrated =
            await searchService.getPlaylistSongs(observedListIdOnClient2!);
        if (hydrated.isNotEmpty) {
          results.add(ProbeResult(
            'client2 listId hydration',
            ProbeStatus.pass,
            'Hydrated ${hydrated.length} song(s) from listId',
          ));
        } else {
          results.add(ProbeResult(
            'client2 listId hydration',
            ProbeStatus.fail,
            'getPlaylistSongs($observedListIdOnClient2) returned []',
          ));
        }
      } else {
        results.add(const ProbeResult(
          'listId broadcast',
          ProbeStatus.unsupported,
          'No listId observed on client2',
        ));
        results.add(const ProbeResult(
          'client2 listId hydration',
          ProbeStatus.unsupported,
          'Skipped (no listId broadcast)',
        ));
      }
    } else {
      results.add(const ProbeResult(
        'listId broadcast',
        ProbeStatus.fail,
        'client2 failed to connect',
      ));
      results.add(const ProbeResult(
        'client2 listId hydration',
        ProbeStatus.unsupported,
        'Skipped (client2 not connected)',
      ));
    }

    _printSummaryTable(results);
    _printRecommendations(results);
  } finally {
    await listIdSub.cancel();
    await client1.disconnect();
    await client2.disconnect();
    await client1.dispose();
    await client2.dispose();
    searchService.dispose();
  }

  exit(0);
}
