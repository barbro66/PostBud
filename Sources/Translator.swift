import Foundation
import AppKit
import CoreText
import PDFKit
import Vision
import Translation

/// Apple's on-device translation (free, private). Headless use needs macOS 26.
enum AppleTranslate {
    static let source = Locale.Language(identifier: "da")

    /// Maps a language name such as "English" or "ukrainian", or a code such as "en", to a language.
    static func language(for name: String) -> Locale.Language? {
        let n = name.trimmingCharacters(in: .whitespaces).lowercased()
        guard !n.isEmpty else { return nil }
        let en = Locale(identifier: "en")
        for code in Locale.LanguageCode.isoLanguageCodes {
            let id = code.identifier
            let names = [id,
                         en.localizedString(forLanguageCode: id),
                         Locale(identifier: id).localizedString(forLanguageCode: id)]
                .compactMap { $0?.lowercased() }
            if names.contains(n) { return Locale.Language(identifier: id) }
        }
        if n == "norwegian" { return Locale.Language(identifier: "nb") }
        return nil
    }

    static func status(for name: String) async -> LanguageAvailability.Status? {
        guard let target = language(for: name) else { return nil }
        return await LanguageAvailability().status(from: source, to: target)
    }

    @available(macOS 26.0, *)
    static func translate(_ texts: [String], to target: Locale.Language) async throws -> [String] {
        let session = TranslationSession(installedSource: source, target: target)
        var out = texts
        let requests = texts.enumerated()
            .filter { !$0.element.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset)) }
        guard !requests.isEmpty else { return out }
        for r in try await session.translations(from: requests) {
            if let id = r.clientIdentifier, let i = Int(id) { out[i] = r.targetText }
        }
        return out
    }

    /// Text of a PDF; pages without a text layer (scans) are read with text recognition.
    static func pdfText(_ url: URL) -> String? {
        guard let doc = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { continue }
            var t = page.string ?? ""
            if t.trimmingCharacters(in: .whitespacesAndNewlines).count < 40, let o = ocr(page) { t = o }
            pages.append(t)
        }
        return pages.joined(separator: "\n\n")
    }

    static func ocr(_ page: PDFPage) -> String? {
        let b = page.bounds(for: .mediaBox)
        let img = page.thumbnail(of: NSSize(width: b.width * 2.5, height: b.height * 2.5), for: .mediaBox)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["da-DK", "en-US"]
        req.usesLanguageCorrection = true
        try? VNImageRequestHandler(cgImage: cg).perform([req])
        let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// Splits text into paragraphs, joining lines that were only wrapped.
    static func paragraphs(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if !cur.isEmpty { out.append(cur); cur = "" }
                continue
            }
            if cur.isEmpty { cur = line; continue }
            let ends = cur.last.map { ".:!?;".contains($0) } ?? true
            let startsLower = line.first?.isLowercase ?? false
            if !ends && (startsLower || cur.count > 50) {
                cur += " " + line
            } else {
                out.append(cur); cur = line
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    @available(macOS 26.0, *)
    static func test(language name: String) async -> String {
        guard let lang = language(for: name) else { return "Failed: Apple can't translate into \(name)." }
        do {
            let t = try await translate(["Du har fået ny post fra kommunen."], to: lang)
            return "Works: “\(t[0])”"
        } catch { return "Failed: \(error.localizedDescription)" }
    }
}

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
        if Settings.translator == .apple {
            if #available(macOS 26.0, *), let lang = AppleTranslate.language(for: target) {
                return await runApple(folder: folder, target: target, subject: subject, lang: lang)
            }
            if (Keychain.get("anthropic") ?? "").isEmpty {
                FileHandle.standardError.write(Data("Apple translation into \(target) is not available on this Mac (needs macOS 26 and a supported language)\n".utf8))
                return 4
            }
            // fall back to Claude, which has a key
        }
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

    @available(macOS 26.0, *)
    static func runApple(folder: URL, target: String, subject: String, lang: Locale.Language) async -> Int32 {
        if !subject.isEmpty, let t = try? await AppleTranslate.translate([subject], to: lang).first, t != subject {
            print("SUBJECT\t\(t.replacingOccurrences(of: "\n", with: " "))")
        }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var failed = false
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let base = file.deletingPathExtension().lastPathComponent
            if base.hasSuffix("(\(target))") { continue }
            let text: String?
            switch file.pathExtension.lowercased() {
            case "pdf": text = AppleTranslate.pdfText(file)
            case "html", "htm", "txt": text = plainText(file)
            default: continue
            }
            guard let text, text.trimmingCharacters(in: .whitespacesAndNewlines).count > 20 else { continue }
            do {
                let out = try await AppleTranslate.translate(AppleTranslate.paragraphs(text), to: lang)
                let dest = folder.appendingPathComponent("\(base) (\(target)).pdf")
                writePDF(title: "\(base) – \(target)",
                         note: "Machine translation made on this Mac by Apple Translation. Layout and tables are not kept. The original document is attached separately and is the authoritative version.",
                         body: out.joined(separator: "\n\n"),
                         to: dest)
                print("FILE\t\(dest.path)")
            } catch {
                failed = true
                FileHandle.standardError.write(Data("translate \(file.lastPathComponent): \(error.localizedDescription). If the language is not downloaded, open PostBud and click Download.\n".utf8))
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
