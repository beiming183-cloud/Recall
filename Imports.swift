import Foundation

enum ShelfImport {
    // Replacing or editing a book keeps its ID so notes stay attached. A
    // matching ID alone no longer proves the stored bytes are the requested ones.
    static func store(_ bytes: Data, digest: (Data) -> String, source: (String) throws -> URL) throws -> (id: String, fileHash: String) {
        let hash = digest(bytes)
        var id = hash
        var attempt = 0
        let fm = FileManager.default
        while true {
            let dst = try source(id)
            if !fm.fileExists(atPath: dst.path) {
                let staging = dst.deletingLastPathComponent().appendingPathComponent(".import-\(UUID().uuidString)")
                defer { try? fm.removeItem(at: staging) }
                try bytes.write(to: staging, options: .withoutOverwriting)
                try fm.moveItem(at: staging, to: dst)
                return (id, hash)
            }
            if try Data(contentsOf: dst, options: .mappedIfSafe) == bytes { return (id, hash) }
            attempt += 1
            id = digest(Data("recall-import-v1:\(hash):\(attempt)".utf8))
        }
    }

    static func annotationTarget(_ request: [String: Any], in docs: [[String: Any]]) -> [String: Any]? {
        // A stale ID must never redirect a replacement batch to another book.
        if let raw = request["docId"] {
            guard let value = raw as? String else { return nil }
            let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !id.isEmpty { return docs.first { ($0["id"] as? String) == id } }
        }
        guard let title = (request["docTitle"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else { return nil }
        let matches = docs.filter { ($0["title"] as? String) == title }
        return matches.count == 1 ? matches[0] : nil
    }

    static func archive(_ url: URL, in dir: URL, timestamp: Int = Int(Date().timeIntervalSince1970)) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = url.deletingPathExtension().lastPathComponent
        var dst = dir.appendingPathComponent("\(timestamp)-\(base).json")
        if fm.fileExists(atPath: dst.path) {
            dst = dir.appendingPathComponent("\(timestamp)-\(base)-\(UUID().uuidString).json")
        }
        try fm.moveItem(at: url, to: dst)
        return dst
    }

    static func normalizePathLine(_ rawLine: String) -> URL? {
        let fm = FileManager.default
        var s = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if let marker = s.first, "-*•".contains(marker), s.dropFirst().first?.isWhitespace == true {
            s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let open = s.range(of: "]("), s.hasPrefix("["), s.hasSuffix(")") {
            s = String(s[open.upperBound..<s.index(before: s.endIndex)]).trimmingCharacters(in: .whitespaces)
        }
        // Markdown destinations with spaces can be wrapped in <...>.
        while s.count >= 2, let first = s.first, let last = s.last,
              (first == "<" && last == ">") || (first == last && "\"'`".contains(first)) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if s.isEmpty { return nil }
        if s.lowercased().hasPrefix("file://") {
            if let u = URL(string: s), u.isFileURL { return u.standardizedFileURL }
            let stripped = String(s.dropFirst("file://".count))
            let decoded = stripped.removingPercentEncoding ?? stripped
            return URL(fileURLWithPath: (decoded as NSString).expandingTildeInPath).standardizedFileURL
        }
        let expanded = (s as NSString).expandingTildeInPath
        if fm.fileExists(atPath: expanded) {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        if expanded.contains("\\") {
            let unescaped = expanded.replacingOccurrences(of: #"\\(.)"#, with: "$1", options: .regularExpression)
            if fm.fileExists(atPath: unescaped) {
                return URL(fileURLWithPath: unescaped).standardizedFileURL
            }
        }
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }
}

// PDFKit addresses text in UTF-16 units. Preserve those offsets when a
// quotation runs across line breaks, tabs or multiple spaces.
struct PDFQuote {
    private let needle: String
    private let before: String
    private let after: String

    init(_ quote: String, prefix: String, suffix: String) {
        needle = Self.fold(quote.trimmingCharacters(in: .whitespacesAndNewlines)).text
        before = String(Self.fold(prefix).text.trimmingCharacters(in: .whitespaces).lowercased().suffix(24))
        after = String(Self.fold(suffix).text.trimmingCharacters(in: .whitespaces).lowercased().prefix(24))
    }

    private static func fold(_ text: String) -> (text: String, offsets: [Int]) {
        var units = [UInt16]()
        var offsets = [Int]()
        for (index, unit) in text.utf16.enumerated() {
            if let scalar = UnicodeScalar(unit), CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if units.last == 32 { continue }
                units.append(32)
            } else {
                units.append(unit)
            }
            offsets.append(index)
        }
        return (String(decoding: units, as: UTF16.self), offsets)
    }

    private func score(_ text: NSString, _ hit: NSRange) -> Int {
        let left = max(0, hit.location - 64)
        let right = min(text.length, NSMaxRange(hit) + 64)
        let pre = text.substring(with: NSRange(location: left, length: hit.location - left))
            .trimmingCharacters(in: .whitespaces).lowercased()
        let post = text.substring(with: NSRange(location: NSMaxRange(hit), length: right - NSMaxRange(hit)))
            .trimmingCharacters(in: .whitespaces).lowercased()
        return zip(before.reversed(), pre.reversed()).prefix { $0 == $1 }.count
             + zip(after, post).prefix { $0 == $1 }.count
    }

    func locate(pageCount: Int, pageHint: Int?, textAt: (Int) -> String?) -> (page: Int, range: NSRange)? {
        guard pageCount > 0, !needle.isEmpty else { return nil }
        let maximum = before.count + after.count
        var best: (page: Int, range: NSRange)?
        var bestScore = -1
        // Search the hinted page first so it breaks ties, but let a more
        // specific context on another page win after a document edit.
        func scan(_ page: Int) {
            guard let source = textAt(page), !source.isEmpty else { return }
            // Most single-word searches miss most pages. Avoid building an
            // offset table when whitespace folding cannot change the result.
            if maximum == 0 || !needle.contains(" ") {
                let direct = (source as NSString).range(of: needle, options: .caseInsensitive)
                if direct.location == NSNotFound {
                    if !needle.contains(" ") { return }
                } else if maximum == 0 {
                    best = (page, direct)
                    bestScore = 0
                    return
                }
            }
            let folded = Self.fold(source)
            let text = folded.text as NSString
            var start = 0
            while start < text.length {
                let hit = text.range(of: needle, options: .caseInsensitive,
                                     range: NSRange(location: start, length: text.length - start))
                guard hit.location != NSNotFound, hit.length > 0 else { break }
                let points = maximum == 0 ? 0 : score(text, hit)
                if points > bestScore {
                    let lo = folded.offsets[hit.location]
                    let hi = folded.offsets[NSMaxRange(hit) - 1] + 1
                    best = (page, NSRange(location: lo, length: hi - lo))
                    bestScore = points
                    if points == maximum { return }
                }
                start = NSMaxRange(text.rangeOfComposedCharacterSequence(at: hit.location))
            }
        }
        if let hint = pageHint, (1...pageCount).contains(hint) { scan(hint) }
        for page in 1...pageCount where page != pageHint {
            if bestScore == maximum { break }
            scan(page)
        }
        return best
    }
}
