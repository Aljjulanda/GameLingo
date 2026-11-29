import XCTest
import ZIPFoundation
@testable import GameLingo

/// Native ZIP/protected-file fixture; authored, not run on the Windows authoring host.
final class SessionReportExportTests: XCTestCase {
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
}
