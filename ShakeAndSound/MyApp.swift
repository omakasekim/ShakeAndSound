import SwiftUI
import AppKit

@main
struct MyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        if let iconImage = NSImage(named: "WaveSound") {
            NSApplication.shared.applicationIconImage = iconImage
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 980, minHeight: 680)
                // All backgrounds are dark; in the light appearance the sidebar text was black on them.
                .preferredColorScheme(.dark)
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
    }
}

/// Transcripts live in memory only, so quitting asks first when there is one.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let speech = SpeechTranscriptionService.shared
        guard speech.isTranscribing || !speech.segments.isEmpty else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "전사 내용을 버리고 종료할까요?"
        alert.informativeText = "전사 내용은 자동으로 저장되지 않습니다. 남기려면 취소한 뒤 '저장'으로 파일에 내보내세요."
        alert.addButton(withTitle: "취소")
        alert.addButton(withTitle: "버리고 종료")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}
