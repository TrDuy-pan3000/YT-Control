import 'package:flutter/foundation.dart';
import '../../core/models/song.dart';
import '../../lounge/lounge_models.dart';

abstract class RemoteTransport {
  ValueListenable<RemoteConnectionState> get connectionState;
  ValueListenable<String?> get connectionError;
  ValueListenable<PlaybackSnapshot> get playbackSnapshot;
  ValueListenable<QueueSnapshot> get queueSnapshot;
  ValueListenable<TvCapabilities> get capabilities;
  ValueListenable<List<PairedTv>> get savedTvs;
  ValueListenable<List<PairedTv>> get discoveredTvs;
  ValueListenable<PairedTv?> get activeTv;

  Future<void> init();
  Future<List<PairedTv>> loadSavedTvs();
  Future<List<PairedTv>> scanNearbyTvs();
  Future<bool> connectDiscoveredTv(PairedTv tv);
  Future<PairedTv> pairWithCode(String code);
  Future<void> removeSavedTv(String screenId);
  Future<bool> checkTvOnline(PairedTv tv);
  Future<bool> connect(PairedTv tv);
  Future<void> ensureConnected();
  Future<void> disconnect();
  Future<List<Song>> searchSongs(String keyword, {bool karaokeMode = true});
  Future<List<String>> getSuggestions(String query, {bool karaokeMode = true});
  Future<void> playNow(Song song);
  Future<void> addToQueue(Song song);
  Future<void> playNext(Song song);
  Future<void> removeAt(int index);
  Future<void> reorder(int oldIndex, int newIndex);
  Future<void> jumpToIndex(int index);
  Future<void> play();
  Future<void> pause();
  Future<void> next();
  Future<void> previous();
  Future<void> seekTo(double seconds);
  Future<void> setVolume(int level);
  Future<void> dispose();
}
