import SwiftUI
import AppKit

struct TranslateRow: View {
    @Binding var language: String
    @State private var apiKey = Keychain.get("anthropic") ?? ""
    @State private var testResult: String?
    @State private var testing = false

    private let common = ["English", "German", "Ukrainian", "Arabic", "Polish", "Romanian", "Lithuanian",
                          "Turkish", "Persian", "Somali", "Tigrinya", "Urdu", "Tamil", "Vietnamese", "Chinese",
                          "Spanish", "French", "Italian", "Portuguese", "Russian", "Swedish", "Norwegian"]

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
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult {
                        Text(testResult).font(.caption)
                            .foregroundStyle(testResult.hasPrefix("Works") ? .green : .orange)
                            .lineLimit(2)
                    }
                    Spacer()
                    Link("Get an API key", destination: URL(string: "https://platform.claude.com/settings/keys")!)
                        .font(.caption)
                }
                Text("Each new letter is sent to Anthropic's API and translated by Claude, a few øre per letter on your API account. PostBud adds a translated PDF next to each original. The Danish original is the authoritative version.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
