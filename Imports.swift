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
}
