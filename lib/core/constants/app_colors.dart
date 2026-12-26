import 'package:flutter/material.dart';

abstract class AppColors {
  // === Nền (Obsidian Stage) ===
  static const background      = Color(0xFF0B0B0F);  // Deep matte obsidian canvas
  static const surface         = Color(0xFF15151C);  // Elevated matte card
  static const surfaceElevated = Color(0xFF1B1B25);  // Floating dock & sheets
  static const surfaceLight    = Color(0xFF20202C);  // Active rows & subtle fills
  static const border          = Color(0xFF282836);  // Hairline border

  // === Chủ đạo (Warm Karaoke Stage) ===
  static const primary         = Color(0xFFFF6B4A);  // Warm stage coral
  static const primaryLight    = Color(0xFFFF8C70);  // Hover / highlight coral
  static const accent          = Color(0xFFF5B74C);  // Soft stage gold

  // === Text ===
  static const textPrimary     = Color(0xFFF7F7FA);
  static const textSecondary   = Color(0xFF9A9AAC);
  static const textMuted       = Color(0xFF646478);

  // === Trạng thái ===
  static const success         = Color(0xFF10B981);
  static const error           = Color(0xFFEF4444);
  static const warning         = Color(0xFFF59E0B);

  // === TV Specific ===
  static const tvFocusBorder   = Color(0xFFFF8C70);  // Warm coral focus ring
  static const tvFocusGlow     = Color(0x33FF6B4A);  // Subtle coral stage glow
}
