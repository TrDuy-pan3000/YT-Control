import 'dart:async';
import 'dart:io';

import 'package:yt_control/pc_bridge/pc_bridge_server.dart';

String _joinPath(String dir, String child) {
  final sep = Platform.pathSeparator;
  if (dir.endsWith('/') || dir.endsWith('\\')) {
    return '$dir$child';
  }
  return '$dir$sep$child';
}

Future<void> main(List<String> args) async {
  var port = 48721;
  var webDir = _joinPath(File(Platform.resolvedExecutable).parent.path, 'web');
  var noBrowser = false;

  for (final arg in args) {
    if (arg.startsWith('--port=')) {
      final parsed = int.tryParse(arg.substring('--port='.length));
      if (parsed == null || parsed < 0 || parsed > 65535) {
        stderr.writeln('Error: Invalid --port value: $arg');
        exit(1);
      }
      port = parsed;
    } else if (arg.startsWith('--web-dir=')) {
      webDir = arg.substring('--web-dir='.length).trim();
    } else if (arg == '--no-browser') {
      noBrowser = true;
    } else {
      stderr.writeln('Warning: Ignoring unknown argument: $arg');
    }
  }

  final indexFile = File(_joinPath(webDir, 'index.html'));
  if (!await indexFile.exists()) {
    stderr.writeln('Error: index.html not found at ${indexFile.path}');
    stderr.writeln('Make sure web assets are placed in: $webDir');
    exit(1);
  }

  final shutdownCompleter = Completer<void>();
  late final PcBridgeServer server;

  Future<void> shutdown() async {
    if (!shutdownCompleter.isCompleted) {
      shutdownCompleter.complete();
    }
    await server.stop();
  }

  server = PcBridgeServer(
    webDir: webDir,
    port: port,
    onIdleShutdown: () {
      unawaited(shutdown());
    },
  );

  final actualPort = await server.start();
  final url = 'http://127.0.0.1:$actualPort';
  stdout.writeln('YT-Control PC Bridge running at $url');

  StreamSubscription<ProcessSignal>? sigintSub;
  try {
    sigintSub = ProcessSignal.sigint.watch().listen((_) {
      unawaited(shutdown());
    });
  } catch (_) {
    // Signal watching may be unavailable in some environments.
  }

  if (!noBrowser) {
    await _launchBrowser(url);
  }

  await shutdownCompleter.future;
  await sigintSub?.cancel();
  await server.stop();
  exit(0);
}

Future<void> _launchBrowser(String url) async {
  final localAppData = Platform.environment['LOCALAPPDATA'];
  final profileBase = (localAppData != null && localAppData.trim().isNotEmpty)
      ? localAppData.trim()
      : Directory.systemTemp.path;
  final profileDir = _joinPath(_joinPath(profileBase, 'YT-Control'), 'browser_profile');
  try {
    final dir = Directory(profileDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
  } catch (_) {}

  const browserCandidates = <String>[
    r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe',
    r'C:\Program Files\Microsoft\Edge\Application\msedge.exe',
    r'C:\Program Files\Google\Chrome\Application\chrome.exe',
  ];

  final appArgs = <String>[
    '--app=$url',
    '--window-size=1200,800',
    '--user-data-dir=$profileDir',
  ];

  for (final candidate in browserCandidates) {
    if (File(candidate).existsSync()) {
      try {
        await Process.start(
          candidate,
          appArgs,
          mode: ProcessStartMode.detached,
        );
        return;
      } catch (_) {}
    }
  }

  try {
    await Process.start(
      'cmd',
      ['/c', 'start', '', url],
      mode: ProcessStartMode.detached,
    );
  } catch (e) {
    stderr.writeln('Warning: Could not launch browser automatically: $e');
  }
}
