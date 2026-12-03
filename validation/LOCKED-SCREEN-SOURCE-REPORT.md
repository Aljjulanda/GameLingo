# iPhone library / locked-screen regression: source handoff

Prepared 2026-12-03 in the existing `Aljjulanda/GameLingo` checkout, branch
`codex/gamelingo-0.6.0`, baseline `3b765b7fa9816ef753902a81c03dcc3f44196f39`.
Changes are local and uncommitted. Existing AGENTS.md changes and release evidence
were present before this task and have been left intact.
The [review patch](LOCKED-SCREEN-SOURCE.patch) contains only this task's iOS source,
test and project-reference changes, including both new Swift files.

The authoritative application is `iOS/GameLingo`, its native bridges in
`iOS/Native`, and `iOS/GameLingo.xcodeproj`. The root architecture describes
Windows; older iPhone README foreground-only statements predate the current
`SessionPolicy`, audio background mode and recovery implementation. This report
describes inspected source, not a newer accepted release.

## Supported diagnosis

The reported comparison is library off = works locked; library on = stalls
locked. Whether unlocking alone resumes the library path remains unknown.
No physical reproduction, locked-device log or verified single root cause is
claimed. These are confirmed code differences and risks addressed by the patch:

| Boundary | Inspected implementation and implication |
| --- | --- |
| Session/source selection | `AppModel.selectGame` and `activateProfile` explicitly stopped a running session on game/scope selection. New profiles default background audio off. This is the earliest source-selection path capable of stopping capture, audio and TV altogether. It does not prove a same-game enable toggle caused the reported lock-only stall. |
| Capture/decode | AppModel owns RemotePlayService and FramePipeline. Chiaki's native callback feeds a bounded VideoToolbox decoder, then a single latest CVPixelBuffer slot. Dialogue sampling uses a DispatchSourceTimer, not a SwiftUI view task or display link. There is no library-specific decoder or capture foreground guard. |
| OCR | Dialogue OCR receives background CPU configuration. SpatialUIPipeline had a separate Vision owner that never received it. Manual-ROI and masked-menu image creation still used a GPU-capable CIContext. This is a potential background resource dependency, not evidence of a reproduced Vision failure. |
| Library dependency | FramePipeline read output keys and publication scope synchronously on the same queue as SQLite, speaker-name lookups and self-tests. A library queue stall could therefore stop dialogue progress before the next translation, despite continued decoded frame arrivals. OfflineTranslator also waited on that queue without a caller deadline. |
| Lookup/error | Indexed exact/normalized/punctuation matching, a 33-candidate fuzzy limit, a small cache and SQLite's 50 ms progress deadline already existed. That deadline did not cover queue wait or Swift candidate matching. A read error detached the database until another activation. |
| Routing/publication | Library hits and misses already shared OfflineTranslator with local CPU CTranslate2/Argos fallback. Existing correction, speaker, punctuation, identity and subtitle deduplication rules remain. Request cancellation, tracker generations, run IDs and the delivery fence already reject obsolete work; source-key checks now also guard late translator/menu/spatial/main-queue delivery. |
| Imported storage | Imports copy security-scoped Files content into app-owned storage, finish validation before registry commit, and close the external scope. The library root, registry and translations.sqlite already use protection until first user authentication. Live lookup does not repeatedly open an external provider URL. No protection relaxation or global protection change was needed. |
| Learning/TV | Learning ingress is separately queued and capped at 16. TVHub owns bounded WSS sends and independent heartbeat/pong handling on its queue; rendering ACKs and network diagnostics already exist. These paths were retained. Native reconnects require console availability; intentional stop/rest remains authoritative and no wake path was added. |

`BackgroundAudio` is app-owned, opt-in AVAudioEngine playback/mixWithOthers with a
silent source, interruption, route, silence-hint and media-reset observers. Source
selection has no independent audio engine. The patch preserves this implementation
and its finite execution grace; it adds no restart timer or background extension.
An engine's running state does not certify continued OCR, decoding or OS runtime.
Apple documents [CPU-only Vision requests](https://developer.apple.com/documentation/vision/vnrequest/usescpuonly)
and [audio interruption handling](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions).
These APIs do not establish this app's 15-minute locked-device acceptance. CPU
processing may be slower; actual iPhone/OS behavior remains a device question.

## Source changes and review scope

- `App/AppModel.swift`, `Core/SessionPolicy.swift`, and
  `Views/TranslationSettingsView.swift`: source/profile changes retire old output
  while keeping Remote Play, audio and WSS alive. A running session retains its
  explicit background preference; saved per-game preferences remain available.
  Explicit audio-setting changes are handled by AppModel even with its view hidden.
  Other per-game settings and translation modes still apply.
- `Core/BoundedLookupWorker.swift`, `Translation/TranslationPacks.swift`: one
  admitted lookup, an 80 ms total wait/work budget and cancellable checkpoints.
  A timed-out operation retains its slot until exit, preventing repeated timed-out
  requests from growing a backlog. Metadata uses a short independent lock and
  never drains SQLite. Selection invalidates old output immediately. Activation
  hashing checks for superseded selection between chunks. Parsing/import remains
  off the main/capture/audio queues; the indexed database and caches are reused.
- `Core/PackDatabase.swift`, `Core/PackFuzzyMatching.swift`,
  `Core/HybridMetrics.swift`, `Translation/OfflineTranslator.swift`: extend the
  existing 50 ms SQLite budget through Swift candidate work; propagate cancellation;
  distinguish busy/timeout/read-error fallback. Recoverable lookup errors keep the
  database selected. A missing, ambiguous, unsupported, busy, failed or timed-out
  library lookup uses the existing local route. No paid/online engine is enabled.
- `OCR/VisionDialogueOCR.swift`, `VideoProcessing/FramePipeline.swift`,
  `VideoProcessing/SpatialUIPipeline.swift`: propagate lifecycle to both OCR owners,
  use software Core Image processing in background, defer screen preview rendering
  while backgrounded, and reject old-source completions. Menu cache invalidation
  follows source changes; no menu feature or history was added.
- `Services/PipelineProbe.swift` and AppModel: bounded content-free stage counters,
  last-start/last-progress uptime and in-flight counts, periodic pipeline/source/audio
  snapshots, and lookup outcomes/durations. The existing 1,024-event ring, resource
  limits, memory/decoder counters and TV ACKs are reused. New fields contain no
  dialogue, speaker text, frames or credentials. Existing opt-in text diagnostics
  were not expanded. Normal lookup success events are sampled; errors remain visible.
- `CoreTests/BoundedLookupWorkerTests.swift`, `CoreTests/PackDatabaseTests.swift`,
  `CoreTests/SessionTests.swift`, `GameLingoTests/PackIntegrationTests.swift`: prepared
  regression fixtures. Project metadata was regenerated solely to reference the new
  Core source; no compiler or build script ran.

Manual review covered ownership, queue ordering, late completion/fence checks,
cache namespaces, timeout retirement, finite recovery and intentional-stop guards.
The OS cannot be forced to cancel a blocked filesystem syscall: the caller can
time out and use local fallback, and the single library slot stays occupied until
that operation exits. The 50/80 ms budgets need device latency assessment. Existing
background audio/reconnection behavior and OS suspension remain unverified here.

## Checks actually run

Commands used the installed Orange Python 3.12.12 interpreter with `-B`:

| Check | Actual result and exact scope |
| --- | --- |
| `iOS/Scripts/generate-project.py` | Regenerated deterministic Xcode project text only; added the new Core source reference. |
| `iOS/Scripts/validate-source.py` | Passed: Python AST, resource plists, schemes, display-schema parity, deterministic project references, 92 Swift source presence checks, 43 protected baseline platform files; eight pre-existing approved TV exceptions. Does not parse/type-check Swift. |
| `iOS/Scripts/test-session-diagnostics-portable.py` | 7 passed: portable schema/archive/wire fixtures and passive source guards. Does not execute the Swift recorder, native ZIP or real WSS. |
| `iOS/Scripts/test-upgrade060-portable.py` | 5 passed: real Python SQLite migration/rollback/query isolation fixtures, feature handshake and version/app-group consistency. Does not run the iPhone SQLite wrapper. |
| `git diff --check -- iOS` | Passed whitespace/error check. |
| `git apply --check --reverse validation/LOCKED-SCREEN-SOURCE.patch` | Passed: the complete review patch matches the prepared working tree, including new files. Check only; no patch was applied. |

Prepared, **not run**: four new BoundedLookupWorker tests (success/miss/error,
bounded queue wait/admission, discarded late results, cancellation), two new
PackDatabase tests (cancelled/timed-out cache and query paths, candidate-loop
cancellation), two SessionPolicy tests (source profiles across foreground/background,
opt-in retention, interruption/network recovery, intentional stop), and four native
pack tests (in-flight source switch, injected transient read error with real Argos
fallback/recovery, blocked queue timeout with nonblocking metadata, cancellation).
The debug-only read fault hook is confined to the test's supplied owner queue.
Existing pack hit/miss/ambiguity/native fallback, audio interruption/manual stop,
stream recovery and TV reconnection fixtures are relevant follow-up coverage.
Swift compilation, package tests, simulator/native tests, hardware tests and
build-producing checks were deliberately not run.

## Physical-device validation after a separately authorized build

1. Record iPhone model/iOS, source revision, pack identity/size, ROI, engine/quality
   settings, background opt-in, TV build and LAN. Use the same repeatable gameplay
   segment for library off and on. Start unlocked, confirm fresh TV subtitles/ACKs,
   then lock for **at least 15 minutes per condition** while new dialogue continues.
   Do not force-quit or power off. A still-visible old subtitle is not progress.
2. Repeat lock/unlock cycles and library disable/enable/source selection without
   stopping the session. Include a saved game profile whose background flag differs.
   Record whether unlocking alone resumes a stall rather than assuming it does.
3. Exercise known hits, misses, ambiguous/low-confidence matches and the largest
   supported available pack. Confirm misses/timeouts/errors use the already chosen
   local translator, and old-source results cannot replace newer dialogue. Verify
   Arabic shaping, speaker labels, placement, clocks and no duplicate publication.
4. Interrupt audio with another app; end the interruption and allow appropriate
   automatic recovery, both locked and unlocked. Record audio active/interrupted
   events and actual fresh capture/OCR/publication progress. Repeat with temporary
   TV/network interruption; reconnect must deliver fresh dialogue without replay.
5. Intentionally stop translation, then exercise audio/network/foreground events;
   it must stay stopped. Manually shut down/rest PS5 while connected and during an
   outage; leave it in rest and confirm no wake packet or automatic wake-up. Resume
   console/session only through explicit user action.
6. For each interval record monotonic progress in native input/decode output,
   sampled frames, completed dialogue OCR, library outcome/duration/in-flight state,
   translation completion/publication, WSS sends and correlated TV draw ACKs. Include
   end-to-end and per-stage latency, RSS trend/thermal state, cancellation/duplicate
   counts and heartbeat/reconnect evidence. Main callback gaps can suggest lost
   execution opportunity but do not themselves prove OS suspension. Correlate any
   stall with the earliest non-progressing stage and system logs. A TV draw callback
   is not proof of visible panel output; observe the TV as well.

Real-device locked-screen stability remains unverified until these steps run.

Source changes prepared; stopped before build. No build, signing, CI dispatch, or deployment was performed.
