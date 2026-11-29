import XCTest
import ZIPFoundation
@testable import GameLingo

/// Native protected-file/export fixtures; execution requires the explicitly authorized CI build.
final class SessionReportExportTests: XCTestCase {
    private func exported(_ store: SessionReportStore, _ report: SessionDiagnosticReport?) async throws -> URL {
        let ready = expectation(description:"Report output available")
        var result: Result<URL,Error>?
        store.export(report) { result = $0; ready.fulfill() }
        await fulfillment(of:[ready],timeout:10)
        return try XCTUnwrap(result).get()
    }
    private func decode(_ data: Data) throws -> SessionDiagnosticReport {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(SessionDiagnosticReport.self,from:data)
    }
    func testOneOfflineArchiveContainsPhoneAndMissingTVAndPreservesEarlierSession() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SessionReportStore(root:root)
        let recorder = SessionReportRecorder()
        let id = recorder.start(metadata:["app_version":"fixture","source_commit":"unknown"],now:1)
        recorder.event("success",token:id,now:2); recorder.stop(id,now:3)
        let value = try XCTUnwrap(recorder.snapshot())
        let exported = expectation(description:"bounded offline ZIP")
        var result: Result<URL,Error>?
        store.export(value) { result = $0; exported.fulfill() }
        await fulfillment(of:[exported],timeout:5)
        let url = try XCTUnwrap(result).get()
        let archive = try Archive(url:url,accessMode:.read)
        XCTAssertNotNil(archive["report.json"]); XCTAssertNotNil(archive["summary.txt"])
        XCTAssertLessThan(try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? .max,SessionReportStore.fileBudget)
        let later = recorder.start(metadata:[:],now:4)
        recorder.event("cancelled",token:later)
        store.checkpoint(try XCTUnwrap(recorder.snapshot()))
        let restored = expectation(description:"previous report still shareable without TV")
        store.export(value) { response in
            switch response {
            case .success: break
            case .failure(let error): XCTFail("Previous report export failed: \(error)")
            }
            restored.fulfill()
        }
        await fulfillment(of:[restored],timeout:5)
        XCTAssertTrue(FileManager.default.fileExists(atPath:root.appendingPathComponent(id+".json").path))
    }
    func testSaturatedSessionExportsVerifiedArchiveAndRestoresAfterReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SessionReportStore(root:root), recorder = SessionReportRecorder()
        let id = recorder.start(metadata:["fixture":"synthetic two-hour-sized bounded suffix; not device evidence"])
        for index in 0..<5000 {
            recorder.event("fixture.observed",token:id,fields:["source":String(repeating:"Game text نص عربي ",count:15)],every:2)
            recorder.resource(DiagnosticResource(uptime:Double(index),cpuOneCorePercent:42,battery:0.8,rssBytes:1,active:true,charge:2,thermal:0,queueDepth:1,contextEntries:5),token:id)
        }
        recorder.stop(id)
        let input = try XCTUnwrap(recorder.snapshot(summary:"Synthetic fixture summary"))
        let first = try await exported(store,input)
        var data = Data()
        do {
            let archive = try Archive(url:first,accessMode:.read)
            let entry = try XCTUnwrap(archive["report.json"])
            let crc = try archive.extract(entry,bufferSize:65536,skipCRC32:false) { data.append($0) }
            XCTAssertEqual(crc,entry.checksum)
            XCTAssertNotNil(archive["summary.txt"])
        }
        let restored = try decode(data)
        XCTAssertEqual(restored.sessionID,id)
        XCTAssertEqual(restored.resources.count,SessionReportRecorder.resourceLimit)
        XCTAssertEqual(restored.counters["fixture.observed"],5000)
        XCTAssertGreaterThan(restored.resourceEvictions,0)
        let second = try await exported(SessionReportStore(root:root),nil)
        XCTAssertNotEqual(first,second,"Repeated export must publish a new closed file, not replace an open ZIP")
        XCTAssertTrue(FileManager.default.fileExists(atPath:second.path))
    }
    func testArchiveFailureReturnsOneExplicitJSONReport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SessionReportStore(root:root,archiveWriter:{ _,_,_ in throw NSError(domain:NSCocoaErrorDomain,code:NSFileWriteNoPermissionError) })
        let recorder = SessionReportRecorder(); let id = recorder.start(metadata:[:]); recorder.stop(id)
        let url = try await exported(store,recorder.snapshot(summary:"Still useful without ZIP"))
        XCTAssertEqual(url.pathExtension,"json")
        let report = try decode(Data(contentsOf:url))
        XCTAssertEqual(report.sessionID,id)
        XCTAssertEqual(report.summary,"Still useful without ZIP")
        XCTAssertTrue(report.metadata["export_details"]?.contains("json_fallback") == true)
        XCTAssertTrue(report.metadata["export_details"]?.contains("archive.write") == true)
        XCTAssertTrue(report.metadata["export_details"]?.contains(String(NSFileWriteNoPermissionError)) == true)
    }
    func testLiveSnapshotSurvivesCheckpointStorageFailureAndInvalidSample() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:parent) }
        let blocked = parent.appendingPathComponent("not-a-directory"); try Data("fixture".utf8).write(to:blocked)
        let store = SessionReportStore(root:blocked,exportRoot:parent.appendingPathComponent("cache"))
        let recorder = SessionReportRecorder(); let id = recorder.start(metadata:[:]); recorder.stop(id)
        var report = try XCTUnwrap(recorder.snapshot())
        report.resources = [DiagnosticResource(uptime:1,cpuOneCorePercent:.nan,battery:nil,rssBytes:1,active:true,charge:0,thermal:0,queueDepth:0,contextEntries:0)]
        let url = try await exported(store,report)
        let archive = try Archive(url:url,accessMode:.read); var data = Data()
        _ = try archive.extract(XCTUnwrap(archive["report.json"]),bufferSize:65536,skipCRC32:false) { data.append($0) }
        let output = try decode(data)
        XCTAssertTrue(output.resources.isEmpty)
        XCTAssertEqual(output.resourceEvictions,1)
        XCTAssertTrue(output.metadata["export_details"]?.contains("checkpoint_warning") == true)
        XCTAssertTrue(output.metadata["export_details"]?.contains("invalid_resource_samples_omitted") == true)
        XCTAssertEqual(try Data(contentsOf:blocked),Data("fixture".utf8))
    }
    func testNoSessionHasSpecificMessageInsteadOfGenericExportFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        do { _ = try await exported(SessionReportStore(root:root),nil); XCTFail("No session should not export unrelated content") }
        catch { XCTAssertTrue(error.localizedDescription.contains("لا توجد جلسة مسجلة")) }
    }
}
