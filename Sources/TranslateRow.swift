import SwiftUI
import AppKit
import Translation

struct TranslateRow: View {
    @Binding var language: String
    @State private var engine = Settings.translator
    @State private var apiKey = Keychain.get("anthropic") ?? ""
    @State private var testResult: String?
    @State private var testing = false
    @State private var appleStatus: LanguageAvailability.Status?
    @State private var download: TranslationSession.Configuration?

    private let common = ["English", "German", "Ukrainian", "Arabic", "Polish", "Romanian", "Lithuanian",
                          "Turkish", "Persian", "Somali", "Tigrinya", "Urdu", "Tamil", "Vietnamese", "Chinese",
                          "Spanish", "French", "Italian", "Portuguese", "Russian", "Swedish", "Norwegian"]

    private var appleHeadless: Bool {
        if #available(macOS 26.0, *) { return true } else { return false }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Translate into") {
                HStack {
                    TextField("Don't translate", text: $language).textFieldStyle(.roundedBorder)
                    Menu("Choose") {
                        Button("Don't translate") { language = "" }
                        Divider()
                        ForEach(common, id: \.self) { l in Button(l) { language = l } }
                    }
                    .fixedSize()
                }
            }
            if !language.isEmpty {
                LabeledContent("Translator") {
                    Picker("", selection: $engine) {
                        Text("Apple, on this Mac (free)").tag(TranslatorEngine.apple)
                        Text("Claude (API key)").tag(TranslatorEngine.claude)
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    .onChange(of: engine) { Settings.translator = engine; testResult = nil }
                }
                if engine == .apple { appleRows } else { claudeRows }
            }
        }
        .task(id: language) { await refreshStatus() }
        .translationTask(download) { session in
            try? await session.prepareTranslation()
            await refreshStatus()
            download = nil
        }
    }

    @ViewBuilder private var appleRows: some View {
        HStack {
            appleStatusText
            Spacer()
            if appleStatus == .supported, let lang = AppleTranslate.language(for: language) {
                Button("Download language") {
                    download = TranslationSession.Configuration(source: AppleTranslate.source, target: lang)
                }
            }
            if appleStatus == .installed, appleHeadless {
                Button("Test") {
                    testing = true; testResult = nil
                    Task {
                        if #available(macOS 26.0, *) { testResult = await AppleTranslate.test(language: language) }
                        testing = false
                    }
                }
                .disabled(testing)
            }
        }
        testLine
        Text("Letters are translated on this Mac by Apple's translation, so they stay private and it costs nothing. Scanned letters are read with text recognition first. The wording is plainer than Claude's and tables lose their layout. The Danish original is the authoritative version.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var appleStatusText: some View {
        if !appleHeadless {
            Text("Needs macOS 26 or later. Choose Claude instead.").font(.caption).foregroundStyle(.orange)
        } else {
            switch appleStatus {
            case .installed?:
                Label("Danish → \(language) is ready", systemImage: "checkmark.circle.fill")
                    .font(.caption).foregroundStyle(.green)
            case .supported?:
                Text("Danish → \(language) needs a one-time download.").font(.caption)
            case .unsupported?:
                Text("Apple can't translate Danish into \(language). Choose Claude instead.")
                    .font(.caption).foregroundStyle(.orange)
            case nil:
                Text(AppleTranslate.language(for: language) == nil
                     ? "Apple doesn't know the language “\(language)”. Pick one from Choose."
                     : "Checking…")
                    .font(.caption).foregroundStyle(.secondary)
            @unknown default:
                EmptyView()
            }
        }
    }

    @ViewBuilder private var claudeRows: some View {
        LabeledContent("Claude API key") {
            HStack {
                SecureField("sk-ant-…", text: $apiKey).textFieldStyle(.roundedBorder)
                    .onChange(of: apiKey) { Keychain.set("anthropic", apiKey.trimmingCharacters(in: .whitespacesAndNewlines)) }
                Button("Test") {
                    testing = true; testResult = nil
                    Task {
                        testResult = await Claude.test(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines), language: language)
                        testing = false
                    }
                }
                .disabled(apiKey.isEmpty || testing)
            }
        }
        HStack {
            testLine
            Spacer()
            Link("Get an API key", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                .font(.caption)
        }
        Text("Each new letter is sent to Anthropic's API and translated by Claude, a few øre per letter on your API account. PostBud adds a translated PDF next to each original. The Danish original is the authoritative version.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var testLine: some View {
        HStack {
            if testing { ProgressView().controlSize(.small) }
            if let testResult {
                Text(testResult).font(.caption)
                    .foregroundStyle(testResult.hasPrefix("Works") ? .green : .orange)
                    .lineLimit(2)
            }
        }
    }

    private func refreshStatus() async {
        appleStatus = await AppleTranslate.status(for: language)
    }
}
