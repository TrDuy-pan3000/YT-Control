import 'dart:convert';

import '../core/models/song.dart';
import '../lounge/lounge_models.dart';

const int defaultRoomDiscoveryPort = 48722;
const String roomProbePrefix = 'YT_CONTROL_PROBE_V2:';
const String roomBeaconPrefix = 'YT_CONTROL_ROOM_V2:';
const String tvDiscoverProbe = 'YT_CONTROL_DISCOVER_TV_V2';
const String tvShareBeaconPrefix = 'YT_CONTROL_TV_V2:';
const String tvHubBeaconPrefix = 'YT_CONTROL_TV_HUB_V3:';

class DiscoveredTvHubBeacon {
  final String screenId;
  final String name;
  final int wsPort;
  final String? hostAddress;

  const DiscoveredTvHubBeacon({
    required this.screenId,
    required this.name,
    required this.wsPort,
    this.hostAddress,
  });
}

String encodeTvHubBeacon({
  required String screenId,
  required String name,
  required int wsPort,
}) {
  final safeName = name.trim().isEmpty ? 'YT Karaoke TV' : name.trim();
  final b64Name = base64Url.encode(utf8.encode(safeName));
  return '$tvHubBeaconPrefix$screenId:$wsPort:$b64Name';
}

DiscoveredTvHubBeacon? parseTvHubBeacon(String raw, {String? hostAddress}) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith(tvHubBeaconPrefix)) return null;
  final payload = trimmed.substring(tvHubBeaconPrefix.length);
  final parts = payload.split(':');
  if (parts.length != 3) return null;

  final screenId = parts[0].trim();
  final wsPort = int.tryParse(parts[1].trim());
  final b64Name = parts[2].trim();

  if (wsPort == null || wsPort < 1 || wsPort > 65535 || b64Name.isEmpty) {
    return null;
  }

  String name = 'YT Karaoke TV';
  try {
    final decoded = utf8.decode(base64Url.decode(b64Name)).trim();
    if (decoded.isNotEmpty) {
      name = decoded;
    }
  } catch (_) {
    // Keep fallback name if encoding is invalid.
  }

  return DiscoveredTvHubBeacon(
    screenId: screenId,
    name: name,
    wsPort: wsPort,
    hostAddress: hostAddress,
  );
}

class DiscoveredTvBeacon {
  final String screenId;
  final String name;
  final String? hostAddress;

  const DiscoveredTvBeacon({
    required this.screenId,
    required this.name,
    this.hostAddress,
  });
}

bool isTvDiscoverProbe(String raw) => raw.trim() == tvDiscoverProbe;

String encodeTvShareBeacon(String screenId, String name) {
  final safeName = name.trim().isEmpty ? 'SmartTube TV' : name.trim();
  final b64Name = base64Url.encode(utf8.encode(safeName));
  return '$tvShareBeaconPrefix$screenId:$b64Name';
}

DiscoveredTvBeacon? parseTvShareBeacon(String raw, {String? hostAddress}) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith(tvShareBeaconPrefix)) return null;
  final payload = trimmed.substring(tvShareBeaconPrefix.length);
  final sep = payload.indexOf(':');
  if (sep <= 0) return null;

  final screenId = payload.substring(0, sep).trim();
  final b64Name = payload.substring(sep + 1).trim();
  if (screenId.isEmpty || b64Name.isEmpty) return null;

  String name = 'SmartTube TV';
  try {
    final decoded = utf8.decode(base64Url.decode(b64Name)).trim();
    if (decoded.isNotEmpty) {
      name = decoded;
    }
  } catch (_) {
    // Keep fallback name if encoding is invalid.
  }

  return DiscoveredTvBeacon(
    screenId: screenId,
    name: name,
    hostAddress: hostAddress,
  );
}

class RoomBeacon {
  final String screenId;
  final int wsPort;
  final String hostId;
  final int startedAtMs;
  final String? hostAddress;

  const RoomBeacon({
    required this.screenId,
    required this.wsPort,
    required this.hostId,
    required this.startedAtMs,
    this.hostAddress,
  });
}

String encodeProbe(String screenId) => '$roomProbePrefix$screenId';

String? parseProbe(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith(roomProbePrefix)) return null;
  final screenId = trimmed.substring(roomProbePrefix.length).trim();
  if (screenId.isEmpty) return null;
  return screenId;
}

String encodeBeacon(RoomBeacon beacon) =>
    '$roomBeaconPrefix${beacon.screenId}:${beacon.wsPort}:${beacon.hostId}:${beacon.startedAtMs}';

RoomBeacon? parseBeacon(String raw, {String? hostAddress}) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith(roomBeaconPrefix)) return null;
  final payload = trimmed.substring(roomBeaconPrefix.length);
  final parts = payload.split(':');
  if (parts.length != 4) return null;

  final screenId = parts[0].trim();
  final wsPort = int.tryParse(parts[1]);
  final hostId = parts[2].trim();
  final startedAtMs = int.tryParse(parts[3]);

  if (screenId.isEmpty ||
      wsPort == null ||
      wsPort <= 0 ||
      wsPort > 65535 ||
      hostId.isEmpty ||
      startedAtMs == null ||
      startedAtMs < 0) {
    return null;
  }

  return RoomBeacon(
    screenId: screenId,
    wsPort: wsPort,
    hostId: hostId,
    startedAtMs: startedAtMs,
    hostAddress: hostAddress,
  );
}

sealed class RoomSyncMessage {
  const RoomSyncMessage();

  String get type;

  Map<String, dynamic> toJson();
}

class RoomHelloMessage extends RoomSyncMessage {
  final String clientId;
  final String screenId;

  const RoomHelloMessage({
    required this.clientId,
    required this.screenId,
  });

  @override
  String get type => 'hello';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'clientId': clientId,
        'screenId': screenId,
      };
}

class RoomQueueSnapshotMessage extends RoomSyncMessage {
  final QueueSnapshot snapshot;

  const RoomQueueSnapshotMessage(this.snapshot);

  @override
  String get type => 'queue_snapshot';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'snapshot': snapshot.toJson(),
      };
}

class RoomMutationRequestMessage extends RoomSyncMessage {
  static const Set<String> validMutations = {
    'addSong',
    'playNow',
    'playNext',
    'removeAt',
    'reorder',
    'jumpToIndex',
    'next',
    'previous',
  };

  final String mutation;
  final Song? song;
  final int? index;
  final int? oldIndex;
  final int? newIndex;
  final bool? tvIsPlaying;

  const RoomMutationRequestMessage({
    required this.mutation,
    this.song,
    this.index,
    this.oldIndex,
    this.newIndex,
    this.tvIsPlaying,
  });

  @override
  String get type => 'mutation_request';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'mutation': mutation,
        if (song != null) 'song': song!.toJson(),
        if (index != null) 'index': index,
        if (oldIndex != null) 'oldIndex': oldIndex,
        if (newIndex != null) 'newIndex': newIndex,
        if (tvIsPlaying != null) 'tvIsPlaying': tvIsPlaying,
      };
}

class RoomPeerCountMessage extends RoomSyncMessage {
  final int count;

  const RoomPeerCountMessage(this.count);

  @override
  String get type => 'peer_count';

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'count': count,
      };
}

String encodeRoomMessage(RoomSyncMessage message) =>
    jsonEncode(message.toJson());

RoomSyncMessage? decodeRoomMessage(String raw) {
  final dynamic decoded;
  try {
    decoded = jsonDecode(raw);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final map = Map<String, dynamic>.from(decoded);
  final type = map['type'];

  switch (type) {
    case 'hello':
      final clientId = map['clientId'];
      final screenId = map['screenId'];
      if (clientId is String &&
          clientId.isNotEmpty &&
          screenId is String &&
          screenId.isNotEmpty) {
        return RoomHelloMessage(clientId: clientId, screenId: screenId);
      }
      return null;

    case 'queue_snapshot':
      final rawSnapshot = map['snapshot'];
      if (rawSnapshot is Map) {
        return RoomQueueSnapshotMessage(
          QueueSnapshot.fromJson(Map<String, dynamic>.from(rawSnapshot)),
        );
      }
      return null;

    case 'mutation_request':
      final mutation = map['mutation'];
      if (mutation is! String ||
          !RoomMutationRequestMessage.validMutations.contains(mutation)) {
        return null;
      }
      Song? song;
      final rawSong = map['song'];
      if (rawSong is Map) {
        try {
          song = Song.fromJson(Map<String, dynamic>.from(rawSong));
        } catch (_) {
          return null;
        }
      }
      return RoomMutationRequestMessage(
        mutation: mutation,
        song: song,
        index: map['index'] is num ? (map['index'] as num).toInt() : null,
        oldIndex:
            map['oldIndex'] is num ? (map['oldIndex'] as num).toInt() : null,
        newIndex:
            map['newIndex'] is num ? (map['newIndex'] as num).toInt() : null,
        tvIsPlaying: map['tvIsPlaying'] is bool ? map['tvIsPlaying'] as bool : null,
      );

    case 'peer_count':
      final count = map['count'];
      if (count is num) {
        return RoomPeerCountMessage(count.toInt());
      }
      return null;

    default:
      return null;
  }
}
