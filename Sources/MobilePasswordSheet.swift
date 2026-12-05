import SwiftUI
import WebKit

/// Guides the user through creating an e-Boks mobile access password
/// (Mobiladgang) on e-boks.dk, inside the app.
struct MobilePasswordSheet: View {
    let onDone: (String?) -> Void
    @State private var chosen = ""
    @State private var confirm = ""

    private var ok: Bool { chosen.count >= 4 && chosen == confirm }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Create a mobile password").font(.headline)
                step(1, "Click Log på and log in with MitID.")
                step(2, "Open Menu, then Mobiladgang. Some versions call it Indstillinger → Mobiladgang.")
                step(3, "Choose Opret mobiladgang, or Skift min adgangskode if you already have one, and pick a password.")
                step(4, "Type the same password below. You do not need the activation code.")
                Divider()
                SecureField("Password you chose", text: $chosen).textFieldStyle(.roundedBorder)
                SecureField("Repeat it", text: $confirm).textFieldStyle(.roundedBorder)
                if !confirm.isEmpty && chosen != confirm {
                    Text("The two passwords differ.").font(.caption).foregroundStyle(.red)
                }
                Spacer()
                HStack {
                    Button("Cancel") { onDone(nil) }
                    Spacer()
                    Button("Use this password") { onDone(chosen) }
                        .buttonStyle(.borderedProminent).disabled(!ok)
                }
            }
            .padding(16)
            .frame(width: 260)
            Divider()
            SiteView(url: URL(string: "https://www.e-boks.dk/")!)
        }
        .frame(width: 960, height: 720)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(n)").font(.caption.bold()).frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor.opacity(0.2)))
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SiteView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.uiDelegate = context.coordinator
        wv.load(URLRequest(url: url))
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKUIDelegate {
        // Open target=_blank links (MitID help, pop-ups) in the same view.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
            return nil
        }
    }
}
