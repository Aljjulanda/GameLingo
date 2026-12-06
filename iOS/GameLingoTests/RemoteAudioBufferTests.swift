import XCTest
import AVFAudio
@testable import GameLingo

final class RemoteAudioBufferTests: XCTestCase {
    func testPlaybackUsesActualStereoPCMAndBoundsLatency() throws {
        let input = RemoteAudioBuffer(); input.enable(true)
        let pcm: [Int16] = [16384,-16384,8192,-8192]
        pcm.withUnsafeBufferPointer { input.append($0.baseAddress!,frames:2,channels:2,rate:48000) }
        let output = AVAudioPCMBuffer(pcmFormat:AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!,frameCapacity:4)!
        output.frameLength = 4
        input.render(4,into:UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList))
        XCTAssertEqual(output.floatChannelData![0][0],0.5,accuracy:0.0001)
        XCTAssertEqual(output.floatChannelData![1][0],-0.5,accuracy:0.0001)
        XCTAssertEqual(output.floatChannelData![0][2],0) // underrun, not a keepalive source
        let many = [Int16](repeating:8192,count:9600)
        for _ in 0..<20 { many.withUnsafeBufferPointer { input.append($0.baseAddress!,frames:4800,channels:2,rate:48000) } }
        XCTAssertLessThanOrEqual(Int(input.progress["queued_pcm_frames"]!)!,12000)
        input.enable(false); XCTAssertFalse(input.live); XCTAssertEqual(input.progress["queued_pcm_frames"],"0")
    }
    func testDisabledAndUnsupportedFormatsCannotClaimLivePlayback() {
        let input = RemoteAudioBuffer(); let pcm: [Int16] = [10,20]
        pcm.withUnsafeBufferPointer { input.append($0.baseAddress!,frames:1,channels:2,rate:48000) }
        XCTAssertFalse(input.live); input.enable(true)
        pcm.withUnsafeBufferPointer { input.append($0.baseAddress!,frames:1,channels:1,rate:44100) }
        XCTAssertFalse(input.live); XCTAssertEqual(input.progress["received_pcm_frames"],"0")
    }
}
