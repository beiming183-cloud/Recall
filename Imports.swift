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
}
