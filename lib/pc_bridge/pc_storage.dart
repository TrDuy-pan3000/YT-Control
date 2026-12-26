import 'dart:convert';
import 'dart:io';

import '../lounge/lounge_models.dart';

class PcStorage {
  static const String _fileName = 'paired_tvs.json';

  final String storageDir;

  PcStorage({String? storageDir}) : storageDir = storageDir ?? _defaultDir();

  static String _defaultDir() {
    if (Platform.isWindows) {
      final appData = Platform.environment['APPDATA'];
      if (appData != null && appData.trim().isNotEmpty) {
        return _joinPath(appData.trim(), 'YT-Control');
      }
    }
    return Directory.current.path;
  }

  static String _joinPath(String dir, String child) {
    final sep = Platform.pathSeparator;
    if (dir.endsWith('/') || dir.endsWith('\\')) {
      return '$dir$child';
    }
    return '$dir$sep$child';
  }

  String get filePath => _joinPath(storageDir, _fileName);

  Future<Map<String, dynamic>> _readData() async {
    final file = File(filePath);
    if (!await file.exists()) {
      return <String, dynamic>{'lastScreenId': null, 'tvs': <dynamic>[]};
    }

    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Corrupt or unreadable JSON falls back to empty defaults.
    }

    return <String, dynamic>{'lastScreenId': null, 'tvs': <dynamic>[]};
  }

  Future<void> _writeData(Map<String, dynamic> data) async {
    final dir = Directory(storageDir);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final file = File(filePath);
    await file.writeAsString(jsonEncode(data), flush: true);
  }

  Future<List<PairedTv>> loadTvs() async {
    final data = await _readData();
    final rawTvs = data['tvs'];
    if (rawTvs is! List) return <PairedTv>[];

    final tvs = <PairedTv>[];
    for (final entry in rawTvs) {
      if (entry is Map) {
        try {
          final tv = PairedTv.fromJson(Map<String, dynamic>.from(entry));
          if (tv.screenId.isNotEmpty && tv.loungeToken.isNotEmpty) {
            tvs.add(tv);
          }
        } catch (_) {
          // Skip malformed TV entry.
        }
      }
    }
    return tvs;
  }

  Future<void> saveTvs(List<PairedTv> tvs) async {
    final data = await _readData();
    data['tvs'] = tvs.map((tv) => tv.toJson()).toList();
    await _writeData(data);
  }

  Future<String?> loadLastScreenId() async {
    final data = await _readData();
    final raw = data['lastScreenId'];
    if (raw is String && raw.trim().isNotEmpty) {
      return raw.trim();
    }
    return null;
  }

  Future<void> saveLastScreenId(String? screenId) async {
    final data = await _readData();
    data['lastScreenId'] =
        (screenId != null && screenId.trim().isNotEmpty) ? screenId.trim() : null;
    await _writeData(data);
  }
}
