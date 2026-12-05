import SwiftUI
import WebKit

enum LoginOutcome: Equatable { case activated, failed(String) }

struct LoginSheet: View {
    let password: String
    let onDone: (LoginOutcome?) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Log in with MitID").font(.headline)
                Spacer()
                Button("Cancel") { onDone(nil) }
            }
            .padding(12)
            Divider()
            LoginWebView(password: password, onDone: onDone)
        }
        .frame(width: 760, height: 760)
    }
}

struct LoginWebView: NSViewRepresentable {
    let password: String
    let onDone: (LoginOutcome?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = context.coordinator
        wv.load(URLRequest(url: AuthServer.shared.url))
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: LoginWebView
        private var filled = false
        private var finished = false

        init(_ parent: LoginWebView) { self.parent = parent }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !finished else { return }
            let path = webView.url?.path ?? ""

            // First page of the helper: fill in the e-Boks password and continue.
            if !filled && (path == "/" || path.isEmpty) {
                filled = true
                let pw = parent.password
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "'", with: "\\'")
                let js = """
                (function(){var i=document.querySelector('input[name=password]');
                if(!i){return false;} i.value='\(pw)'; i.form.submit(); return true;})()
                """
                webView.evaluateJavaScript(js)
                return
            }

            // Helper result pages use a plain <h2> heading.
            webView.evaluateJavaScript("[(document.querySelector('h2')||{}).innerText||'', document.body?document.body.innerText:'']") { result, _ in
                guard let arr = result as? [String], arr.count == 2 else { return }
                let h2 = arr[0], text = arr[1]
                if h2.contains("Device is activated") {
                    self.finished = true
                    self.parent.onDone(.activated)
                } else if h2 == "Error" {
                    self.finished = true
                    let msg = text.replacingOccurrences(of: "Error", with: "")
                        .components(separatedBy: "Go back").first?
                        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown error"
                    self.parent.onDone(.failed(msg))
                }
            }
        }
    }
}
