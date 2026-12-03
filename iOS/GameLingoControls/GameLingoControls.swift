import SwiftUI
import WidgetKit
import AppIntents

/// Compiled only in the extension target: no app-process routing, PS5,
/// model loading or notification delivery is needed to prove this action.
struct DiagnoseControlIntent: AppIntent {
    static var title: LocalizedStringResource = "Test GameLingo Control"
    static var openAppWhenRun = false
    func perform() async throws -> some IntentResult {
        ControlCommandReceipt.record("extension.diagnostic.executed",extensionProcess:true)
        return .result()
    }
}

@main
struct GameLingoControls: WidgetBundle {
    var body: some Widget {
        TranslationControl()
        DiagnosticControl()
    }
}

struct DiagnosticControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind:"dev.gamelingo.ios.control-diagnostic") {
            ControlWidgetButton(action:DiagnoseControlIntent()) {
                Label("اختبار GameLingo",systemImage:"checkmark.circle")
            }
        }
        .displayName("اختبار تحكم GameLingo")
        .description("اختبار الزر فقط؛ لا يبدأ جلسة. راجع النتيجة في إعدادات GameLingo.")
    }
}
struct TranslationControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind:SessionControlStore.kind,provider:SessionValueProvider()) { snapshot in
            // The app resolves the action against its actual coordinator. An
            // unavailable/expired shared snapshot cannot turn an OFF tap into ON.
            // ControlWidgetTemplateBuilder on iOS 18 has no conditional branch.
            ControlWidgetButton(action:ToggleTranslationIntent()) {
                Label(snapshot.enabledValue() == nil ? "حالة الجلسة غير متاحة" : snapshot.phase.rawValue.capitalized,systemImage:"gamecontroller.fill")
            }
        }
        .displayName("GameLingo")
        .description("بدء أو إيقاف ترجمة اللعبة باستخدام إعداداتك المحفوظة")
    }
}

struct SessionValueProvider: ControlValueProvider {
    var previewValue: SessionControlSnapshot { SessionControlSnapshot(phase:.stopped,updated:Date()) }
    func currentValue() async throws -> SessionControlSnapshot { SessionControlStore.snapshot() }
}
