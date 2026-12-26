import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../core/constants/app_colors.dart';
import '../../lounge/lounge_models.dart';
import '../../lounge/lounge_parser.dart';
import '../services/remote_transport.dart';
import 'lounge_control_screen.dart';

class LoungeConnectScreen extends StatefulWidget {
  const LoungeConnectScreen({
    super.key,
    this.autoConnectLastTv = false,
    this.onLegacyLanConnect,
    this.onOpenLegacyModes,
    this.onOpenTvHub,
  });

  final bool autoConnectLastTv;
  final VoidCallback? onLegacyLanConnect;
  final VoidCallback? onOpenLegacyModes;
  final VoidCallback? onOpenTvHub;

  @override
  State<LoungeConnectScreen> createState() => _LoungeConnectScreenState();
}

class _LoungeConnectScreenState extends State<LoungeConnectScreen> {
  final TextEditingController _codeController = TextEditingController();
  final FocusNode _codeFocusNode = FocusNode();

  late final RemoteTransport _transport;
  bool _listenerAttached = false;

  final Map<String, bool?> _onlineStatus = {};
  final Set<String> _checkingIds = {};

  bool _isPairing = false;
  bool _isAutoConnecting = false;
  bool _isScanningNearby = false;
  bool _autoConnectCancelled = false;
  bool _autoConnectStarted = false;
  bool _manualPairExpanded = false;
  String? _connectingScreenId;
  String? _autoConnectTvName;
  String? _codeValidationError;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _codeController.addListener(_handleCodeChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_listenerAttached) {
      _transport = Provider.of<RemoteTransport>(context, listen: false);
      _transport.savedTvs.addListener(_handleSavedTvsChanged);
      _listenerAttached = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _bootstrap();
      });
    }
  }

  @override
  void dispose() {
    if (_listenerAttached) {
      _transport.savedTvs.removeListener(_handleSavedTvsChanged);
    }
    _codeController.removeListener(_handleCodeChanged);
    _codeController.dispose();
    _codeFocusNode.dispose();
    super.dispose();
  }

  List<PairedTv> _sortedTvs(List<PairedTv> tvs) {
    final sorted = List<PairedTv>.from(tvs);
    sorted.sort((a, b) => b.lastConnectedAt.compareTo(a.lastConnectedAt));
    return sorted;
  }

  Future<void> _bootstrap() async {
    List<PairedTv> tvs = _transport.savedTvs.value;
    if (tvs.isEmpty) {
      try {
        tvs = await _transport.loadSavedTvs();
      } catch (_) {
        tvs = _transport.savedTvs.value;
      }
    }
    if (!mounted) return;

    final sorted = _sortedTvs(tvs);

    // Always scan Wi-Fi simultaneously when no saved TV exists.
    if (sorted.isEmpty) {
      await _scanNearbyTvs();
      if (!mounted) return;
      if (_transport.discoveredTvs.value.isEmpty) {
        setState(() => _manualPairExpanded = true);
      }
      return;
    }

    if (widget.autoConnectLastTv &&
        !_autoConnectStarted &&
        !_autoConnectCancelled &&
        sorted.isNotEmpty) {
      _autoConnectStarted = true;
      PairedTv target = sorted.first;
      if (!target.hasHub) {
        await _scanNearbyTvs();
        if (!mounted || _autoConnectCancelled) return;
        final refreshed = _sortedTvs(_transport.savedTvs.value);
        target = refreshed.isNotEmpty ? refreshed.first : sorted.first;
      }
      final ok = await _startAutoConnect(target);
      if (!ok && mounted && !_autoConnectCancelled) {
        _checkMissingStatuses(_sortedTvs(_transport.savedTvs.value));
        _scanNearbyTvs();
      }
      return;
    }

    _checkMissingStatuses(sorted);
    _scanNearbyTvs();
  }

  Future<void> _scanNearbyTvs() async {
    if (_isScanningNearby || !mounted) return;
    setState(() => _isScanningNearby = true);
    try {
      await _transport.scanNearbyTvs();
    } catch (_) {
      // Ignore scan errors gracefully.
    }
    if (mounted) {
      setState(() => _isScanningNearby = false);
    }
  }

  Future<void> _connectDiscoveredTv(PairedTv tv) async {
    if (_isBusy) return;
    setState(() {
      _connectingScreenId = tv.screenId;
      _errorMessage = null;
    });

    bool ok = false;
    try {
      ok = await _transport.connectDiscoveredTv(tv);
    } catch (e) {
      ok = false;
      if (mounted) {
        setState(() {
          _errorMessage = _formatError(
            e,
            fallback: 'Không thể kết nối tới "${tv.name}".',
          );
        });
      }
    }

    if (!mounted) return;
    if (ok) {
      _navigateToControl();
      return;
    }

    setState(() {
      _connectingScreenId = null;
      _errorMessage ??= _friendlyConnectionError(
        fallback:
            'Không thể kết nối nhanh tới "${tv.name}". Hãy kiểm tra SmartTube trên TV.',
      );
    });
  }

  void _handleSavedTvsChanged() {
    if (!mounted) return;
    _checkMissingStatuses(_sortedTvs(_transport.savedTvs.value));
  }

  void _checkMissingStatuses(List<PairedTv> tvs, {bool force = false}) {
    final activeIds = tvs.map((t) => t.screenId).toSet();
    _onlineStatus.removeWhere((id, _) => !activeIds.contains(id));

    for (final tv in tvs) {
      if (_checkingIds.contains(tv.screenId)) continue;
      if (!force && _onlineStatus.containsKey(tv.screenId)) continue;
      _checkSingleTvOnline(tv);
    }
  }

  Future<void> _checkSingleTvOnline(PairedTv tv) async {
    _checkingIds.add(tv.screenId);
    if (mounted) {
      setState(() {
        _onlineStatus[tv.screenId] = null;
      });
    }

    bool online = false;
    try {
      online = await _transport.checkTvOnline(tv);
    } catch (_) {
      online = false;
    } finally {
      _checkingIds.remove(tv.screenId);
    }

    if (!mounted) return;
    if (_transport.savedTvs.value.any((t) => t.screenId == tv.screenId)) {
      setState(() {
        _onlineStatus[tv.screenId] = online;
      });
    }
  }

  void _handleCodeChanged() {
    if (_codeValidationError != null && _codeController.text.isNotEmpty) {
      final sanitized = sanitizeTvCode(_codeController.text);
      if (sanitized != null || _digitsOnly(_codeController.text).length < 12) {
        setState(() {
          _codeValidationError = null;
        });
      }
    } else if (mounted) {
      setState(() {});
    }
  }

  String _digitsOnly(String raw) => raw.replaceAll(RegExp(r'\D'), '');

  Future<bool> _startAutoConnect(PairedTv tv) async {
    setState(() {
      _isAutoConnecting = true;
      _autoConnectTvName = tv.name;
      _connectingScreenId = tv.screenId;
      _errorMessage = null;
    });

    bool ok = false;
    try {
      ok = await _transport.connect(tv);
    } catch (e) {
      ok = false;
      if (mounted && !_autoConnectCancelled) {
        setState(() {
          _errorMessage = _formatError(
            e,
            fallback: 'Không thể tự động kết nối tới "${tv.name}".',
          );
        });
      }
    }

    if (!mounted) return false;

    if (_autoConnectCancelled) {
      setState(() {
        _isAutoConnecting = false;
        _connectingScreenId = null;
        _autoConnectTvName = null;
      });
      return false;
    }

    if (ok) {
      _navigateToControl();
      return true;
    }

    setState(() {
      _isAutoConnecting = false;
      _connectingScreenId = null;
      _autoConnectTvName = null;
      _errorMessage ??= _friendlyConnectionError(
        fallback:
            'Không thể kết nối tới "${tv.name}". Hãy kiểm tra TV đang mở SmartTube/YouTube.',
      );
    });
    return false;
  }

  void _cancelAutoConnect() {
    _autoConnectCancelled = true;
    setState(() {
      _isAutoConnecting = false;
      _connectingScreenId = null;
      _autoConnectTvName = null;
    });
    _transport.disconnect().catchError((_) {});
  }

  Future<void> _connectToTv(PairedTv tv) async {
    if (_isBusy) return;

    setState(() {
      _connectingScreenId = tv.screenId;
      _errorMessage = null;
      _autoConnectCancelled = false;
    });

    bool ok = false;
    try {
      ok = await _transport.connect(tv);
    } catch (e) {
      ok = false;
      if (mounted) {
        setState(() {
          _errorMessage = _formatError(
            e,
            fallback: 'Không thể kết nối tới "${tv.name}".',
          );
        });
      }
    }

    if (!mounted) return;

    if (ok) {
      _navigateToControl();
      return;
    }

    setState(() {
      _connectingScreenId = null;
      _errorMessage ??= _friendlyConnectionError(
        fallback: 'TV "${tv.name}" hiện đang ngoại tuyến hoặc không phản hồi.',
      );
    });
  }

  Future<void> _pairAndConnect() async {
    if (_isBusy) return;

    final raw = _codeController.text;
    final sanitized = sanitizeTvCode(raw);
    if (sanitized == null) {
      setState(() {
        _codeValidationError = 'Vui lòng nhập đủ 12 chữ số mã TV.';
        _errorMessage = null;
      });
      _codeFocusNode.requestFocus();
      return;
    }

    FocusScope.of(context).unfocus();
    setState(() {
      _isPairing = true;
      _codeValidationError = null;
      _errorMessage = null;
    });

    PairedTv? tv;
    try {
      tv = await _transport.pairWithCode(sanitized);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPairing = false;
        _errorMessage = _formatError(
          e,
          fallback:
              'Ghép nối thất bại. Hãy kiểm tra lại mã 12 số trên TV và thử lại.',
        );
      });
      return;
    }

    if (!mounted) return;
    setState(() {
      _connectingScreenId = tv!.screenId;
    });

    bool ok = false;
    try {
      ok = await _transport.connect(tv);
    } catch (e) {
      ok = false;
      if (mounted) {
        setState(() {
          _errorMessage = _formatError(
            e,
            fallback:
                'Đã lưu TV "${tv!.name}" nhưng chưa thể kết nối. Vui lòng thử lại.',
          );
        });
      }
    }

    if (!mounted) return;

    if (ok) {
      _navigateToControl();
      return;
    }

    setState(() {
      _isPairing = false;
      _connectingScreenId = null;
      _errorMessage ??= _friendlyConnectionError(
        fallback:
            'Đã ghép nối nhưng TV "${tv!.name}" chưa phản hồi. Hãy thử bấm Kết nối.',
      );
    });
  }

  Future<void> _confirmDeleteTv(PairedTv tv) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          backgroundColor: AppColors.surfaceElevated,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: const BorderSide(color: AppColors.border, width: 1),
          ),
          title: const Text(
            'Xóa TV đã lưu?',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 17,
            ),
          ),
          content: Text(
            'Bạn có muốn xóa "${tv.name}" khỏi danh sách? Lần sau sẽ cần nhập lại mã 12 số.',
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13.5,
              height: 1.4,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text(
                'Hủy',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text(
                'Xóa',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        );
      },
    );

    if (confirmed != true || !mounted) return;

    try {
      await _transport.removeSavedTv(tv.screenId);
      if (mounted) {
        setState(() {
          _onlineStatus.remove(tv.screenId);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = _formatError(e, fallback: 'Không thể xóa TV đã lưu.');
        });
      }
    }
  }

  void _navigateToControl() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoungeControlScreen()),
    );
  }

  bool get _isBusy =>
      _isPairing || _isAutoConnecting || _connectingScreenId != null;

  String _friendlyConnectionError({required String fallback}) {
    final raw = _transport.connectionError.value;
    if (raw == null || raw.trim().isEmpty) return fallback;
    return _cleanErrorMessage(raw);
  }

  String _formatError(Object error, {required String fallback}) {
    final cleaned = _cleanErrorMessage(error.toString());
    return cleaned.isEmpty ? fallback : cleaned;
  }

  String _cleanErrorMessage(String raw) {
    var cleaned = raw.trim();
    final loungeMatch = RegExp(r'^LoungeException\((.+?)(?:,\s*status=\d+)?\)$')
        .firstMatch(cleaned);
    if (loungeMatch != null && loungeMatch.group(1) != null) {
      cleaned = loungeMatch.group(1)!.trim();
    }
    return cleaned
        .replaceFirst(RegExp(r'^Exception:\s*'), '')
        .replaceFirst(RegExp(r'^StateError:\s*'), '')
        .trim();
  }

  @override
  Widget build(BuildContext context) {
    final digitCount = _digitsOnly(_codeController.text).length;
    final hasFooterLinks = widget.onOpenTvHub != null ||
        widget.onLegacyLanConnect != null ||
        widget.onOpenLegacyModes != null;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(context),
                  const SizedBox(height: 24),
                  if (_isAutoConnecting) ...[
                    _buildAutoConnectBanner(),
                    const SizedBox(height: 16),
                  ],
                  if (_errorMessage != null) ...[
                    _buildErrorBanner(_errorMessage!),
                    const SizedBox(height: 16),
                  ],
                  _buildSavedTvsSection(),
                  _buildDiscoveredTvsSection(),
                  _buildCollapsiblePairCard(digitCount),
                  if (hasFooterLinks) ...[
                    const SizedBox(height: 24),
                    const Divider(
                      height: 1,
                      thickness: 1,
                      color: AppColors.border,
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (widget.onOpenTvHub != null)
                          TextButton.icon(
                            onPressed: _isBusy ? null : widget.onOpenTvHub,
                            icon: const Icon(
                              Icons.router_rounded,
                              size: 15,
                              color: AppColors.textSecondary,
                            ),
                            label: const Text(
                              'Dùng thiết bị này làm TV Hub',
                              style: TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        if (widget.onLegacyLanConnect != null)
                          TextButton.icon(
                            onPressed:
                                _isBusy ? null : widget.onLegacyLanConnect,
                            icon: const Icon(
                              Icons.settings_ethernet_rounded,
                              size: 15,
                              color: AppColors.textMuted,
                            ),
                            label: const Text(
                              'Kết nối IP cũ',
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        if (widget.onOpenLegacyModes != null)
                          TextButton.icon(
                            onPressed:
                                _isBusy ? null : widget.onOpenLegacyModes,
                            icon: const Icon(
                              Icons.tune_rounded,
                              size: 15,
                              color: AppColors.textMuted,
                            ),
                            label: const Text(
                              'Chế độ TV cũ',
                              style: TextStyle(
                                color: AppColors.textMuted,
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final canPop = Navigator.of(context).canPop();
    return Row(
      children: [
        if (canPop) ...[
          IconButton(
            onPressed: _isBusy ? null : () => Navigator.of(context).pop(),
            icon: const Icon(
              Icons.arrow_back_rounded,
              color: AppColors.textPrimary,
            ),
            tooltip: 'Quay lại',
          ),
          const SizedBox(width: 4),
        ],
        Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: const Color(0xFF12121A),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border, width: 1),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: Image.asset(
              'assets/images/karahome_logo.png',
              fit: BoxFit.cover,
            ),
          ),
        ),
        const SizedBox(width: 14),
        const Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'KaraHome',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                ),
              ),
              SizedBox(height: 2),
              Text(
                'Kết nối SmartTube TV',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAutoConnectBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.45),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.primary),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              'Đang kết nối tới ${_autoConnectTvName ?? 'TV gần nhất'}...',
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: _cancelAutoConnect,
            style: TextButton.styleFrom(
              foregroundColor: AppColors.primaryLight,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              visualDensity: VisualDensity.compact,
            ),
            child: const Text(
              'Hủy',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildErrorBanner(String message) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: AppColors.error.withValues(alpha: 0.4),
          width: 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppColors.error,
            size: 19,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFFFCA5A5),
                fontSize: 13,
                height: 1.4,
              ),
            ),
          ),
          IconButton(
            onPressed: () => setState(() => _errorMessage = null),
            icon: const Icon(
              Icons.close_rounded,
              color: AppColors.textMuted,
              size: 18,
            ),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      ),
    );
  }

  Widget _buildSavedTvsSection() {
    return ValueListenableBuilder<List<PairedTv>>(
      valueListenable: _transport.savedTvs,
      builder: (context, tvs, _) {
        if (tvs.isEmpty) return const SizedBox.shrink();
        final sorted = _sortedTvs(tvs);
        return Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'TV đã lưu',
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.1,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _isBusy
                        ? null
                        : () => _checkMissingStatuses(sorted, force: true),
                    icon: const Icon(Icons.refresh_rounded, size: 15),
                    label:
                        const Text('Kiểm tra', style: TextStyle(fontSize: 12)),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ...sorted.map(
                (tv) => Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: _buildSavedTvCard(tv),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSavedTvCard(PairedTv tv) {
    final online = _onlineStatus[tv.screenId];
    final isConnectingThis = _connectingScreenId == tv.screenId;

    final Color dotColor;
    final String statusLabel;
    if (online == null) {
      dotColor = AppColors.textMuted;
      statusLabel = 'Đang kiểm tra...';
    } else if (online) {
      dotColor = AppColors.success;
      statusLabel = 'Trực tuyến';
    } else {
      dotColor = AppColors.warning;
      statusLabel = 'Ngoại tuyến';
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isConnectingThis
              ? AppColors.primary.withValues(alpha: 0.7)
              : AppColors.border,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: AppColors.surfaceElevated,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: AppColors.border, width: 1),
            ),
            child: const Icon(
              Icons.tv_rounded,
              color: AppColors.accent,
              size: 21,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tv.name,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.15,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: dotColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      statusLabel,
                      style: TextStyle(
                        color: online == true
                            ? AppColors.success
                            : AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: _isBusy ? null : () => _connectToTv(tv),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: Colors.white,
              disabledBackgroundColor: AppColors.surfaceLight,
              disabledForegroundColor: AppColors.textMuted,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              elevation: 0,
            ),
            child: isConnectingThis
                ? const SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    'Kết nối',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                  ),
          ),
          const SizedBox(width: 2),
          IconButton(
            onPressed: _isBusy ? null : () => _confirmDeleteTv(tv),
            icon: const Icon(
              Icons.delete_outline_rounded,
              color: AppColors.textMuted,
              size: 19,
            ),
            tooltip: 'Xóa TV',
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _buildDiscoveredTvsSection() {
    return ValueListenableBuilder<List<PairedTv>>(
      valueListenable: _transport.discoveredTvs,
      builder: (context, tvs, _) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Row(
                      children: [
                        Icon(
                          Icons.wifi_find_rounded,
                          color: AppColors.success,
                          size: 17,
                        ),
                        SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            'TV trong Wi-Fi',
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.1,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed:
                        (_isBusy || _isScanningNearby) ? null : _scanNearbyTvs,
                    icon: _isScanningNearby
                        ? const SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.primary,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 15),
                    label: Text(
                      _isScanningNearby ? 'Đang quét...' : 'Quét lại',
                      style: const TextStyle(fontSize: 12),
                    ),
                    style: TextButton.styleFrom(
                      foregroundColor: AppColors.textSecondary,
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (tvs.isEmpty)
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.border, width: 1),
                  ),
                  child: Text(
                    _isScanningNearby
                        ? 'Đang tìm TV Hub hoặc máy đã ghép nối cùng mạng Wi-Fi...'
                        : 'Chưa thấy TV Hub nào trên Wi-Fi này. Bạn có thể ghép nối bằng mã 12 số bên dưới.',
                    style: const TextStyle(
                      color: AppColors.textMuted,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
                )
              else
                ...tvs.map((tv) {
                  final isConnectingThis = _connectingScreenId == tv.screenId;
                  final badgeLabel = tv.hasHub
                      ? 'Trực tiếp qua Wi-Fi · Không cần mã'
                      : '1 chạm · Không cần nhập mã TV';

                  return Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isConnectingThis
                              ? AppColors.success
                              : AppColors.success.withValues(alpha: 0.45),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 42,
                            height: 42,
                            decoration: BoxDecoration(
                              color: AppColors.success.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(11),
                              border: Border.all(
                                color: AppColors.success.withValues(alpha: 0.35),
                                width: 1,
                              ),
                            ),
                            child: Icon(
                              tv.hasHub ? Icons.router_rounded : Icons.tv_rounded,
                              color: AppColors.success,
                              size: 21,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  tv.name,
                                  style: const TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.15,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 3),
                                Row(
                                  children: [
                                    Container(
                                      width: 6.5,
                                      height: 6.5,
                                      decoration: const BoxDecoration(
                                        color: AppColors.success,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        badgeLabel,
                                        style: const TextStyle(
                                          color: AppColors.success,
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w500,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            onPressed: _isBusy
                                ? null
                                : () => _connectDiscoveredTv(tv),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.primary,
                              foregroundColor: Colors.white,
                              disabledBackgroundColor: AppColors.surfaceLight,
                              disabledForegroundColor: AppColors.textMuted,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                              elevation: 0,
                            ),
                            child: isConnectingThis
                                ? const SizedBox(
                                    width: 15,
                                    height: 15,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Text(
                                    'Kết nối',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCollapsiblePairCard(int digitCount) {
    return ValueListenableBuilder<List<PairedTv>>(
      valueListenable: _transport.savedTvs,
      builder: (context, saved, _) {
        return ValueListenableBuilder<List<PairedTv>>(
          valueListenable: _transport.discoveredTvs,
          builder: (context, discovered, _) {
            final hasAnyTv = saved.isNotEmpty || discovered.isNotEmpty;
            if (!hasAnyTv || _manualPairExpanded) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildPairNewTvCard(digitCount),
                  if (hasAnyTv)
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () =>
                            setState(() => _manualPairExpanded = false),
                        child: const Text(
                          'Ẩn mục nhập mã 12 số',
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                ],
              );
            }

            return OutlinedButton.icon(
              onPressed: _isBusy
                  ? null
                  : () => setState(() => _manualPairExpanded = true),
              icon: const Icon(Icons.add_link_rounded, size: 17),
              label: const Text(
                'Thêm TV mới bằng mã 12 số',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textSecondary,
                backgroundColor: AppColors.surface,
                side: const BorderSide(color: AppColors.border, width: 1),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildPairNewTvCard(int digitCount) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(
                Icons.add_link_rounded,
                color: AppColors.primaryLight,
                size: 20,
              ),
              SizedBox(width: 8),
              Text(
                'Ghép nối bằng mã TV',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildInstructionStep(
            '1',
            const [
              TextSpan(text: 'Mở '),
              TextSpan(
                text: 'SmartTube',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              TextSpan(text: ' (hoặc YouTube) trên TV.'),
            ],
          ),
          const SizedBox(height: 8),
          _buildInstructionStep(
            '2',
            const [
              TextSpan(text: 'Vào '),
              TextSpan(
                text: 'Cài đặt → Liên kết bằng mã TV',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              TextSpan(text: ' ('),
              TextSpan(
                text: 'Link with TV code',
                style: TextStyle(fontStyle: FontStyle.italic),
              ),
              TextSpan(text: ').'),
            ],
          ),
          const SizedBox(height: 8),
          _buildInstructionStep(
            '3',
            const [
              TextSpan(text: 'Nhập '),
              TextSpan(
                text: '12 chữ số',
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
              TextSpan(text: ' bên dưới (chỉ cần 1 lần duy nhất).'),
            ],
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _codeController,
            focusNode: _codeFocusNode,
            enabled: !_isBusy,
            keyboardType: TextInputType.number,
            textAlign: TextAlign.center,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _pairAndConnect(),
            inputFormatters: const [_TvCodeInputFormatter()],
            cursorColor: AppColors.primary,
            style: const TextStyle(
              color: AppColors.textPrimary,
              fontSize: 20,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.4,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
            decoration: InputDecoration(
              hintText: '000 - 000 - 000 - 000',
              hintStyle: TextStyle(
                color: AppColors.textMuted.withValues(alpha: 0.7),
                fontSize: 19,
                fontWeight: FontWeight.w500,
                letterSpacing: 1.4,
              ),
              filled: true,
              fillColor: AppColors.background,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 16,
              ),
              errorText: _codeValidationError,
              errorStyle:
                  const TextStyle(color: AppColors.error, fontSize: 12.5),
              helperText: '$digitCount / 12 chữ số',
              helperStyle: TextStyle(
                color:
                    digitCount == 12 ? AppColors.success : AppColors.textMuted,
                fontSize: 12,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: const BorderSide(color: AppColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: BorderSide(
                  color: digitCount == 12
                      ? AppColors.success.withValues(alpha: 0.7)
                      : AppColors.border,
                ),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide:
                    const BorderSide(color: AppColors.primary, width: 1.6),
              ),
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(13),
                borderSide: const BorderSide(color: AppColors.error),
              ),
              suffixIcon: _codeController.text.isNotEmpty
                  ? IconButton(
                      onPressed: _isBusy ? null : () => _codeController.clear(),
                      icon: const Icon(
                        Icons.close_rounded,
                        color: AppColors.textMuted,
                        size: 19,
                      ),
                      tooltip: 'Xóa mã',
                    )
                  : null,
            ),
          ),
          const SizedBox(height: 18),
          SizedBox(
            height: 48,
            child: ElevatedButton.icon(
              onPressed: _isBusy ? null : _pairAndConnect,
              icon: _isPairing
                  ? const SizedBox(
                      width: 17,
                      height: 17,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.link_rounded, size: 19),
              label: Text(
                _isPairing ? 'Đang ghép nối...' : 'Ghép nối & Kết nối',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                disabledBackgroundColor: AppColors.surfaceLight,
                disabledForegroundColor: AppColors.textMuted,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(13),
                ),
                elevation: 0,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInstructionStep(String number, List<InlineSpan> spans) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 21,
          height: 21,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.16),
            shape: BoxShape.circle,
            border: Border.all(
              color: AppColors.primary.withValues(alpha: 0.35),
              width: 1,
            ),
          ),
          child: Text(
            number,
            style: const TextStyle(
              color: AppColors.primaryLight,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
                height: 1.4,
              ),
              children: spans,
            ),
          ),
        ),
      ],
    );
  }
}

/// Formats any pasted or typed TV pairing code into `000 - 000 - 000 - 000`.
class _TvCodeInputFormatter extends TextInputFormatter {
  const _TvCodeInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    final clipped = digits.length > 12 ? digits.substring(0, 12) : digits;

    final rawCursor = newValue.selection.end.clamp(0, newValue.text.length);
    final digitsBeforeCursor = newValue.text
        .substring(0, rawCursor)
        .replaceAll(RegExp(r'\D'), '')
        .length
        .clamp(0, clipped.length);

    final formatted = _formatDigits(clipped);
    final newCursor = _cursorOffsetForDigits(formatted, digitsBeforeCursor);

    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: newCursor),
    );
  }

  static String _formatDigits(String digits) {
    final buffer = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && i % 3 == 0) {
        buffer.write(' - ');
      }
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }

  static int _cursorOffsetForDigits(String formatted, int digitCount) {
    if (digitCount <= 0) return 0;
    var seen = 0;
    for (var i = 0; i < formatted.length; i++) {
      final code = formatted.codeUnitAt(i);
      if (code >= 48 && code <= 57) {
        seen++;
        if (seen == digitCount) {
          return i + 1;
        }
      }
    }
    return formatted.length;
  }
}
