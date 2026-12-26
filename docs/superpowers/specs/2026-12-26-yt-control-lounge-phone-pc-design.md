# YT-Control v2 Design: SmartTube / YouTube TV Remote (Multi-Phone + Windows PC)

**Date:** 2026-12-26  
**Project:** `e:\YT-control` (Flutter 3.44.0 / Dart 3.12.0)  
**Target TV (verified via ADB):** ASG `TV-SP01A` (`rtd2851a`, Android 11 / API 30, `armeabi-v7a`, 1 GB RAM) — optimized with **SmartTube v32.99** + **Projectivy Launcher v4.74** + 40 disabled bloatware/GMS packages (`302 MB` RAM available while SmartTube runs full-screen).

---

## 1. Intent & Why

The original `YT-Control` v1.2.x played YouTube karaoke videos inside `flutter_inappwebview` using the YouTube IFrame API on the TV, paired with a phone remote over LAN WebSocket + mDNS/subnet scan.

Live inspection of both the codebase and the real target TV revealed two root causes of lag and slow loading:
1. **TV hardware limit:** The target TV has only **1 GB total RAM** and a **2020 WebView (`83.0.4103.120`)**. Running Flutter + Chromium WebView + YouTube web JS exhausts RAM, causing slow loading and frame drops.
2. **LAN discovery & UI bottlenecks:** `WsServerService.startServer()` blocked `MdnsAdvertiser.registerService()`, forcing a 4-second mDNS timeout followed by a 254-host TCP subnet scan; LAN WebSocket also breaks when phone and TV connect to different routers/subnets in the same house (`192.168.0.x` vs `192.168.1.x`).

**User's core priorities:**
1. Once a song is selected, the TV **must play the entire video smoothly without stutter, reload, or interruption**.
2. **Explicit phone/PC commands** (*Phát ngay*, *Qua bài*, *Lùi bài*, *Nhảy tới bài*, *Tạm dừng*, *Tua*) are allowed to control or interrupt active playback immediately; background queue edits (add, remove upcoming, reorder upcoming) must **never** interrupt the currently playing track.
3. **Minimal ongoing APK maintenance** (no frequent updates when YouTube changes stream decryption).
4. **Multi-device synchronized queue:** Multiple Android phones and Windows PC connected to the same TV karaoke session **must share and see the exact same synchronized upcoming queue**.
5. Support **both Android Phone and Windows PC** (PC-1 packaging: no Visual Studio C++ dependency).

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
1. **Butter-smooth TV playback with low maintenance:** Delegate video playback to **SmartTube** (already installed on the optimized TV) or official **YouTube for Android TV**, controlled via the standard **YouTube Lounge (MDx)** protocol.
2. **One-time pairing & cross-network reliability:** Pair once using the 12-digit **TV Code** (*Settings → Link with TV code* in SmartTube/YouTube TV), persist `screenId` + `loungeToken` locally, auto-refresh tokens, and auto-reconnect on launch — working across different Wi-Fi routers/subnets and mobile data.
3. **Full multi-device synchronized karaoke remote experience:**
   - Fast YouTube search with Karaoke toggle (`youtube_explode_dart`, zero API key).
   - **Synchronized queue across Phone ↔ Phone ↔ PC:** play now, add to end of queue, play next (insert after current song), remove, reorder, tap any queued song to jump to it — all connected devices see the same active song and upcoming queue in realtime.
   - **Zero-interruption background edits vs. explicit user interrupts:** adding/removing upcoming/reordering never calls `setPlaylist` mid-song; explicit user commands (*Phát ngay*, *Qua bài*, *Lùi bài*, *Nhảy tới bài*, *Tạm dừng*, *Tua*) control or interrupt playback immediately.
   - TV natively auto-advances to the next queued song even when the phone screen is locked.
   - Realtime playback controls: Play/Pause, Next, Previous, Seek ±10s, interactive progress scrubber, Volume control, and live Now Playing sync.
4. **Dual-platform client (Android Phone + Windows PC) from one codebase:**
   - **Android Phone:** Release APK (`flutter build apk --release --split-per-abi`).
   - **Windows PC (PC-1 architecture):** Single double-click `YT-Control.exe` compiled via `dart compile exe` (zero Visual Studio C++ dependency) that runs the shared Dart Lounge/Search backend locally on loopback and launches the responsive Flutter Web UI in a clean frameless app window (Edge/Chrome `--app`).
5. **Responsive UI:** 1-column tabbed layout on phones; 2-column desktop layout (Search left, Queue + Controls right) with keyboard shortcuts on PC.
6. **Non-destructive compatibility:** Keep existing Legacy TV Mode (`lib/tv/`) accessible as a secondary option on Android without deleting or losing the user's current uncommitted edits.

### Non-Goals
- Implementing an in-app ExoPlayer/Media3 YouTube stream extractor inside `YT-Control` (rejected because it requires frequent APK updates when YouTube updates stream ciphers).
- Compiling a native `flutter build windows` C++ runner (requires 4–6 GB Visual Studio C++ Build Tools, which are not installed; PC-1 satisfies the Windows PC requirement immediately without blocking future native Windows support).
- Multi-user room PINs, karaoke scoring, user accounts, or Play Store publishing.

### Anti-Goals
- Requiring WebView video decoding on the 1 GB TV.
- Requiring the user to re-enter the 12-digit TV Code every time they open the app.
- Exposing YouTube Lounge/Search directly from browser JS where CORS would block requests.
- Rebuilding the full screen on every 1-second progress tick.

---

## 3. Approaches Considered

### A. TV Playback & Control Protocol
1. **In-app Native Player (`media_kit`/ExoPlayer) + `youtube_explode_dart` stream extraction:** Smooth playback and single-APK ownership, *but* breaks periodically when YouTube changes stream signatures/ciphers, requiring frequent APK rebuilds and reinstalls on TV + phone.
2. **Optimize existing WebView IFrame player:** Least code change, *but* hits the 1 GB RAM / WebView 83 hardware ceiling and fails on embed-restricted karaoke videos (YouTube error 101/150).
3. **YouTube Lounge Protocol controlling SmartTube / YouTube TV (CHOSEN):** Native hardware-accelerated playback on the optimized TV (ad-free via SmartTube, ~232 MB RAM still free while SmartTube runs), stable long-lived Lounge protocol (minimal APK maintenance), works across Wi-Fi subnets/4G, and supports native TV-side queue auto-advance.

### B. Multi-Device Queue Synchronization (Multiple Phones + PC)
1. **Per-device local queue only:** Rejected — multiple phones joining the same karaoke session must share the exact same upcoming queue.
2. **YouTube Lounge `listId` hydration (Primary) + LAN Room Sync (`lib/sync/lan_room_sync.dart`, Automatic Fallback/Coordinator) (CHOSEN):**
   - Every connected remote binds to the same `screenId`.
   - On LAN, clients discover/elect a single **Room Host** per `screenId` (UDP broadcast port `48722` + WebSocket `/room`). The Host owns the authoritative `QueueController`, serializes Lounge commands to SmartTube (preventing double-skip/race conditions when two phones tap concurrently), and broadcasts monotonic versioned `QueueSnapshot` updates to all peers.
   - When UDP broadcast is unavailable or across subnets, remotes still receive Lounge `nowPlaying`/`playlistModified` events and hydrate `listId` via `YouTubeSearchService.getPlaylistSongs` when available.

### C. Windows PC Packaging
1. **PC-1: Shared Dart Local Bridge (`dart compile exe`) + Flutter Web App Window via Edge/Chrome `--app` (CHOSEN):** Builds immediately with the installed Dart 3.12 + Flutter 3.44 + Edge/Chrome toolchain (no Visual Studio required), shares 100% of pure-Dart Lounge/Search/Queue logic with Android, eliminates browser CORS completely, and launches as a standalone desktop window with one double-click.
2. **PC-2: Native `flutter build windows` `.exe`:** True standalone Win32 binary without Edge/Chrome, *but* requires installing Visual Studio 2022 Build Tools ("Desktop development with C++", ~4–6 GB). Can still be added later with zero architecture changes because the UI is already Flutter.

---

## 4. Technical Architecture

### 4.1 High-Level Component Diagram

```
┌────────────────────────────────────────────────────────────────────┐
│                    Shared Pure-Dart Core (lib/)                    │
│  • YouTubeLoungeClient (pairing, token refresh, bc/bind, commands) │
│  • YouTubeSearchService (youtube_explode_dart, medium thumbnails)  │
│  • Shared models: Song, PairedTv, PlaybackSnapshot, QueueItem      │
└───────────────────┬──────────────────────────────┬─────────────────┘
                    │                              │
     Direct import  │               Compiled via   │ dart compile exe
   (Android APK)    ▼               (Windows PC)   ▼
┌───────────────────────────┐    ┌───────────────────────────────────┐
│  Android Flutter App      │    │  YT-Control.exe (Local Bridge)    │
│  LoungeRemoteTransport    │    │  • 127.0.0.1:<port> HTTP + WS     │
│  (SharedPreferences)      │    │  • %APPDATA%\YT-Control\tvs.json  │
└─────────────┬─────────────┘    │  • Serves ./web (Flutter Web)     │
              │                  │  • Launches Edge/Chrome --app     │
              │                  └─────────────────┬─────────────────┘
              │                                    │ Local HTTP + WS
              │                                    ▼ (no CORS)
              │                  ┌───────────────────────────────────┐
              │                  │  Flutter Web UI (App Window)      │
              │                  │  LocalBridgeRemoteTransport       │
              │                  └───────────────────────────────────┘
              │                                    │
              └──────────────┬─────────────────────┘
                             ▼ HTTPS (YouTube Lounge API)
                 ┌───────────────────────┐
                 │  SmartTube on TV      │
                 │  (ASG TV-SP01A, 1GB)  │
                 └───────────────────────┘
```

### 4.2 Pure-Dart YouTube Lounge Client (`lib/lounge/`)

Must have **zero Flutter/UI imports** (`dart:async`, `dart:convert`, `dart:io` or `package:http` only) so it compiles cleanly into both the Android APK and `bin/yt_control_pc.dart`.

#### Endpoints & Lifecycle
1. **Pair with 12-digit TV Code (`pairWithCode(String rawCode)`):**
   - Strip non-digits; validate 12 digits.
   - `POST https://www.youtube.com/api/lounge/pairing/get_screen` with form field `pairing_code=<12digits>`.
   - Parse `screen` object → extract `screenId`, `loungeToken`, `name` (default `"SmartTube TV"` if absent), `expiration`.
   - Persist `PairedTv(screenId, loungeToken, name, lastConnectedAt)`.
2. **Token Refresh (`refreshLoungeToken(String screenId)`):**
   - `POST https://www.youtube.com/api/lounge/pairing/get_lounge_token_batch` with `screen_ids=<screenId>`.
   - Invoked automatically before connecting if stored token is missing/expired or when `bc/bind` returns `401` / `403` / `400 Unknown SID`.
3. **Screen Online Check (`isScreenOnline(String loungeToken)`):**
   - `POST https://www.youtube.com/api/lounge/pairing/get_screen_availability` with `lounge_token=<token>`.
   - Used to display online/offline badge on saved TVs without initiating a full session.
4. **Session Bind & Event Stream (`bc/bind`):**
   - Base URL: `https://www.youtube.com/api/lounge/bc/bind`.
   - **Handshake POST:** `device=REMOTE_CONTROL`, `id=<persistent-client-uuid>`, `name=YT-Control`, `mdx-version=3`, `loungeIdToken=<token>`, `VER=8`, `v=2`, `RID=<int>`, `CVER=1`, `app=youtube-desktop`.
   - Parse YouTube's length-prefixed chunked array framing (`<length>\n<json-array>`) into discrete events:
     - `c` → capture `SID`
     - `S` → capture `gsessionid`
     - `loungeStatus` → detect connected TV device(s); mark connected once a `LOUNGE_SCREEN` device is online
     - `nowPlaying` → `videoId`, `currentTime`, `duration`, `state` (`1`=playing, `2`=paused, `3`=buffering, `0`=ended), `listId`, `currentIndex`
     - `onStateChange` → `currentTime`, `duration`, `state`
     - `onVolumeChanged` → `volume` (`0..100`), `muted`
     - `playlistModified` → `videoId`, `listId` (keep queue pointer in sync)
     - `loungeScreenDisconnected` → mark TV offline/disconnected and enter backoff reconnect loop
   - **Long-Polling GET Loop:** `VER=8`, `RID=rpc`, `SID`, `gsessionid`, `AID=<lastEventId>`, `CI=0`, `TYPE=xmlhttp`, `loungeIdToken`.
   - **Reconnect Strategy:** Exponential backoff (`2s → 4s → 8s → max 15s`) on network/stream drop; refresh `loungeToken` on auth/SID errors; stop cleanly on explicit `disconnect()`.
5. **Command Dispatch (`sendCommand(String sc, [Map<String, String> params])`):**
   - `POST` to `bc/bind` with `SID`, `gsessionid`, `RID=<increment>`, `OFS=<increment>`, `count=1`, `req0__sc=<sc>`, and `req0_<key>=<value>` for each param.
   - Supported commands:
     - `setPlaylist` (`videoId`, `currentIndex`, `videoIds` — starts playback or replaces/syncs queue)
     - `addVideo` (`videoId` — appends to TV queue)
     - `insertVideo` (`videoId` — inserts right after currently playing video — "Ưu tiên phát kế tiếp")
     - `removeVideo` (`videoId` — removes from TV queue)
     - `play`, `pause`, `next`, `previous`
     - `seekTo` (`newTime` in seconds)
     - `setVolume` (`volume` `0..100`)
     - `getNowPlaying` (initial state sync after bind)
6. **SmartTube Compatibility, Zero-Interruption Queue & Multi-Device Reconciliation:**
   - SmartTube implements YouTube Lounge, but some builds handle `addVideo`/`removeVideo`/`reorder` slightly differently from official YouTube TV.
   - **Strategy:** Maintain an authoritative pure-Dart `QueueController` owned by the transport/backend layer (`DirectLoungeTransport` on Android, `PcBridgeServer` on Windows PC, coordinated across devices by `LanRoomSync`).
   - **Never interrupt active playback on background queue edits:**
     - `addSong`: if queue empty and TV is idle → `setPlaylist`; if queue non-empty OR TV is already playing → `addVideo` (never cuts off the active track).
     - Seeding on join: if TV is already playing an external video on connect, seed `queue[0]` with that video (hydrated via `getVideoById`).
     - `removeAt(index)`: if `index != currentIndex` → `removeVideo`; if `index == currentIndex` → advance/clear explicitly.
     - `reorder`: updates the queue locally/across peers and sets `hasDeferredReorder = true`, deferring TV playlist resync until track transition / explicit skip.
     - Explicit user interrupts (`playNow`, `jumpToIndex`, `next`, `previous`, `pause`, `seekTo`) execute immediately on TV.
   - **Mandatory live check during implementation:** Verify `pairWithCode`, `setPlaylist`, `addVideo`, `insertVideo`, `removeVideo`, `play/pause`, `seekTo`, `next`, `setVolume`, `listId` multi-remote hydration, and auto-advance against the real `org.smarttube.beta` v32.99 running on `192.168.0.108` via `tool/probe_smarttube.dart`.

### 4.3 Unified `RemoteTransport` Interface (`lib/remote/services/remote_transport.dart`)

Decouples all Remote UI screens/widgets from how commands reach the TV:

- **State exposed (using `ValueNotifier` / `ChangeNotifier` selectively so 1s progress ticks NEVER trigger full-screen rebuilds):**
  - `ValueListenable<RemoteConnectionState> connectionState` (`disconnected`, `connecting`, `connected`, `tvOffline`, `error`)
  - `ValueListenable<String?> connectionError`
  - `ValueListenable<PlaybackSnapshot> playbackSnapshot` (`videoId`, `state`, `positionSeconds`, `durationSeconds`, `volume`, `updatedAt` — UI uses a lightweight local 1s timer to interpolate `positionSeconds` smoothly while playing, corrected whenever TV emits `onStateChange`/`nowPlaying`)
  - `PairedTv? activeTv`
  - `Future<List<PairedTv>> loadSavedTvs()` / `removeSavedTv(String screenId)` / `pairWithCode(String code)`
  - `Future<bool> connect(PairedTv tv)` / `disconnect()`
  - `Future<List<Song>> searchSongs(String query, {bool karaokeMode})`
  - Playback & queue actions: `playQueue(List<Song> queue, int startIndex)`, `appendSong(Song song)`, `insertNextSong(Song song)`, `removeSong(Song song, List<Song> updatedQueue, int newIndex)`, `reorderQueue(List<Song> updatedQueue, int newIndex)`, `play()`, `pause()`, `next()`, `previous()`, `seekTo(double seconds)`, `setVolume(int level)`.

- **Implementations:**
  1. `DirectLoungeTransport` (Android Phone — uses `YouTubeLoungeClient` + `YouTubeSearchService` + `SharedPreferences` directly).
  2. `BridgeLoungeTransport` (Web / Windows PC — talks over `http://127.0.0.1:<port>/api/...` and `ws://127.0.0.1:<port>/ws` to `YT-Control.exe`; detects base URL from `Uri.base` automatically when served by the bridge!).

### 4.4 Windows PC Bridge & Launcher (`bin/yt_control_pc.dart`)

Compiled with `dart compile exe bin/yt_control_pc.dart -o build/pc/YT-Control.exe` alongside `build/pc/web/` (copied from `flutter build web --release`).

#### Behavior on Launch
1. Resolve executable directory (`Platform.resolvedExecutable`) and locate `./web/index.html` (fail with a clear message box / console message if missing).
2. Bind `HttpServer` on `InternetAddress.loopbackIPv4` (port `48721`, fallback port `0` if busy).
3. Load/save paired TVs JSON at `%APPDATA%\YT-Control\paired_tvs.json`.
4. Local API routes (loopback-only, no external exposure):
   - `GET /api/health` → `{ok: true, version}`
   - `GET /api/tvs` → list of saved `PairedTv` + optional live online status
   - `POST /api/tvs/pair` `{code}` → pairs via `YouTubeLoungeClient.pairWithCode`, saves and returns `PairedTv`
   - `DELETE /api/tvs/<screenId>` → removes saved TV
   - `POST /api/connect` `{screenId}` → connects Lounge session
   - `POST /api/disconnect` → disconnects Lounge session
   - `POST /api/command` `{action, ...}` → dispatches Lounge command
   - `GET /api/search?q=...&karaoke=true` → runs `YouTubeSearchService.search`
   - `GET /api/video/<videoId>` → resolves metadata for a video playing on TV
   - `GET /ws` (WebSocket) → streams realtime `connectionState`, `playbackSnapshot`, `nowPlaying`, `queueSync` events to the Flutter Web UI; tracks active browser clients.
   - All other `GET` paths → serve static files from `./web/` (SPA fallback to `index.html`).
5. **App Window Launch:**
   - Locate `msedge.exe` (standard `Program Files (x86)` / `Program Files` paths), fallback to `chrome.exe`, fallback to default browser (`cmd /c start`).
   - Launch with `--app=http://127.0.0.1:<port> --window-size=1180,780 --user-data-dir=%LOCALAPPDATA%\YT-Control\browser_profile`.
   - **Clean exit:** When the last `/ws` client disconnects (user closed the app window), wait **6 seconds** (so browser reload `F5` reconnects without killing the process); if still 0 clients after 6s, close Lounge session and exit `YT-Control.exe` cleanly so no zombie background process remains!

### 4.5 UI & UX Design (Phone + PC Responsive)

1. **Startup routing (`lib/app.dart` / `lib/main.dart`):**
   - **On Web (Windows PC):** Open directly to `LoungeConnectScreen` (or auto-connect directly to `RemoteControlScreen` if a last-paired TV exists and is online!). Never show "TV Receiver Mode" on PC.
   - **On Android:**
     - If user previously selected Phone Remote and has a paired TV, show a prominent 1-tap **"Kết nối lại <TV Name>"** shortcut at the top of the home screen, or go to `LoungeConnectScreen`.
     - Keep a compact secondary button **"Chế độ TV cũ (WebView LAN)"** on `ModeSelectionScreen` for backwards compatibility.
2. **Pairing & Connect Screen (`lib/remote/screens/lounge_connect_screen.dart`):**
   - **Saved TVs list:** Cards showing TV name, online/offline indicator dot, 1-tap Connect, delete button.
   - **Pair New TV card:** Formatted 12-digit numeric input (`000 - 000 - 000 - 000`) with paste support + big **"Ghép nối TV"** button + concise 3-step Vietnamese instruction pointing to SmartTube (*Cài đặt → Liên kết bằng mã TV*).
   - **Legacy LAN link (Android only):** Small text link at bottom (*"Kết nối thủ công qua IP (Chế độ TV cũ)"*) preserving access to `RemoteConnectScreen` / `WsClientService`.
3. **Responsive Remote Control Screen (`lib/remote/screens/remote_control_screen.dart`):**
   - **Header:** Connected TV name + green/amber status pill + "Đổi TV" button + disconnect action.
   - **Narrow layout (`width < 800`, Phone):**
     - Search bar + Karaoke toggle on top.
     - 2 Tabs: `Tìm kiếm` | `Hàng đợi (N)`.
     - Bottom sticky `PlaybackControls` panel (driven by `ValueListenableBuilder<PlaybackSnapshot>` — zero full-screen `setState` per second).
   - **Wide layout (`width >= 800`, Windows PC):**
     - Left pane (55%): Search bar + Karaoke toggle + scrollable search results list.
     - Right pane (45%): Top = Queue list (drag-to-reorder, delete, jump-to-song); Bottom = `PlaybackControls` with Now Playing artwork/title, volume slider, interactive progress bar, and playback buttons.
     - **Desktop keyboard shortcuts:** `Ctrl+K` (focus search box), `Space` (play/pause when not typing in search), `Shift+Right` / `Shift+Left` (next/previous song), `ArrowRight` / `ArrowLeft` (seek ±10s when not typing).
   - **Search result actions:**
     - Primary button **`+ Chọn`** (if queue empty → plays immediately; otherwise appends to end of queue).
     - Quick icon button **`Phát kế tiếp`** (`insertVideo` — puts song right after the current song, essential for karaoke!).
     - Optional **`Phát ngay`** action to jump straight to that song.
4. **Search Service Enhancements (`lib/core/services/youtube_search_service.dart`):**
   - Use `video.thumbnails.mediumResUrl` (much faster load on phones & PC) instead of `highResUrl`.
   - Add `getVideoById(String videoId)` to hydrate metadata when TV plays a video not initiated by this client.
   - Add request sequence token in UI so slow earlier search queries never overwrite newer results.
   - Add **explicit search submit on Enter** in addition to 500ms debounce so PC keyboard search feels instant.

### 4.6 Existing Uncommitted Files & Dependencies
- Preserve existing uncommitted edits in `AndroidManifest.xml`, `tv_player_controller.dart`, `tv_player_widget.dart`, `pubspec.yaml`.
- Dependencies check:
  - Add `http: ^1.2.0` (standard pure-Dart HTTP client for Lounge API and Bridge client; works identically on Android, Web, and Dart CLI).
  - Add `shelf` / `shelf_web_socket`? Not strictly required (`dart:io` built-in `HttpServer` + `WebSocketTransformer` already handles static serving + JSON API + WebSocket cleanly with zero extra dependencies!).
  - Guard Android-only plugins (`flutter_inappwebview`, `nsd`, `wakelock_plus`, `network_info_plus`) behind `kIsWeb` / conditional imports so `flutter build web --release` compiles with **zero platform plugin errors**!
  - Note on `cached_network_image` on Flutter Web: works on Web or can fall back cleanly to `Image.network` when `kIsWeb` is true (avoids `sqflite` web incompatibilities from `flutter_cache_manager`!).

---

## 5. Verification & Deliverable Plan

1. **Automated Unit Tests (`flutter test`):**
   - `YouTubeLoungeClient`: TV code sanitization/validation, chunked length-prefixed Lounge response parser (split chunks, multi-event arrays, `SID`/`gsessionid`/`nowPlaying`/`onStateChange`/`onVolumeChanged`/`loungeScreenDisconnected`), command URL/form encoding, token-refresh trigger on 401/403.
   - `QueueManager`: add/autoplay, insertNext, reorder, remove, TV-driven `syncCurrentByVideoId`.
   - `LocalBridgeServer` (`bin/yt_control_pc.dart` server class): loopback HTTP routes, static serving, WebSocket event broadcast, saved TVs JSON persistence.
2. **Real-Device Live Verification (on `192.168.0.108` SmartTube v32.99):**
   - Pair real TV Code from SmartTube → test play song, add 2nd song, insert-next song, pause/resume, seek, volume, skip next, and verify TV plays smoothly and auto-advances when song ends.
3. **Real Build Deliverables:**
   - **Android Phone APK:** `flutter build apk --release --split-per-abi` (producing `arm64-v8a` & `armeabi-v7a` APKs).
   - **Windows PC Bundle (`build/pc/`):** `YT-Control.exe` + `web/` folder + build script `scripts/build_pc.ps1`, smoke-tested live on this Windows 11 PC.

---

## 6. Left to the Builder

- Internal helper class/file decomposition inside `lib/lounge/` and `lib/pc_bridge/`.
- Exact spacing, typography polish, snackbar copy, and icon choices within the existing dark theme (`AppColors`).
- Whether to include optional LAN DIAL/SSDP discovery in Phase 2 or keep v2.0 focused on 1-time TV Code pairing (TV Code pairing is mandatory; DIAL is optional enhancement).
- Build script implementation details (`scripts/build_pc.ps1` and `scripts/build_all.ps1`).
