# Automatic session diagnostics — source delivery

This change adds the report only. Work stays in the existing local checkout on `codex/gamelingo-0.6.0`, based on `fa44c674ad06614530515dd99986dc2ba56d409a`. No application build, Swift/Gradle compilation, remote workflow, push, signing, installation, deployment or release was started. The initial source delivery kept 0.6.0 / 16. The subsequent explicit publication request authorizes preparing 0.6.0 / 17 in the app, embedded control extension and TV, solely to distinguish the new installable diagnostic build. The five pre-existing untracked release/TCL validation files remain untouched.

## Publication authorization and build boundary

The user subsequently requested publication. Local publication preparation updates build numbers and the matching metadata fixture only; app behavior remains diagnostics-only. A push to the existing branch automatically starts the existing iOS/Core/TV workflows. Stop immediately at that boundary, provide available execution links, and leave the workflows running without monitoring. CI completion, artifact validation and the actual GitHub release remain pending until the user explicitly requests continuation. The initial no-build validation record below is not a claim that a later CI artifact succeeded.

## Normal use after an authorized build and installation

1. Start translation and play normally. Diagnostics starts automatically with the ordinary session, independently of the optional measurement/text-capture toggles. There are no per-event prompts or new capture workflow.
2. Stop translation normally. The local report is checkpointed asynchronously; existing two-second sampling callbacks can record up to 120 seconds of idle evidence. Immediate export is supported. A later export can include settled samples only if iOS actually allowed those callbacks; no new background execution is requested.
3. In the existing performance/measurements screen, press **تصدير تقرير الجلسة الموحد**. One preparation action opens the system share sheet with **one ZIP** containing `report.json` and `summary.txt`. Choose where to save or share it. There is no upload without that explicit system share action.

The latest report remains exportable after relaunch from its local checkpoint. An active checkpoint without a stop timestamp is explicitly incomplete, not a recovered crash trace. Export of a current session never silently substitutes an earlier session after a failure. Phone-only export works when TV is missing, legacy, offline or timed out. Previously received TV evidence retains its original session, process, timestamps and age.

## Schema, correlation and budgets

`validation/session-report-v1.schema.json` documents diagnostic schema **1**. Legacy text measurement sharing, optional QualityCapture and learning schema **3** exports remain available and unchanged in format. The existing authenticated WSS envelope remains v1; `diagnostics_v1` is an additive negotiated feature with its own payload schema 1.

| Storage / transport | Bound and accounting |
| --- | --- |
| Phone event ring | 1,024 slots and conservative 768 KiB encoded-content budget; O(1) eviction; cumulative counters, event evictions and sampled-out counts |
| Phone resource ring | 2,048 samples; evicted suffix count; existing two-second sampling only, through at most 120 seconds after stop |
| Phone counters / metadata | 192 counter keys; 93 recorder metadata keys plus three persistence fields; bounded keys/values; explicit truncation markers |
| TV event ring | 256 content-free events; 64 cumulative counter keys; explicit first/last sequence, eviction and truncation |
| TV pull | At most 24 events / 12,000 UTF-8 bytes per response; one outstanding request; timeout is observed at the next existing opportunity; six-second heartbeat polling, no new timer |
| Backpressure | Diagnostic sends defer when the existing TV outbound queue has two or more entries; no diagnostic wait in gameplay, stop or export |
| Disk / export | Three JSON reports, each at most 4 MiB, and one ZIP at most 4 MiB; steady data at most 16 MiB. Atomic/export staging and summary are bounded; conservative transient budget below 24.125 MiB |
| Persistence queue | One utility writer, at most three pending session snapshots; same-session snapshots coalesce; coalescing and retention drops are reported |
| Control evidence | Latest receipt plus at most 16 provenance-only receipts per process in existing local/shared preferences; explicitly labeled two-second pre-start receipt window |
| Text evidence | Privacy-filtered local game-text excerpts, at most 240 characters each, deterministic first/every-N sampling and bounded failure/anomaly samples; no full frames, screenshots, video, audio or frame-buffer retention |

One correlation ID belongs to the phone session and is sent to TV only after authentication and negotiation. Every retained event has its sequence, process origin and process-local monotonic timestamp. Job IDs, source generations, sampled frame wall stamps, sampled frame sequences, arrival uptime and wire sequence references connect the available stages. Frame wall stamps can repeat or jump; they are not a universal monotonic frame counter.

TV uptime is never directly subtracted from phone uptime as latency. Each admitted TV response records phone send/receive bounds, TV uptime and an offset interval. These are uncertainty bounds for correlation, not a synchronization or one-way-latency claim. TV process changes reset the cursor explicitly; ordinary reconnects keep the cursor. Sequence gaps, truncation and age are exported. A malformed diagnostic response is ignored without changing gameplay decisions.

JSON encoding happens on the utility writer. ZIPFoundation streams the bounded report files into the archive. The bounded report itself is encoded in memory; this is not an unbounded streaming dialogue dump. No dependencies were added.

## Evidence and definitions

- Bundle metadata supplies actual app/control versions and builds. TV PackageManager supplies its installed version/build, OS and hardware identity. Source commit is read from optional `GameLingoSourceCommit` bundle metadata when supplied; otherwise it is **unknown**. TV source commit is **unknown** because it is not embedded in the current build configuration. No source provenance is invented from the old hardcoded version string or the checkout HEAD.
- Existing `RuntimeMeasurement`, `PipelineProbe`, resource callbacks, pipeline metrics, capture/export infrastructure and learning stores are reused. CPU is process CPU time divided by elapsed sample time, where one core is 100%; multi-core use may exceed 100%. Covered seconds exclude callback intervals over eight seconds. The initial invalid CPU sentinel is excluded. Thermal duration holds the previous sampled state only across covered intervals. Battery delta is signed end-minus-start percentage points, with charging-state counts. RSS is sampled whole-process resident bytes, with explicit active/peak/idle and post-stop ages, not allocator attribution. Rolling p95 uses nearest rank over the last at most 120 valid samples; empty zero means not observed.
- Passive hooks cover lifecycle, recovery, audio/network interruption and terminal shutdown intent/execution through the existing session diagnostics. Decoder snapshots report input/output counts and queue depth; overflow/rejection and IDR recovery are separate evidence. There are no new per-decoded-frame JSON writes or buffer captures.
- Translation evidence covers selected OCR/normalization/segmentation, confidence filtering, UI suppression, tracker/dedup outcomes, pending replacement, lookup strategies, cache outcomes, native input/output excerpts, queue/service/callback delay, cancellation/error/stale context, retry, publication, routing and TV enqueue/acceptance/draw callbacks. Hook counts are not unique dialogue counts. Their sampled/evicted ledger reconciles; feature funnel stages do not automatically form equal denominators because corrections, leases, retries and incomplete work are separate events.
- Spatial/menu evidence includes observed/category/selected row counts, fingerprints/namespaces, sampled text/confidence/bounds, dimensions/freshness, recall hit/miss, validation/stale completion, invalidation, offers and existing cache/save aggregates. Document evidence starts before the AppModel prerequisite guard and proceeds through frame receipt, timeout, OCR/chunks, translation, page offer, draw callback and finish/cancellation/failure.
- A TV receiver acceptance or spatial ACK is not proof of pixels. A subtitle draw callback means the existing drawing path ran for that ID. A menu draw callback means at least one item reached a draw call for that snapshot; it does not certify every offered item. Occlusion, panel output and translation quality require human/device validation.
- Control evidence records executable intent receipts, process, desired state where known, coordinator phase and reload requests. Shared storage unavailability is explicit. Missing/unreadable extension receipts do not prove no tap; embedded extension metadata does not validate signing, entitlements or OS registration. No signing/routing repair was made.
- Pack/game metadata uses only existing explicit verified aliases, without creating or applying new aliases. Learning evidence reports raw bounded suffix counts and overlapping validated/trusted/unverified subsets using the existing export definitions, observation/evidence count discrepancies, same-source/speaker/different-context observations and heuristic anomaly candidates. Context is retrieval data, never Argos sentence context. Generated output is unverified and no model training or improvement is claimed.

`summary.txt` separates confirmed hook observations, hypotheses that remain unproven and missing evidence. No user acceptance case is marked passed automatically.

## Validation actually executed

- New portable schema/archive/wire/source contract fixtures: **7 passed**.
- Existing upgrade/SQL/metadata/capability portable fixtures: **5 passed**.
- Existing pack converter/SQLite fixtures: **17 passed**.
- Source validation passed: **91 app Swift sources**, **43 preserved platform files** and the existing reviewed TV exclusions. Generated Xcode project matches the generator and its OpenStep structure parses.
- Tree-sitter checked **20 changed/new Swift** and **7 Kotlin** files. No newly introduced file had a new parser failure. Existing grammar limitations also occur at HEAD in `TranslationPacks.swift`, `MenuOverlay.kt` and `SubtitleCanvas.kt`; this check cannot certify those complete files. Parsing is not compilation or type checking.
- `git diff --check` passed. Detailed results and exact scope are in `SESSION-DIAGNOSTICS-CHECKS.json`.

Native fixtures were **authored, not run**: recorder limits/reconciliation/generation/redaction/resource clocks; protected-file ZIP export and prior-session preservation; authenticated phone loopback WSS correlation; Android bounded snapshots; and `DiagnosticsRunner` for a real LAN iPhone-to-production-TV-Receiver exchange. The latter uses a fixed synthetic Canvas bitmap and explicitly does not certify panel visibility. None is represented as successful device evidence.

## Remaining limits and physical validation

Native Swift/Kotlin compilation/type checking is outstanding. Verify on iPhone and the TCL receiver: report sharing, locked-device protected-file behavior, missing/legacy TV and delayed responses, rapid stop/restart, process death between checkpoints, independent process clocks, receipt visibility, stage/error coverage and byte/queue retention bounds. Play through the previously failing instructions/objectives/phone/manual-document/control cases to collect evidence; their behavior was not repaired.

Measure diagnostic overhead on hardware. No memory, CPU, energy or stability improvement is claimed. Instruments Allocations/VMTracker/Energy is still needed for allocator ownership and energy attribution. Full per-candidate OCR rejection reasoning, visual/semantic correctness, OS control registration/signing and crash stacks remain unavailable. Checkpoint writes and stop are asynchronous; a crash can lose the suffix since the last successful checkpoint, and slow/failing storage cannot promise a completed flush before process termination.

## Prepared commands — NOT executed

Available: bundled Python, Git, existing JDK 21.0.12.1+1, Gradle 8.9 under the supplied tools folder, Android SDK/build-tools 34.0.0. Swift/Xcode are unavailable on this Windows host. No signing keys or installation tooling were accessed.

Non-build checks used bundled Python with existing helper libraries in `iOS/.build/validation-tools` and `C:/Users/julanda/.cache/gamelingo060-checks`.

The following are concrete later commands, **not authorization to run them**. Every test command here compiles application/shared application sources and crosses the mandatory build-stop boundary. A later authorized launch must be handed off immediately, leaving it running; do not wait for results or inspect logs/status.

```powershell
$env:JAVA_HOME = 'C:/Users/julanda/Documents/Codex/2026-10-23/set-up-my-tv-with-https/work/tools/jdk/jdk-21.0.12.1+1'
$env:ANDROID_HOME = 'C:/Users/julanda/Documents/Codex/2026-10-23/set-up-my-tv-with-https/work/tools/android-sdk'
$env:PATH = "$env:JAVA_HOME/bin;$env:PATH"
& 'C:/Users/julanda/Documents/Codex/2026-10-23/set-up-my-tv-with-https/work/tools/gradle/gradle-8.9/bin/gradle.bat' -p android-tv :app:testDebugUnitTest --tests dev.gamelingo.tv.SessionDiagnosticsTest --no-daemon --max-workers=1
```

On a separately available Mac/Xcode host:

```sh
swift test --package-path iOS --filter SessionDiagnosticsTests
xcodebuild -project iOS/GameLingo.xcodeproj -scheme GameLingo -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

`DiagnosticsRunner` requires starting a fresh phone session after the fixture begins; it rejects a previous session ID. Running or installing it additionally requires a new explicit instruction for the native build/installation and local pairing fixture. No workflow or release link exists for this source-only iteration.

## Exact changed files

The following list is generated from the final local scope, excluding the five pre-existing untracked user files.

- `android-tv/app/build.gradle`
- `android-tv/app/src/androidTest/java/dev/gamelingo/tv/DiagnosticsRunner.kt`
- `android-tv/app/src/main/java/dev/gamelingo/tv/MenuOverlay.kt`
- `android-tv/app/src/main/java/dev/gamelingo/tv/Receiver.kt`
- `android-tv/app/src/main/java/dev/gamelingo/tv/ReceiverCapabilities.kt`
- `android-tv/app/src/main/java/dev/gamelingo/tv/SessionDiagnostics.kt`
- `android-tv/app/src/main/java/dev/gamelingo/tv/SubtitleCanvas.kt`
- `android-tv/app/src/test/java/dev/gamelingo/tv/SessionDiagnosticsTest.kt`
- `iOS/CoreTests/SessionDiagnosticsTests.swift`
- `iOS/GameLingo.xcodeproj/project.pbxproj`
- `iOS/GameLingo/App/AppModel.swift`
- `iOS/GameLingo/Core/InstalledControlInfo.swift`
- `iOS/GameLingo/Core/PackDatabase.swift`
- `iOS/GameLingo/Core/RuntimeMeasurement.swift`
- `iOS/GameLingo/Core/SessionControlState.swift`
- `iOS/GameLingo/Core/SessionDiagnosticsReport.swift`
- `iOS/GameLingo/Networking/TVHub.swift`
- `iOS/GameLingo/OCR/VisionDialogueOCR.swift`
- `iOS/GameLingo/RemotePlay/RemotePlayService.swift`
- `iOS/GameLingo/Resources/Info.plist`
- `iOS/GameLingo/Services/SessionReportStore.swift`
- `iOS/GameLingo/Translation/ImprovementWorker.swift`
- `iOS/GameLingo/Translation/OfflineTranslator.swift`
- `iOS/GameLingo/Translation/TranslationPacks.swift`
- `iOS/GameLingo/VideoProcessing/FramePipeline.swift`
- `iOS/GameLingo/VideoProcessing/SpatialUIPipeline.swift`
- `iOS/GameLingo/VideoProcessing/VideoDecoder.swift`
- `iOS/GameLingo/Views/MainView.swift`
- `iOS/GameLingoControls/Info.plist`
- `iOS/GameLingoTests/AppleIntegrationTests.swift`
- `iOS/GameLingoTests/SessionReportExportTests.swift`
- `iOS/Scripts/test-session-diagnostics-portable.py`
- `iOS/Scripts/test-upgrade060-portable.py`
- `validation/SESSION-DIAGNOSTICS-CHECKS.json`
- `validation/SESSION-DIAGNOSTICS-DESIGN.md`
- `validation/SESSION-DIAGNOSTICS-REPORT.md`
- `validation/session-report-v1.schema.json`
