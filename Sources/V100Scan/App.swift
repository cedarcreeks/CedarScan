import AppKit
import SwiftUI
import V100Kit
import V100ScanUI

@main
struct V100ScanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("V100Scan") {
            ScanView(model: delegate.model)
                .task { await delegate.start() }
        }
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private var started = false

    func applicationDidFinishLaunching(_ n: Notification) {
        // a bare executable (swift run) is not a foreground app until it says so
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ n: Notification) { model.scanner.close() }

    func start() async {
        guard !started else { return }
        started = true
        await model.connect()
        if let i = CommandLine.arguments.firstIndex(of: "--self-test"), i + 1 < CommandLine.arguments.count {
            await SelfTest.run(model, report: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }
}
