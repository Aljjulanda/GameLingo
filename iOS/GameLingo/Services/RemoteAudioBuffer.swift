import AVFAudio
import Foundation

/// 250 ms ring, fed only by actual decoded Remote Play PCM. No synthetic source
/// is used to maintain background execution. Underruns are zero-filled for audio
/// safety; the owner stops playback when input is absent for two seconds.
final class RemoteAudioBuffer {
    private let lock = NSLock()
    private var samples = [Float](repeating:0,count:24_000)
    private var head = 0
    private var count = 0
    private var enabled = false
    private var arrival = -Double.infinity
    private var received: UInt64 = 0
    private var rendered: UInt64 = 0
    private var notificationAt = -Double.infinity
    var onArrival: (() -> Void)?
    var onStarvation: (() -> Void)?
    private var reportedStarvation = false
    func enable(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        enabled = value; head = 0; count = 0; arrival = -.infinity; notificationAt = -.infinity; reportedStarvation = false
    }
    func append(_ pcm: UnsafePointer<Int16>,frames: Int,channels: UInt32,rate: UInt32) {
        guard frames > 0, frames <= 5760, channels == 2, rate == 48000 else { return }
        lock.lock()
        guard enabled else { lock.unlock(); return }
        let now = ProcessInfo.processInfo.systemUptime
        arrival = now; received &+= UInt64(frames)
        reportedStarvation = false
        let size = frames*2
        if count+size > samples.count { let drop = count+size-samples.count; head = (head+drop)%samples.count; count -= drop }
        for i in 0..<size { samples[(head+count+i)%samples.count] = Float(pcm[i])/32768 }
        count += size
        let notify = now-notificationAt >= 1
        if notify { notificationAt = now }
        lock.unlock()
        if notify { onArrival?() }
    }
    @discardableResult
    func render(_ frames: Int, into buffers: UnsafeMutableAudioBufferListPointer) -> Bool {
        lock.lock()
        let available = min(frames,count/2)
        for channel in 0..<min(2,buffers.count) {
            guard let bytes = buffers[channel].mData else { continue }
            let output = bytes.assumingMemoryBound(to:Float.self)
            for i in 0..<frames { output[i] = i < available ? samples[(head+i*2+channel)%samples.count] : 0 }
        }
        head = (head+available*2)%samples.count; count -= available*2; rendered &+= UInt64(available)
        let starved = !reportedStarvation && ProcessInfo.processInfo.systemUptime-arrival >= 2
        if starved { reportedStarvation = true }
        lock.unlock()
        if starved { onStarvation?() }
        return available > 0
    }
    var live: Bool { lock.lock(); defer { lock.unlock() }; return enabled && ProcessInfo.processInfo.systemUptime-arrival < 2 }
    var progress: [String:String] {
        lock.lock(); defer { lock.unlock() }
        return ["received_pcm_frames":String(received),"rendered_pcm_frames":String(rendered),"queued_pcm_frames":String(count/2),"last_pcm_uptime":arrival.isFinite ? String(arrival) : "none"]
    }
}
