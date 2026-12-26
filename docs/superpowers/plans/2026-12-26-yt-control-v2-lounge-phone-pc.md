# YT-Control v2 Implementation Plan (Multi-Phone + Windows PC → SmartTube TV)

**Goal:** Build `YT-Control` v2 from the existing Flutter repo `e:\YT-control` so multiple Android phones AND a Windows PC (`YT-Control.exe` via Dart local bridge + Flutter Web `--app` window, zero Visual Studio C++ dependency) share a synchronized karaoke queue controlling **SmartTube v32.99** (and YouTube for Android TV) via the **YouTube Lounge (MDx)** protocol, with zero mid-song stutter on queue edits while still allowing explicit phone/PC commands (*Phát ngay*, *Qua bài*, *Lùi bài*, *Tạm dừng*, *Tua*, *Nhảy tới bài*) to control or interrupt playback immediately.

**Spec:** `docs/superpowers/specs/2026-12-26-yt-control-lounge-phone-pc-design.md`

## Global Constraints
- **Toolchain:** Flutter `3.44.0`, Dart `3.12.0` (`windows_x64`), Android SDK installed, Edge & Chrome installed, **Visual Studio C++ NOT installed** (Windows PC uses `dart compile exe` + `flutter build web --release`).
- **Pure-Dart boundary:** Files under `lib/lounge/`, `lib/sync/`, `lib/pc_bridge/`, `lib/core/models/song.dart`, `lib/core/services/youtube_search_service.dart`, and `bin/yt_control_pc.dart` MUST have **ZERO `package:flutter/...` imports**.
- **Web build boundary:** `flutter build web --release` MUST NOT pull in `dart:io`, `flutter_inappwebview`, `nsd`, `wakelock_plus`, `network_info_plus`, or `cached_network_image` (`sqflite`).
- **Preserve user's uncommitted edits:** `android/app/src/main/AndroidManifest.xml`, `lib/tv/services/tv_player_controller.dart`, `lib/tv/widgets/tv_player_widget.dart`, and existing lines in `pubspec.yaml`.
- **PowerShell 5.1 shell:** No `&&` chaining; use `;` and check `$LASTEXITCODE`.
- **Target TV (verified):** `192.168.0.108:5555` (`ASG TV-SP01A`, Android 11, 1 GB RAM, `armeabi-v7a`, `org.smarttube.beta` v32.99).

## Review Focus
1. Chunked Lounge HTTP framing split mid-line/mid-JSON → `test/lounge/lounge_parser_test.dart`
2. Expired `loungeToken` (401/403 or `400 Unknown SID`) auto-refreshing via `get_lounge_token_batch` without re-pairing → `test/lounge/youtube_lounge_client_test.dart`
3. Zero-interruption queue add/remove/reorder vs. explicit phone interrupt (`playNow`/`jumpToIndex`/`next`/`pause`/`seekTo`), plus seeding externally playing TV track into `queue[0]` on join → `test/lounge/queue_controller_test.dart`
4. Multi-phone concurrent queue edits over LAN Room Sync (single Room Host serializing Lounge commands + versioned broadcast to peers with zero double-skip) → `test/sync/lan_room_sync_test.dart`
5. PC `F5` browser reload surviving 6s WebSocket disconnect grace period while preserving queue, and clean server exit when last window actually closes → `test/pc_bridge/pc_bridge_server_test.dart`

## Ordered Tasks
- [x] Task 1: Dependencies (`http: ^1.2.0`), update spec, save plan, run `flutter pub get`
- [ ] Task 2: Pure-Dart YouTube Lounge Client (`lib/lounge/`) + tests
- [ ] Task 3: Pure-Dart `QueueController` & Multi-Device LAN Room Sync (`lib/lounge/queue_controller.dart`, `lib/sync/`) + tests
- [ ] Task 4: Enhance Pure-Dart `YouTubeSearchService` + tests
- [ ] Task 5: Unified `RemoteTransport` (`DirectLoungeTransport` + `BridgeLoungeTransport`)
- [ ] Task 6: Windows PC Local Bridge Server & `.exe` Launcher (`lib/pc_bridge/`, `bin/yt_control_pc.dart`, `scripts/build_pc.ps1`) + tests
- [ ] Task 7: Flutter Web Enablement & Platform Bootstrap Guards
- [ ] Task 8: Responsive Phone + PC UI (`LoungeConnectScreen`, `LoungeControlScreen`, `ModeSelectionScreen`, `SearchBarWidget`)
- [ ] Task 9: Live SmartTube Probe Tool (`tool/probe_smarttube.dart`) & Full Verification Builds (`flutter analyze`, `flutter test`, `build_pc.ps1` + smoke test, `flutter build apk --release --split-per-abi`)
