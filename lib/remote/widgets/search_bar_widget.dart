import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_strings.dart';

class SearchBarWidget extends StatefulWidget {
  final Function(String keyword, bool karaokeMode) onSearch;
  final FocusNode? focusNode;
  final String? initialQuery;
  final TextEditingController? controller;
  final ValueChanged<String>? onQueryChanged;
  final bool initialKaraokeMode;

  const SearchBarWidget({
    super.key,
    required this.onSearch,
    this.focusNode,
    this.initialQuery,
    this.controller,
    this.onQueryChanged,
    this.initialKaraokeMode = true,
  });

  @override
  State<SearchBarWidget> createState() => _SearchBarWidgetState();
}

class _SearchBarWidgetState extends State<SearchBarWidget> {
  late TextEditingController _controller;
  late bool _ownsController;
  late FocusNode _focusNode;
  late bool _ownsFocusNode;

  late bool _isKaraokeMode;
  bool _hasText = false;
  bool _isFocused = false;
  String _lastText = '';
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _isKaraokeMode = widget.initialKaraokeMode;

    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      _controller = TextEditingController(text: widget.initialQuery ?? '');
      _ownsController = true;
    }

    if (widget.focusNode != null) {
      _focusNode = widget.focusNode!;
      _ownsFocusNode = false;
    } else {
      _focusNode = FocusNode();
      _ownsFocusNode = true;
    }

    _hasText = _controller.text.isNotEmpty;
    _lastText = _controller.text;
    _isFocused = _focusNode.hasFocus;

    _controller.addListener(_onTextChanged);
    _focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant SearchBarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.controller != oldWidget.controller) {
      _controller.removeListener(_onTextChanged);
      if (_ownsController) {
        _controller.dispose();
      }
      if (widget.controller != null) {
        _controller = widget.controller!;
        _ownsController = false;
      } else {
        _controller = TextEditingController(text: widget.initialQuery ?? '');
        _ownsController = true;
      }
      _hasText = _controller.text.isNotEmpty;
      _lastText = _controller.text;
      _controller.addListener(_onTextChanged);
    }

    if (widget.focusNode != oldWidget.focusNode) {
      _focusNode.removeListener(_onFocusChanged);
      if (_ownsFocusNode) {
        _focusNode.dispose();
      }
      if (widget.focusNode != null) {
        _focusNode = widget.focusNode!;
        _ownsFocusNode = false;
      } else {
        _focusNode = FocusNode();
        _ownsFocusNode = true;
      }
      _isFocused = _focusNode.hasFocus;
      _focusNode.addListener(_onFocusChanged);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onTextChanged);
    if (_ownsController) {
      _controller.dispose();
    }
    _focusNode.removeListener(_onFocusChanged);
    if (_ownsFocusNode) {
      _focusNode.dispose();
    }
    _debounceTimer?.cancel();
    super.dispose();
  }

  void _onFocusChanged() {
    if (_focusNode.hasFocus != _isFocused && mounted) {
      setState(() {
        _isFocused = _focusNode.hasFocus;
      });
    }
  }

  void _onTextChanged() {
    final text = _controller.text;
    final hasText = text.isNotEmpty;
    if (hasText != _hasText && mounted) {
      setState(() {
        _hasText = hasText;
      });
    }
    if (text == _lastText) {
      return;
    }
    _lastText = text;
    widget.onQueryChanged?.call(text);
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 500), () {
      widget.onSearch(text, _isKaraokeMode);
    });
  }

  void _onSubmitted(String value) {
    _debounceTimer?.cancel();
    _lastText = value;
    widget.onSearch(value, _isKaraokeMode);
  }

  void _onClear() {
    _debounceTimer?.cancel();
    _controller.clear();
    _lastText = '';
    widget.onQueryChanged?.call('');
    widget.onSearch('', _isKaraokeMode);
  }

  void _onToggleKaraoke() {
    _debounceTimer?.cancel();
    setState(() {
      _isKaraokeMode = !_isKaraokeMode;
    });
    widget.onSearch(_controller.text, _isKaraokeMode);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      color: AppColors.background,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        height: 50,
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(25),
          border: Border.all(
            color: _isFocused ? AppColors.primary : AppColors.border,
            width: _isFocused ? 1.4 : 1.0,
          ),
        ),
        child: Row(
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 14, right: 8),
              child: Icon(
                Icons.search_rounded,
                color: _isFocused
                    ? AppColors.primary
                    : AppColors.textSecondary,
                size: 20,
              ),
            ),
            Expanded(
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                textInputAction: TextInputAction.search,
                onSubmitted: _onSubmitted,
                cursorColor: AppColors.primary,
                style: const TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
                decoration: const InputDecoration(
                  hintText: AppStrings.searchHint,
                  hintStyle: TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w400,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 12),
                ),
              ),
            ),
            if (_hasText)
              IconButton(
                icon: const Icon(
                  Icons.close_rounded,
                  color: AppColors.textSecondary,
                  size: 19,
                ),
                onPressed: _onClear,
                splashRadius: 18,
                visualDensity: VisualDensity.compact,
                tooltip: 'Xóa',
              ),

            // Compact Karaoke toggle pill
            Padding(
              padding: const EdgeInsets.only(right: 6, left: 2),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _onToggleKaraoke,
                  borderRadius: BorderRadius.circular(18),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _isKaraokeMode
                          ? AppColors.primary.withValues(alpha: 0.16)
                          : AppColors.surfaceElevated,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: _isKaraokeMode
                            ? AppColors.primary.withValues(alpha: 0.7)
                            : AppColors.border,
                        width: 1,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.mic_rounded,
                          size: 14,
                          color: _isKaraokeMode
                              ? AppColors.primaryLight
                              : AppColors.textMuted,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          AppStrings.karaokeToggle,
                          style: TextStyle(
                            color: _isKaraokeMode
                                ? AppColors.primaryLight
                                : AppColors.textMuted,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.1,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
