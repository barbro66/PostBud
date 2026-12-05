import SwiftUI
import AppKit

@main
struct PostBudApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() {
        // Headless mode, used by the scheduled background agent.
        let args = CommandLine.arguments
        if args.contains("--run") {
            exit(Job.run(firstRunNote: false))
        }
        // Re-registers the background agent, e.g. after a rebuild changed the app's signature.
        if args.contains("--reschedule") {
            try? Schedule.disable()
            do {
                try Schedule.enable()
                print("schedule: \(Schedule.status)")
                exit(0)
            } catch {
                print("schedule error: \(error.localizedDescription)")
                exit(1)
            }
        }
        // Used by the background job: --translate <folder> <language> <subject>
        if let i = args.firstIndex(of: "--translate"), args.count > i + 2 {
            let folder = URL(fileURLWithPath: args[i + 1])
            let target = args[i + 2]
            let subject = args.count > i + 3 ? args[i + 3] : ""
            let box = ExitBox()
            Task.detached {
                box.code = await Translator.run(folder: folder, target: target, subject: subject)
                box.done = true
            }
            // Keep the main run loop turning: the Translation framework may need it.
            let deadline = Date().addingTimeInterval(600)
            while !box.done && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
            exit(box.done ? box.code : 6)
        }
    }

    var body: some Scene {
        Window("PostBud", id: "main") {
            ContentView()
                .frame(width: 520)
        }
        .windowResizability(.contentSize)
    }
}

final class ExitBox: @unchecked Sendable { var code: Int32 = 0; var done = false }

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) { AuthServer.shared.stop() }
}
