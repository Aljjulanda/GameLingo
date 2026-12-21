import AVFAudio
import UIKit

@MainActor
protocol BackgroundAudioPlayback: AnyObject {
    var isRunning: Bool { get }
    func stop()
}

/// One optional source at a time: actual PS5 PCM or an explicit silent
/// experiment. Playback alone does not prove locked-screen translation.
@MainActor
final class BackgroundAudio {
    var onChange: ((Bool,Bool,String) -> Void)?
    var onRecovery: (() -> Void)?
    private var engine: BackgroundAudioPlayback?
    private let makePlayback: (BackgroundAudioMode,RemoteAudioBuffer) throws -> BackgroundAudioPlayback
    let buffer = RemoteAudioBuffer()
    private var observers: [NSObjectProtocol] = []
    private(set) var mode: BackgroundAudioMode = .off
    var wanted: Bool { mode != .off }
    private(set) var interrupted = false
    private let session = AVAudioSession.sharedInstance()
    private var lastRecoveryAttempt = -100.0
    convenience init() {
        self.init(makePlayback: { try SystemBackgroundAudioPlayback(mode:$0,buffer:$1) })
    }
    init(makePlayback: @escaping (BackgroundAudioMode,RemoteAudioBuffer) throws -> BackgroundAudioPlayback) {
        self.makePlayback = makePlayback
        buffer.onArrival = { [weak self] in Task { @MainActor in self?.recover() } }
        buffer.onStarvation = { [weak self] in Task { @MainActor in self?.recover() } }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName:AVAudioSession.interruptionNotification,object:nil,queue:.main) { [weak self] note in
            Task { @MainActor [weak self] in self?.interruption(note) }
        })
        observers.append(center.addObserver(forName:AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wanted else { return }; self.engine?.stop(); self.engine = nil
                self.onChange?(false,self.interrupted,"أُعيدت خدمات الصوت")
                if !self.interrupted { self.lastRecoveryAttempt = -100 }
                self.recover(); self.onRecovery?()
            }
        })
        observers.append(center.addObserver(forName:AVAudioSession.routeChangeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wanted else { return }
                self.engine?.stop(); self.engine = nil
                if !self.interrupted { self.lastRecoveryAttempt = -100 }
                self.onChange?(false,self.interrupted,"تغيّر مخرج الصوت؛ جارٍ استعادة النمط المختار")
                self.recover()
                self.onRecovery?()
            }
        })
        observers.append(center.addObserver(forName:AVAudioSession.silenceSecondaryAudioHintNotification,object:nil,queue:.main) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, self.wanted,
                      let raw = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
                      AVAudioSession.SilenceSecondaryAudioHintType(rawValue:raw) == .end else { return }
                self.lastRecoveryAttempt = -100; self.recover(); self.onRecovery?()
            }
        })
    }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    func start(mode selected: BackgroundAudioMode) {
        guard selected != .off else { stop(); return }
        guard mode != selected else { recover(); return }
        // Retire the previous source and its queued PCM before selecting the
        // next. Changing modes must not override a system interruption.
        engine?.stop(); engine = nil; mode = selected
        if !interrupted { lastRecoveryAttempt = -100 }
        buffer.enable(selected.receivesRemoteAudio)
        onChange?(false,interrupted,selected == .real ? "بانتظار صوت PS5 الحقيقي؛ تشغيل الخلفية غير مثبت بعد" : "جارٍ تفعيل تجربة الصوت الصامت")
        recover()
    }
    func recover(foreground: Bool = false) {
        guard wanted else { return }
        guard mode.canPlay(hasPCM:buffer.live) else {
            if engine != nil { engine?.stop(); engine = nil; onChange?(false,interrupted,"انقطع صوت PS5؛ لا يوجد صوت مولد لإبقاء التطبيق نشطًا") }
            return
        }
        // Foreground reactivation is an additional opportunity if the system did
        // not deliver interruption-ended. Never contend with another audible app.
        let now = ProcessInfo.processInfo.systemUptime
        if interrupted {
            guard !session.isOtherAudioPlaying, !session.secondaryAudioShouldBeSilencedHint,
                  foreground || now-lastRecoveryAttempt >= 15 else { return }
            interrupted = false
        }
        if engine?.isRunning != true && (foreground || now-lastRecoveryAttempt >= 2) { activate() }
    }
    private func activate() {
        guard wanted, mode.canPlay(hasPCM:buffer.live), !interrupted, engine?.isRunning != true else { return }
        lastRecoveryAttempt = ProcessInfo.processInfo.systemUptime
        do {
            engine = try makePlayback(mode,buffer)
            onChange?(true,false,mode == .real ? "صوت PS5 الحقيقي نشط؛ اختبر وصول حوار جديد أثناء القفل" : "تجربة الصوت الصامت نشطة؛ استمرار الترجمة بالخلفية غير مضمون")
        } catch {
            engine?.stop(); engine = nil
            onChange?(false,false,"تعذر تفعيل تجربة الخلفية · \((error as NSError).code)")
        }
    }
    /// The real branch keeps its bounded underrun handling and never switches
    /// to the generator. Silent playback never reads or requires Remote PCM.
    nonisolated static func render(mode: BackgroundAudioMode, buffer: RemoteAudioBuffer, frames: Int,
                                   into buffers: UnsafeMutableAudioBufferListPointer) -> Bool {
        if mode == .real { return buffer.render(frames,into:buffers) }
        for output in buffers {
            if let bytes = output.mData { memset(bytes,0,Int(output.mDataByteSize)) }
        }
        return false
    }
    private func interruption(_ note: Notification) {
        guard wanted else { return }
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue:raw) else { return }
        if type == .began {
            interrupted = true; engine?.stop(); engine = nil
            lastRecoveryAttempt = ProcessInfo.processInfo.systemUptime
            let suspended = note.userInfo?[AVAudioSessionInterruptionWasSuspendedKey] as? Bool ?? false
            onChange?(false,true,suspended ? "علّق iOS جلسة الصوت؛ نية الترجمة محفوظة" : "الصوت متوقف بسبب مقاطعة؛ نية الترجمة محفوظة")
        } else {
            let options = AVAudioSession.InterruptionOptions(rawValue:note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
            interrupted = !options.contains(.shouldResume)
            if wanted && !interrupted { activate(); onRecovery?() }
            else { onChange?(false,interrupted,"بانتظار سماح النظام باستئناف الصوت") }
        }
    }
    func stop() {
        mode = .off; interrupted = false; buffer.enable(false); engine?.stop(); engine = nil
        lastRecoveryAttempt = -100
        try? session.setActive(false,options:.notifyOthersOnDeactivation)
        onChange?(false,false,"تجربة الخلفية متوقفة")
    }
}

/// The system backend is replaceable in lifecycle tests so they exercise the
/// service's actual transitions without requiring an audible Simulator device.
@MainActor
private final class SystemBackgroundAudioPlayback: BackgroundAudioPlayback {
    private let engine = AVAudioEngine()
    var isRunning: Bool { engine.isRunning }
    init(mode: BackgroundAudioMode, buffer: RemoteAudioBuffer) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback,mode:.default,options:[.mixWithOthers])
        try session.setPreferredIOBufferDuration(0.1)
        try session.setActive(true)
        let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
        let source = AVAudioSourceNode(format:format) { silence,_,frames,buffers -> OSStatus in
            silence.pointee = ObjCBool(!BackgroundAudio.render(mode:mode,buffer:buffer,frames:Int(frames),into:UnsafeMutableAudioBufferListPointer(buffers)))
            return noErr
        }
        engine.attach(source); engine.connect(source,to:engine.mainMixerNode,format:format)
        engine.prepare()
        do { try engine.start() } catch { engine.stop(); throw error }
    }
    func stop() { engine.stop() }
}
