import Foundation
import Security
import ServiceManagement
import AppKit

enum Paths {
    static let resources = Bundle.main.resourceURL!
    static let perlLib = resources.appendingPathComponent("perl/lib").path
    static let authScript = resources.appendingPathComponent("perl/bin/eboks-auth-mitid").path
    static let notifyScript = resources.appendingPathComponent("perl/eboks-notify.pl").path

    static var support: URL {
        let u = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PostBud", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static var log: URL { support.appendingPathComponent("postbud.log") }
    static var documents: URL { support.appendingPathComponent("documents", isDirectory: true) }
    static var seen: URL { support.appendingPathComponent("seen.txt") }
}

enum Keychain {
    private static let service = "dk.barbro.postbud"

    static func set(_ account: String, _ value: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account,
                                kSecReturnData as String: true,
                                kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete(_ account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}

enum Delivery: String { case mail, folder }
enum TranslatorEngine: String { case apple, claude }

enum Settings {
    static var delivery: Delivery {
        get { Delivery(rawValue: UserDefaults.standard.string(forKey: "delivery") ?? "") ?? .mail }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "delivery") }
    }
    static var folder: String {
        get { UserDefaults.standard.string(forKey: "folder")
              ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("e-Boks").path }
        set { UserDefaults.standard.set(newValue, forKey: "folder") }
    }
    /// Where documents are saved: the chosen folder, or app support when emailing.
    static var store: URL {
        delivery == .folder ? URL(fileURLWithPath: folder) : Paths.documents
    }
    /// Target language code for translation, or "" for none.
    static var translateTo: String {
        get { UserDefaults.standard.string(forKey: "translateTo") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "translateTo") }
    }
    /// Which translator to use: Apple's on-device translation (free) or Claude (API key).
    static var translator: TranslatorEngine {
        get { TranslatorEngine(rawValue: UserDefaults.standard.string(forKey: "translator") ?? "") ?? .apple }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "translator") }
    }
    /// Hours between checks; 0 means twice a day at 07:47 and 17:47.
    static var checkEvery: Int {
        get { UserDefaults.standard.integer(forKey: "checkEvery") }
        set { UserDefaults.standard.set(newValue, forKey: "checkEvery") }
    }
    static var email: String {
        get { UserDefaults.standard.string(forKey: "email") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "email") }
    }
}

enum Job {
    /// Runs one check for new post. Returns the perl exit status.
    @discardableResult
    static func run(firstRunNote: Bool) -> Int32 {
        guard let cpr = Keychain.get("cpr"), let pw = Keychain.get("password"),
              Settings.delivery == .folder || !Settings.email.isEmpty else {
            appendLog("Not set up yet: open PostBud to finish setup.")
            return 2
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [Paths.notifyScript]
        var env = ProcessInfo.processInfo.environment
        env["PERL5LIB"] = Paths.perlLib
        env["POSTBUD_DIR"] = Paths.support.path
        env["EBOKS_MAIL_TO"] = Settings.delivery == .mail ? Settings.email : ""
        env["POSTBUD_STORE"] = Settings.store.path
        env["POSTBUD_TRANSLATE"] = Settings.translateTo
        env["POSTBUD_BIN"] = Bundle.main.executablePath ?? ""
        try? FileManager.default.createDirectory(at: Settings.store, withIntermediateDirectories: true)
        p.environment = env
        let input = Pipe()
        p.standardInput = input
        if !FileManager.default.fileExists(atPath: Paths.log.path) {
            FileManager.default.createFile(atPath: Paths.log.path, contents: nil)
        }
        if let fh = try? FileHandle(forWritingTo: Paths.log) {
            fh.seekToEndOfFile()
            p.standardOutput = fh
            p.standardError = fh
        }
        do { try p.run() } catch {
            appendLog("Could not start perl: \(error.localizedDescription)")
            return 3
        }
        input.fileHandleForWriting.write(Data("\(cpr)\n\(pw)\n".utf8))
        try? input.fileHandleForWriting.close()
        p.waitUntilExit()
        return p.terminationStatus
    }

    static func appendLog(_ s: String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date())) \(s)\n"
        if let fh = try? FileHandle(forWritingTo: Paths.log) {
            fh.seekToEndOfFile(); fh.write(Data(line.utf8)); try? fh.close()
        } else {
            try? line.write(to: Paths.log, atomically: true, encoding: .utf8)
        }
    }

    static func lastLogLines(_ n: Int = 6) -> String {
        guard let s = try? String(contentsOf: Paths.log, encoding: .utf8) else { return "" }
        return s.split(separator: "\n").suffix(n).joined(separator: "\n")
    }
}

/// The twice-daily check. A plain launchd agent in ~/Library/LaunchAgents that
/// runs this app with --run. (SMAppService agents need a Developer ID or App
/// Store signature to pass macOS's launch constraints; PostBud is not signed
/// that way, so they never started.)
enum Schedule {
    static let label = "dk.barbro.postbud.schedule"
    static let legacy = SMAppService.agent(plistName: "dk.barbro.postbud.agent.plist")

    static var plist: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var isOn: Bool { FileManager.default.fileExists(atPath: plist.path) }
    static var needsApproval: Bool { false }
    static var status: String { isOn ? "on (\(plist.path))" : "off" }

    /// launchd start times for the chosen frequency, always at minute 47.
    static var calendar: [[String: Int]] {
        let n = Settings.checkEvery
        if n <= 0 { return [["Hour": 7, "Minute": 47], ["Hour": 17, "Minute": 47]] }
        if n == 1 { return [["Minute": 47]] }
        return stride(from: 0, to: 24, by: n).map { ["Hour": $0, "Minute": 47] }
    }

    static var describe: String {
        switch Settings.checkEvery {
        case ...0: return "07:47 and 17:47"
        case 1: return "every hour, at :47"
        default: return "every \(Settings.checkEvery) hours, at :47"
        }
    }
    static var describeDanish: String {
        switch Settings.checkEvery {
        case ...0: return "kl. 7.47 og 17.47"
        case 1: return "hver time"
        default: return "hver \(Settings.checkEvery). time"
        }
    }

    static func enable() throws {
        try? legacy.unregister()
        guard let exe = Bundle.main.executablePath else {
            throw NSError(domain: "PostBud", code: 4, userInfo: [NSLocalizedDescriptionKey: "Cannot find PostBud's own program."])
        }
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [exe, "--run"],
            "StartCalendarInterval": calendar,
            "ProcessType": "Background",
        ]
        try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plist, options: .atomic)
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        let rc = launchctl(["bootstrap", "gui/\(getuid())", plist.path])
        if rc != 0 {
            throw NSError(domain: "PostBud", code: 5, userInfo: [NSLocalizedDescriptionKey: "launchctl bootstrap failed (\(rc))."])
        }
    }

    static func disable() throws {
        try? legacy.unregister()
        launchctl(["bootout", "gui/\(getuid())/\(label)"])
        if isOn { try FileManager.default.removeItem(at: plist) }
    }

    @discardableResult
    private static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }
}

enum Mailer {
    /// Sends a short confirmation mail through Apple Mail. The first call makes
    /// macOS ask the user to let PostBud control Mail, which the scheduled job needs.
    static func sendConfirmation(to address: String) -> String? {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let body = "PostBud er sat op. Ny post fra e-Boks og Digital Post bliver sendt til denne adresse \(Schedule.describeDanish).\n\nPostBud is set up. New post from e-Boks and Digital Post will be sent to this address \(Settings.checkEvery > 0 ? Schedule.describe : "at " + Schedule.describe)."
        let src = """
        tell application "Mail"
            set m to make new outgoing message with properties {subject:"PostBud is set up", content:\(q(body)), visible:false}
            tell m to make new to recipient at end of to recipients with properties {address:\(q(address))}
            send m
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err { return (err[NSAppleScript.errorMessage] as? String) ?? "Mail could not send." }
        return nil
    }
}
