import AppIntents
import Foundation

// ===== 捕捉 App Intents（2026-12-22 第一批 1/3）=====
// 快捷指令／Siri／锁屏与操作按钮（经控制中心）共用：
// - 文字意图打开 App：参数入队列后预填进编辑器，用户确认保存
//   （Li 2026-12-22 22:19 定直达编辑器，不画新界面）；
// - 语音／照片意图打开 App 直达编辑器录音／选图态（麦克风与
//   选图权限在 App 内走系统流程，扩展里不录不选）。
// 本文件同时编进 App 与 BearyWidget（控制中心按钮意图类型
// 两边可达，同 BearyWriteDiaryIntent 先例）；AppShortcuts
// 注册只在 App target（BearyCaptureShortcuts.swift）。

/// 记一句进编辑器预填（快捷指令可传变量／听写结果）。
struct BearyCaptureTextIntent: AppIntent {
    static var title: LocalizedStringResource = "capture.intent.text.title"
    static var description = IntentDescription("capture.intent.text.description")
    static var openAppWhenRun: Bool = true

    @Parameter(title: "capture.intent.text.parameter")
    var text: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: IntentDialog(
                LocalizedStringResource("capture.intent.text.empty")))
        }
        guard trimmed.count <= BearyCaptureQueue.maxTextCount else {
            return .result(dialog: IntentDialog(
                LocalizedStringResource("capture.text.too_long")))
        }
        guard BearyCaptureQueue.enqueueText(trimmed, source: "intent") != nil else {
            return .result(dialog: IntentDialog(
                LocalizedStringResource("capture.intent.failed")))
        }
        BearyCaptureRequest.mark(.prefill)
        return .result(dialog: IntentDialog(
            LocalizedStringResource("capture.intent.text.done")))
    }
}

/// 语音记一句：打开 App 直达编辑器录音态。
struct BearyCaptureVoiceIntent: AppIntent {
    static var title: LocalizedStringResource = "capture.intent.voice.title"
    static var description = IntentDescription("capture.intent.voice.description")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        BearyCaptureRequest.mark(.voice)
        return .result()
    }
}

/// 选一张照片：打开 App 直达编辑器选图态。
struct BearyCapturePhotoIntent: AppIntent {
    static var title: LocalizedStringResource = "capture.intent.photo.title"
    static var description = IntentDescription("capture.intent.photo.description")
    static var openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        BearyCaptureRequest.mark(.photo)
        return .result()
    }
}
