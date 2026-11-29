# Session diagnostics (design recorded before implementation)

Scope: automatic local evidence and one explicit export action only. No functional repairs, new signing, deployment, version bump, pack activation or identity merging.

## Confirmed blind spots

- `App/AppModel.swift:performanceSnapshot` labels every artifact `0.5.0 (15)`; installed identity must come from bundle metadata. `Core/InstalledControlInfo.swift` inspects embedded metadata, not signing/registration validity.
- `Core/RuntimeMeasurement.swift` retains aggregates only; it lacks a resource series, CPU coverage, thermal duration and post-stop idle age. Whole-process RSS cannot attribute allocations to Argos. Existing two-second callbacks are sufficient; no new wake loop is needed.
- `Services/PipelineProbe.swift` has bounded stage aggregates but resets globally and lacks job/session correlation. `VideoProcessing/FramePipeline.swift`, `SpatialUIPipeline.swift`, `Translation/OfflineTranslator.swift` and `ImprovementWorker.swift` have concrete decisions suitable for passive hooks.
- `Networking/TVHub.swift` and Android `Receiver.kt` already use authenticated, bounded WSS. Spatial ACK means receiver acceptance. `SubtitleCanvas.kt` can report execution of draw callbacks; even these do not prove visible panel pixels or semantic correctness. Existing wall-clock frame-to-ACK measurement is not synchronized one-way latency.
- Control receipts currently store one latest value per process. Shared storage may be unavailable; absence is not proof of no press. Document requests can be rejected before entering the pipeline; zero document totals do not locate failure.
- Learning schema 3 export inspected read-only: raw 200, validated 45 and unverified 128 overlap; trusted 0, OCR corrections 0, approved 1 and proposals 3. A bounded suffix is not a whole-session ledger. Context is retrieval evidence, not model sentence context. Generated Argos output is unverified.

## Concrete implementation

- Add `Core/SessionDiagnosticsReport.swift`: schema 1 typed bounded event/resource rings, cumulative counters, explicit unknown/coverage states, per-process monotonic and wall provenance, generation tokens. Content samples are deterministic and privacy-filtered; no images, audio/video or raw network payloads. Fixed key/count/byte caps and truncation accounting.
- Add `Services/SessionReportStore.swift`: serial utility persistence, coalesced checkpoints from existing callbacks, atomic per-session files, three retained sessions, 4 MiB file/export budget. A single ZIP contains `report.json` and `summary.txt`. Reuse existing ZIPFoundation dependency. Prior completed sessions survive crash/start and failed export. Export never uploads.
- Integrate AppModel start/stop, resource callbacks, lifecycle/control/document ingress, configuration snapshots and existing export UI. Keep the legacy text summary and learning export. Resource sampling remains on the existing callback; immediate versus settled idle is timestamped. Capture bundle/build/device/model/game/pack/config, never console credentials/account identifiers.
- Add passive, token-scoped OCR/classification/tracker/lookup/translation/publication/spatial/document/learning/decode hooks. Stage service, queue and callback delays are separately named. Low-level high-frequency paths use counters/sampling without buffer capture. Snapshot existing metrics with definitions and missing coverage.
- Add Android `SessionDiagnostics.kt` with 256 content-free events and cumulative counters. Negotiate `diagnostics_v1` independently of envelope v1, begin a correlated session over authenticated WSS, and pull bounded batches through existing heartbeat opportunities. No gameplay wait, disk queue or new timer. Keep per-target clocks separate; expose phone send/receive bracket and TV uptime to bound clock offset, not invented one-way latency. Sequence gaps and stale/offline/legacy states remain explicit. Draw, clear and expiry are distinct evidence.
- New native fixtures exercise recorder/export/protocol behavior but remain **authored, unrun** here. Portable Python/schema/source/parser checks run without compiling app sources. Do not invoke Gradle compilation, Swift test, Xcode or CI: this chat has no build/push authorization. Any later application build invocation is an immediate handoff boundary under AGENTS.md.

## Limits and physical follow-up

No report proves translation correctness, visual acceptance, entitlement validity, OS Control registration or allocator ownership. Crashes between checkpoints lose the unflushed suffix; interrupted files are labeled incomplete. iPhone/TV roundtrip, protected-file behavior while locked, draw coverage, rapid stop/restart and overhead need physical testing. Instruments Allocations/VMTracker/Energy remains required for memory/energy attribution.
