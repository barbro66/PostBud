import Foundation
import AppKit
import CoreText

/// Minimal client for the Anthropic Messages API.
enum Claude {
    static let model = "claude-sonnet-5-5"

    static let system = """
    You translate Danish letters from public authorities and companies (Digital Post / e-Boks) for the person who received them. \
    Output only the translation as plain text, with no commentary, preface or markdown. \
    Keep the structure: headings, paragraph breaks, lists and tables as aligned plain text. \
    Keep names, addresses, CPR numbers, case and reference numbers, amounts, account numbers, dates and times exactly as written. \
    Where a Danish term has no exact equivalent (for example kommune, Familieretshuset, SKAT, årsopgørelse, forskudsopgørelse, NemKonto), \
    translate it and keep the Danish term in brackets the first time. \
    Never summarise or leave anything out, including deadlines, conditions and small print. \
    If the text is already in the target language, output exactly: SKIP
    """

    static func send(apiKey: String, content: [[String: Any]], maxTokens: Int = 16000) async throws -> (String, Bool) {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        let body: [String: Any] = ["model": model, "max_tokens": maxTokens, "system": system,
                                   "messages": [["role": "user", "content": content]]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200 else {
            let msg = (obj["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            throw NSError(domain: "Claude", code: status, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        let text = ((obj["content"] as? [[String: Any]]) ?? [])
            .compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
            .joined()
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), (obj["stop_reason"] as? String) == "max_tokens")
    }

    /// Small request used by the Test button.
    static func test(apiKey: String, language: String) async -> String {
        do {
            let (t, _) = try await send(apiKey: apiKey,
                content: [["type": "text", "text": "Translate into \(language): Du har fået ny post fra kommunen."]], maxTokens: 200)
            return "Works: “\(t)”"
        } catch { return "Failed: \(error.localizedDescription)" }
    }
}

/// Headless translation of one letter's folder:
///   PostBud --translate <folder> <language name> <subject>
/// Writes "<file> (<Language>).pdf" next to each document and prints
/// "SUBJECT\t…" and "FILE\t…" lines for the caller.
enum Translator {
    static func run(folder: URL, target: String, subject: String) async -> Int32 {
        guard let key = Keychain.get("anthropic"), !key.isEmpty else {
            FileHandle.standardError.write(Data("no Claude API key; open PostBud to add one\n".utf8))
            return 4
        }

        if !subject.isEmpty, let (t, _) = try? await Claude.send(apiKey: key,
            content: [["type": "text", "text": "Translate this letter subject line into \(target). Output only the translation:\n\(subject)"]],
            maxTokens: 300), t != "SKIP" {
            print("SUBJECT\t\(t.replacingOccurrences(of: "\n", with: " "))")
        }

        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var failed = false
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let base = file.deletingPathExtension().lastPathComponent
            if base.hasSuffix("(\(target))") { continue }
            let instruction: [String: Any] = ["type": "text", "text": "Translate this document into \(target)."]
            var content: [[String: Any]]
            switch file.pathExtension.lowercased() {
            case "pdf":
                guard let data = try? Data(contentsOf: file), data.count < 30_000_000 else { continue }
                content = [["type": "document",
                            "source": ["type": "base64", "media_type": "application/pdf", "data": data.base64EncodedString()]],
                           instruction]
            case "html", "htm", "txt":
                guard let text = plainText(file), text.count > 20 else { continue }
                content = [["type": "text", "text": text], instruction]
            default:
                continue
            }
            do {
                let (out, truncated) = try await Claude.send(apiKey: key, content: content)
                if out == "SKIP" || out.isEmpty { continue }
                let dest = folder.appendingPathComponent("\(base) (\(target)).pdf")
                writePDF(title: "\(base) – \(target)",
                         note: "Machine translation by Claude (Anthropic). The original document is attached separately and is the authoritative version.",
                         body: out + (truncated ? "\n\n[The translation stopped here because the document is very long. See the original for the rest.]" : ""),
                         to: dest)
                print("FILE\t\(dest.path)")
            } catch {
                failed = true
                FileHandle.standardError.write(Data("translate \(file.lastPathComponent): \(error.localizedDescription)\n".utf8))
            }
        }
        return failed ? 1 : 0
    }

    static func plainText(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        if url.pathExtension.lowercased() == "txt" { return raw }
        var s = raw.replacingOccurrences(of: "(?is)<(script|style)[^>]*>.*?</\\1>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</p>|</div>|</h[1-6]>|</li>|</tr>", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
                       "&aelig;": "æ", "&oslash;": "ø", "&aring;": "å", "&AElig;": "Æ", "&Oslash;": "Ø", "&Aring;": "Å"] {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s
    }

    static func writePDF(title: String, note: String, body: String, to url: URL) {
        var media = CGRect(x: 0, y: 0, width: 595, height: 842)  // A4
        guard let ctx = CGContext(url as CFURL, mediaBox: &media, nil) else { return }
        let fg = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 4
        let s = NSMutableAttributedString()
        s.append(NSAttributedString(string: title + "\n", attributes: [.font: NSFont.boldSystemFont(ofSize: 14), fg: NSColor.black.cgColor]))
        s.append(NSAttributedString(string: note + "\n\n", attributes: [.font: NSFont.systemFont(ofSize: 9), fg: NSColor.darkGray.cgColor]))
        s.append(NSAttributedString(string: body, attributes: [.font: NSFont.systemFont(ofSize: 11), fg: NSColor.black.cgColor, .paragraphStyle: para]))
        let setter = CTFramesetterCreateWithAttributedString(s as CFAttributedString)
        var start = 0
        let total = s.length
        repeat {
            ctx.beginPDFPage(nil)
            let path = CGPath(rect: media.insetBy(dx: 56, dy: 60), transform: nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), path, nil)
            CTFrameDraw(frame, ctx)
            let shown = CTFrameGetVisibleStringRange(frame).length
            ctx.endPDFPage()
            if shown == 0 { break }
            start += shown
        } while start < total
        ctx.closePDF()
    }
}
