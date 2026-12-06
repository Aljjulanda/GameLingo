import AVFAudio
import UIKit

/// Opt-in playback of actual PS5 PCM. Audio playback alone is not proof of
/// ongoing OCR, translation or delivery while the phone is locked.
@MainActor
final class BackgroundAudio {
    var onChange: ((Bool,Bool,String) -> Void)?
    var onRecovery: (() -> Void)?
    private var engine: AVAudioEngine?
    let buffer = RemoteAudioBuffer()
    private var observers: [NSObjectProtocol] = []
    private(set) var wanted = false
    private(set) var interrupted = false
    private let session = AVAudioSession.sharedInstance()
    private var lastRecoveryAttempt = -100.0
    init() {
        buffer.onArrival = { [weak self] in Task { @MainActor in self?.recover() } }
        buffer.onStarvation = { [weak self] in Task { @MainActor in self?.recover() } }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName:AVAudioSession.interruptionNotification,object:nil,queue:.main) { [weak self] note in
            Task { @MainActor [weak self] in self?.interruption(note) }
        })
        observers.append(center.addObserver(forName:AVAudioSession.mediaServicesWereResetNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }; self.engine = nil
                self.onChange?(false,self.interrupted,"أُعيدت خدمات الصوت")
                if self.wanted { self.lastRecoveryAttempt = -100; self.recover(); self.onRecovery?() }
            }
        })
        observers.append(center.addObserver(forName:AVAudioSession.routeChangeNotification,object:nil,queue:.main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wanted else { return }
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
    func start() {
        guard !wanted else { return }
        wanted = true; buffer.enable(true)
        onChange?(false,false,"بانتظار صوت PS5 الحقيقي؛ تشغيل الخلفية غير مثبت بعد")
    }
    func recover(foreground: Bool = false) {
        guard wanted else { return }
        guard buffer.live else {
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
        guard wanted, buffer.live, !interrupted, engine?.isRunning != true else { return }
        lastRecoveryAttempt = ProcessInfo.processInfo.systemUptime
        do {
            try session.setCategory(.playback,mode:.default,options:[.mixWithOthers])
            try session.setPreferredIOBufferDuration(0.1)
            try session.setActive(true)
            let engine = AVAudioEngine()
            let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:2)!
            let source = AVAudioSourceNode(format:format) { [buffer] silence,_,frames,buffers -> OSStatus in
                silence.pointee = ObjCBool(!buffer.render(Int(frames),into:UnsafeMutableAudioBufferListPointer(buffers)))
                return noErr
            }
            engine.attach(source); engine.connect(source,to:engine.mainMixerNode,format:format)
            engine.prepare(); try engine.start(); self.engine = engine
            onChange?(true,false,"صوت PS5 الحقيقي نشط؛ اختبر وصول حوار جديد أثناء القفل")
        } catch {
            engine?.stop(); engine = nil
            onChange?(false,false,"تعذر تفعيل تجربة الخلفية · \((error as NSError).code)")
        }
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
        wanted = false; interrupted = false; buffer.enable(false); engine?.stop(); engine = nil
        try? session.setActive(false,options:.notifyOthersOnDeactivation)
        onChange?(false,false,"تجربة الخلفية متوقفة")
    }
}
