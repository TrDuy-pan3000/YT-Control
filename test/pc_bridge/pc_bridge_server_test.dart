import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yt_control/pc_bridge/pc_bridge_server.dart';
import 'package:yt_control/pc_bridge/pc_storage.dart';

void main() {
  late Directory tempRoot;
  late Directory webDir;
  late Directory storageDir;
  late File secretFile;
  late PcBridgeServer server;
  late int port;
  var idleShutdownCount = 0;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('yt_control_pc_bridge_test_');
    webDir = Directory('${tempRoot.path}${Platform.pathSeparator}web');
    storageDir = Directory('${tempRoot.path}${Platform.pathSeparator}storage');
    await webDir.create(recursive: true);
    await storageDir.create(recursive: true);

    await File('${webDir.path}${Platform.pathSeparator}index.html').writeAsString(
      '<!doctype html><html><body>YT-Control Web</body></html>',
      flush: true,
    );
    secretFile = File('${tempRoot.path}${Platform.pathSeparator}secret.txt');
    await secretFile.writeAsString('TOP_SECRET_DATA', flush: true);

    idleShutdownCount = 0;
    server = PcBridgeServer(
      webDir: webDir.path,
      port: 0,
      enableUdp: false,
      idleShutdownDelay: const Duration(milliseconds: 250),
      storage: PcStorage(storageDir: storageDir.path),
      onIdleShutdown: () {
        idleShutdownCount++;
      },
    );
    port = await server.start();
  });

  tearDown(() async {
    await server.stop();
    if (await tempRoot.exists()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<(int, String, ContentType?)> getWithBody(String path) async {
    final client = HttpClient();
    try {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      final res = await req.close();
      final body = await utf8.decoder.bind(res).join();
      return (res.statusCode, body, res.headers.contentType);
    } finally {
      client.close(force: true);
    }
  }

  Future<(int, String)> postJson(String path, Map<String, dynamic> payload) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(Uri.parse('http://127.0.0.1:$port$path'));
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(payload));
      final res = await req.close();
      final body = await utf8.decoder.bind(res).join();
      return (res.statusCode, body);
    } finally {
      client.close(force: true);
    }
  }

  test('GET /api/health returns 200 ok with version 2.0.0', () async {
    final (status, body, _) = await getWithBody('/api/health');
    expect(status, HttpStatus.ok);
    final json = jsonDecode(body) as Map<String, dynamic>;
    expect(json['ok'], true);
    expect(json['version'], '2.0.0');
  });

  test('GET / serves index.html with text/html', () async {
    final (status, body, contentType) = await getWithBody('/');
    expect(status, HttpStatus.ok);
    expect(contentType?.mimeType, 'text/html');
    expect(body, contains('YT-Control Web'));
  });

  test('Path traversal GET /../secret.txt does not expose parent file', () async {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    socket.write(
      'GET /../secret.txt HTTP/1.1\r\n'
      'Host: 127.0.0.1:$port\r\n'
      'Connection: close\r\n\r\n',
    );
    await socket.flush();
    final responseText = await utf8.decoder.bind(socket).join();
    await socket.close();

    expect(responseText, isNot(contains('TOP_SECRET_DATA')));
    expect(
      responseText.startsWith('HTTP/1.1 403') ||
          responseText.startsWith('HTTP/1.1 404'),
      isTrue,
    );

    final rawSocket = await Socket.connect(InternetAddress.loopbackIPv4, port);
    rawSocket.write(
      'GET /%2e%2e/secret.txt HTTP/1.1\r\n'
      'Host: 127.0.0.1:$port\r\n'
      'Connection: close\r\n\r\n',
    );
    await rawSocket.flush();
    final encResponse = await utf8.decoder.bind(rawSocket).join();
    await rawSocket.close();

    expect(encResponse, isNot(contains('TOP_SECRET_DATA')));
    expect(
      encResponse.startsWith('HTTP/1.1 403') ||
          encResponse.startsWith('HTTP/1.1 404'),
      isTrue,
    );
  });

  test('WS reload within grace period cancels shutdown and preserves queue', () async {
    final ws1 = await WebSocket.connect('ws://127.0.0.1:$port/ws');
    final firstMsg = jsonDecode(await ws1.first as String) as Map<String, dynamic>;
    expect(firstMsg['type'], 'state');
    expect(firstMsg['connectionState'], 'disconnected');
    expect((firstMsg['queueSnapshot']['items'] as List), isEmpty);

    final (addStatus, addBody) = await postJson('/api/queue/add', {
      'song': {
        'videoId': 'abc12345678',
        'title': 'Karaoke Song',
        'thumbnailUrl': 'https://i.ytimg.com/vi/abc12345678/hqdefault.jpg',
        'duration': '03:45',
        'channelName': 'Test Channel',
      },
      'tvIsPlaying': false,
    });
    expect(addStatus, HttpStatus.ok);
    final addJson = jsonDecode(addBody) as Map<String, dynamic>;
    expect(addJson['ok'], true);

    await ws1.close();

    // Simulate F5 reload within 250ms idle shutdown grace period.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final ws2 = await WebSocket.connect('ws://127.0.0.1:$port/ws');
    final reloadMsg = jsonDecode(await ws2.first as String) as Map<String, dynamic>;
    expect(reloadMsg['type'], 'state');
    final items = reloadMsg['queueSnapshot']['items'] as List;
    expect(items.length, 1);
    expect(items.first['videoId'], 'abc12345678');

    // Wait past the original idleShutdownDelay to prove timer was cancelled.
    await Future<void>.delayed(const Duration(milliseconds: 350));
    expect(idleShutdownCount, 0);

    await ws2.close();
  });

  test('Idle shutdown fires after last WS disconnects and grace period expires', () async {
    final ws = await WebSocket.connect('ws://127.0.0.1:$port/ws');
    final initial = jsonDecode(await ws.first as String) as Map<String, dynamic>;
    expect(initial['type'], 'state');

    await ws.close();
    await Future<void>.delayed(const Duration(milliseconds: 450));
    expect(idleShutdownCount, 1);
  });
}
