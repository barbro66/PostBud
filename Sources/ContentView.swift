import SwiftUI
import AppKit

struct ContentView: View {
    @State private var cpr = Keychain.get("cpr") ?? ""
    @State private var password = Keychain.get("password") ?? ""
    @State private var email = Settings.email
    @State private var delivery = Settings.delivery
    @State private var folder = Settings.folder
    @State private var translateTo = Settings.translateTo
    @AppStorage("activated") private var activated = false

    @State private var showLogin = false
    @State private var showMobileSetup = false
    @State private var busy = false
    @State private var message: String?
    @State private var scheduleOn = Schedule.isOn
    @State private var checkEvery = Settings.checkEvery
    @State private var logTail = Job.lastLogLines()

    private var detailsValid: Bool {
        cpr.filter(\.isNumber).count == 10 && !password.isEmpty && (delivery == .folder || email.contains("@"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            GroupBox(label: Label("1. Your details", systemImage: "person.text.rectangle")) {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("CPR number") {
                        TextField("DDMMYY-XXXX", text: $cpr).textFieldStyle(.roundedBorder)
                    }
                    LabeledContent("e-Boks mobile password") {
                        SecureField("", text: $password).textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("This is the password for the e-Boks app, not your MitID.")
                            .font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Don't have one? Create it…") { showMobileSetup = true }
                            .buttonStyle(.link).font(.caption)
                    }
                    Picker("New post", selection: $delivery) {
                        Text("Email it to me").tag(Delivery.mail)
                        Text("Save to a folder").tag(Delivery.folder)
                    }
                    .pickerStyle(.segmented)
                    if delivery == .mail {
                        LabeledContent("Send to") {
                            TextField("you@example.com", text: $email).textFieldStyle(.roundedBorder)
                        }
                        Text("Sent from Apple Mail, so Mail must be set up on this Mac.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        LabeledContent("Folder") {
                            HStack {
                                Text(folder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button("Choose…") { chooseFolder() }
                            }
                        }
                        Text("Each letter gets its own subfolder. You also get a notification.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    TranslateRow(language: $translateTo)
                        .onChange(of: translateTo) { Settings.translateTo = translateTo.trimmingCharacters(in: .whitespaces) }
                }
                .padding(6)
            }

            GroupBox(label: Label("2. Connect this Mac with MitID", systemImage: "person.badge.key")) {
                HStack {
                    if activated {
                        Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Spacer()
                        Button("Connect again") { startLogin() }.disabled(!detailsValid || busy)
                    } else {
                        Text("You approve once in the MitID app. PostBud is then registered under Mobiladgang → Aktiverede enheder.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Log in with MitID") { startLogin() }
                            .buttonStyle(.borderedProminent).disabled(!detailsValid || busy)
                    }
                }
                .padding(6)
            }

            GroupBox(label: Label("3. Check for new post", systemImage: "clock")) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        if scheduleOn {
                            Label("On: \(Schedule.describe)", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Text(delivery == .mail ? "Emails each new letter with its documents attached."
                                                   : "Saves each new letter to your folder.")
                                .font(.callout)
                        }
                        Spacer()
                        if scheduleOn {
                            Button("Check now") { checkNow() }.disabled(busy)
                            Button("Turn off") { turnOff() }.disabled(busy)
                        } else {
                            Button("Turn on") { turnOn() }
                                .buttonStyle(.borderedProminent).disabled(!activated || !detailsValid || busy)
                        }
                    }
                    Picker("Check", selection: $checkEvery) {
                        Text("Twice a day (07:47 and 17:47)").tag(0)
                        Text("Every 6 hours").tag(6)
                        Text("Every 3 hours").tag(3)
                        Text("Every hour").tag(1)
                    }
                    .fixedSize()
                    .onChange(of: checkEvery) {
                        Settings.checkEvery = checkEvery
                        if scheduleOn {
                            do { try Schedule.enable() } catch { message = "Could not change the schedule: \(error.localizedDescription)" }
                        }
                    }
                    if !logTail.isEmpty {
                        Text(logTail).font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(6).textSelection(.enabled)
                    }
                    HStack {
                        Button("Show documents") {
                            try? FileManager.default.createDirectory(at: Settings.store, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(Settings.store)
                        }
                        Button("Open log") { NSWorkspace.shared.open(Paths.log) }
                    }
                    .buttonStyle(.link).font(.caption)
                }
                .padding(6)
            }

            if let message {
                Text(message).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if busy { ProgressView().controlSize(.small) }

            Text("PostBud is an unofficial client that uses e-Boks's mobile API. It may stop working when e-Boks or MitID change their login. Your details stay in this Mac's Keychain.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .sheet(isPresented: $showLogin) {
            LoginSheet(password: password) { outcome in
                showLogin = false
                AuthServer.shared.stop()
                switch outcome {
                case .activated?: activated = true; message = nil
                case .failed(let m)?: message = "MitID login failed: \(m)"
                case nil: break
                }
            }
        }
        .sheet(isPresented: $showMobileSetup) {
            MobilePasswordSheet { chosen in
                showMobileSetup = false
                if let chosen { password = chosen; saveDetails() }
            }
        }
        .onDisappear { saveDetails() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
            VStack(alignment: .leading) {
                Text("PostBud").font(.title2).bold()
                Text("Your e-Boks and Digital Post, delivered to your Mac.").foregroundStyle(.secondary)
            }
        }
    }

    private func saveDetails() {
        let digits = cpr.filter(\.isNumber)
        if digits.count == 10 { Keychain.set("cpr", digits) }
        if !password.isEmpty { Keychain.set("password", password) }
        Settings.email = email.trimmingCharacters(in: .whitespaces)
        Settings.delivery = delivery
        Settings.folder = folder
        Settings.translateTo = translateTo
    }

    private func startLogin() {
        saveDetails()
        message = nil
        do { try AuthServer.shared.start(); showLogin = true }
        catch { message = error.localizedDescription }
    }

    private func turnOn() {
        saveDetails()
        busy = true; message = nil
        DispatchQueue.global().async {
            // First run marks existing post as seen, so nothing old is sent.
            let status = Job.run(firstRunNote: true)
            DispatchQueue.main.async {
                if status != 0 {
                    busy = false
                    logTail = Job.lastLogLines()
                    message = "The first check failed. See the log. Check your CPR number and password, or connect again with MitID."
                    return
                }
                if Settings.delivery == .mail, let err = Mailer.sendConfirmation(to: Settings.email) {
                    message = "Apple Mail could not send: \(err). Allow PostBud to control Mail in System Settings → Privacy & Security → Automation."
                }
                do { try Schedule.enable() } catch { message = "Could not turn on the schedule: \(error.localizedDescription)" }
                if Schedule.needsApproval {
                    message = "Allow PostBud in System Settings → General → Login Items & Extensions, then come back."
                }
                scheduleOn = Schedule.isOn || Schedule.needsApproval
                logTail = Job.lastLogLines()
                busy = false
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use this folder"
        panel.directoryURL = URL(fileURLWithPath: folder).deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { folder = url.path; saveDetails() }
    }

    private func checkNow() {
        busy = true
        DispatchQueue.global().async {
            Job.run(firstRunNote: false)
            DispatchQueue.main.async { logTail = Job.lastLogLines(); busy = false }
        }
    }

    private func turnOff() {
        try? Schedule.disable()
        scheduleOn = Schedule.isOn
    }
}
