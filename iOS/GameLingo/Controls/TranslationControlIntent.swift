import AppIntents
import WidgetKit
#if GAMELINGO_APP
import UIKit
#endif

@available(iOS 18.0, *)
struct ToggleTranslationIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle GameLingo Translation"
    static var openAppWhenRun: Bool = false
    @MainActor func perform() async throws -> some IntentResult {
        #if GAMELINGO_APP
        ControlCommandReceipt.record("app.received.toggle")
        do {
            if AppModel.shared.controlStartNeedsForeground && !AppModel.shared.controlEnabled {
                try await requestToContinueInForeground()
            }
            try AppModel.shared.toggleTranslationFromControl()
            ControlCommandReceipt.record("app.accepted.toggle",detail:AppModel.shared.sessionStatus)
        } catch {
            ControlCommandReceipt.record("app.failed.toggle",detail:error.localizedDescription)
            ControlCenter.shared.reloadControls(ofKind:SessionControlStore.kind)
            throw error
        }
        #else
        ControlCommandReceipt.record("extension.wrongProcess.toggle",extensionProcess:true)
        throw TranslationControlError(message:"تعذر تنفيذ التحكم داخل التطبيق. افتح GameLingo مرة واحدة وتأكد من تضمين امتداد التحكم عند التوقيع.")
        #endif
        ControlCenter.shared.reloadControls(ofKind:SessionControlStore.kind)
        return .result()
    }
}

@available(iOS 18.0, *)
@available(iOSApplicationExtension, unavailable)
extension ToggleTranslationIntent: ForegroundContinuableIntent {}

@available(iOS 18.0, *)
struct SetTranslationIntent: SetValueIntent {
    static var title: LocalizedStringResource = "GameLingo Translation"
    static var openAppWhenRun: Bool = false
    @Parameter(title:"Translation enabled") var value: Bool
    @MainActor func perform() async throws -> some IntentResult {
        #if GAMELINGO_APP
        // Execute against the same model as the UI, including a cold launch.
        ControlCommandReceipt.record("app.received.set",detail:String(value))
        do {
            if value && AppModel.shared.controlStartNeedsForeground && !AppModel.shared.controlSessionExecuting {
                // Ask iOS to open the app before requesting a new session. This is
                // an explicit user action, not a cold background entitlement.
                try await requestToContinueInForeground()
            }
            try AppModel.shared.setTranslationFromControl(value)
            ControlCommandReceipt.record("app.accepted.set",detail:AppModel.shared.sessionStatus)
        } catch {
            ControlCommandReceipt.record("app.failed.set",detail:error.localizedDescription)
            ControlCenter.shared.reloadControls(ofKind:SessionControlStore.kind)
            throw error
        }
        #else
        ControlCommandReceipt.record("extension.wrongProcess.set",extensionProcess:true)
        // Never silently succeed after executing in the wrong process.
        throw TranslationControlError(message:"تعذر تشغيل التحكم. افتح GameLingo مرة واحدة وتأكد من توقيع التطبيق وامتداد التحكم معًا.")
        #endif
        ControlCenter.shared.reloadControls(ofKind:SessionControlStore.kind)
        return .result()
    }
}

// iOS 18 runs this intent in the app process, initially in the background.
// This does not grant unlimited background Remote Play/OCR execution time.
@available(iOS 18.0, *)
@available(iOSApplicationExtension, unavailable)
extension SetTranslationIntent: ForegroundContinuableIntent {}

struct TranslationControlError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}
