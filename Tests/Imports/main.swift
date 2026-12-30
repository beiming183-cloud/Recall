// swiftc Imports.swift Tests/Imports/main.swift -o build/import-tests && build/import-tests
import Foundation

let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("recall-import-\(UUID().uuidString)", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: root) }

func check(_ condition: Bool, _ message: String) {
    if !condition {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

func source(_ id: String) -> URL { root.appendingPathComponent(id) }
let original = Data("<h1>A</h1>".utf8)
let edited = Data("<h1>B</h1>".utf8)
let secondEdit = Data("<h1>C</h1>".utf8)

// Stable stand-in for the app's digest, independent of CryptoKit.
var ids = [Data: String]()
func testID(_ bytes: Data) -> String {
    if let existing = ids[bytes] { return existing }
    let id = "doc-\(ids.count)"
    ids[bytes] = id
    return id
}
func importOriginal() throws -> (id: String, fileHash: String) {
    try ShelfImport.store(original, digest: testID, source: source)
}

let first = try importOriginal()
check(first.id == testID(original), "keep the original ID for a new file")
check(try importOriginal().id == first.id, "reuse unchanged files")
try edited.write(to: source(first.id), options: .atomic)
let again = try importOriginal()
check(again.id != first.id && again.fileHash == first.fileHash, "separate identity from contents after an edit")
check(try Data(contentsOf: source(first.id)) == edited, "the edited book stays at its original ID")
check(try Data(contentsOf: source(again.id)) == original, "the reimport opens the requested bytes")
check(try importOriginal().id == again.id, "deduplicate a repeated import of the original")
try secondEdit.write(to: source(again.id), options: .atomic)
let third = try importOriginal()
check(try Data(contentsOf: source(again.id)) == secondEdit, "keep a second edited copy")
check(try Data(contentsOf: source(third.id)) == original, "find a free ID after multiple edits")
check(try fm.contentsOfDirectory(atPath: root.path).count == 3, "only the three distinct books remain")
print("Import storage checks passed")

let docs = [
    ["id": "a", "title": "讲义"],
    ["id": "b", "title": "讲义"],
    ["id": "c", "title": "练习"],
]
func target(_ request: [String: Any]) -> String? {
    ShelfImport.annotationTarget(request, in: docs)?["id"] as? String
}
check(target(["docId": " b ", "docTitle": "讲义"]) == "b", "explicit ID disambiguates duplicate titles")
check(target(["docId": "missing", "docTitle": "讲义"]) == nil, "do not guess on stale ID")
check(target(["docId": "missing", "docTitle": "练习"]) == nil, "a stale ID cannot redirect to a new book")
check(target(["docId": 123, "docTitle": "练习"]) == nil, "reject malformed IDs")
check(target(["docTitle": "讲义"]) == nil, "ambiguous title needs an ID")
check(target(["docTitle": " 练习 "]) == "c", "allow a unique title without an ID")

let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
try fm.createDirectory(at: inbox, withIntermediateDirectories: true)
let packet = inbox.appendingPathComponent("review.json")
let archive = inbox.appendingPathComponent("processed", isDirectory: true)
let blocked = inbox.appendingPathComponent("failed")
try original.write(to: packet)
try edited.write(to: blocked)
do {
    _ = try ShelfImport.archive(packet, in: blocked)
    check(false, "a file in place of the archive directory must fail")
} catch {
    check(try Data(contentsOf: packet) == original, "failed moves keep the original packet for retry")
    check(try Data(contentsOf: blocked) == edited, "leave the blocking file untouched")
}
let one = try ShelfImport.archive(packet, in: archive, timestamp: 1)
try edited.write(to: packet)
let two = try ShelfImport.archive(packet, in: archive, timestamp: 1)
check(one != two, "two identically named packets in the same second have distinct archives")
check(try Data(contentsOf: one) == original, "first archived packet intact")
check(try Data(contentsOf: two) == edited, "second archived packet intact")
check(!fm.fileExists(atPath: packet.path), "only successfully moved packets leave the inbox")
print("Annotation targeting and archive checks passed")

let sample = root.appendingPathComponent("复习 1 (课件).html")
try original.write(to: sample)
let path = sample.path
for line in [
    path, "`\(path)`", "\"\(path)\"", "'\(path)'", "• [课件](\(sample.absoluteString))",
    path.replacingOccurrences(of: " ", with: "\\ "),
    "- [课件](<\(path)>)", "*\t[讲义](<\(sample.absoluteString)>)", "<\(sample.absoluteString)>",
] {
    check(ShelfImport.normalizePathLine(line)?.path == path, "resolve local path: \(line)")
}
check(ShelfImport.normalizePathLine("  ") == nil, "ignore blank lines")
check(ShelfImport.normalizePathLine("[空](<>)") == nil, "ignore empty link targets")
print("Local path checks passed")

func checkQuote(_ pages: [String], _ quote: String, _ hint: Int?, _ prefix: String, _ suffix: String,
                _ expectedPage: Int, _ selected: String, last: Bool = true) {
    let match = PDFQuote(quote, prefix: prefix, suffix: suffix)
        .locate(pageCount: pages.count, pageHint: hint) { pages[$0 - 1] }
    let target = pages[expectedPage - 1] as NSString
    let span = target.range(of: selected, options: last ? .backwards : [])
    check(match?.page == expectedPage && match?.range == span, "match \(quote) on page \(expectedPage) at \(span)")
}

let repeated = ["先看容量甲，再看容量乙。"]
for hint in [1, nil] {
    checkQuote(repeated, "容量", hint, "再看", "乙", 1, "容量")
}
checkQuote(repeated, "容量", nil, "", "", 1, "容量", last: false)
checkQuote(["A peak voltage low B peak\n  voltage high"], "PEAK voltage", 1, "B ", " high", 1, "peak\n  voltage")
checkQuote(["一号🔬 记录A 二号🔬\n记录B"], "🔬 记录", 1, "二号", "B", 1, "🔬\n记录")
checkQuote(["左容量甲", "右容量乙"], "容量", 1, "右", "乙", 2, "容量")
checkQuote(["左容量甲", "右容量乙"], "容量", 2, "", "", 2, "容量")
checkQuote(["容量甲", "容量甲"], "容量", 2, "", "甲", 2, "容量")
checkQuote(["能能能量"], "能能", nil, "", "量", 1, "能能")
let noQuote = PDFQuote("缺失", prefix: "", suffix: "")
check(noQuote.locate(pageCount: 0, pageHint: 1) { _ in nil } == nil, "empty PDF has no match")
check(noQuote.locate(pageCount: 1, pageHint: 99) { _ in "其他内容" } == nil, "missing quote has no match")
print("PDF quote checks passed")
