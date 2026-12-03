import XCTest
@testable import LingoCore

/// Authored for a later explicitly authorized native test run. No device evidence is simulated.
final class SessionDiagnosticsTests: XCTestCase {
    func testBoundsSamplingReconciliationAndStaleGeneration() throws {
        let recorder = SessionReportRecorder()
        let old = recorder.start(metadata:["app_version":"fixture"],now:1)
        for index in 0..<12000 {
            recorder.event("success",token:old,fields:["sample":String(repeating:"x",count:512)],every:2,now:Double(index))
            recorder.resource(DiagnosticResource(uptime:Double(index),cpuOneCorePercent:0,battery:nil,rssBytes:42,active:true,charge:0,thermal:0,queueDepth:0,contextEntries:0),token:old)
        }
        let report = try XCTUnwrap(recorder.snapshot())
        XCTAssertLessThanOrEqual(report.events.count,SessionReportRecorder.eventLimit)
        XCTAssertEqual(report.resources.count,SessionReportRecorder.resourceLimit)
        XCTAssertEqual(report.counters.values.reduce(0,+),UInt64(report.events.count)+report.eventEvictions+report.sampledOut)
        XCTAssertEqual(report.resourceEvictions,12000-UInt64(report.resources.count))
        XCTAssertLessThan(try JSONEncoder().encode(report).count,4*1024*1024)
        let next = recorder.start(metadata:[:],now:20)
        recorder.event("cancelled",token:old)
        recorder.event("cancelled",token:next)
        recorder.event("failed",token:next)
        recorder.stop(next,now:21)
        let stopped = try XCTUnwrap(recorder.snapshot())
        XCTAssertEqual(stopped.counters["cancelled"],1)
        XCTAssertEqual(stopped.staleWrites,1)
        XCTAssertEqual(stopped.state,"stopped")
        XCTAssertEqual(stopped.stoppedUptime,21)
    }
    func testRedactionUnknownMetadataAndRoundTrip() throws {
        XCTAssertFalse(SessionReportRecorder.safeText("A normal spoken sentence.").contains("spoken"),"Routine diagnostics omit dialogue by default")
        for value in ["Bearer sensitive", "mail@example.com", "PIN:123456", "password test", "https://fixture.invalid", "ABCDEFGHIJKLMNOPQRSTUVWXYZ123456"] {
            XCTAssertEqual(SessionReportRecorder.safeText(value),"[redacted]")
        }
        let recorder = SessionReportRecorder()
        let id = recorder.start(metadata:["source_commit":"unknown","token":"must-not-serialize"])
        recorder.event("failed",token:id,fields:["password":"must-not-serialize"])
        let report = try XCTUnwrap(recorder.snapshot())
        let data = try JSONEncoder().encode(report)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("must-not-serialize"))
        let restored = try JSONDecoder().decode(SessionDiagnosticReport.self,from:data)
        XCTAssertEqual(restored.schema,1)
        XCTAssertEqual(restored.tv["coverage"],"unavailable")
        XCTAssertEqual(restored.metadata["source_commit"],"unknown")
    }
    func testCounterKeyBudgetAndResourceClockCoverage() throws {
        let recorder = SessionReportRecorder()
        let id = recorder.start(metadata:[:])
        for index in 0..<1000 { recorder.event("fixture.\(index)",token:id) }
        let report = try XCTUnwrap(recorder.snapshot())
        XCTAssertEqual(report.counters.count,SessionReportRecorder.counterLimit)
        XCTAssertEqual(report.counterKeyDrops,1000-UInt64(SessionReportRecorder.counterLimit))
        var measurement = RuntimeMeasurement()
        measurement.start(now:0)
        measurement.sample(now:0,active:true,rss:1,cpu:-1,battery:0.8,charge:1,thermal:0)
        measurement.sample(now:2,active:true,rss:2,cpu:50,battery:0.7,charge:1,thermal:1)
        measurement.sample(now:12,active:true,rss:3,cpu:40,battery:0.6,charge:1,thermal:2)
        measurement.stop(now:12)
        measurement.sample(now:17,active:false,rss:2,cpu:0,battery:-1,charge:0,thermal:0)
        XCTAssertEqual(measurement.thermalSeconds,[2,0,0,0])
        XCTAssertEqual(measurement.unobservedSeconds,10)
        XCTAssertEqual(measurement.cpuAverage,50)
        XCTAssertEqual(try XCTUnwrap(measurement.batteryDelta),-20,accuracy:0.001)
        XCTAssertTrue(measurement.summary.contains("idle post-stop seconds: 5.0"))
    }
}
