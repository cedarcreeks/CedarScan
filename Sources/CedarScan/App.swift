import AppKit
import SwiftUI
import CedarScanKit
import CedarScanUI

@main
struct CedarScanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("CedarScan") {
            ScanView(model: delegate.model)
                .tint(Self.cedar)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appInfo) { Button("\(Tx.t("about")) CedarScan") { Self.about() } }
        }
    }

    /// CedarLabs' cedar (#92552F), the accent of the CedarLabs apps.
    static let cedar = Color(.sRGB, red: 0x92 / 255, green: 0x55 / 255, blue: 0x2F / 255)

    /// The standard About panel, signed by CedarLabs, with a link to the project.
    @MainActor static func about() {
        let link = "https://github.com/cedarcreeks/CedarScan"
        let text = NSMutableAttributedString(string: "\(Tx.t("about.by"))\n\n\(Tx.t("about.what"))\n\n",
                                             attributes: [.font: NSFont.systemFont(ofSize: 11),
                                                          .foregroundColor: NSColor.secondaryLabelColor])
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: 12, weight: .semibold),
                          range: NSRange(location: 0, length: (Tx.t("about.by") as NSString).length))
        text.append(NSAttributedString(string: "github.com/cedarcreeks/CedarScan",
                                       attributes: [.font: NSFont.systemFont(ofSize: 11), .link: URL(string: link)!]))
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        text.addAttribute(.paragraphStyle, value: centred, range: NSRange(location: 0, length: text.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: text])
        NSApp.activate(ignoringOtherApps: true)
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
        model.scanner.closeOnTermination()
        // From here, not from the window's `.task`: SwiftUI runs a view's task only once the window is drawn, and a window
        // that opens hidden (behind a full-screen app, in another Space) is not, so the app never connected (21-dec).
        Task { await start() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ n: Notification) {
        model.scanner.cancel()
        model.scanner.close()
    }

    func start() async {
        guard !started else { return }
        started = true
        model.keepsSettings = !CommandLine.arguments.contains { ["--self-test", "--lag-test", "--power-test"].contains($0) }
        if let i = CommandLine.arguments.firstIndex(of: "--lag-test"), i + 2 < CommandLine.arguments.count {
            await SelfTest.lag(model, image: URL(fileURLWithPath: CommandLine.arguments[i + 1]),
                               report: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
        }
        await model.connect()
        if let i = CommandLine.arguments.firstIndex(of: "--power-test"), i + 1 < CommandLine.arguments.count {
            await SelfTest.power(model, report: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
        if let i = CommandLine.arguments.firstIndex(of: "--self-test"), i + 1 < CommandLine.arguments.count {
            await SelfTest.run(model, report: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        }
    }
}
