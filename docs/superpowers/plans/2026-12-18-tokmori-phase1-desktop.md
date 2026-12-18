# Tokmori Phase 1 (Windows Desktop) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A Flutter Windows app that shows Claude / Codex / Antigravity quota as ring charts in a dashboard and a desktop widget, with tray, alerts, the Mori mascot, and self-update.

**Architecture:** `packages/tokmori_core` is pure Dart: models, three collectors, polling, alert rules, update check. `app/` is one Flutter app that renders core state; a single window switches between dashboard mode and widget mode. Collectors never write credential files; all process and HTTP access is injected so parsers are tested against fixtures.

**Tech Stack:** Flutter 3.50.3 / Dart 3.14.3 (`C:\src\flutter\bin`), `package:http`, `package:test`, Riverpod, `window_manager`, `tray_manager`, `local_notifier`, `launch_at_startup`, `shared_preferences`, `package_info_plus`, `archive`, `crypto`.

**Spec:** `docs/superpowers/specs/2026-12-18-tokmori-design.md` (read §2 anti-goals, §4.2, §4.3, §5, "0단계 실측 결과", §10)

## Global Constraints

- Never print, log, persist or sync an access token, refresh token, email or account id. Error messages must not embed response bodies.
- Never write to `~/.claude`, `~/.codex`, `~/.gemini`. Read only.
- A failed fetch is never shown as 0%. Keep the last good windows and set `status: stale`.
- One provider failing must not affect the others (each collector runs in its own try/catch and timeout).
- UI text is Korean. Code, identifiers, commit messages are English.
- User-visible product name is **토큰모리** (English form **Tokenmori**): window title, dashboard header, tray tooltip, notification app name, Windows exe ProductName/FileDescription (`Tokenmori`). Package, folder, repo and identifier names stay `tokmori`.
- Percent colours: `< 50` green, `50 ≤ x < 80` yellow, `≥ 80` red, stale grey.
- Mori stage from the highest visible `usedPercent`: `< 50` calm, `50 ≤ x < 80` puffed, `80 ≤ x < 100` bursting, `≥ 100` asleep.
- Poll interval default 5 min; allowed 1, 5, 15 min. Alert thresholds default 80 and 95.
- New dependencies beyond the Tech Stack line need a one-line reason in the commit message.
- Fixtures in `packages/tokmori_core/test/fixtures/` were saved with a UTF-8 BOM; re-save them without BOM in Task 1.
- Commit after each task. End commit messages with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. Credential file missing, unreadable or not JSON → `needsLogin`, no crash, other providers still update.
2. CLI not installed (`claude`, `codex`, `agy` absent from PATH and known locations) → `notInstalled` with a Korean hint.
3. CLI hangs → killed at timeout, process tree not leaked, snapshot `stale`.
4. Provider returns an unexpected shape (missing keys, nulls, extra windows) → parser skips what it cannot read; zero readable windows → `error`, last good value kept.
5. Reset time already in the past while the PC slept → countdown shows "곧 갱신", never a negative duration.

---

### Task 1: Core models and display rules

**Files:**
- Create: `packages/tokmori_core/pubspec.yaml`, `lib/tokmori_core.dart`, `lib/src/models.dart`, `lib/src/display_rules.dart`
- Test: `packages/tokmori_core/test/display_rules_test.dart`

**Interfaces — Produces:**
```dart
enum ProviderId { claude, codex, antigravity }
enum SnapshotStatus { ok, stale, needsLogin, notInstalled, error }
enum MoriStage { calm, puffed, bursting, asleep }
enum UsageLevel { low, mid, high, stale }

class UsageWindow {            // immutable, ==/hashCode, toJson/fromJson
  final String id;             // "5h", "7d", "7d:fable", "weekly"
  final String label;          // Korean: "5시간", "주간", "주간 · Fable"
  final Duration? duration;    // window length; null if unknown
  final double usedPercent;    // clamped 0..100
  final DateTime? resetAt;     // UTC
}
class ProviderSnapshot {       // immutable, copyWith, toJson/fromJson
  final ProviderId provider;
  final String? plan;
  final List<UsageWindow> windows;
  final DateTime fetchedAt;    // UTC, time of last successful fetch
  final SnapshotStatus status;
  final String? message;       // Korean hint for the user
}
class RingSelection { final UsageWindow? outer; final UsageWindow? inner; final List<UsageWindow> extras; }

RingSelection selectRings(List<UsageWindow> windows);
MoriStage moriStageFor(Iterable<ProviderSnapshot> visible);
UsageLevel levelFor(double usedPercent, {required bool stale});
String formatCountdown(DateTime? resetAt, DateTime now); // "2시간 10분", "35분", "3일 4시간", "곧 갱신", "" when null
```

- [ ] **Step 1: Failing tests**
  - `selectRings`: windows `[5h, 7d, 7d:fable]` → outer `5h`, inner `7d`, extras `[7d:fable]`. Outer = shortest `duration`, inner = longest among windows whose id has no `:`; scoped ids (containing `:`) always go to extras. One window → outer only, inner null. Empty → both null.
  - `moriStageFor`: max percent 49.9 → calm, 50 → puffed, 79.9 → puffed, 80 → bursting, 100 → asleep; snapshots with status other than `ok`/`stale` or with no windows are ignored; nothing to read → calm.
  - `levelFor(80, stale:false)` → high; `levelFor(10, stale:true)` → stale.
  - `formatCountdown`: +2h10m → `"2시간 10분"`; +35m → `"35분"`; +3d4h → `"3일 4시간"`; past or < 1 min → `"곧 갱신"`; null → `""`.
  - `ProviderSnapshot.fromJson(toJson(x)) == x`.
- [ ] **Step 2:** `dart test` in `packages/tokmori_core` → fails (symbols missing).
- [ ] **Step 3:** Implement. Re-save the five fixtures without BOM.
- [ ] **Step 4:** `dart test` → passes. `dart analyze` → no issues.
- [ ] **Step 5:** Commit `feat(core): models and display rules`.

### Task 2: Collector infrastructure and Claude collector

**Files:**
- Create: `lib/src/collectors/collector.dart`, `lib/src/collectors/process_runner.dart`, `lib/src/collectors/claude_collector.dart`
- Test: `test/claude_collector_test.dart`

**Interfaces — Produces:**
```dart
class ProcessOutput { final int exitCode; final String stdout; final String stderr; final bool timedOut; }
typedef ProcessRunner = Future<ProcessOutput> Function(
  String executable, List<String> args,
  {Duration timeout, Map<String, String>? environment, String? stdin, String? workingDirectory});
ProcessRunner defaultProcessRunner();        // dart:io; kills the process tree on timeout (taskkill /T /F on Windows); runInShell for .cmd shims
class ExecutableNotFound implements Exception {}

abstract class UsageCollector {
  ProviderId get id;
  /// Never throws. `previous` supplies windows to keep when this fetch fails.
  Future<ProviderSnapshot> collect({ProviderSnapshot? previous});
}
ProviderSnapshot staleFrom(ProviderId id, ProviderSnapshot? previous, SnapshotStatus status, String message, DateTime now);

class ClaudeCollector implements UsageCollector {
  ClaudeCollector({required http.Client client, required ProcessRunner run,
      required String homeDir, DateTime Function()? clock});
}
List<UsageWindow> parseClaudeUsage(Map<String, dynamic> json);
List<UsageWindow> parseClaudeCliUsage(String resultText);
```

**Behaviour (from spec "0단계 실측 결과"):**
1. Read `<home>/.claude/.credentials.json` → `claudeAiOauth.accessToken`, `subscriptionType` (plan). Missing/invalid → `needsLogin`, message `"Claude Code에 로그인해 주세요"`.
2. `GET https://api.anthropic.com/api/oauth/usage`, headers `Authorization: Bearer <token>`, `anthropic-beta: oauth-2025-04-20`, timeout 15 s.
3. On 401: run `claude -p /usage --output-format json` (timeout 60 s, working dir = system temp). Then re-read the credential file and retry step 2 once. If the retry still fails but the CLI JSON has a `result` string, use `parseClaudeCliUsage(result)`.
4. `claude` not found and token rejected → `stale` (or `needsLogin` when there is no previous snapshot), message `"Claude Code를 한 번 실행해 주세요"`.
5. Any other failure → `staleFrom(..., SnapshotStatus.stale, "Claude 사용량을 가져오지 못했어요")`.

- [ ] **Step 1: Failing tests** (http via `package:http/testing.dart` `MockClient`, runner as a closure, credentials in a temp dir)
  - `parseClaudeUsage(fixture claude_usage.json)` → three windows: `5h` (2.0, duration 5 h, resetAt `2026-12-18T18:20:00Z`, label `"5시간"`), `7d` (27.0, 7 d, `2026-12-22T13:00:00Z`, `"주간"`), `7d:fable` (5.0, label `"주간 · Fable"`, from `limits[]` entry with `kind == "weekly_scoped"`, id suffix = `scope_key`). `five_hour`/`seven_day` null → that window omitted.
  - `parseClaudeCliUsage(fixture result)` → `5h` 2.0 and `7d` 27.0 and `7d:fable` 5.0, all `resetAt == null`. Regexes: `Current session: (\d+)% used`, `Current week \(all models\): (\d+)% used`, `Current week \(([^)]+)\): (\d+)% used`.
  - 200 path → `status ok`, plan `"pro"`, runner never called.
  - 401 then CLI then 200 → `status ok`, runner called once with `['-p', '/usage', '--output-format', 'json']`, second request carries the re-read token.
  - 401, CLI ok, retry 401 → windows from CLI text, `status ok`.
  - Missing credentials file → `needsLogin`.
  - 500 with `previous` → `status stale`, windows equal `previous.windows`, `fetchedAt == previous.fetchedAt`.
  - Body `"not json"` with 200 → `stale`, no throw.
  - Review Focus 3: runner returns `timedOut: true` → `stale`.
  - No test output or snapshot `message` contains the token string.
- [ ] **Step 2:** `dart test` → fails.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** `dart test`, `dart analyze` → clean.
- [ ] **Step 5:** Commit `feat(core): claude collector`.

### Task 3: Codex collector

**Files:**
- Create: `lib/src/collectors/codex_collector.dart`
- Test: `test/codex_collector_test.dart`

**Interfaces — Consumes:** Task 2 types. **Produces:**
```dart
class CodexCollector implements UsageCollector {
  CodexCollector({required http.Client client, required ProcessRunner run,
      required String homeDir, DateTime Function()? clock});
}
ProviderSnapshot? parseCodexRpc(String stdout, DateTime now);      // finds the line with "id":2
List<UsageWindow> parseCodexWham(Map<String, dynamic> json);
String? codexPlanFromWham(Map<String, dynamic> json);
```

**Behaviour:**
1. Primary: run `codex app-server` with stdin = the three lines below joined by `\n` plus trailing newline, timeout 20 s. The runner must close stdin after writing and may stop reading once a line containing `"id":2` arrives (add an optional `stopWhen: bool Function(String line)` parameter to `ProcessRunner` in this task and use it).
   ```
   {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"tokmori","title":"Tokmori","version":"0.1.0"}}}
   {"jsonrpc":"2.0","method":"initialized"}
   {"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read"}
   ```
   Parse `result.rateLimits`: `primary`/`secondary` → `usedPercent`, `windowDurationMins`, `resetsAt` (unix seconds); `planType`.
2. Fallback (primary failed or codex not found): read `<home>/.codex/auth.json` → `tokens.access_token`, `tokens.account_id`; `GET https://chatgpt.com/backend-api/wham/usage` with `Authorization: Bearer`, `ChatGPT-Account-Id` when present, `User-Agent: codex-cli`. Parse `rate_limit.primary_window`/`secondary_window` → `used_percent`, `limit_window_seconds`, `reset_at`; `plan_type`.
3. Window id/label from duration: 18000 s → `5h` / `"5시간"`; 604800 s → `7d` / `"주간"`; anything else → `"${hours}h"` / `"${hours}시간"`.
4. Both fail: no auth file and no CLI → `notInstalled`, `"Codex CLI를 설치하고 로그인해 주세요"`; 401 → `needsLogin`, `"Codex를 한 번 실행해 주세요"`; else `stale`.

- [ ] **Step 1: Failing tests**
  - `parseCodexRpc(fixture codex_rpc_rate_limits.json as one line, preceded by two unrelated notification lines)` → plan `"plus"`, windows `5h` 1.0 resetAt `DateTime.fromMillisecondsSinceEpoch(1797607917000, isUtc: true)`, `7d` 12.0.
  - `parseCodexWham(fixture codex_wham_usage.json)` → same two windows (reset 1797607918).
  - RPC ok → http never called. RPC exit code 1 → wham used → `ok`. `secondary` null → one window.
  - Runner throws `ExecutableNotFound` and no auth file → `notInstalled`.
  - Wham 401 → `needsLogin`. Garbage stdout and wham 500 with `previous` → `stale` keeping previous windows.
- [ ] **Steps 2–4:** fail, implement, pass, analyze clean.
- [ ] **Step 5:** Commit `feat(core): codex collector`.

### Task 4: Antigravity collector

**Files:**
- Create: `lib/src/collectors/antigravity_collector.dart`
- Test: `test/antigravity_collector_test.dart`

**Interfaces — Produces:**
```dart
class AntigravityCollector implements UsageCollector {
  AntigravityCollector({required ProcessRunner run, DateTime Function()? clock, List<String>? executableCandidates});
}
List<UsageWindow> parseAgyUsage(Map<String, dynamic> json);
```

**Behaviour:**
1. Executable candidates in order: `agy` on PATH, `%LOCALAPPDATA%\agy\bin\agy.exe`, the first `agy.exe` under `%LOCALAPPDATA%\Microsoft\WinGet\Packages\Google.AntigravityCLI_*`.
2. Run `agy usage --json`, env `AGY_CLI_DISABLE_AUTO_UPDATE=true`, working dir = system temp, timeout 90 s. If exit code ≠ 0 or JSON lacks groups, run `agy -p /usage --output-format json --print-timeout 30s` (timeout 45 s).
3. Accept `command.data.groups` or top-level `groups`. Each bucket → `usedPercent = (1 - remaining_fraction) * 100`, `resetAt = reset_time`; also accept camelCase `remainingFraction`/`resetTime`. `window` `"weekly"` → id `weekly`, 7 d, label `"주간"`; `"5h"` → `5h`, 5 h, `"5시간"`; `"24h"` → `24h`, 24 h, `"24시간"`. With more than one group, append the group name: id `weekly:<slug>`, label `"주간 · <group name>"` for groups after the first.
4. Not found → `notInstalled`, `"Antigravity CLI(agy)를 설치해 주세요"`. Output mentions login/auth and no groups → `needsLogin`, `"agy를 실행해 로그인해 주세요"`.

- [ ] **Step 1: Failing tests**
  - `parseAgyUsage(fixture agy_usage.json)` → one window: id `weekly`, usedPercent closeTo(3.287, 0.01), resetAt `2026-12-24T21:19:12Z`.
  - Top-level `groups` with camelCase keys parses the same.
  - First command exit 2 → second command tried with the exact args above.
  - `ExecutableNotFound` → `notInstalled`. `timedOut` → `stale`.
- [ ] **Steps 2–4:** fail, implement, pass, analyze clean.
- [ ] **Step 5:** Commit `feat(core): antigravity collector`.

### Task 5: Poller and alert rules

**Files:**
- Create: `lib/src/usage_poller.dart`, `lib/src/alerts.dart`
- Test: `test/usage_poller_test.dart`, `test/alerts_test.dart`

**Interfaces — Produces:**
```dart
class UsagePoller {
  UsagePoller({required List<UsageCollector> collectors, Duration interval = const Duration(minutes: 5),
      Map<ProviderId, ProviderSnapshot>? initial});
  Stream<Map<ProviderId, ProviderSnapshot>> get stream;   // broadcast; emits after each provider finishes
  Map<ProviderId, ProviderSnapshot> get current;
  Future<void> refreshNow();          // concurrent calls share one in-flight refresh
  void start(); void stop(); set interval(Duration d);
  void setEnabled(ProviderId id, bool enabled);
}

enum AlertKind { threshold, reset }
class AlertEvent { final AlertKind kind; final ProviderId provider; final UsageWindow window; final int? threshold; }
class AlertState { /* toJson/fromJson; per "provider|windowId": fired thresholds, last percent, last resetAt */ }
class AlertEvaluator {
  AlertEvaluator({List<int> thresholds = const [80, 95], AlertState? state});
  List<AlertEvent> evaluate(Map<ProviderId, ProviderSnapshot> snapshots, DateTime now);
  AlertState get state;
}
```

**Rules (spec §10 알림):**
- Threshold event when a window's percent crosses a threshold upward and that threshold has not fired in the current reset cycle. Crossing two thresholds at once fires only the highest.
- A new cycle starts when `resetAt` changes to a later value, or, when `resetAt` is null, percent drops by ≥ 20 points. A new cycle clears fired thresholds and emits one `reset` event if the previous percent was ≥ 50.
- Only snapshots with `status == ok` are evaluated. First observation of a window fires threshold events but never a reset event.
- Poller: collectors run concurrently; an exception escaping a collector is caught and turned into `staleFrom(... error ...)`; failures back off that provider to `min(interval * 2^n, 30 min)`.

- [ ] **Step 1: Failing tests**
  - Alerts: 70 → 85 fires `threshold 80`; 85 → 90 fires nothing; 90 → 96 fires `95`; 10 → 96 on first sight fires only `95`.
  - Same window, `resetAt` moves later and percent 96 → 3 → one `reset` event; then 3 → 81 fires `80` again.
  - `resetAt` null, 90 → 60 → `reset`; 90 → 75 → nothing.
  - `status: stale` snapshot → no events and state unchanged.
  - `AlertState` round-trips through JSON.
  - Poller with fake collectors: one throwing collector does not stop the other's snapshot from being emitted; two overlapping `refreshNow()` calls invoke each collector once; `setEnabled(id,false)` removes it from `current`.
- [ ] **Steps 2–4:** fail, implement, pass, analyze clean.
- [ ] **Step 5:** Commit `feat(core): poller and alert rules`.

### Task 6: App scaffold, ring chart, dashboard

**Files:**
- Create: `app/` via `flutter create --platforms=windows,android --org io.github.lumero --project-name tokmori app`
- Create: `app/lib/main.dart`, `app/lib/app_state.dart`, `app/lib/shared/theme.dart`, `app/lib/shared/usage_ring.dart`, `app/lib/shared/provider_card.dart`, `app/lib/desktop/dashboard_page.dart`
- Test: `app/test/usage_ring_test.dart`, `app/test/provider_card_test.dart`

**Interfaces — Consumes:** everything from core (path dependency `../packages/tokmori_core`). **Produces:**
```dart
class UsageRing extends StatelessWidget {     // CustomPainter; outer and optional inner ring, centre text
  const UsageRing({super.key, required this.selection, required this.stale, this.showRemaining = false, this.size = 120});
}
class ProviderCard extends StatelessWidget { const ProviderCard({super.key, required this.snapshot, this.showRemaining = false}); }
// Riverpod
final pollerProvider, snapshotsProvider /* Stream */, settingsProvider /* Task 7 */;
```

**UI (spec §5.1, §6):** three cards in a row (wrap under 720 px), each: provider name · plan, `UsageRing` (outer = shortest window, inner = longest), a legend line per ring `"5시간 42% · 리셋 2시간 10분"`, extras as `"주간 · Fable 5%"` rows, and a status line for non-ok states showing `snapshot.message`. Header: title `토큰모리`, refresh button, settings button, `"3분 전 갱신"`. Theme: light = cream background `#FFF8EC`, cards `#FFFFFF` radius 20, accent `#F2994A`, text `#4A3728`; dark = `#221B16` / `#2E2620`; ring colours green `#5BB974`, yellow `#F2C94C`, red `#EB5757`, stale `#B8B0A8`, track at 15 % opacity.

- [ ] **Step 1: Failing widget tests**
  - `ProviderCard` for a Claude snapshot with `5h 42`, `7d 55`, `7d:fable 5` shows texts `"Claude"`, `"42%"`, `"주간 55%"` (substring), `"주간 · Fable 5%"`.
  - `showRemaining: true` → centre shows `"58%"`.
  - `status: needsLogin` with empty windows → shows the message and no `"0%"` text anywhere.
  - `status: stale` → ring uses stale colour (assert through a `@visibleForTesting` `ringColorFor`).
  - Antigravity snapshot with one window → one ring, no inner legend.
- [ ] **Step 2:** `flutter test` in `app` → fails.
- [ ] **Step 3:** Implement; `main.dart` wires real collectors (`http.Client()`, `defaultProcessRunner()`, home from `USERPROFILE`) into `UsagePoller` and starts it.
- [ ] **Step 4:** `flutter test`, `flutter analyze` clean; `flutter build windows --debug` succeeds.
- [ ] **Step 5:** Commit `feat(app): dashboard with ring cards`.

### Task 7: Widget mode, tray, settings, autostart

**Files:**
- Create: `app/lib/desktop/window_controller.dart`, `app/lib/desktop/widget_page.dart`, `app/lib/desktop/tray_controller.dart`, `app/lib/desktop/settings_page.dart`, `app/lib/settings.dart`
- Modify: `app/lib/main.dart`, `app/windows/runner/` only if transparency requires it
- Test: `app/test/settings_test.dart`, `app/test/widget_page_test.dart`

**Interfaces — Produces:**
```dart
enum WindowMode { dashboard, widget }
enum WidgetPin { desktop, alwaysOnTop }
enum UpdatePolicy { auto, notifyOnly }
class Settings {  // immutable, copyWith, toJson/fromJson, persisted in shared_preferences key "settings.v1"
  final int pollMinutes;            // 1 | 5 | 15, default 5
  final List<int> thresholds;       // default [80, 95]
  final bool notifications;         // default true
  final ThemeMode themeMode;        // default system
  final bool launchAtStartup;       // default false
  final WidgetPin widgetPin;        // default desktop
  final bool showMori;              // default true
  final bool showRemaining;         // default false
  final Set<ProviderId> enabled;    // default all
  final WindowMode lastMode;        // default dashboard
  final Map<String, List<double>> bounds;  // per mode: [x, y, w, h]
  final UpdatePolicy updatePolicy;  // default auto
}
class WindowController { Future<void> setMode(WindowMode m); Future<void> applyPin(WidgetPin p); }
```

**Behaviour (spec §4.3, §5.2, §5.3, §10 창 동작):**
- Widget mode: frameless, transparent background, not in taskbar, size 320×120, draggable anywhere, position saved per mode. `WidgetPin.desktop` → always-on-bottom; `alwaysOnTop` → always-on-top. Double-click → dashboard. Right-click menu: 새로고침 / 바탕화면에 붙이기 ↔ 항상 위 / 대시보드 열기 / 종료.
- Widget content: one mini ring (36 px, outer window only) + percent per enabled provider with initials `C`, `X`, `A`; the soonest `resetAt` among windows ≥ 50 % (or soonest overall) as `"리셋 35분"`; Mori slot (Task 8).
- Dashboard mode: normal framed window 900×560, min 640×420. Its close button switches to widget mode instead of exiting (`setPreventClose`).
- Start in `settings.lastMode`. Unknown/invalid saved JSON → defaults (no crash).
- Tray: icon per `MoriStage` (placeholder `.ico` files `app/assets/tray/{calm,puffed,bursting,asleep}.ico`), tooltip with one line per provider `"Claude 5시간 42% · 주간 55%"`, menu 대시보드 / 위젯 / 새로고침 / 종료. Left-click toggles window visibility.
- Settings page covers every `Settings` field; changing `pollMinutes`, `enabled`, `launchAtStartup`, `widgetPin`, `themeMode` takes effect immediately.
- Pause Mori animation and skip repaint work while the window is hidden.

- [ ] **Step 1: Failing tests** — `Settings.fromJson(toJson(x)) == x`; `Settings.fromJson({})` equals defaults; `pollMinutes: 7` in JSON → 5; `WidgetPage` with three snapshots shows `"C"`, `"X"`, `"A"` and the soonest countdown; a disabled provider is absent.
- [ ] **Step 2:** fails. **Step 3:** implement.
- [ ] **Step 4:** tests and analyze clean; `flutter build windows --debug` succeeds. Manual check recorded in the commit body: does the widget survive Win+D with `WidgetPin.desktop`? If not, set the default to `alwaysOnTop` and say so.
- [ ] **Step 5:** Commit `feat(app): widget mode, tray, settings`.

### Task 8: Notifications and Mori

**Files:**
- Create: `app/lib/desktop/notifier.dart`, `app/lib/shared/mori.dart`, `app/lib/shared/mori_sprites.dart`, `app/assets/mori/` (placeholders until design assets land)
- Test: `app/test/mori_test.dart`, `app/test/notifier_test.dart`

**Interfaces — Produces:**
```dart
class MoriSprites {  // asset paths: assets/mori/<stage>_walk_<0..3>.png and assets/mori/<stage>_idle.png, 256×256 transparent
  static String walk(MoriStage s, int frame); static String idle(MoriStage s);
}
class Mori extends StatefulWidget { const Mori({super.key, required this.stage, required this.summary, this.height = 64, this.roam = true}); }
String moriSummary(Map<ProviderId, ProviderSnapshot> snaps, DateTime now);
String alertTitle(AlertEvent e); String alertBody(AlertEvent e, DateTime now);
```

**Behaviour (spec §5.4):** Mori walks left↔right along the bottom strip, flipping horizontally at the edges; speed px/s calm 40, puffed 28, bursting 16 (with a ±3° wobble), asleep 0 (idle sprite at the right corner). Walk cycle 4 frames at 6 fps. Tap → speech bubble with `summary` for 4 s. Placeholder sprites: generate simple coloured-circle PNGs with a script at `tool/make_placeholder_sprites.dart` so the app runs before real art exists. `roam: false` renders the idle sprite only (widget mode).
- `moriSummary` → the highest window: `"Codex 5시간 한도 87%, 35분 뒤 리셋"`; nothing readable → `"아직 사용량을 못 읽었어요"`.
- Notifications via `local_notifier`: threshold → title `"Codex 5시간 한도 80% 도달"`, body `"35분 뒤 리셋돼요"`; reset → title `"Claude 주간 한도가 리셋됐어요"`. Sent only when `settings.notifications`; `AlertState` persisted in shared_preferences key `alerts.v1`.

- [ ] **Step 1: Failing tests** — `moriSummary` strings above; `alertTitle`/`alertBody` strings above; `Mori(stage: asleep)` builds the idle asset path `assets/mori/asleep_idle.png`; tapping Mori shows the summary text.
- [ ] **Steps 2–4:** fail, implement, pass, analyze clean, debug build succeeds.
- [ ] **Step 5:** Commit `feat(app): mori mascot and alerts`.

### Task 9: Self-update

**Files:**
- Create: `packages/tokmori_core/lib/src/update_check.dart`, `app/lib/desktop/updater.dart`, `app/lib/app_config.dart`, `tool/release_windows.ps1`
- Test: `packages/tokmori_core/test/update_check_test.dart`

**Interfaces — Produces:**
```dart
class ReleaseAsset { final String name; final Uri url; final int size; }
class ReleaseInfo { final String version; final String notes; final List<ReleaseAsset> assets; }
int compareVersions(String a, String b);                       // "v1.2.10" > "1.2.9"; ignores leading "v" and "+build"
Future<ReleaseInfo?> fetchLatestRelease(http.Client c, {required String owner, required String repo});
ReleaseAsset? pickAsset(ReleaseInfo r, {required String suffix});          // e.g. "-windows-x64.zip"
String? sha256For(String checksumsText, String fileName);                  // parses "<hex>  <name>" lines
bool verifySha256(List<int> bytes, String expectedHex);
```

**Behaviour (spec "자동 업데이트 설계"):**
- `app_config.dart`: `const githubOwner = 'LuMero-0003'; const githubRepo = 'tokmori';` (public repo). Empty owner → update check disabled.
- Check on start and every 24 h: `GET https://api.github.com/repos/<owner>/<repo>/releases/latest`. 404/403/network error → `null`, silent.
- Release assets: `tokenmori-<version>-windows-x64.zip` and `SHA256SUMS.txt`.
- Desktop flow: download zip to `%TEMP%\tokmori-update\`, verify SHA-256 against `SHA256SUMS.txt` (mismatch → delete and abort with a notification), extract to a staging dir, write a `.cmd` that waits for the app PID to exit, `robocopy`s staging over the install dir, restarts the exe, and deletes itself; then exit the app. `UpdatePolicy.notifyOnly` → show a banner with a "지금 업데이트" button instead of installing. `auto` → install when the window is hidden or at next start; never interrupt a visible dashboard without the banner.
- Refuse to self-update when the install dir is not writable or the exe runs from the Flutter `build\` dir (dev run).
- `tool/release_windows.ps1`: `flutter build windows --release`, zip `build\windows\x64\runner\Release`, write `SHA256SUMS.txt`.

- [ ] **Step 1: Failing tests** — `compareVersions("v1.2.10","1.2.9") > 0`, `("1.0.0","1.0.0+3") == 0`, `("0.9","1.0.0") < 0`; `fetchLatestRelease` parses `tag_name`, `body`, `assets[].name/browser_download_url/size` from a MockClient response and returns null on 404; `pickAsset` finds the zip; `sha256For("ab12  tokenmori-1.0.0-windows-x64.zip\n", ...)` → `"ab12"`; `verifySha256` true/false cases with a known digest (`sha256("abc")` = `ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad`).
- [ ] **Steps 2–4:** fail, implement, pass, analyze clean, debug build succeeds.
- [ ] **Step 5:** Commit `feat: self-update from GitHub Releases`.

### Task 10: Real art swap (after design assets are approved)

**Files:** `app/assets/mori/*.png`, `app/assets/tray/*.ico`, `app/windows/runner/resources/app_icon.ico`, `app/pubspec.yaml` assets section.

- [ ] Replace placeholders with the approved sprites (same file names and 256×256 size), regenerate tray `.ico` (16/24/32/48 px) and the app icon.
- [ ] `flutter test`, `flutter build windows --release` succeed; commit `feat(app): mori art`.

---

## Phase 1 exit check (orchestrator)

- `dart test` in core and `flutter test` in app pass; `flutter analyze` clean.
- Release build runs on this PC and shows live Claude, Codex and Antigravity numbers that match the probes.
- Widget mode, tray, settings persistence, a forced alert, and Mori stages verified by hand.
