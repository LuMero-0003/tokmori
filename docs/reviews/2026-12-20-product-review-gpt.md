# Tokenmori — 1.0.0 product and engineering review

**My recommendation is to make 1.0.0 a release focused on trustworthiness.** The existing feature set is already substantial enough for a Windows desktop utility. The biggest remaining opportunities are making the numbers consistently trustworthy, keeping the app unobtrusive during long-running use, and ensuring that failures recover without user intervention.

The question I would use to judge the product is whether someone can leave Tokenmori running for a week, glance at it whenever they need to choose an agent, and trust what it tells them.

## Review scope

I reviewed the README, all five collectors, polling and alert logic, display rules, statistics storage and queries, Flutter state management, dashboard, widget, settings, statistics, notification and update implementations, relevant Windows runner code, design documentation, and existing tests.

- **Read-only.** No files were modified, including `AGENTS.md`.
- **Static review.** I did not run the application, execute tests, contact provider endpoints, or profile Windows processes. Performance impact and real-world failure frequency are therefore unmeasured.
- **Effort estimates** assume one developer familiar with this repository, including regression tests.

| Effort | Approximate implementation time |
|---|---|
| **S** | Up to one working day |
| **M** | 1–3 working days |
| **L** | 4–10 working days |

For readability, file citations use these prefixes.

| Prefix | Repository directory |
|---|---|
| `core/` | `packages/tokmori_core/lib/src/` |
| `app/` | `app/lib/` |
| `desktop/` | `app/lib/desktop/` |
| `shared/` | `app/lib/shared/` |
| `runner/` | `app/windows/runner/` |

---

# A. Improvements to existing functionality

Ranked by expected value to someone who uses Tokenmori throughout the day. I would treat the first eight as the main 1.0 release candidates, with A3 and A4 specifically requiring resolution before release.

## 1. Make transient failures almost invisible, especially Claude 429

**Effort M · Before 1.0**

There is an important distinction in the existing implementation. Tokenmori **already preserves the previous successful value in memory** when Claude returns 429.

The actual sequence is:

- Claude treats every unsuccessful response other than 401 as a generic failure.
- `staleFrom()` retains the previous windows and original fetch timestamp.
- The poller increments the failure counter and doubles the polling interval.
- The UI greys the ring and reports a failed refresh.
- A manual refresh can immediately make another request regardless of the automatic backoff.

With the default five-minute interval, a momentary 429 can delay the next automatic attempt for ten minutes.

The closely spaced same-account requests causing 429 are from your observation. The application's handling is confirmed in code.

**Recommended behavior**

| Situation | User experience | Collection behavior |
|---|---|---|
| First 429, recent successful data | Keep normal ring, subtle retry indicator | Respect `Retry-After`, otherwise retry after a short randomized delay |
| Repeated 429 | Keep value, display age and next retry | Increasing provider-specific cooldown |
| Network disconnected | Keep value, show offline state | Resume when connectivity returns |
| Data substantially overdue | Grey ring with last successful time | Continue controlled retries |
| Authentication rejected | Explicit login or key action | Avoid repeated automatic requests |
| First launch with no previous data | Waiting or rate-limited explanation | Retry without requiring user action |

I would separate **data freshness** from **the outcome of the latest request**. A failed request does not immediately invalidate a value collected 20 seconds earlier.

Also enforce the cooldown for manual refreshes, while still providing immediate visual feedback.

**Files**

- `core/collectors/claude_collector.dart:90–101,136–153,285–286`
- `core/collectors/collector.dart:13–28`
- `core/collectors/http_get.dart:10–15,49–74`
- `core/usage_poller.dart:11–15,75–82,145–155,191–205`
- `shared/provider_meta.dart:203–275`
- `shared/provider_card.dart:194–197,459–474`

**Tests to add:** 200 → 429 → 200, repeated 429, missing and invalid `Retry-After`, manual refresh during cooldown, and successful recovery without duplicate alerts or fabricated history samples.

---

## 2. Persist the last successful snapshot across restarts

**Effort M · Before 1.0**

The poller already accepts an `initial` snapshot map, but the application constructs it without one.

Consequently, after a Windows restart, application update, or crash, every provider starts empty. If Claude is rate-limited or Gemini takes a long time, useful information that was available moments earlier disappears.

The statistics history is separate and is not used to seed the dashboard.

I would:

- Save a small, sanitized snapshot after each successful collection.
- Restore it immediately at startup with an explicit cached state.
- Keep its original timestamp.
- Exclude cached startup values from alert evaluation and history recording.
- Invalidate cached information when the provider is disabled or its account changes.
- Avoid storing credentials, raw provider responses, or account identifiers.

DeepSeek balances deserve additional consideration because they represent monetary information. Make their persistence optional or omit them initially.

**Files**

- `core/usage_poller.dart:47–56,85–89`
- `app/app_state.dart:224–251`
- `core/models.dart:258`
- `app/stats_state.dart:85–104`
- `core/stats/usage_history.dart:156–191`

This would improve perceived startup speed more than a splash screen.

---

## 3. Fix the scoped-only limit rendering failure

**Effort S · Release blocker**

This is a concrete null-safety issue reachable through a valid collector result.

Claude's parser accepts model-specific weekly limits independently of the ordinary five-hour and weekly limits.

A response containing only a model-specific limit can therefore produce the following state:

```text
snapshot.status = ok
snapshot.windows = [7d:fable]
snapshot.hasValues = true
selection.outer = null
statusCopy = null
```

The dashboard and widget then both force-unwrap `copy!` when there is no outer ring.

That can produce a Flutter build exception and leave the affected card or widget unusable.

**Fix:** Define a display fallback for provider snapshots containing only scoped windows. Either promote the most relevant scoped window to the outer ring with its model label, or show a compact list of scoped limits.

**Files**

- `core/collectors/claude_collector.dart:296–342`
- `core/display_rules.dart:22–43`
- `core/models.dart:258`
- `shared/provider_meta.dart:203–213`
- `shared/provider_card.dart:194–197,297–313,375–381`
- `desktop/widget_page.dart:426–462`

The existing `packages/tokmori_core/test/display_rules_test.dart:30–93` covers scoped extras combined with ordinary windows. Add scoped-only fixtures and render them through both actual UI components.

---

## 4. Strengthen updater ownership checks and crash recovery

**Effort M–L · Release blocker**

The updater is already more carefully implemented than most small desktop applications. It verifies downloaded hashes, checks archive paths and sizes, preserves uninstaller files, checks installation directories, and has rollback logic.

The remaining issue is **how it determines ownership of folders it deletes**.

The updater derives sibling directory names from the installation folder:

```text
Tokenmori\
Tokenmori.update-new\
Tokenmori.update-old\
```

`deleteOwnedDir()` checks that the path matches its expected argument and rejects links. However, several calls pass the same derived path as both the target and the expected value.

Startup cleanup can recursively remove these sibling directories without confirming that Tokenmori created them. The batch script also removes existing backup directories.

This matters particularly for portable installations in user-managed folders.

I would require:

- A transaction identifier and ownership record created before staging.
- Refusal to overwrite or delete an unrelated existing directory.
- The same ownership validation in both Dart and the update script.
- Explicit recovery for an interrupted transaction.
- Retention of the previous installation until the new app is confirmed usable.

The existing script intentionally leaves the backup when the new process remains alive without confirming startup. Make that condition recoverable and visible on the next launch.

**Files**

- `desktop/updater.dart:139–187,244–257,263–307,733–789,833–842`
- `desktop/update_controller.dart:194–209,227–241`
- `app/test/updater_test.dart:321–373,641–712,736–1029`

**Tests to add:** unrelated sibling directories containing sentinel files, interruption between renames, unconfirmed startup timeout, failed confirmation-marker write, and recovery on the next normal launch.

---

## 5. Make the widget and tray show the limit that actually matters

**Effort M · Before 1.0**

There is a discrepancy between what the different surfaces communicate.

For example:

| Window | Used |
|---|---:|
| Claude five-hour | 18% |
| Claude weekly | 98% |
| Claude model-specific weekly | 100% |

The dashboard can reveal all three. The widget shows only the shortest unscoped window. The tray menu also selects the outer window. Meanwhile, Mori's state can indicate exhaustion because it considers every window.

A user glancing at the widget could reasonably conclude that Claude has plenty of capacity.

There are two additional inconsistencies:

- The tray tooltip always formats used percentage, even when the user has selected remaining percentage.
- The tray menu can display stale percentages without marking them as stale.

I would centralize selection and formatting into shared presentation rules, with a small secondary warning indicator when another limit is more restrictive.

Also revise widget reset selection. Its current earliest-time comparison includes timestamps that have already passed, allowing a delayed provider response to occupy the clock indefinitely.

**Files**

- `desktop/widget_page.dart:16–41,126–134,426–489`
- `shared/app_menu.dart:261–283`
- `shared/summary.dart:8–28,36–49,55–89`
- `shared/usage_lines.dart:41–54,101–121`
- `core/display_rules.dart:22–62`
- `app/main.dart:819–824,950–965`

This is one of the highest-value improvements for people who primarily use the widget.

---

## 6. Make reset detection consistent across alerts, statistics, and Mori

**Effort M · Before 1.0**

There are three distinct implementations of reset behavior.

| Component | Current interpretation |
|---|---|
| Alerts | Previous reset time reached within tolerance and usage dropped by at least one point |
| Statistics | Previous reset timestamp passed |
| Mori | Usage dropped after the old reset time, or dropped substantially without a known time |

These can disagree.

For example, if a provider continues returning 100% with an expired reset timestamp, history can count repeated samples as new threshold crossings. The alert evaluator correctly avoids treating unchanged usage as a reset.

Conversely, after a long sleep, a genuinely new window may already have reached a higher percentage than the previous one. The current alert logic can retain the previously fired thresholds and suppress a warning for the new cycle.

The existing tests deliberately favor avoiding false resets. Preserve that protection.

I would introduce a shared cycle-transition rule that considers:

- Previous and current reset timestamps.
- Whether the old reset time has passed.
- Timestamp corrections and jitter.
- Percentage changes.
- Missing reset data from CLI fallbacks.

Statistics should count crossings once per confirmed cycle and break chart lines across resets.

**Files**

- `core/alerts.dart:113–122,143–207`
- `core/stats/stats_queries.dart:100–123`
- `shared/mori_reaction.dart:58–82`
- `core/stats/usage_history.dart:173–181`
- `packages/tokmori_core/test/alerts_test.dart:76–209`
- `packages/tokmori_core/test/stats/stats_queries_test.dart:65–81`

---

## 7. Make disabled providers genuinely inactive

**Effort S–M · Before 1.0**

Opening Settings can trigger a full collection for a disabled Claude, Codex, or Gemini provider.

This is intentional in the current implementation, to display connection status. It also means opening Settings can:

- Contact an endpoint the user has disabled.
- Start a CLI subprocess.
- Trigger a Claude request close to another account-level request.
- Start a second collection outside the poller's in-flight protection.

DeepSeek and OpenCode Go are explicitly excluded, which is good.

I would display the last known status for disabled providers, with a **Check connection** button for an explicit probe. Route that action through the same request coordination and cooldown logic as ordinary polling.

Also clarify first-run behavior in the README. The implementation keeps providers enabled when discovery is inconclusive, whereas the README describes enabling only confirmed services.

**Files**

- `app/app_state.dart:96–109,119–139,190–211`
- `desktop/settings_page.dart:495–515`
- `core/collectors/codex_collector.dart:84–104,140–164`
- `core/collectors/antigravity_collector.dart:65–100`
- `README.md:54–55`
- `app/test/first_run_test.dart:90–169`

---

## 8. Add actionable failure reasons and a local diagnostics panel

**Effort M · Before 1.0**

The application currently collapses many unrelated failures into the same message.

For example, Claude's generic failure can represent a timeout, rate limit, invalid JSON, provider outage, or changed response structure. `boundedGet()` also reduces several transport failures to a null status.

The presentation layer sometimes identifies a failure by inspecting Korean message text with `contains('실행해')`. That creates a maintenance dependency between user-facing wording and program logic.

Introduce a typed failure reason separate from `SnapshotStatus`.

| Reason | Suggested user-facing action |
|---|---|
| Rate limited | Automatic retry in 45 seconds |
| Authorization expired | Open Claude Code and sign in again |
| CLI missing | Install the required CLI |
| CLI timed out | Run the CLI once to verify it responds |
| Response format changed | Check for a Tokenmori update |
| Network unavailable | Last successful reading shown |
| Statistics file unavailable | Some local records could not be read |

Add a diagnostics section showing each provider's source, last success, last attempt, collection duration, failure category, next retry, and consecutive failures.

Keep a bounded local event buffer with sanitized fields. Never record raw response bodies, CLI output, request headers, credentials, or full paths.

**Files**

- `core/models.dart:5`
- `core/collectors/http_get.dart:10–15,75–86`
- `core/collectors/claude_collector.dart:64–70,141–153`
- `core/collectors/codex_collector.dart:87–129`
- `shared/provider_meta.dart:215–275,306–309`
- `desktop/settings_page.dart:427–479`
- `app/stats_state.dart:386–409`

This would also make future bug reports considerably more useful.

---

## 9. Reduce statistics CPU consumption and retained memory

**Effort M–L · Before or immediately after 1.0**

**Performance impact inferred from code. No CPU or memory measurements were taken.**

The statistics implementation already uses isolates for scanning and summary calculation, which is a good foundation. There are several remaining sources of unnecessary work.

### Recomputing summaries every 30 seconds

`statsSummaryProvider` watches `nowProvider`, which updates every 30 seconds while the application is visible. Each recalculation invokes `Isolate.run()` with the statistics data.

The summary includes trend calculations, forecasts, project rankings, pricing calculations, and the four-week heatmap.

Most of those values only need recalculation when the underlying data, selected period, filter, or calendar day changes.

### Retaining statistics after leaving the page

`statsProvider` and the summary family are not declared `autoDispose`. Closing the page stops the scan timer, but the loaded buckets, projects, samples and computed view states can remain resident.

The number of available view combinations is significant.

### Rewriting unchanged cache data

Every completed scan calls `store.save(path)`, which JSON-encodes and writes the entire token store, even when no additional records were found.

**Recommended changes**

- Separate expensive historical aggregation from time-sensitive forecast presentation.
- Recalculate rankings and heatmaps only on relevant data changes.
- Dispose unused summary views.
- Release large statistics data after a configurable or short idle period.
- Skip unchanged cache writes.
- Pause periodic scans when Statistics is open behind a hidden window.

**Files**

- `app/app_state.dart:315–327`
- `app/stats_state.dart:239–278,286–354,478–518`
- `desktop/stats_page.dart:148–194`
- `core/stats/stats_queries.dart:467–508`
- `core/stats/token_store.dart:208–212,262–265,399–458`

---

## 10. Bound long-running memory growth in collection and statistics

**Effort M · Before or soon after 1.0**

There are two separate concerns.

### Cancellation callbacks

A consent grant exposes a single long-lived `Future` that completes when consent is withdrawn.

Each DeepSeek request attaches a cancellation callback to that future. OpenCode's request-joining logic does something similar. Those callbacks have no explicit removal mechanism after a request completes.

**Inferred risk:** completed requests can leave callbacks retained until the provider is disabled or the grant changes. The exact heap impact needs profiling.

Use removable cancellation registrations that are released in `finally`.

### Statistics retention

Usage history has an explicit 90-day retention policy. The token store retains per-file buckets and request identifiers, with special handling for files that disappear.

Active log files can continue accumulating deduplication identifiers and buckets over long periods. The statistics design document assumes relatively small storage.

Introduce a documented token-store retention policy and compaction strategy that preserves incremental scanning correctness.

**Files**

- `core/collectors/consent_gate.dart:10–28,33–41`
- `core/collectors/http_get.dart:36–45`
- `core/collectors/opencode_go_collector.dart:180–205,399–400`
- `core/collectors/deepseek_collector.dart:315–321`
- `core/stats/token_store.dart:84–115,410–415,458,519–551`
- `core/stats/usage_history.dart:80–81`
- `docs/superpowers/specs/2026-12-19-tokmori-stats-design.md:80,114`

---

## 11. Fix inaccurate statistics and incomplete-scan reporting

**Effort S–M · Before 1.0**

Three issues stand out.

### OpenCode Go can show a misleading $0

`StatsSummary` suppresses the estimated cost for Antigravity, but OpenCode Go also has no token-log source. A selected OpenCode trend can therefore receive an empty cost calculation and display `$0`.

The footnote already correctly explains that OpenCode has no token figures.

Use explicit provider capabilities and display unavailable cost as absent.

### Inaccessible files are silently skipped

The scanner ignores various file listing, size, and open failures. A scan can finish successfully while excluding records.

Show a small warning such as “3 log files could not be read, totals may be incomplete.”

### Forecast availability depends on polling frequency

The forecast expects at least three samples within 30 minutes, spanning at least 20 minutes. At the supported 15-minute polling interval, three ordinary requests with collection overhead can exceed the 30-minute range.

Make the forecast sampling range account for configured polling frequency and actual sample spacing.

**Files**

- `core/stats/stats_queries.dart:183–218,485–496`
- `core/stats/token_store.dart:301–324,399–405,463–470`
- `desktop/stats_page.dart:553–579,1474–1505`
- `app/settings.dart:16`
- `core/usage_poller.dart:191–205`

---

## 12. Recover cleanly after Windows sleep, wake, and network changes

**Effort M · Before 1.0**

The poller schedules its next collection from the completion of the previous one. The Windows runner handles display power changes by repainting.

I did not find an explicit resume path that revalidates usage freshness or requests overdue provider data.

**Inferred failure scenario:** a laptop wakes after several hours, the app repaints existing values, and normal polling or a pre-existing backoff determines when they are corrected.

I would implement:

- A Windows resume event delivered to Dart.
- Immediate re-evaluation of snapshot age and reset timestamps.
- A single coordinated refresh of overdue providers after connectivity settles.
- Respect for active service-specific cooldowns.
- A small delay between providers to avoid a startup burst.

**Files**

- `runner/flutter_window.cpp:818–829`
- `app/main.dart:967–970`
- `app/app_state.dart:278–327`
- `core/usage_poller.dart:202–235`
- `core/display_rules.dart:81–93`

Test overnight sleep across a five-hour reset and wake-up without connectivity.

---

## 13. Improve startup resilience and isolate optional component failures

**Effort M · Before 1.0**

Before `runApp()`, the application awaits preferences, the Mori manifest, and package information. Desktop initialization then awaits several native operations, notification setup, and another package-information lookup before starting updates.

An exception from notification initialization can prevent the remaining initialization sequence from executing.

There is already recovery for failure to attach the application window. Apply the same principle to other optional components.

I would:

- Load package information once.
- Allow the dashboard to appear when optional metadata or notification initialization fails.
- Initialize tray, alerts, and updates independently with bounded failure handling.
- Report notification failures through Settings.
- Retry tray initialization if it fails.
- Cache the resolved Antigravity executable instead of recursively searching WinGet directories on every collection.

The last item is particularly relevant because the current executable discovery uses synchronous directory enumeration.

**Files**

- `app/main.dart:44–50,200–264`
- `shared/mori_sprites.dart:33–50`
- `desktop/tray_controller.dart:36–51`
- `core/collectors/antigravity_collector.dart:65,123–155`
- `runner/main.cpp:53–100`

---

## 14. Distinguish a failed update check from being up to date

**Effort S–M · Before 1.0**

The update checker returns `null` for:

- No newer release.
- Network failures.
- GitHub errors or rate limiting.
- Invalid release metadata.
- Missing required release assets.

The Settings tile can then display “latest version” for all of those outcomes.

Additionally, a transient download failure records the version as failed and prevents future automatic retries for that version.

I would use separate check results and failure classifications:

| Failure | Recovery |
|---|---|
| Network, timeout, temporary GitHub error | Automatic retry with backoff |
| Missing release assets | Retry later |
| Checksum or payload mismatch | Block that release and explain why |
| Failed installation or rollback | Require explicit retry |
| Update check failed | Show last successful check time |

Keep an explicit **Retry update** action available after failure.

Also apply timeouts to redirect and error-response stream draining, which currently sits outside the successful-download stream timeout.

**Files**

- `core/update_check.dart:112–169,245–283`
- `desktop/updater.dart:614–626`
- `desktop/update_controller.dart:280–314,367–369,423–449,586–603`
- `app/test/update_controller_test.dart:410–445`

---

## 15. Make manual refresh feedback truthful

**Effort S · Before 1.0**

The dashboard's refresh glyph displays a checkmark whenever its busy state ends. That can happen even when every request failed.

The application already tracks failed providers separately, but only `error` and `stale` are included in the refresh outcome. Authentication problems and rejected keys are excluded.

The global refresh also waits for the slowest provider. Antigravity alone can take 90 seconds followed by a 45-second fallback.

I would display:

- A checkmark for complete success.
- A partial-success indicator with the affected provider names.
- A failure indicator for complete failure.
- Independent per-provider progress so completed providers remain usable.

Keep the existing ability to refresh just one provider.

**Files**

- `shared/refresh_glyph.dart:57–74`
- `desktop/dashboard_page.dart:286–293,374–390`
- `app/app_state.dart:351–399,417–435`
- `core/collectors/antigravity_collector.dart:13–22,86–100`
- `app/test/refresh_feedback_test.dart:33–104`

---

## 16. Protect settings and alerts against persistence failures

**Effort M · Before 1.0**

Both settings and alert persistence use serialized future chains.

They handle a `false` return from preference writes, but a thrown exception can leave the chain failed. Subsequent `.then()` callbacks can be skipped, potentially preventing later writes in that session.

The user may continue changing settings without realizing the changes are not surviving restarts.

Additionally, shutdown flushes several independent settings operations inside one shared `try` block. Failure of an earlier operation can skip the remaining ones.

I would make each write queue recover after exceptions, preserve dirty state, and show a persistent warning if saving repeatedly fails.

Also provide an explicit flush for queued usage-history writes during exit.

**Files**

- `app/settings.dart:439–470`
- `desktop/notifier.dart:206–239`
- `app/stats_state.dart:85–113`
- `app/main.dart:423–449`

Regression test with a preference backend that throws once and succeeds on the next write.

---

## 17. Improve credential and local-statistics privacy

**Effort M · Before or soon after 1.0**

The existing credential protections are a strong foundation. DPAPI storage, request cancellation, fixed API endpoints, disabled redirects, and OpenCode child-environment filtering are all worth retaining.

I would address the remaining areas below.

### Avoid raw isolate error messages

The statistics controller writes `msg.first` from isolate errors to stderr. Depending on the exception, that could include a local path or input detail.

Log only error category and sanitized operating-system error codes.

### Make project-name storage explicit

Statistics store both project folder names and, where available, parent folder names for disambiguation.

That is documented in the detailed design, but the README provides a simpler description. Parent names can contain client or company information.

Offer a privacy option to replace project names with stable generic identifiers.

### Reduce unnecessary child-process environment exposure

`childEnvironment()` deliberately preserves `DEEPSEEK_API_KEY` for compatibility. Review which subprocesses genuinely require inherited provider credentials, especially utility helper processes.

I would preserve CLI compatibility and give unrelated helpers a narrower environment.

### Bound all HTTP bodies

OpenCode applies a 64 KiB response limit. The other HTTP collectors generally rely on the optional default of no byte limit.

Apply reasonable provider-specific bounds.

**Files**

- `desktop/secret_store.dart:126–142,198–216`
- `app/stats_state.dart:406–409`
- `core/stats/privacy.dart:39–47,80–106`
- `core/collectors/process_runner.dart:56–76,266–273`
- `core/collectors/http_get.dart:28–60`
- `core/collectors/opencode_go_collector.dart:31,372–379`
- `README.md:34,61–67`

---

## 18. Correct account changes and unstable window identities

**Effort M–L · Soon after 1.0, with basic safeguards before release**

Alert state is keyed by provider and window ID. History follows a similar model.

If someone changes their OpenCode key, the current poller snapshot is cleared, but the previous account's fired alert thresholds and historical data can remain associated with the new account.

Claude can also retain an earlier snapshot after credentials change and the new account's first request fails.

There is another identity issue with Gemini. The first readable group receives unscoped IDs, while later groups receive IDs derived from their names. Reordering the groups can change which limit is treated as the primary one.

I would:

- Introduce account generations without persisting raw credentials.
- Reset current-cycle alert state on confirmed account changes.
- Divide history into account periods or offer a clear-history decision.
- Use stable Gemini group identifiers when available.
- Add fixtures for reordered, missing, and renamed groups.

Avoid treating ordinary OAuth token rotation as proof of a different account.

**Files**

- `core/alerts.dart:149–156`
- `core/stats/usage_history.dart:91–92,161–171`
- `core/collectors/claude_collector.dart:57–61,90–101,162–171`
- `core/collectors/antigravity_collector.dart:195–249`
- `app/app_state.dart:247–248`
- `app/opencode_state.dart:63–83,103–117`

---

## 19. Improve accessibility and preserve functionality when Mori is disabled

**Effort M · Before or soon after 1.0**

Tokenmori already supports reduced motion, several keyboard shortcuts, and semantic labels. Those are good starting points.

The largest remaining issues are:

- Chart detail inspection relies on mouse hover.
- Widget ring and reset-clock interactions rely on gesture detectors.
- The heatmap's semantic description explains its colors without providing the underlying values.
- Disabling Mori also disables card summaries, widget ring summaries, reset summaries, and the update-dot interaction.

The last issue is especially important. Someone turning off a mascot may still want all the information that the mascot previously delivered.

Provide a compact, keyboard-accessible information popup as an alternative presentation.

**Files**

- `app/main.dart:606–645,1021–1039,1066–1082`
- `desktop/widget_page.dart:173–189`
- `desktop/chart_tip.dart:80–89`
- `desktop/stats_page.dart:605–613,1286–1295`
- `shared/usage_ring.dart:144–149`

Test with keyboard-only navigation, Windows Narrator, reduced motion, and Windows display/text scaling.

---

## 20. Establish a measurable Windows performance budget

**Effort M · Before 1.0**

I would measure before spending significant time optimizing Mori or rewriting the rendering architecture.

There are already several deliberate optimizations:

- Idle sprite changes can use timers instead of a continuous ticker.
- Walking animations temporarily stop their ticker between drawing changes.
- Sprites are decoded at their original pixel-art resolution.
- Charts use repaint boundaries.
- Hidden-window visibility gates the application clock.

These are good decisions.

The areas I would investigate first are root rebuilds, statistics aggregation, synchronous history writes, and CLI execution.

`UsageHistory.record()` performs a synchronous append with `flush: true`, and the recorder invokes it from the application's asynchronous queue. The queue itself does not move that operation onto a background isolate.

**Files**

- `shared/mori.dart:369–453`
- `shared/mori_sprites.dart:14–18`
- `app/main.dart:910–995,1094–1108`
- `app/stats_state.dart:96–104`
- `core/stats/usage_history.dart:184–191`
- `desktop/chart_tip.dart:80–89`
- `core/collectors/codex_collector.dart:140–164`

### Suggested release measurements

These are proposed acceptance targets, not measurements of the current application.

| Scenario | Initial target |
|---|---|
| Hidden in tray between polls | Near-zero sustained CPU |
| Dashboard idle | Below 1% average CPU on a representative development PC |
| Widget idle | Below 1% average CPU |
| Statistics open, no new data | Below 1% average CPU after initial processing |
| Repeated opening and closing of Statistics | No continuing increase in retained memory |
| 24-hour operation | Stable working set after warm-up |
| Provider refresh | No visible UI freeze |
| Application launch | First useful dashboard within two seconds on a typical SSD-equipped PC |

Measure compiled release builds, including child-process CPU and memory. Record the machine specifications so future measurements are comparable.

---

## 21. Consolidate provider-specific rules before they become difficult to maintain

**Effort M–L · Soon after 1.0**

Provider behavior is currently distributed across collectors, metadata, display rules, settings, widget selection, statistics queries, and alert processing.

The OpenCode `$0` issue is an example of how adding a provider can leave a capability assumption elsewhere in the application.

I would introduce a small, typed provider capability definition.

| Capability | Claude | Codex | Gemini | DeepSeek | OpenCode Go |
|---|---|---|---|---|---|
| Percentage limits | Yes | Yes | Yes | No | Yes |
| Monetary balance | No | No | No | Yes | No |
| Local token statistics | Yes | Yes | No | No | No |
| Usage forecast | Yes | Yes | Yes | No | Yes |
| Explicit app-managed key | No | No | No | No | Yes |

Use this definition to drive UI availability, statistics sections, alert types, and settings.

I would also gradually split `main.dart` into desktop lifecycle, alert coordination, update coordination, and application routing. It currently handles all four alongside mascot behavior.

**Files**

- `shared/provider_meta.dart:128–170`
- `app/app_state.dart:77–109`
- `app/main.dart:139–275,376–449,910–1108`
- `core/stats/stats_queries.dart:467–508`
- `desktop/settings_page.dart:219–236,427–515`

This does not require a large architectural rewrite for 1.0.

---

# B. Features worth adding

Ranked by daily usefulness. These are product recommendations inferred from the intended usage pattern and the existing implementation. I have not conducted user research.

## 1. Show the most restrictive limit and likely exhaustion time directly on the dashboard

**Effort M · Before 1.0**

**Rationale:** Users opening Tokenmori usually want to know whether they can continue working with an agent.

The forecast engine already exists, but the user must open Statistics and choose a provider to see its result.

Add a compact line when the forecast is sufficiently reliable.

```text
Claude
5h       43% used
Weekly   91% used

Weekly limit likely reached in 1h 20m
Resets tomorrow at 14:00
```

Only show a prediction when exhaustion is expected before reset. Reuse the existing minimum sample, freshness, and rate-limiting safeguards.

Maintain a small rolling sample set for the dashboard so this does not require scanning token logs.

**Files:** `core/stats/stats_queries.dart:183–236`, `app/stats_state.dart:47–104`, `shared/provider_card.dart:337–456`, `desktop/dashboard_page.dart:430–581`.

---

## 2. Personalized alerts per provider and limit window

**Effort M · Before 1.0**

**Rationale:** A weekly Claude limit and a five-hour Codex limit rarely deserve identical notification settings.

The existing threshold chips apply globally.

Allow global defaults with optional per-provider overrides:

| Service | Window | Thresholds |
|---|---|---|
| Claude | Five-hour | 80%, 95% |
| Claude | Weekly | 60%, 80%, 95% |
| Codex | Five-hour | 90%, 100% |
| Gemini | Weekly | Disabled |

Include separate controls for threshold and reset notifications.

The existing evaluator already maintains state per provider and window, making this a natural extension.

**Files:** `core/alerts.dart:124–153,186–200`, `app/settings.dart:25–26,69–70`, `desktop/settings_page.dart:237–267`, `desktop/notifier.dart:206–220`.

---

## 3. “Notify me when available again”

**Effort S–M · Before 1.0**

**Rationale:** Someone who has exhausted a limit wants to switch agents and return when the original one becomes usable.

Existing automatic reset notifications are useful, but users cannot explicitly request a one-time reminder for a particular window.

Add a bell action to a ring or its context menu.

```text
Claude weekly
100% used · resets in 2h 14m

🔔 Notify when available
```

Persist the reminder across restarts. Clear it after a successful collection confirms availability, with a separate indication if the expected reset time has arrived but fresh data is unavailable.

**Files:** `core/alerts.dart:143–182`, `desktop/notifier.dart:151–220`, `desktop/dashboard_page.dart:377–390`, `shared/provider_card.dart:559–581`, `app/settings.dart`.

---

## 4. A compact agent availability summary

**Effort M · Before or immediately after 1.0**

**Rationale:** People using several coding agents need to decide where to continue their work.

Example:

```text
Available
Codex       72% remaining
Gemini      58% remaining

Near limit
Claude      Weekly 8% remaining

Unavailable
OpenCode    Resets in 34m
```

This should be available from the tray and optionally on the dashboard.

Use all relevant windows, explicitly distinguish model-specific restrictions, and separate stale or unknown providers.

Avoid implying that percentages from different providers represent equivalent amounts of work. The summary should communicate availability rather than estimate cross-provider token capacity.

**Files:** `core/display_rules.dart:22–69`, `shared/summary.dart:36–89`, `shared/app_menu.dart:228–283`, `desktop/dashboard_page.dart:430–581`.

---

## 5. Configurable widget contents and compact layouts

**Effort M · Before or soon after 1.0**

**Rationale:** The widget is likely to be the most frequently viewed part of the application, and its useful configuration depends heavily on the user's workflow.

Offer three layouts:

| Layout | Contents |
|---|---|
| Compact | Primary percentage per agent |
| Dual | Five-hour and weekly limits together |
| Detailed | Limits, next reset, and optional forecast |

Also allow:

- A widget-specific provider selection.
- Independent provider ordering.
- Selection of primary or most restrictive limit.
- A separate widget mascot toggle.

The dashboard can continue monitoring all providers while the widget shows only two or three.

**Files:** `desktop/widget_page.dart:47–79,126–134,253–286,404–505`, `app/settings.dart:142–158`, `desktop/window_controller.dart:253–322`, `app/main.dart:580–599`.

---

## 6. Daily usage pacing and a weekly consumption budget

**Effort M · Soon after 1.0**

**Rationale:** A weekly limit at 70% usage means something very different on Monday and on the final day of the cycle.

Show how much of the available time and capacity has been consumed.

```text
Weekly usage       68%
Cycle elapsed      42%

At the current pace, you may run out early.
Suggested daily allowance: 7.8 percentage points
```

Use the known window duration and reset timestamp, suppressing the calculation for incomplete or unreliable windows.

Much of the required arithmetic already exists in the forecast implementation.

**Files:** `core/stats/stats_queries.dart:159–236`, `core/models.dart:26–44`, `shared/provider_card.dart:394–456`, `desktop/stats_page.dart:553–629`.

---

## 7. Reset schedule covering all providers

**Effort S–M · Soon after 1.0**

**Rationale:** Users planning a long coding session benefit from seeing when each limit becomes usable again.

Provide a chronological list accessible from the widget clock or tray.

```text
Today
14:20   Codex five-hour
16:45   Claude five-hour
21:00   Gemini daily

Tomorrow
09:00   Claude weekly
```

The current reset summary chooses the soonest reset for each provider. Extend it into a complete sorted schedule with window labels, local clock times, cached-data indicators, and reminder actions.

**Files:** `shared/usage_lines.dart:72–123`, `desktop/widget_page.dart:16–41`, `core/display_rules.dart:81–115`, `app/main.dart:639–650`.

---

## 8. Quiet hours and smarter notification suppression

**Effort M · Soon after 1.0**

**Rationale:** A tool that remains running all day should respect meetings, presentations, sleep, and focused coding sessions.

Extend the current one-hour mute with:

- Mute for 30 minutes, one hour, or until tomorrow.
- Scheduled quiet hours.
- Suppression during fullscreen applications or presentations.
- Optional grouping of several simultaneous provider alerts.
- An optional summary when quiet hours end.

The updater already has Windows user-idle and busy-state integration that could support some of this behavior.

**Files:** `desktop/notifier.dart:16–149`, `desktop/user_idle.dart`, `app/main.dart:320–335,376–390`, `shared/app_menu.dart:136–140,186–216`, `desktop/settings_page.dart:237–267`.

---

## 9. A global keyboard shortcut for a temporary usage popup

**Effort M · Soon after 1.0**

**Rationale:** A developer working in an editor or terminal should be able to check limits without reaching for the mouse or leaving the current application.

For example, a configurable shortcut could display a small provider summary for three seconds near the active monitor.

Requirements:

- Windows global hotkey registration.
- Conflict detection.
- Optional non-activating popup.
- Automatic dismissal.
- Respect for multi-monitor placement and reduced motion.

The repository already has native popup placement and Flutter-to-Windows method-channel infrastructure.

**Files:** `runner/flutter_window.cpp:258–308,760–848`, `runner/popup_menu.cpp`, `runner/popup_place.h`, `desktop/native_shell.dart`, `app/settings.dart`.

---

## 10. DeepSeek low-balance alerts

**Effort S–M · Soon after 1.0**

**Rationale:** Discovering that a prepaid account is empty during a coding session is avoidable.

DeepSeek already supplies balances and availability. The alert evaluator currently iterates percentage windows, so a balance-only provider does not participate.

Add independent thresholds per currency, an unavailable-account alert, and a rearmed state after a top-up.

For example:

```text
Notify below $5.00
Notify below $1.00
Notify when unavailable
```

Use the provider's decimal amount representation and avoid combining different currencies.

**Files:** `core/collectors/deepseek_collector.dart:187–234,326–354`, `core/alerts.dart:143–153`, `shared/balance_strip.dart:69–177`, `desktop/settings_page.dart:237–267`.

---

## 11. Local notification history

**Effort S–M · Soon after 1.0**

**Rationale:** Windows notifications are easy to miss, especially during fullscreen work or quiet hours.

Keep a small local list of recent events:

```text
15:42   Claude weekly reached 95%
14:05   Codex five-hour limit reset
12:31   Gemini collection recovered
```

The persisted alert state currently tracks fired thresholds for deduplication. A separate bounded history would make missed notifications discoverable and help explain why an alert did or did not fire.

Store only known event types and sanitized values.

**Files:** `core/alerts.dart:3–36`, `desktop/notifier.dart:174–239`, `app/main.dart:376–390`, `app/stats_state.dart`.

---

## 12. Statistics comparisons and project drill-down

**Effort M–L · Soon after 1.0**

**Rationale:** Token totals become more useful when people can understand what changed in their usage.

Add:

- Today versus yesterday.
- Last seven days versus previous seven days.
- Project → model breakdown.
- Model → project breakdown.
- Daily token and estimated API-equivalent cost charts.
- Input, output, and cached-token composition.

The hourly buckets already contain most of the required dimensions. This is mainly additional query and presentation work.

Preserve the existing explanation that calculated costs are API-equivalent estimates and local logs represent activity on this PC.

**Files:** `core/stats/token_store.dart:539–551`, `core/stats/stats_queries.dart:297–358,442–508`, `desktop/stats_page.dart:140–189,1120–1254`.

---

## 13. Privacy mode for screen sharing

**Effort S · Soon after 1.0**

**Rationale:** Developers frequently share their screens, and provider plans, usage, project names, and balances can reveal sensitive workplace information.

A single tray action could:

- Hide monetary balances.
- Hide project and model names in Statistics.
- Hide plan labels.
- Suppress detailed notification content.
- Optionally replace exact percentages with broad availability indicators.

Keep collection running and restore the normal presentation when privacy mode ends.

**Files:** `shared/app_menu.dart:228–255`, `shared/provider_card.dart:194–201`, `shared/balance_strip.dart:69–138`, `desktop/stats_page.dart:1120–1254`, `desktop/notifier.dart:151–170`.

---

## 14. Flexible provider polling intervals

**Effort M · Soon after 1.0**

**Rationale:** A lightweight HTTP balance request and a potentially slow CLI subprocess have very different collection costs.

A user might reasonably choose:

| Provider | Interval |
|---|---:|
| Claude | 5 minutes |
| Codex | 5 minutes |
| Gemini | 15 minutes |
| DeepSeek | 30 minutes |
| OpenCode Go | 5 minutes |

Keep a global default with optional per-provider overrides. Automatically respect endpoint cooldowns and consider a slower interval when Windows has been idle for a long time.

The poller already schedules providers independently, although they share a base interval.

**Files:** `core/usage_poller.dart:23–34,68–71,202–235`, `app/app_state.dart:224–270`, `app/settings.dart:16,25`, `desktop/settings_page.dart:201–208`.

---

# Suggested 1.0 release boundary

I would keep the release scope relatively narrow.

| Include in 1.0 | Suitable for 1.1 and later |
|---|---|
| Reliable cached readings and 429 handling | Advanced statistics comparisons |
| Safe updater recovery | Global hotkey popup |
| Correct widget and tray information | Multiple widget layouts |
| Consistent reset and alert behavior | Quiet-hour schedules |
| Actionable errors and diagnostics | Detailed pacing budgets |
| Startup and persistence resilience | Privacy-mode presentation |
| Measured idle performance | Notification history |
| Basic forecast visibility | Advanced per-provider scheduling |
| Personalized alerts or reset reminders | Project drill-down |

The existing repository already has meaningful automated coverage, including real updater-script tests, collector failure cases, first-run handling, widget layout, motion, and statistics scanning. I would spend the remaining testing effort on **interactions between those components**.

### Release acceptance scenarios

| Scenario | Expected result |
|---|---|
| Claude returns 429 immediately after a successful refresh | Previous reading remains useful, controlled retry occurs |
| All providers fail during startup | Cached readings and clear status appear |
| Only scoped Claude limits are returned | Dashboard and widget render successfully |
| Weekly usage is exhausted while five-hour usage is low | Widget communicates the restriction |
| Windows sleeps through a reset | Fresh reading and correct alert cycle after wake |
| Statistics remains open for several hours | CPU and retained memory remain stable |
| Settings opens with providers disabled | No unexpected provider requests |
| Network disappears during an update | Recovery and eventual retry |
| Update staging directory already contains unrelated files | Installation refuses without deleting them |
| Notification initialization fails | Dashboard, polling, and updates continue operating |
| Preferences write fails temporarily | Later settings changes can still persist |
| Mori is disabled | Essential usage information remains accessible |

---

# The five things I would do first

| Priority | Work | Effort | Why |
|---:|---|---|---|
| **1** | Implement freshness handling, Claude 429 cooldowns, and last-success caching | M–L | The product's primary purpose is trustworthy usage information. A temporary request failure should have minimal impact. |
| **2** | Fix scoped-only rendering and unify widget, tray, and dashboard limit presentation | M | Prevents a concrete rendering failure and misleading readings on the most frequently viewed surfaces. |
| **3** | Harden updater directory ownership and interrupted-update recovery | M–L | Automatic updates run unattended. A rare destructive failure would outweigh many successful feature additions. |
| **4** | Unify reset detection and improve alert reliability | M | Users need confidence that important warnings arrive once and that a new usage cycle is recognized correctly. |
| **5** | Measure and optimize long-running CPU, memory, statistics scanning, and startup behavior | M–L | A desktop monitoring utility earns its place by remaining available without competing with the coding agents it monitors. |

**After those five, my first new feature would be bringing the existing exhaustion forecast onto the dashboard.** The calculation engine is already there, and surfacing its result would help Tokenmori answer the most useful daily question: *Can I finish what I'm working on before this agent runs out?*