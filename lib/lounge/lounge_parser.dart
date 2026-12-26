import 'dart:convert';
import 'lounge_models.dart';

/// Strips whitespace and separators from a user-entered TV pairing code.
/// Returns the normalized 12-digit string, or `null` if invalid.
String? sanitizeTvCode(String raw) {
  final digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length != 12) return null;
  return digits;
}

/// Incremental parser for YouTube Lounge `bc/bind` length-prefixed framing:
/// `<decimal-length>\n<json-array>` where each array item is `[eventId, [type, payload?]]`.
class LoungeChunkParser {
  final StringBuffer _buffer = StringBuffer();
  int _lastEventId = 0;

  int get lastEventId => _lastEventId;

  void reset({bool resetEventId = false}) {
    _buffer.clear();
    if (resetEventId) _lastEventId = 0;
  }

  List<LoungeEvent> addChunk(String chunk) {
    if (chunk.isEmpty) return const [];
    _buffer.write(chunk);

    final events = <LoungeEvent>[];
    var content = _buffer.toString();

    while (content.isNotEmpty) {
      // Trim leading newlines/whitespace between frames.
      final trimmedStart = content.trimLeft();
      if (trimmedStart.isEmpty) {
        content = '';
        break;
      }
      if (trimmedStart.length != content.length) {
        content = trimmedStart;
      }

      final newlineIndex = content.indexOf('\n');
      if (newlineIndex == -1) {
        // Length prefix line is incomplete; wait for more data.
        break;
      }

      final lengthStr = content.substring(0, newlineIndex).trim();
      final declaredLength = int.tryParse(lengthStr);
      if (declaredLength == null || declaredLength < 0) {
        // Unexpected line (e.g., proxy/error text). Skip line safely.
        content = content.substring(newlineIndex + 1);
        continue;
      }

      final bodyStart = newlineIndex + 1;
      final available = content.length - bodyStart;
      if (available < declaredLength) {
        // Frame body split across HTTP chunks; wait for remaining bytes/chars.
        break;
      }

      final frame = content.substring(bodyStart, bodyStart + declaredLength);
      content = content.substring(bodyStart + declaredLength);

      _parseFrame(frame, events);
    }

    _buffer
      ..clear()
      ..write(content);

    return events;
  }

  void _parseFrame(String frame, List<LoungeEvent> out) {
    dynamic decoded;
    try {
      decoded = jsonDecode(frame);
    } catch (_) {
      return;
    }

    if (decoded is! List) return;

    for (final entry in decoded) {
      if (entry is! List || entry.length < 2) continue;
      final rawId = entry[0];
      final eventId = rawId is int ? rawId : int.tryParse(rawId.toString()) ?? 0;
      if (eventId > _lastEventId) {
        _lastEventId = eventId;
      }

      final body = entry[1];
      if (body is! List || body.isEmpty) continue;
      final type = body[0]?.toString();
      final payload = body.length >= 2 ? body[1] : null;

      final event = _mapEvent(eventId, type, payload);
      if (event != null) {
        out.add(event);
      }
    }
  }

  LoungeEvent? _mapEvent(int eventId, String? type, dynamic payload) {
    switch (type) {
      case 'c':
        if (payload != null) {
          return SidAssignedEvent(eventId, payload.toString());
        }
        return null;

      case 'S':
        if (payload != null) {
          return GSessionAssignedEvent(eventId, payload.toString());
        }
        return null;

      case 'loungeStatus':
        return _parseLoungeStatus(eventId, payload);

      case 'nowPlaying':
        return _parseNowPlaying(eventId, payload);

      case 'onStateChange':
        return _parseStateChange(eventId, payload);

      case 'onVolumeChanged':
        return _parseVolumeChanged(eventId, payload);

      case 'playlistModified':
        return _parsePlaylistModified(eventId, payload);

      case 'loungeScreenDisconnected':
        return ScreenDisconnectedEvent(eventId);

      default:
        return null;
    }
  }

  LoungeEvent _parseLoungeStatus(int eventId, dynamic payload) {
    var online = false;
    String? screenName;
    if (payload is Map && payload['devices'] != null) {
      dynamic devices = payload['devices'];
      if (devices is String) {
        try {
          devices = jsonDecode(devices);
        } catch (_) {
          devices = null;
        }
      }
      if (devices is List) {
        for (final device in devices) {
          if (device is Map && device['type'] == 'LOUNGE_SCREEN') {
            online = true;
            final name = device['name'];
            if (name is String && name.trim().isNotEmpty) {
              screenName = name.trim();
            }
            break;
          }
        }
      }
    }
    return LoungeStatusEvent(eventId, online, screenName: screenName);
  }

  LoungeEvent? _parseNowPlaying(int eventId, dynamic payload) {
    if (payload is! Map) return null;
    final videoId = _nonEmptyString(payload['videoId']);
    final listId = _nonEmptyString(payload['listId']);
    final currentIndex = _parseInt(payload['currentIndex']);
    final state = loungePlaybackStateFromCode(payload['state']);
    final currentTime = _parseDouble(payload['currentTime']);
    final duration = _parseDouble(payload['duration']);
    return NowPlayingEvent(
      eventId,
      videoId: videoId,
      listId: listId,
      currentIndex: currentIndex,
      state: state,
      currentTime: currentTime,
      duration: duration,
    );
  }

  LoungeEvent? _parseStateChange(int eventId, dynamic payload) {
    if (payload is! Map) return null;
    return StateChangeEvent(
      eventId,
      state: loungePlaybackStateFromCode(payload['state']),
      currentTime: _parseDouble(payload['currentTime']),
      duration: _parseDouble(payload['duration']),
    );
  }

  LoungeEvent? _parseVolumeChanged(int eventId, dynamic payload) {
    if (payload is! Map) return null;
    final volume = (_parseInt(payload['volume']) ?? 100).clamp(0, 100);
    final rawMuted = payload['muted'];
    final muted = rawMuted == true || rawMuted?.toString().toLowerCase() == 'true';
    return VolumeChangedEvent(eventId, volume: volume, muted: muted);
  }

  LoungeEvent? _parsePlaylistModified(int eventId, dynamic payload) {
    if (payload is! Map) return null;
    return PlaylistModifiedEvent(
      eventId,
      videoId: _nonEmptyString(payload['videoId']),
      listId: _nonEmptyString(payload['listId']),
    );
  }

  String? _nonEmptyString(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  int? _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  double _parseDouble(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? 0;
    return 0;
  }
}
