import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/constants/app_colors.dart';
import '../../core/models/song.dart';
import '../../lounge/lounge_models.dart';
import '../services/remote_transport.dart';
import '../widgets/mini_player_dock.dart';
import '../widgets/now_playing_sheet.dart';
import '../widgets/playback_controls.dart';
import '../widgets/queue_list_widget.dart';
import '../widgets/search_bar_widget.dart';
import '../widgets/search_results_widget.dart';
import 'lounge_connect_screen.dart';

class LoungeControlScreen extends StatefulWidget {
  const LoungeControlScreen({super.key});

  @override
  State<LoungeControlScreen> createState() => _LoungeControlScreenState();
}

class _LoungeControlScreenState extends State<LoungeControlScreen>
    with WidgetsBindingObserver {
  static const String _recentSearchesKey = 'recent_searches_v1';
  static const int _maxRecentSearches = 6;
  static const int _maxSuggestions = 6;

  late final RemoteTransport _transport;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  final ValueNotifier<double> _positionNotifier = ValueNotifier<double>(0);

  Timer? _ticker;
  Timer? _suggestTimer;
  bool _initialized = false;

  int _phoneTabIndex = 0;
  int _searchSeq = 0;
  int _suggestSeq = 0;

  bool _currentKaraokeMode = true;
  bool _showSuggestions = false;
  bool _suppressNextSuggest = false;
  DateTime _lastQueryChangeAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastSearchedQuery = '';
  bool _lastSearchedKaraokeMode = true;

  List<Song> _searchResults = const [];
  List<String> _suggestions = const [];
  List<String> _recentSearches = const [];
  SearchResultsState _searchState = SearchResultsState.idle;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _ticker = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _tickPosition(),
    );
    _loadRecentSearches();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _initialized && mounted) {
      unawaited(_transport.ensureConnected());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _transport = Provider.of<RemoteTransport>(context, listen: false);
      _transport.playbackSnapshot.addListener(_onPlaybackSnapshotChanged);
      _positionNotifier.value =
          _transport.playbackSnapshot.value.interpolatedPosition(DateTime.now());
      _initialized = true;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _suggestTimer?.cancel();
    if (_initialized) {
      _transport.playbackSnapshot.removeListener(_onPlaybackSnapshotChanged);
    }
    _positionNotifier.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loadRecentSearches() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_recentSearchesKey);
      if (saved != null && mounted) {
        setState(() {
          _recentSearches = saved
              .map((s) => s.trim())
              .where((s) => s.isNotEmpty)
              .take(_maxRecentSearches)
              .toList(growable: false);
        });
      }
    } catch (_) {
      // Ignore storage errors gracefully.
    }
  }

  Future<void> _saveRecentSearch(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    final lower = trimmed.toLowerCase();
    final updated = <String>[
      trimmed,
      ..._recentSearches.where((item) => item.toLowerCase() != lower),
    ].take(_maxRecentSearches).toList(growable: false);

    if (mounted) {
      setState(() {
        _recentSearches = updated;
      });
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_recentSearchesKey, updated);
    } catch (_) {
      // Ignore storage errors gracefully.
    }
  }

  void _onPlaybackSnapshotChanged() {
    final snap = _transport.playbackSnapshot.value;
    _positionNotifier.value = snap.interpolatedPosition(DateTime.now());
  }

  void _tickPosition() {
    if (!_initialized) return;
    final snap = _transport.playbackSnapshot.value;
    if (snap.state == LoungePlaybackState.playing) {
      final nextPos = snap.interpolatedPosition(DateTime.now());
      final prevPos = _positionNotifier.value;
      if ((nextPos - prevPos).abs() >= 0.4 ||
          nextPos.round() != prevPos.round()) {
        _positionNotifier.value = nextPos;
      }
    }
  }

  bool _isEditingText() {
    if (_searchFocusNode.hasFocus) return true;
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext == null) return false;
    if (primaryContext.widget is EditableText) return true;
    return primaryContext.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  void _onQueryChanged(String query) {
    final trimmed = query.trim();
    _lastQueryChangeAt = DateTime.now();
    _suggestTimer?.cancel();

    if (_suppressNextSuggest) {
      _suppressNextSuggest = false;
      if (_showSuggestions || _suggestions.isNotEmpty) {
        setState(() {
          _showSuggestions = false;
          _suggestions = const [];
        });
      }
      return;
    }

    if (trimmed.isEmpty) {
      _suggestSeq++;
      if (_showSuggestions || _suggestions.isNotEmpty) {
        setState(() {
          _showSuggestions = false;
          _suggestions = const [];
        });
      }
      return;
    }

    if (_phoneTabIndex != 0 && MediaQuery.of(context).size.width < 800) {
      setState(() {
        _phoneTabIndex = 0;
      });
    }

    final seq = ++_suggestSeq;
    _suggestTimer = Timer(const Duration(milliseconds: 150), () async {
      try {
        final items = await _transport.getSuggestions(
          trimmed,
          karaokeMode: _currentKaraokeMode,
        );
        if (!mounted || seq != _suggestSeq) return;
        final currentTrimmed = _searchController.text.trim();
        if (currentTrimmed.isEmpty) {
          setState(() {
            _showSuggestions = false;
            _suggestions = const [];
          });
          return;
        }
        final filtered = items
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .take(_maxSuggestions)
            .toList(growable: false);
        setState(() {
          _suggestions = filtered;
          _showSuggestions = filtered.isNotEmpty;
        });
      } catch (_) {
        if (!mounted || seq != _suggestSeq) return;
        setState(() {
          _suggestions = const [];
          _showSuggestions = false;
        });
      }
    });
  }

  void _hideSuggestions() {
    _suggestTimer?.cancel();
    _suggestSeq++;
    if (_showSuggestions || _suggestions.isNotEmpty) {
      setState(() {
        _showSuggestions = false;
        _suggestions = const [];
      });
    }
  }

  void _selectSuggestion(String suggestion) {
    final trimmed = suggestion.trim();
    if (trimmed.isEmpty) return;

    _suggestTimer?.cancel();
    _suggestSeq++;
    _suppressNextSuggest = _searchController.text != trimmed;
    _searchController.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    _searchFocusNode.unfocus();

    if (mounted) {
      setState(() {
        _showSuggestions = false;
        _suggestions = const [];
        _phoneTabIndex = 0;
      });
    }

    _saveRecentSearch(trimmed);
    _handleSearch(trimmed, _currentKaraokeMode, force: true);
  }

  void _fillSuggestion(String suggestion) {
    final trimmed = suggestion.trim();
    if (trimmed.isEmpty) return;

    _searchController.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    _searchFocusNode.requestFocus();
  }

  Future<void> _handleSearch(
    String keyword,
    bool karaokeMode, {
    bool force = false,
  }) async {
    final trimmed = keyword.trim();
    _currentKaraokeMode = karaokeMode;

    if (trimmed.isEmpty) {
      _searchSeq++;
      _hideSuggestions();
      _lastSearchedQuery = '';
      _lastSearchedKaraokeMode = karaokeMode;
      if (mounted) {
        setState(() {
          _searchResults = const [];
          _searchState = SearchResultsState.idle;
        });
      }
      return;
    }

    final elapsedSinceType =
        DateTime.now().difference(_lastQueryChangeAt).inMilliseconds;
    final isExplicitSubmit = force ||
        karaokeMode != _lastSearchedKaraokeMode ||
        elapsedSinceType < 240;
    if (isExplicitSubmit) {
      _hideSuggestions();
      if (force || _lastQueryChangeAt.millisecondsSinceEpoch > 0) {
        _saveRecentSearch(trimmed);
      }
    }

    if (!force &&
        trimmed == _lastSearchedQuery &&
        karaokeMode == _lastSearchedKaraokeMode &&
        _searchState == SearchResultsState.success) {
      return;
    }

    final seq = ++_searchSeq;
    _lastSearchedQuery = trimmed;
    _lastSearchedKaraokeMode = karaokeMode;

    if (mounted) {
      setState(() {
        _searchState = SearchResultsState.loading;
      });
    }

    try {
      final results =
          await _transport.searchSongs(trimmed, karaokeMode: karaokeMode);
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchResults = results;
        _searchState = results.isEmpty
            ? SearchResultsState.empty
            : SearchResultsState.success;
      });
    } catch (_) {
      if (!mounted || seq != _searchSeq) return;
      setState(() {
        _searchResults = const [];
        _searchState = SearchResultsState.error;
      });
    }
  }

  Future<void> _addToQueue(Song song) async {
    if (_lastSearchedQuery.isNotEmpty) {
      _saveRecentSearch(_lastSearchedQuery);
    }
    _hideSuggestions();
    try {
      await _transport.addToQueue(song);
      _showSnack('Đã thêm vào hàng đợi');
    } catch (_) {
      _showSnack('Không thể thêm bài vào hàng đợi', isError: true);
    }
  }

  Future<void> _playNext(Song song) async {
    if (_lastSearchedQuery.isNotEmpty) {
      _saveRecentSearch(_lastSearchedQuery);
    }
    _hideSuggestions();
    try {
      await _transport.playNext(song);
      _showSnack('Sẽ phát kế tiếp');
    } catch (_) {
      _showSnack('Không thể chèn bài phát kế tiếp', isError: true);
    }
  }

  Future<void> _playNow(Song song) async {
    if (_lastSearchedQuery.isNotEmpty) {
      _saveRecentSearch(_lastSearchedQuery);
    }
    _hideSuggestions();
    try {
      await _transport.playNow(song);
      _showSnack('Đang phát ngay trên TV');
    } catch (_) {
      _showSnack('Không thể phát ngay bài này', isError: true);
    }
  }

  void _togglePlayPause() {
    final state = _transport.playbackSnapshot.value.state;
    if (state == LoungePlaybackState.playing ||
        state == LoungePlaybackState.buffering) {
      _transport.pause();
    } else {
      _transport.play();
    }
  }

  void _seekRelative(double deltaSeconds) {
    final snap = _transport.playbackSnapshot.value;
    final current = snap.interpolatedPosition(DateTime.now());
    final rawTarget = current + deltaSeconds;
    final target = snap.durationSeconds > 0
        ? rawTarget.clamp(0.0, snap.durationSeconds)
        : (rawTarget < 0 ? 0.0 : rawTarget);
    _positionNotifier.value = target;
    _transport.seekTo(target);
  }

  void _seekTo(double seconds) {
    final snap = _transport.playbackSnapshot.value;
    final target = snap.durationSeconds > 0
        ? seconds.clamp(0.0, snap.durationSeconds)
        : (seconds < 0 ? 0.0 : seconds);
    _positionNotifier.value = target;
    _transport.seekTo(target);
  }

  void _adjustVolume(int delta) {
    if (!_transport.capabilities.value.canSetVolume) return;
    final next = (_transport.playbackSnapshot.value.volume + delta).clamp(0, 100);
    _transport.setVolume(next);
  }

  void _setVolume(double level) {
    if (!_transport.capabilities.value.canSetVolume) return;
    _transport.setVolume(level.round().clamp(0, 100));
  }

  void _focusSearch() {
    if (_phoneTabIndex != 0) {
      setState(() {
        _phoneTabIndex = 0;
      });
    }
    _searchFocusNode.requestFocus();
  }

  void _setPhoneTab(int index) {
    if (_phoneTabIndex == index) return;
    setState(() {
      _phoneTabIndex = index;
      if (index == 1) {
        _suggestTimer?.cancel();
        _suggestSeq++;
        _showSuggestions = false;
        _suggestions = const [];
      }
    });
    if (index == 1) {
      _searchFocusNode.unfocus();
    }
  }

  Song? _resolveCurrentSong(QueueSnapshot queue, PlaybackSnapshot snap) {
    if (queue.currentSong != null) return queue.currentSong;
    if (snap.isActivePlayback) {
      return Song(
        videoId: snap.videoId!,
        title: 'Đang phát trên TV',
        thumbnailUrl: '',
        duration: '',
        channelName: _transport.activeTv.value?.name ?? 'SmartTube TV',
      );
    }
    return null;
  }

  Song? _resolveNextSong(QueueSnapshot queue) {
    if (queue.currentIndex >= 0 && queue.currentIndex + 1 < queue.items.length) {
      return queue.items[queue.currentIndex + 1];
    }
    return null;
  }

  void _openNowPlayingSheet() {
    NowPlayingSheet.show(
      context,
      builder: (_) {
        return ValueListenableBuilder<RemoteConnectionState>(
          valueListenable: _transport.connectionState,
          builder: (context, connState, _) {
            final isConnected = connState == RemoteConnectionState.connected;
            return ValueListenableBuilder<TvCapabilities>(
              valueListenable: _transport.capabilities,
              builder: (context, caps, _) {
                return ValueListenableBuilder<QueueSnapshot>(
                  valueListenable: _transport.queueSnapshot,
                  builder: (context, queue, _) {
                    return ValueListenableBuilder<PlaybackSnapshot>(
                      valueListenable: _transport.playbackSnapshot,
                      builder: (context, snap, _) {
                        return ValueListenableBuilder<PairedTv?>(
                          valueListenable: _transport.activeTv,
                          builder: (context, tv, _) {
                            final currentSong = _resolveCurrentSong(queue, snap);
                            final nextSong = _resolveNextSong(queue);
                            final isPlaying =
                                snap.state == LoungePlaybackState.playing ||
                                    snap.state == LoungePlaybackState.buffering;

                            return NowPlayingSheet(
                              currentSong: currentSong,
                              nextSong: nextSong,
                              tvName: tv?.name ?? 'SmartTube TV',
                              isPlaying: isPlaying,
                              isConnected: isConnected,
                              canSetVolume: caps.canSetVolume,
                              positionListenable: _positionNotifier,
                              duration: snap.durationSeconds,
                              volume: snap.volume,
                              onPlayPause: _togglePlayPause,
                              onNext: () => _transport.next(),
                              onPrevious: () => _transport.previous(),
                              onSeekForward: () => _seekRelative(10),
                              onSeekBackward: () => _seekRelative(-10),
                              onSeekTo: _seekTo,
                              onVolumeChanged: (level) =>
                                  _setVolume(level.toDouble()),
                            );
                          },
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Future<void> _switchTv() async {
    await _transport
        .disconnect()
        .timeout(const Duration(milliseconds: 600), onTimeout: () {});
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => const LoungeConnectScreen(autoConnectLastTv: false),
      ),
    );
  }

  void _showSnack(String message, {bool isError = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isError
                  ? Icons.error_outline_rounded
                  : Icons.check_circle_rounded,
              size: 18,
              color: isError ? AppColors.error : AppColors.primaryLight,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: AppColors.surfaceElevated,
        elevation: 6,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: isError
                ? AppColors.error.withValues(alpha: 0.5)
                : AppColors.border,
            width: 1,
          ),
        ),
        duration: const Duration(milliseconds: 1800),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyK, control: true):
            _FocusSearchIntent(),
        SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _FocusSearchIntent(),
        SingleActivator(LogicalKeyboardKey.space): _TogglePlayPauseIntent(),
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekForwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekBackwardIntent(),
        SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
            _NextTrackIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
            _PreviousTrackIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _FocusSearchIntent: CallbackAction<_FocusSearchIntent>(
            onInvoke: (_) {
              _focusSearch();
              return null;
            },
          ),
          _TogglePlayPauseIntent: _PlaybackShortcutAction(
            isAllowed: () => !_isEditingText(),
            onInvokeAction: _togglePlayPause,
          ),
          _SeekForwardIntent: _PlaybackShortcutAction(
            isAllowed: () => !_isEditingText(),
            onInvokeAction: () => _seekRelative(10),
          ),
          _SeekBackwardIntent: _PlaybackShortcutAction(
            isAllowed: () => !_isEditingText(),
            onInvokeAction: () => _seekRelative(-10),
          ),
          _NextTrackIntent: _PlaybackShortcutAction(
            isAllowed: () => !_isEditingText(),
            onInvokeAction: () => _transport.next(),
          ),
          _PreviousTrackIntent: _PlaybackShortcutAction(
            isAllowed: () => !_isEditingText(),
            onInvokeAction: () => _transport.previous(),
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: AppColors.background,
            appBar: _buildAppBar(),
            body: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth >= 800) {
                  return _buildWideLayout();
                }
                return _buildPhoneLayout();
              },
            ),
          ),
        ),
      ),
    );
  }

  PreferredSizeWidget _buildAppBar() {
    return AppBar(
      backgroundColor: AppColors.background,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      toolbarHeight: 58,
      titleSpacing: 16,
      title: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: const Color(0xFF12121A),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border, width: 1),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9),
              child: Image.asset(
                'assets/images/karahome_logo.png',
                fit: BoxFit.cover,
              ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ValueListenableBuilder<PairedTv?>(
                  valueListenable: _transport.activeTv,
                  builder: (context, tv, _) {
                    return Text(
                      tv?.name ?? 'SmartTube TV',
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.25,
                        height: 1.15,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    );
                  },
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    _buildConnectionStatus(),
                    _buildSyncPill(),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 12),
          child: Center(
            child: Material(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                onTap: _switchTv,
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.border, width: 1),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.swap_horiz_rounded,
                        size: 16,
                        color: AppColors.textSecondary,
                      ),
                      SizedBox(width: 5),
                      Text(
                        'Đổi TV',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: ColoredBox(
          color: AppColors.border,
          child: SizedBox(width: double.infinity, height: 1),
        ),
      ),
    );
  }

  Widget _buildConnectionStatus() {
    return ValueListenableBuilder<RemoteConnectionState>(
      valueListenable: _transport.connectionState,
      builder: (context, state, _) {
        final Color color;
        final String label;
        switch (state) {
          case RemoteConnectionState.connected:
            color = AppColors.success;
            label = 'Đã kết nối';
            break;
          case RemoteConnectionState.connecting:
            color = AppColors.warning;
            label = 'Đang nối...';
            break;
          case RemoteConnectionState.tvOffline:
            color = AppColors.error;
            label = 'TV ngoại tuyến';
            break;
          case RemoteConnectionState.error:
            color = AppColors.error;
            label = 'Lỗi kết nối';
            break;
          case RemoteConnectionState.disconnected:
            color = AppColors.textMuted;
            label = 'Chưa kết nối';
            break;
        }

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                color: state == RemoteConnectionState.connected
                    ? AppColors.textSecondary
                    : color,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildSyncPill() {
    return ValueListenableBuilder<QueueSnapshot>(
      valueListenable: _transport.queueSnapshot,
      builder: (context, queue, _) {
        if (queue.peerCount <= 0) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.border, width: 1),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.devices_rounded,
                  color: AppColors.accent,
                  size: 11,
                ),
                const SizedBox(width: 3),
                Text(
                  '${queue.peerCount + 1} máy',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildReconnectBanner() {
    return ValueListenableBuilder<RemoteConnectionState>(
      valueListenable: _transport.connectionState,
      builder: (context, state, _) {
        if (state == RemoteConnectionState.connected) {
          return const SizedBox.shrink();
        }
        final isConnecting = state == RemoteConnectionState.connecting;
        final accentColor = isConnecting ? AppColors.warning : AppColors.error;
        final label = isConnecting
            ? 'Đang kết nối lại TV...'
            : 'Mất kết nối TV';
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: accentColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: accentColor.withValues(alpha: 0.4),
              width: 1,
            ),
          ),
          child: Row(
            children: [
              if (isConnecting)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.warning,
                  ),
                )
              else
                const Icon(
                  Icons.wifi_off_rounded,
                  size: 16,
                  color: AppColors.error,
                ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: accentColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                onPressed: () => unawaited(_transport.ensureConnected()),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.textPrimary,
                  backgroundColor: AppColors.surfaceElevated,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: const BorderSide(color: AppColors.border, width: 1),
                  ),
                ),
                child: const Text(
                  'Kết nối lại',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPhoneLayout() {
    final bool showingSuggestions = _showSuggestions && _suggestions.isNotEmpty;

    return SafeArea(
      top: false,
      child: Column(
        children: [
          _buildReconnectBanner(),
          SearchBarWidget(
            controller: _searchController,
            focusNode: _searchFocusNode,
            onSearch: _handleSearch,
            onQueryChanged: _onQueryChanged,
            initialKaraokeMode: _currentKaraokeMode,
          ),
          _buildSegmentedSwitcher(),
          Expanded(
            child: IndexedStack(
              index: _phoneTabIndex,
              children: [
                showingSuggestions
                    ? _buildSuggestionsList(floating: false)
                    : _buildSearchResults(),
                _buildQueueList(),
              ],
            ),
          ),
          _buildMiniPlayerDock(),
        ],
      ),
    );
  }

  Widget _buildSegmentedSwitcher() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
      child: ValueListenableBuilder<QueueSnapshot>(
        valueListenable: _transport.queueSnapshot,
        builder: (context, queue, _) {
          return Container(
            height: 40,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border, width: 1),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _buildSegmentItem(
                    label: 'Tìm bài',
                    isSelected: _phoneTabIndex == 0,
                    onTap: () => _setPhoneTab(0),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: _buildSegmentItem(
                    label: 'Hàng đợi · ${queue.items.length}',
                    isSelected: _phoneTabIndex == 1,
                    onTap: () => _setPhoneTab(1),
                    showAccentDot: queue.items.isNotEmpty && _phoneTabIndex != 1,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildSegmentItem({
    required String label,
    required bool isSelected,
    required VoidCallback onTap,
    bool showAccentDot = false,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: isSelected
                ? AppColors.primary.withValues(alpha: 0.16)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
            border: isSelected
                ? Border.all(
                    color: AppColors.primary.withValues(alpha: 0.55),
                    width: 1,
                  )
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: isSelected
                      ? AppColors.primaryLight
                      : AppColors.textSecondary,
                  fontSize: 13,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  letterSpacing: -0.1,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              if (showAccentDot) ...[
                const SizedBox(width: 6),
                Container(
                  width: 5.5,
                  height: 5.5,
                  decoration: const BoxDecoration(
                    color: AppColors.accent,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildWideLayout() {
    final bool showingSuggestions = _showSuggestions && _suggestions.isNotEmpty;

    return Row(
      children: [
        Expanded(
          flex: 56,
          child: Column(
            children: [
              _buildReconnectBanner(),
              SearchBarWidget(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onSearch: _handleSearch,
                onQueryChanged: _onQueryChanged,
                initialKaraokeMode: _currentKaraokeMode,
              ),
              Expanded(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: NotificationListener<ScrollStartNotification>(
                        onNotification: (_) {
                          if (_showSuggestions) {
                            _hideSuggestions();
                          }
                          return false;
                        },
                        child: _buildSearchResults(),
                      ),
                    ),
                    if (showingSuggestions)
                      Positioned(
                        top: 2,
                        left: 16,
                        right: 16,
                        child: _buildSuggestionsList(floating: true),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const VerticalDivider(
          width: 1,
          thickness: 1,
          color: AppColors.border,
        ),
        Expanded(
          flex: 44,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                decoration: const BoxDecoration(
                  color: AppColors.background,
                  border: Border(
                    bottom: BorderSide(color: AppColors.border, width: 1),
                  ),
                ),
                child: ValueListenableBuilder<QueueSnapshot>(
                  valueListenable: _transport.queueSnapshot,
                  builder: (context, queue, _) {
                    return Row(
                      children: [
                        const Icon(
                          Icons.queue_music_rounded,
                          color: AppColors.accent,
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          'Hàng đợi (${queue.items.length})',
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const Spacer(),
                        if (queue.hasDeferredReorder)
                          const Tooltip(
                            message:
                                'Thứ tự sẽ đồng bộ khi bài hiện tại chuyển tiếp',
                            child: Icon(
                              Icons.schedule_rounded,
                              size: 16,
                              color: AppColors.warning,
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              Expanded(child: _buildQueueList()),
              _buildWidePlaybackControls(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSuggestionsList({required bool floating}) {
    final card = Container(
      decoration: BoxDecoration(
        color: floating ? AppColors.surfaceElevated : AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.border, width: 1),
        boxShadow: floating
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.52),
                  blurRadius: 22,
                  offset: const Offset(0, 10),
                ),
              ]
            : null,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.symmetric(vertical: 4),
          physics: floating
              ? const NeverScrollableScrollPhysics()
              : const BouncingScrollPhysics(),
          itemCount: _suggestions.length,
          separatorBuilder: (_, __) => const Divider(
            height: 1,
            thickness: 1,
            indent: 46,
            endIndent: 12,
            color: AppColors.border,
          ),
          itemBuilder: (context, index) {
            final suggestion = _suggestions[index];
            return Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _selectSuggestion(suggestion),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.search_rounded,
                        size: 18,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          suggestion,
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        onPressed: () => _fillSuggestion(suggestion),
                        icon: const Icon(
                          Icons.north_west_rounded,
                          size: 17,
                          color: AppColors.textMuted,
                        ),
                        tooltip: 'Điền vào ô tìm kiếm',
                        splashRadius: 18,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(
                          minWidth: 34,
                          minHeight: 34,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );

    if (floating) return card;

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
      child: card,
    );
  }

  Widget _buildSearchResults() {
    return ValueListenableBuilder<TvCapabilities>(
      valueListenable: _transport.capabilities,
      builder: (context, caps, _) {
        return SearchResultsWidget(
          results: _searchResults,
          state: _searchState,
          recentSearches: _recentSearches,
          onTapSuggestion: _selectSuggestion,
          onAddToQueue: _addToQueue,
          onPlayNext: caps.canInsertVideo ? _playNext : null,
          onPlayNow: _playNow,
        );
      },
    );
  }

  Widget _buildQueueList() {
    return ValueListenableBuilder<QueueSnapshot>(
      valueListenable: _transport.queueSnapshot,
      builder: (context, queue, _) {
        return QueueListWidget(
          queue: queue.items,
          currentIndex: queue.currentIndex,
          onReorder: _transport.reorder,
          onRemove: _transport.removeAt,
          onTapSong: _transport.jumpToIndex,
        );
      },
    );
  }

  Widget _buildMiniPlayerDock() {
    return ValueListenableBuilder<RemoteConnectionState>(
      valueListenable: _transport.connectionState,
      builder: (context, connState, _) {
        final isConnected = connState == RemoteConnectionState.connected;
        return ValueListenableBuilder<QueueSnapshot>(
          valueListenable: _transport.queueSnapshot,
          builder: (context, queue, _) {
            return ValueListenableBuilder<PlaybackSnapshot>(
              valueListenable: _transport.playbackSnapshot,
              builder: (context, snap, _) {
                final currentSong = _resolveCurrentSong(queue, snap);
                final isPlaying = snap.state == LoungePlaybackState.playing ||
                    snap.state == LoungePlaybackState.buffering;

                return ValueListenableBuilder<double>(
                  valueListenable: _positionNotifier,
                  builder: (context, position, _) {
                    return MiniPlayerDock(
                      currentSong: currentSong,
                      isPlaying: isPlaying,
                      isConnected: isConnected,
                      position: position,
                      duration: snap.durationSeconds,
                      onPlayPause: _togglePlayPause,
                      onNext: () => _transport.next(),
                      onTapExpand: _openNowPlayingSheet,
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildWidePlaybackControls() {
    return ValueListenableBuilder<RemoteConnectionState>(
      valueListenable: _transport.connectionState,
      builder: (context, connState, _) {
        final isConnected = connState == RemoteConnectionState.connected;
        return ValueListenableBuilder<TvCapabilities>(
          valueListenable: _transport.capabilities,
          builder: (context, caps, _) {
            return ValueListenableBuilder<QueueSnapshot>(
              valueListenable: _transport.queueSnapshot,
              builder: (context, queue, _) {
                return ValueListenableBuilder<PlaybackSnapshot>(
                  valueListenable: _transport.playbackSnapshot,
                  builder: (context, snap, _) {
                    final currentSong = _resolveCurrentSong(queue, snap);
                    final isPlaying =
                        snap.state == LoungePlaybackState.playing ||
                            snap.state == LoungePlaybackState.buffering;

                    return ValueListenableBuilder<double>(
                      valueListenable: _positionNotifier,
                      builder: (context, position, _) {
                        return PlaybackControls(
                          currentSong: currentSong,
                          isPlaying: isPlaying,
                          isConnected: isConnected,
                          position: position,
                          duration: snap.durationSeconds,
                          volume: snap.volume,
                          onPlayPause: _togglePlayPause,
                          onNext: () => _transport.next(),
                          onPrevious: () => _transport.previous(),
                          onSeekForward: () => _seekRelative(10),
                          onSeekBackward: () => _seekRelative(-10),
                          onSeekTo: _seekTo,
                          onVolumeUp: caps.canSetVolume
                              ? () => _adjustVolume(5)
                              : () {},
                          onVolumeDown: caps.canSetVolume
                              ? () => _adjustVolume(-5)
                              : () {},
                          onVolumeChanged:
                              caps.canSetVolume ? _setVolume : (_) {},
                        );
                      },
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

class _FocusSearchIntent extends Intent {
  const _FocusSearchIntent();
}

class _TogglePlayPauseIntent extends Intent {
  const _TogglePlayPauseIntent();
}

class _SeekForwardIntent extends Intent {
  const _SeekForwardIntent();
}

class _SeekBackwardIntent extends Intent {
  const _SeekBackwardIntent();
}

class _NextTrackIntent extends Intent {
  const _NextTrackIntent();
}

class _PreviousTrackIntent extends Intent {
  const _PreviousTrackIntent();
}

class _PlaybackShortcutAction extends Action<Intent> {
  _PlaybackShortcutAction({
    required this.isAllowed,
    required this.onInvokeAction,
  });

  final bool Function() isAllowed;
  final VoidCallback onInvokeAction;

  @override
  bool isEnabled(Intent intent) => isAllowed();

  @override
  Object? invoke(Intent intent) {
    onInvokeAction();
    return null;
  }
}
