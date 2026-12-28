import Cocoa
import Foundation
import PDFKit
@preconcurrency import WebKit

private func docxFail(_ msg: String) -> NSError {
    NSError(domain: "Shelf", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
}

struct DocxPageSpec {
    var widthPt: CGFloat = 595.28      // A4 宽
    var heightPt: CGFloat = 841.89     // A4 高
    var marginTopPt: CGFloat = 72.0    // 2.54cm
    var marginBottomPt: CGFloat = 72.0
    var marginLeftPt: CGFloat = 90.0   // 3.18cm (Word 默认中文边距)
    var marginRightPt: CGFloat = 90.0
    var headerPt: CGFloat = 42.5
    var footerPt: CGFloat = 49.6

    var contentWidthPt: CGFloat { max(220, widthPt - marginLeftPt - marginRightPt) }
    var contentHeightPt: CGFloat { max(220, heightPt - marginTopPt - marginBottomPt) }
}

struct DocxHeading {
    let id: String
    let level: Int
    let text: String
}

struct DocxRendered {
    let html: String
    let page: DocxPageSpec
    let headings: [DocxHeading]
    let headerText: String?
    let footerText: String?
    let title: String
}

// 零依赖 OOXML (.docx) 转静态响应式 HTML（保留兼容与单测入口）
func convertDocxToHTML(_ url: URL) throws -> Data {
    let rendered = try parseDocx(url, forPDF: false)
    guard let data = rendered.html.data(using: .utf8) else {
        throw docxFail("Word 文档转码失败。")
    }
    return data
}

// 零依赖 OOXML (.docx) 高保真排版输出，供原生多页 PDF 渲染引擎使用
func renderDocxForPDF(_ url: URL) throws -> DocxRendered {
    try parseDocx(url, forPDF: true)
}

private func parseDocx(_ url: URL, forPDF: Bool) throws -> DocxRendered {
    let entries = try listZipEntries(url)
    guard entries.contains("word/document.xml") else {
        throw docxFail("无法解析该 Word 文档（可能已加密或文件损坏），请另存为未加密的 .docx 或 PDF 后重试。")
    }
    for entry in entries {
        if entry.hasPrefix("/") || entry.hasPrefix("\\") || entry.split(separator: "/").contains("..") {
            throw docxFail("Word 文档包含异常路径，已拒绝导入。")
        }
    }

    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("reviewshelf-docx-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    try extractWordDirectory(url, to: tmpDir)
    let converter = DocxConverter(tmpRoot: tmpDir, title: url.deletingPathExtension().lastPathComponent, forPDF: forPDF)
    return try converter.render()
}

private func listZipEntries(_ url: URL) throws -> Set<String> {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    proc.arguments = ["-Z1", "--", url.path]
    let out = Pipe()
    let err = Pipe()
    proc.standardOutput = out
    proc.standardError = err
    do {
        try proc.run()
    } catch {
        throw docxFail("无法启动解压缩工具以读取 .docx 文档。")
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    _ = err.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0, let text = String(data: data, encoding: .utf8) else {
        throw docxFail("无法解析该 Word 文档（可能已加密或不是有效的 .docx 文件）。")
    }
    let lines = text.split(whereSeparator: \.isNewline).map(String.init)
    return Set(lines)
}

private func extractWordDirectory(_ url: URL, to dir: URL) throws {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
    proc.arguments = ["-qq", "-o", "--", url.path, "word/*", "-d", dir.path]
    let err = Pipe()
    proc.standardOutput = Pipe()
    proc.standardError = err
    try proc.run()
    _ = err.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let docPath = dir.appendingPathComponent("word/document.xml").path
    guard FileManager.default.fileExists(atPath: docPath) else {
        throw docxFail("无法读取 Word 正文内容（word/document.xml）。")
    }
}

private final class DocxConverter {
    struct Rel {
        let target: String
        let isExternal: Bool
    }
    struct StyleInfo {
        let name: String
        let basedOn: String?
        let outlineLevel: Int?
        let fontSizePt: Double?
        let fontFamily: String?
        let colorHex: String?
        let bold: Bool?
        let italic: Bool?
        let jc: String?
        let spaceBeforePt: Double?
        let spaceAfterPt: Double?
        let lineHeightCSS: String?
        let firstLineCSS: String?
        let leftIndentPt: Double?
    }
    struct NumLevel {
        let ordered: Bool
        let listStyle: String?
        let start: Int
    }

    let tmpRoot: URL
    let wordDir: URL
    let docTitle: String
    let forPDF: Bool

    var pageSpec = DocxPageSpec()
    var headerText: String? = nil
    var footerText: String? = nil

    var defaultFontSizePt: Double = 10.5
    var defaultFontFamily: String? = nil
    var defaultLineHeightCSS: String? = nil
    var defaultSpaceAfterPt: Double? = nil

    var styles: [String: StyleInfo] = [:]
    var numbering: [String: [Int: NumLevel]] = [:]
    var rels: [String: Rel] = [:]
    var footnotes: [String: XMLElement] = [:]
    var usedFootnotes: [(id: String, num: Int)] = []
    var headings: [DocxHeading] = []
    var imageCache: [String: String] = [:]
    var totalMediaBytes = 0
    let maxSingleMediaBytes = 25 * 1024 * 1024
    let maxTotalMediaBytes = 80 * 1024 * 1024

    init(tmpRoot: URL, title: String, forPDF: Bool) {
        self.tmpRoot = tmpRoot.standardizedFileURL
        self.wordDir = self.tmpRoot.appendingPathComponent("word", isDirectory: true)
        self.docTitle = title
        self.forPDF = forPDF
    }

    func safeWordFile(_ relPath: String) -> URL? {
        let cleaned = relPath.hasPrefix("/") ? String(relPath.dropFirst()) : relPath
        let candidate: URL
        if cleaned.hasPrefix("word/") {
            candidate = tmpRoot.appendingPathComponent(cleaned).standardizedFileURL
        } else {
            candidate = wordDir.appendingPathComponent(cleaned).standardizedFileURL
        }
        let base = tmpRoot.path.hasSuffix("/") ? tmpRoot.path : tmpRoot.path + "/"
        guard candidate.path.hasPrefix(base) else { return nil }
        if let vals = try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]), vals.isSymbolicLink == true {
            return nil
        }
        guard FileManager.default.fileExists(atPath: candidate.path) else { return nil }
        return candidate
    }

    func loadXML(_ relPath: String) -> XMLDocument? {
        guard let url = safeWordFile(relPath), let data = try? Data(contentsOf: url) else { return nil }
        return try? XMLDocument(data: data, options: [.nodePreserveWhitespace])
    }

    func render() throws -> DocxRendered {
        guard let doc = loadXML("document.xml"),
              let root = doc.rootElement(),
              let body = firstChild(root, "body") else {
            throw docxFail("Word 文档正文结构无效。")
        }
        parseStyles()
        parseNumbering()
        parseRels("word/_rels/document.xml.rels")
        parseFootnotes()
        parsePageLayout(from: body)

        let bodyHTML = renderBlocks(in: body)
        var footHTML = ""
        if !usedFootnotes.isEmpty {
            var items: [String] = []
            for fn in usedFootnotes {
                if let fnEl = footnotes[fn.id] {
                    let inner = renderBlocks(in: fnEl)
                    items.append("<li id=\"fn-\(escAttr(fn.id))\">\(inner)</li>")
                }
            }
            if !items.isEmpty {
                footHTML = "<section class=\"docx-footnotes\"><hr><ol>\(items.joined())</ol></section>"
            }
        }

        let html = forPDF ? buildPDFHTML(bodyHTML: bodyHTML, footHTML: footHTML) : buildWebHTML(bodyHTML: bodyHTML, footHTML: footHTML)
        return DocxRendered(
            html: html,
            page: pageSpec,
            headings: headings,
            headerText: headerText,
            footerText: footerText,
            title: docTitle
        )
    }

    func buildPDFHTML(bodyHTML: String, footHTML: String) -> String {
        // 严格采用 96dpi/72pt 映射：1pt = 1.3333 CSS px，确保字号、页宽与 Word/WPS 页面视图比例一致
        let contentPx = Int(round(pageSpec.contentWidthPt * 4.0 / 3.0))
        let maxImgH = max(180, Int(floor(pageSpec.contentHeightPt * 4.0 / 3.0 * 0.90)))
        let baseFont = defaultFontFamily ?? "\"DocxScript\",\"Times New Roman\",Times,\"Songti SC\",\"STSong\",\"PingFang SC\",\"Hiragino Sans GB\",serif"
        let baseSize = String(format: "%.2fpt", min(15.0, max(9.0, defaultFontSizePt)))
        let baseLH = defaultLineHeightCSS ?? "1.52"
        let baseAfter = defaultSpaceAfterPt.map { String(format: "%.1fpt", min(18, max(0, $0))) } ?? "4.5pt"

        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <title>\(escHTML(docTitle))</title>
        <style>
        @font-face{font-family:"DocxScript";src:local("STIX Two Text"),local("STIXTwoText"),local("Helvetica Neue");unicode-range:U+00B2-00B3,U+00B9,U+2070-209F}
        @font-face{font-family:"DocxScript";font-weight:700;src:local("STIX Two Text Bold"),local("STIXTwoText-Bold"),local("STIX Two Text"),local("Helvetica Neue");unicode-range:U+00B2-00B3,U+00B9,U+2070-209F}
        *{box-sizing:border-box}
        html,body{margin:0;padding:0;width:\(contentPx)px;background:#ffffff;color:#111111;font-family:\(baseFont);font-size:\(baseSize);line-height:\(baseLH);-webkit-font-smoothing:antialiased;text-rendering:optimizeLegibility}
        .docx-paper{width:\(contentPx)px;margin:0;padding:0;overflow-wrap:break-word;word-break:break-word}
        .docx-paper h1,.docx-paper h2,.docx-paper h3,.docx-paper h4,.docx-paper h5,.docx-paper h6{line-height:1.36;margin:13pt 0 5.5pt;font-weight:700;color:#111111}
        .docx-paper h1{font-size:1.58em;margin-top:15pt}
        .docx-paper h2{font-size:1.30em}
        .docx-paper h3{font-size:1.14em}
        .docx-paper h4{font-size:1.04em}
        .docx-paper h5,.docx-paper h6{font-size:1em}
        .docx-paper > :first-child{margin-top:0}
        .docx-paper p{margin:0 0 \(baseAfter)}
        .docx-paper ul,.docx-paper ol{margin:3pt 0 6pt;padding-left:22pt}
        .docx-paper li{margin:2pt 0}
        .docx-paper li>p{margin:0 0 2pt}
        .docx-paper a{color:#1256a0;text-decoration:none}
        .docx-paper img{max-width:100%;max-height:\(maxImgH)px;width:auto;height:auto;vertical-align:middle;object-fit:contain}
        .docx-paper p.docx-img-p{margin:6pt 0;text-indent:0}
        .docx-table-wrap{max-width:100%;margin:7pt 0}
        .docx-paper table{border-collapse:collapse;width:100%;font-size:.94em;line-height:1.45;table-layout:auto}
        .docx-paper table.docx-tbl-auto{width:auto;min-width:46%}
        .docx-paper th,.docx-paper td{border:0.75pt solid #777777;padding:4.5pt 6.5pt;vertical-align:top;text-align:left;overflow-wrap:break-word}
        .docx-paper th{background:#f3f4f6;font-weight:600}
        .docx-paper table.docx-tbl-borderless th,.docx-paper table.docx-tbl-borderless td{border:none;padding:3pt 5pt}
        .docx-paper table.docx-tbl-threeline{border-top:1.35pt solid #111111;border-bottom:1.35pt solid #111111}
        .docx-paper table.docx-tbl-threeline th,.docx-paper table.docx-tbl-threeline td{border:none;padding:4.5pt 6.5pt}
        .docx-paper table.docx-tbl-threeline tr:first-child th,.docx-paper table.docx-tbl-threeline tr:first-child td{border-bottom:0.75pt solid #333333}
        .docx-paper td>p:first-child,.docx-paper th>p:first-child{margin-top:0}
        .docx-paper td>p:last-child,.docx-paper th>p:last-child{margin-bottom:0}
        .docx-paper hr{border:none;border-top:0.75pt solid #999999;margin:10pt 0}
        .docx-paper .docx-break{height:1px;margin:0;padding:0;overflow:hidden}
        .docx-paper .docx-soft-break{height:0;margin:0;padding:0;overflow:hidden}
        .docx-paper .docx-textbox{border:0.75pt solid #8a949e;border-radius:3pt;padding:7pt 9pt;margin:7pt 0;background:#fafbfc}
        .docx-paper .docx-textbox>p:last-child{margin-bottom:0}
        .docx-paper math[display="block"]{margin:6pt auto;max-width:100%;font-size:1.08em}
        .docx-paper math{font-family:"STIX Two Math","Cambria Math","Times New Roman",serif}
        .docx-paper sub,.docx-paper sup{font-size:.68em;line-height:0;position:relative;vertical-align:baseline}
        .docx-paper sup{top:-.44em}
        .docx-paper sub{bottom:-.24em}
        .docx-paper sup.docx-fn a{text-decoration:none;font-weight:600;color:#111111;padding:0 1px}
        .docx-footnotes{margin-top:16pt;font-size:.86em;color:#333333}
        .docx-footnotes hr{width:34%;margin:0 0 6pt}
        .docx-footnotes ol{padding-left:16pt;margin:0}
        .docx-empty{min-height:1em;margin:0 0 2pt}
        </style>
        </head>
        <body><article class="docx-paper">\(bodyHTML)\(footHTML)</article></body>
        </html>
        """
    }

    func buildWebHTML(bodyHTML: String, footHTML: String) -> String {
        let mainContent = "<main class=\"docx-doc\">\(bodyHTML)\(footHTML)</main>"
        let wrapped: String
        if headings.count >= 2 {
            let navItems = headings.map { h in
                "<a class=\"toc-l\(min(4, max(1, h.level)))\" href=\"#\(escAttr(h.id))\">\(escHTML(h.text))</a>"
            }.joined()
            wrapped = """
            <div data-study-layout class="docx-layout">
              <aside data-study-sidebar class="docx-toc">
                <div class="docx-toc-inner">
                  <div class="docx-toc-head">目录</div>
                  <nav>\(navItems)</nav>
                </div>
              </aside>
              \(mainContent)
            </div>
            """
        } else {
            wrapped = mainContent
        }

        return """
        <!doctype html>
        <html lang="zh-CN">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escHTML(docTitle))</title>
        <style>
        @font-face{font-family:"DocxScript";src:local("STIX Two Text"),local("STIXTwoText"),local("Helvetica Neue");unicode-range:U+00B2-00B3,U+00B9,U+2070-209F}
        *{box-sizing:border-box}
        html,body{margin:0;padding:0;font-family:"DocxScript",-apple-system,BlinkMacSystemFont,"PingFang SC","Hiragino Sans GB","Microsoft YaHei",sans-serif;font-size:16px;line-height:1.78;color:#1f2421;background:#ffffff;-webkit-font-smoothing:antialiased}
        .docx-layout{display:grid;grid-template-columns:248px minmax(0,1fr);min-height:100vh}
        .docx-toc{align-self:stretch;min-height:100%;padding:22px 16px 32px;border-right:1px solid color-mix(in srgb,currentColor 12%,transparent);background:color-mix(in srgb,currentColor 3%,transparent)}
        .docx-toc-inner{position:sticky;top:18px;max-height:calc(100vh - 36px);overflow:auto}
        .docx-toc-head{font-size:13px;font-weight:700;letter-spacing:.04em;opacity:.68;margin:0 0 12px 6px}
        .docx-toc nav{display:flex;flex-direction:column;gap:2px}
        .docx-toc a{display:block;padding:5px 8px;border-radius:6px;text-decoration:none;color:inherit;font-size:13.5px;line-height:1.45;opacity:.84;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
        .docx-toc a:hover{background:color-mix(in srgb,currentColor 8%,transparent);opacity:1}
        .docx-toc a.toc-l2{padding-left:18px;font-size:13px}
        .docx-toc a.toc-l3{padding-left:30px;font-size:12.5px;opacity:.76}
        .docx-toc a.toc-l4{padding-left:40px;font-size:12px;opacity:.7}
        .docx-doc{max-width:860px;width:100%;margin:0 auto;padding:34px 36px 72px;overflow-wrap:break-word;word-break:break-word}
        .docx-doc h1,.docx-doc h2,.docx-doc h3,.docx-doc h4,.docx-doc h5,.docx-doc h6{line-height:1.38;margin:1.35em 0 .55em;font-weight:700;scroll-margin-top:24px}
        .docx-doc h1{font-size:1.68em;padding-bottom:.3em;border-bottom:1px solid color-mix(in srgb,currentColor 14%,transparent)}
        .docx-doc h2{font-size:1.36em}
        .docx-doc h3{font-size:1.16em}
        .docx-doc h4{font-size:1.05em}
        .docx-doc p{margin:.55em 0}
        .docx-doc ul,.docx-doc ol{margin:.5em 0 .75em;padding-left:1.7em}
        .docx-doc li{margin:.24em 0}
        .docx-doc li>p{margin:.2em 0}
        .docx-doc a{color:#0071e3;text-decoration:underline;text-underline-offset:2px}
        html[data-shelf-theme="dark"] .docx-doc a{color:#6ec6a9}
        .docx-doc img{max-width:100%;height:auto;vertical-align:middle;border-radius:3px}
        .docx-doc p.docx-img-p{margin:.85em 0}
        .docx-table-wrap{max-width:100%;overflow-x:auto;margin:1em 0}
        .docx-doc table{border-collapse:collapse;width:auto;max-width:100%;min-width:42%;font-size:.94em;line-height:1.58}
        .docx-doc th,.docx-doc td{border:1px solid color-mix(in srgb,currentColor 20%,transparent);padding:7px 11px;vertical-align:top;text-align:left}
        .docx-doc th{background:color-mix(in srgb,currentColor 6%,transparent);font-weight:600}
        .docx-doc table.docx-tbl-borderless th,.docx-doc table.docx-tbl-borderless td{border:none}
        .docx-doc td>p:first-child,.docx-doc th>p:first-child{margin-top:0}
        .docx-doc td>p:last-child,.docx-doc th>p:last-child{margin-bottom:0}
        .docx-doc hr{border:none;border-top:1px solid color-mix(in srgb,currentColor 16%,transparent);margin:1.4em 0}
        .docx-doc hr.docx-pagebreak{border-top-style:dashed;opacity:.55}
        .docx-doc .docx-textbox{border:1px solid color-mix(in srgb,currentColor 22%,transparent);border-radius:6px;padding:10px 14px;margin:.9em 0;background:color-mix(in srgb,currentColor 3%,transparent)}
        .docx-doc math[display="block"]{margin:.85em auto;overflow-x:auto;max-width:100%;font-size:1.12em}
        .docx-doc math{font-family:"STIX Two Math","Cambria Math","Times New Roman",serif}
        .docx-doc sub,.docx-doc sup{font-size:.70em;line-height:0;position:relative;vertical-align:baseline}
        .docx-doc sup{top:-.42em}
        .docx-doc sub{bottom:-.22em}
        .docx-doc sup.docx-fn a{text-decoration:none;font-weight:600;padding:0 1px}
        .docx-footnotes{margin-top:2.2em;font-size:.9em;opacity:.88}
        .docx-footnotes ol{padding-left:1.5em}
        .docx-empty{min-height:.65em}
        @media (max-width:720px){.docx-doc{padding:22px 18px 56px}}
        </style>
        </head>
        <body>\(wrapped)</body>
        </html>
        """
    }

    // MARK: - 页面规格、页眉页脚与样式元数据

    func parsePageLayout(from body: XMLElement) {
        var sectPr = firstChild(body, "sectPr")
        if sectPr == nil {
            for node in (body.children ?? []).reversed() {
                if let p = node as? XMLElement, (p.localName ?? p.name) == "p",
                   let pPr = firstChild(p, "pPr"),
                   let s = firstChild(pPr, "sectPr") {
                    sectPr = s
                    break
                }
            }
        }
        guard let sect = sectPr else { return }

        if let pgSz = firstChild(sect, "pgSz") {
            let wTwip = attr(pgSz, "w").flatMap(Double.init)
            let hTwip = attr(pgSz, "h").flatMap(Double.init)
            let orient = attr(pgSz, "orient")?.lowercased()
            if let wt = wTwip, let ht = hTwip, wt > 1000, ht > 1000 {
                var w = CGFloat(wt / 20.0)
                var h = CGFloat(ht / 20.0)
                if orient == "landscape" && w < h { swap(&w, &h) }
                pageSpec.widthPt = min(1800, max(250, w))
                pageSpec.heightPt = min(1800, max(250, h))
            }
        }
        if let pgMar = firstChild(sect, "pgMar") {
            let maxH = min(pageSpec.widthPt * 0.34, 180)
            let maxV = min(pageSpec.heightPt * 0.30, 180)
            if let v = attr(pgMar, "top").flatMap(Double.init), v >= 0 {
                pageSpec.marginTopPt = min(maxV, max(24, CGFloat(v / 20.0)))
            }
            if let v = attr(pgMar, "bottom").flatMap(Double.init), v >= 0 {
                pageSpec.marginBottomPt = min(maxV, max(24, CGFloat(v / 20.0)))
            }
            if let v = attr(pgMar, "left").flatMap(Double.init), v >= 0 {
                pageSpec.marginLeftPt = min(maxH, max(24, CGFloat(v / 20.0)))
            }
            if let v = attr(pgMar, "right").flatMap(Double.init), v >= 0 {
                pageSpec.marginRightPt = min(maxH, max(24, CGFloat(v / 20.0)))
            }
            if let v = attr(pgMar, "header").flatMap(Double.init), v >= 0 {
                pageSpec.headerPt = min(pageSpec.marginTopPt - 10, max(14, CGFloat(v / 20.0)))
            }
            if let v = attr(pgMar, "footer").flatMap(Double.init), v >= 0 {
                pageSpec.footerPt = min(pageSpec.marginBottomPt - 10, max(14, CGFloat(v / 20.0)))
            }
        }

        headerText = parseHeaderOrFooter(in: sect, refTag: "headerReference")
        footerText = parseHeaderOrFooter(in: sect, refTag: "footerReference")
    }

    func parseHeaderOrFooter(in sect: XMLElement, refTag: String) -> String? {
        let refs = children(sect, refTag)
        guard !refs.isEmpty else { return nil }
        let chosen = refs.first(where: { (attr($0, "type")?.lowercased() ?? "default") == "default" }) ?? refs[0]
        guard let rId = attr(chosen, "id"), let rel = rels[rId], !rel.isExternal,
              let doc = loadXML(rel.target), let root = doc.rootElement() else { return nil }
        var lines: [String] = []
        for p in children(root, "p") {
            let line = extractFieldAwareText(from: p).trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { lines.append(line) }
        }
        let joined = lines.joined(separator: "  ").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    func extractFieldAwareText(from el: XMLElement) -> String {
        var out = ""
        // 0: 常规, 1: 域指令收集, 2: 跳过缓存显示值
        var fieldState = 0
        var instrBuf = ""

        func emitField(_ instr: String) {
            let upper = instr.uppercased()
            if upper.contains("NUMPAGES") || upper.contains("SECTIONPAGES") {
                out += "{{NUMPAGES}}"
            } else if upper.range(of: "\\bPAGE\\b", options: .regularExpression) != nil {
                out += "{{PAGE}}"
            }
        }

        func walk(_ node: XMLElement) {
            let ln = node.localName ?? node.name ?? ""
            switch ln {
            case "fldSimple":
                if let instr = attr(node, "instr") {
                    let prevLen = out.count
                    emitField(instr)
                    if out.count > prevLen { return }
                }
            case "fldChar":
                let t = attr(node, "fldCharType")?.lowercased() ?? ""
                if t == "begin" {
                    fieldState = 1
                    instrBuf = ""
                } else if t == "separate" {
                    emitField(instrBuf)
                    fieldState = 2
                } else if t == "end" {
                    if fieldState == 1 { emitField(instrBuf) }
                    fieldState = 0
                    instrBuf = ""
                }
                return
            case "instrText":
                if fieldState == 1 { instrBuf += node.stringValue ?? "" }
                return
            case "t":
                if fieldState != 2 { out += node.stringValue ?? "" }
                return
            case "tab":
                if fieldState != 2 { out += "   " }
                return
            default:
                break
            }
            for ch in node.children ?? [] {
                if let ce = ch as? XMLElement { walk(ce) }
            }
        }
        walk(el)
        return out
    }

    // 仅针对 Unicode 上下标区间路由到比例衬线字体，避免 STSongti-SC 对 ₂/₃/₆ 使用全角 em 框造成右侧大空隙
    private static let scriptFont = "\"DocxScript\""

    func mapLatinFontFamily(_ raw: String?) -> String? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let low = name.lowercased()
        if low.contains("times") { return "\"Times New Roman\",Times" }
        if low.contains("georgia") { return "Georgia,\"Times New Roman\",Times" }
        if low.contains("cambria") { return "Cambria,\"STIX Two Text\",\"Times New Roman\",Times" }
        if low.contains("calibri") || low.contains("arial") || low.contains("helvetica") || low.contains("segoe") {
            return "-apple-system,\"Helvetica Neue\",Arial"
        }
        if low.contains("consolas") || low.contains("courier") || low.contains("menlo") || low.contains("mono") {
            return "Menlo,Consolas,\"Courier New\",monospace"
        }
        return nil
    }

    func mapEastAsiaFontFamily(_ raw: String?) -> (stack: String, isSans: Bool)? {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        let low = name.lowercased()
        if low.contains("仿宋") || low.contains("fangsong") {
            return ("\"STFangsong\",\"FangSong\",\"Songti SC\"", false)
        }
        if low.contains("楷") || low.contains("kaiti") {
            return ("\"Kaiti SC\",\"KaiTi\",\"STKaiti\"", false)
        }
        if low.contains("黑") || low.contains("simhei") || low.contains("heiti") {
            return ("\"Heiti SC\",\"STHeiti\",\"PingFang SC\"", true)
        }
        if low.contains("雅黑") || low.contains("yahei") || low.contains("pingfang") || low.contains("等线") || low.contains("dengxian") {
            return ("\"PingFang SC\",\"Hiragino Sans GB\",\"Microsoft YaHei\"", true)
        }
        if low.contains("宋") || low.contains("simsun") || low.contains("song") {
            return ("\"Songti SC\",\"STSong\",\"SimSun\"", false)
        }
        return nil
    }

    func parseSpacingCSS(_ spacing: XMLElement?) -> (beforePt: Double?, afterPt: Double?, lineHeightCSS: String?) {
        guard let sp = spacing else { return (nil, nil, nil) }
        var beforePt: Double? = nil
        var afterPt: Double? = nil
        var lh: String? = nil

        if let b = attr(sp, "before").flatMap(Double.init), b >= 0 {
            beforePt = min(72, b / 20.0)
        } else if let bl = attr(sp, "beforeLines").flatMap(Double.init), bl >= 0 {
            beforePt = min(72, (bl / 100.0) * defaultFontSizePt * 1.35)
        }
        if let a = attr(sp, "after").flatMap(Double.init), a >= 0 {
            afterPt = min(72, a / 20.0)
        } else if let al = attr(sp, "afterLines").flatMap(Double.init), al >= 0 {
            afterPt = min(72, (al / 100.0) * defaultFontSizePt * 1.35)
        }
        if let line = attr(sp, "line").flatMap(Double.init), line > 0 {
            let rule = attr(sp, "lineRule")?.lowercased() ?? "auto"
            if rule == "exact" || rule == "atleast" {
                let pt = min(48, max(10, line / 20.0))
                lh = String(format: "%.1fpt", pt)
            } else {
                // Word 240 = 单倍行距（约等于 CSS 1.28）
                let ratio = min(3.0, max(1.12, (line / 240.0) * 1.26))
                lh = String(format: "%.2f", ratio)
            }
        }
        return (beforePt, afterPt, lh)
    }

    func parseFirstLineCSS(_ ind: XMLElement?) -> String? {
        guard let ind else { return nil }
        if let chars = attr(ind, "firstLineChars").flatMap(Double.init), chars > 30 {
            return String(format: "%.2fem", min(4.0, chars / 100.0))
        }
        if let twips = attr(ind, "firstLine").flatMap(Double.init), twips > 80 {
            if forPDF {
                return String(format: "%.1fpt", min(96, twips / 20.0))
            }
            return String(format: "%.2fem", min(4.0, twips / 240.0))
        }
        return nil
    }

    func extractFontFamily(from rPr: XMLElement?) -> String? {
        guard let rFonts = rPr.flatMap({ firstChild($0, "rFonts") }) else { return nil }
        let eaRaw = attr(rFonts, "eastAsia")
        let latinRaw = attr(rFonts, "ascii") ?? attr(rFonts, "hAnsi")
        let ea = mapEastAsiaFontFamily(eaRaw) ?? mapEastAsiaFontFamily(latinRaw)
        let latin = mapLatinFontFamily(latinRaw) ?? mapLatinFontFamily(eaRaw)
        if let ea {
            let leadLatin = latin ?? (ea.isSans ? "-apple-system,\"Helvetica Neue\"" : "\"Times New Roman\",Times")
            let generic = ea.isSans ? "sans-serif" : "serif"
            return "\(Self.scriptFont),\(leadLatin),\(ea.stack),\(generic)"
        }
        if let latin {
            let isMono = latin.contains("monospace")
            let isSans = latin.contains("Helvetica")
            let fallbackCJK = isSans ? "\"PingFang SC\",\"Hiragino Sans GB\",sans-serif"
                : (isMono ? "\"PingFang SC\",monospace" : "\"Songti SC\",\"STSong\",serif")
            return "\(Self.scriptFont),\(latin),\(fallbackCJK)"
        }
        return nil
    }

    func parseStyles() {
        guard let doc = loadXML("styles.xml"), let root = doc.rootElement() else { return }

        if let defaults = firstChild(root, "docDefaults") {
            if let rPr = firstChild(defaults, "rPrDefault").flatMap({ firstChild($0, "rPr") }) {
                if let sz = firstChild(rPr, "sz").flatMap({ attr($0, "val") }).flatMap(Double.init), sz >= 14 {
                    defaultFontSizePt = min(20, max(8.5, sz / 2.0))
                }
                if let fam = extractFontFamily(from: rPr) { defaultFontFamily = fam }
            }
            if let pPr = firstChild(defaults, "pPrDefault").flatMap({ firstChild($0, "pPr") }) {
                let sp = parseSpacingCSS(firstChild(pPr, "spacing"))
                if let a = sp.afterPt { defaultSpaceAfterPt = a }
                if let lh = sp.lineHeightCSS { defaultLineHeightCSS = lh }
            }
        }

        for st in children(root, "style") {
            guard let id = attr(st, "styleId"), !id.isEmpty else { continue }
            let name = firstChild(st, "name").flatMap { attr($0, "val") } ?? ""
            let basedOn = firstChild(st, "basedOn").flatMap { attr($0, "val") }
            let pPr = firstChild(st, "pPr")
            let rPr = firstChild(st, "rPr")

            var outline: Int? = nil
            if let lvl = pPr.flatMap({ firstChild($0, "outlineLvl") }).flatMap({ attr($0, "val") }),
               let n = Int(lvl), n >= 0 && n <= 5 {
                outline = n + 1
            }

            let fontSizePt = rPr.flatMap { firstChild($0, "sz") }.flatMap { attr($0, "val") }.flatMap(Double.init).map { $0 / 2.0 }
            let fontFam = extractFontFamily(from: rPr)
            let colorHex = rPr.flatMap { firstChild($0, "color") }.flatMap { attr($0, "val") }
            let boldVal: Bool? = rPr.flatMap { firstChild($0, "b") } != nil ? isFlagOn(rPr!, "b") : nil
            let italicVal: Bool? = rPr.flatMap { firstChild($0, "i") } != nil ? isFlagOn(rPr!, "i") : nil
            let jc = pPr.flatMap { firstChild($0, "jc") }.flatMap { attr($0, "val") }?.lowercased()
            let sp = parseSpacingCSS(pPr.flatMap { firstChild($0, "spacing") })
            let ind = pPr.flatMap { firstChild($0, "ind") }
            let firstLine = parseFirstLineCSS(ind)
            let leftPt = ind.flatMap { attr($0, "left") ?? attr($0, "start") }.flatMap(Double.init).map { $0 / 20.0 }

            let info = StyleInfo(
                name: name,
                basedOn: basedOn,
                outlineLevel: outline,
                fontSizePt: fontSizePt,
                fontFamily: fontFam,
                colorHex: colorHex,
                bold: boldVal,
                italic: italicVal,
                jc: jc,
                spaceBeforePt: sp.beforePt,
                spaceAfterPt: sp.afterPt,
                lineHeightCSS: sp.lineHeightCSS,
                firstLineCSS: firstLine,
                leftIndentPt: leftPt
            )
            styles[id] = info

            // 正文 Normal 样式补充文档默认排版
            let isDefaultPara = attr(st, "default") == "1" && (attr(st, "type") ?? "paragraph") == "paragraph"
            if isDefaultPara || name.lowercased() == "normal" {
                if let sz = fontSizePt, sz >= 8.5 && sz <= 16 { defaultFontSizePt = sz }
                if let fam = fontFam { defaultFontFamily = fam }
                if let lh = sp.lineHeightCSS { defaultLineHeightCSS = lh }
                if let a = sp.afterPt { defaultSpaceAfterPt = a }
            }
        }
    }

    func resolveStyleProp<T>(_ styleId: String?, _ getter: (StyleInfo) -> T?, visited: Set<String> = []) -> T? {
        guard let sid = styleId, !sid.isEmpty, !visited.contains(sid), visited.count < 8,
              let info = styles[sid] else { return nil }
        if let v = getter(info) { return v }
        if let parent = info.basedOn {
            var next = visited
            next.insert(sid)
            return resolveStyleProp(parent, getter, visited: next)
        }
        return nil
    }

    func headingLevel(for styleId: String?, visited: Set<String> = []) -> Int? {
        guard let sid = styleId, !sid.isEmpty, !visited.contains(sid), visited.count < 8 else { return nil }
        if let direct = matchHeadingName(sid) { return direct }
        if let info = styles[sid] {
            if let lvl = info.outlineLevel { return lvl }
            if let byName = matchHeadingName(info.name) { return byName }
            if let parent = info.basedOn {
                var next = visited
                next.insert(sid)
                return headingLevel(for: parent, visited: next)
            }
        }
        return nil
    }

    func matchHeadingName(_ raw: String) -> Int? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s == "title" || s == "标题" { return 1 }
        if s == "subtitle" || s == "副标题" { return 2 }
        for prefix in ["heading ", "heading", "标题 ", "标题"] {
            if s.hasPrefix(prefix) {
                let tail = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if let n = Int(tail), n >= 1 && n <= 6 { return n }
            }
        }
        return nil
    }

    func parseNumbering() {
        guard let doc = loadXML("numbering.xml"), let root = doc.rootElement() else { return }
        var abstractMap: [String: [Int: NumLevel]] = [:]
        for absEl in children(root, "abstractNum") {
            guard let aid = attr(absEl, "abstractNumId") else { continue }
            var levels: [Int: NumLevel] = [:]
            for lvl in children(absEl, "lvl") {
                guard let ilvlStr = attr(lvl, "ilvl"), let ilvl = Int(ilvlStr) else { continue }
                let fmt = firstChild(lvl, "numFmt").flatMap { attr($0, "val") }?.lowercased() ?? "bullet"
                let start = firstChild(lvl, "start").flatMap { attr($0, "val") }.flatMap(Int.init) ?? 1
                let ordered = (fmt != "bullet" && fmt != "none")
                let listStyle: String?
                switch fmt {
                case "lowerletter": listStyle = "lower-alpha"
                case "upperletter": listStyle = "upper-alpha"
                case "lowerroman": listStyle = "lower-roman"
                case "upperroman": listStyle = "upper-roman"
                case "chinesecounting", "chinesecountingthousand", "ideographtraditional", "chineselegalsimplified":
                    listStyle = "cjk-ideographic"
                default:
                    listStyle = nil
                }
                levels[ilvl] = NumLevel(ordered: ordered, listStyle: listStyle, start: max(1, start))
            }
            abstractMap[aid] = levels
        }
        for numEl in children(root, "num") {
            guard let nid = attr(numEl, "numId"),
                  let aid = firstChild(numEl, "abstractNumId").flatMap({ attr($0, "val") }),
                  let levels = abstractMap[aid] else { continue }
            numbering[nid] = levels
        }
    }

    func parseRels(_ path: String) {
        guard let doc = loadXML(path), let root = doc.rootElement() else { return }
        for rel in children(root, "Relationship") {
            guard let id = attr(rel, "Id"), let target = attr(rel, "Target") else { continue }
            let isExt = attr(rel, "TargetMode")?.lowercased() == "external"
            rels[id] = Rel(target: target, isExternal: isExt)
        }
    }

    func parseFootnotes() {
        guard let doc = loadXML("footnotes.xml"), let root = doc.rootElement() else { return }
        for fn in children(root, "footnote") {
            guard let id = attr(fn, "id"), let num = Int(id), num > 0 else { continue }
            let kind = attr(fn, "type")?.lowercased() ?? ""
            if kind == "separator" || kind == "continuationseparator" { continue }
            footnotes[id] = fn
        }
    }

    // MARK: - 块级元素渲染

    func renderBlocks(in container: XMLElement) -> String {
        var out = ""
        var listStack: [(tag: String, numId: String, level: Int)] = []

        func closeLists(downTo level: Int = -1) {
            while let top = listStack.last, top.level >= level {
                out += "</\(top.tag)>"
                listStack.removeLast()
            }
        }

        let nodes = (container.children ?? []).compactMap { $0 as? XMLElement }
        for (idx, el) in nodes.enumerated() {
            switch el.localName ?? el.name ?? "" {
            case "p":
                if let listInfo = paragraphListInfo(el) {
                    let tag = listInfo.ordered ? "ol" : "ul"
                    while let top = listStack.last,
                          (top.level > listInfo.level || (top.level == listInfo.level && (top.tag != tag || top.numId != listInfo.numId))) {
                        out += "</\(top.tag)>"
                        listStack.removeLast()
                    }
                    if listStack.last == nil || listStack.last!.level < listInfo.level {
                        var attrs = ""
                        var stylesCSS: [String] = []
                        if listInfo.level > 0 {
                            stylesCSS.append("margin-left:\(min(listInfo.level, 5) * 14)px")
                        }
                        if let ls = listInfo.listStyle {
                            stylesCSS.append("list-style-type:\(ls)")
                        }
                        if !stylesCSS.isEmpty {
                            attrs += " style=\"\(stylesCSS.joined(separator: ";"))\""
                        }
                        if listInfo.ordered && listInfo.start > 1 {
                            attrs += " start=\"\(listInfo.start)\""
                        }
                        out += "<\(tag)\(attrs)>"
                        listStack.append((tag, listInfo.numId, listInfo.level))
                    }
                    let inner = renderParagraphInner(el)
                    if forPDF && inner.hasSoftBreak {
                        out += "<div class=\"docx-soft-break\" data-break=\"soft\"></div>"
                    }
                    out += "<li>\(inner.html.isEmpty ? "&nbsp;" : inner.html)</li>"
                } else {
                    closeLists()
                    let isLastChild = (idx == nodes.count - 1)
                    out += renderParagraph(el, isLastBlock: isLastChild)
                }
            case "tbl":
                closeLists()
                out += renderTable(el)
            case "sdt":
                if let content = firstChild(el, "sdtContent") {
                    closeLists()
                    out += renderBlocks(in: content)
                }
            default:
                break
            }
        }
        closeLists()
        return out
    }

    func paragraphListInfo(_ p: XMLElement) -> (numId: String, level: Int, ordered: Bool, listStyle: String?, start: Int)? {
        guard let pPr = firstChild(p, "pPr"),
              let numPr = firstChild(pPr, "numPr"),
              let numId = firstChild(numPr, "numId").flatMap({ attr($0, "val") }),
              numId != "0" else { return nil }
        let ilvl = firstChild(numPr, "ilvl").flatMap { attr($0, "val") }.flatMap(Int.init) ?? 0
        let lvl = numbering[numId]?[ilvl]
        return (numId, ilvl, lvl?.ordered ?? false, lvl?.listStyle, lvl?.start ?? 1)
    }

    func renderParagraph(_ p: XMLElement, isLastBlock: Bool = false) -> String {
        let pPr = firstChild(p, "pPr")
        let styleId = pPr.flatMap { firstChild($0, "pStyle") }.flatMap { attr($0, "val") }
        var hLevel = headingLevel(for: styleId)
        if hLevel == nil,
           let directLvl = pPr.flatMap({ firstChild($0, "outlineLvl") }).flatMap({ attr($0, "val") }).flatMap(Int.init),
           directLvl >= 0 && directLvl <= 5 {
            hLevel = directLvl + 1
        }

        let pageBreakBefore = pPr.map { isFlagOn($0, "pageBreakBefore") } ?? false
        var prefix = ""
        if forPDF && pageBreakBefore {
            prefix += "<div class=\"docx-break\" data-break=\"hard\"></div>"
        }

        let inner = renderParagraphInner(p)
        if forPDF && inner.hasSoftBreak && !pageBreakBefore {
            prefix += "<div class=\"docx-soft-break\" data-break=\"soft\"></div>"
        }

        var suffix = ""
        if forPDF {
            if inner.hasPageBreak {
                suffix += "<div class=\"docx-break\" data-break=\"hard\"></div>"
            } else if !isLastBlock, let sect = pPr.flatMap({ firstChild($0, "sectPr") }) {
                let sectType = firstChild(sect, "type").flatMap { attr($0, "val") }?.lowercased() ?? "nextpage"
                if sectType != "continuous" {
                    suffix += "<div class=\"docx-break\" data-break=\"hard\"></div>"
                }
            }
        }

        let hasBottomBorder = pPr.flatMap { firstChild($0, "pBdr") }.flatMap { firstChild($0, "bottom") } != nil

        // 纯分页 / 纯分割线 / 空段
        if inner.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !inner.hasVisual {
            if inner.hasPageBreak {
                return forPDF ? (prefix + "<div class=\"docx-break\" data-break=\"hard\"></div>") : "<hr class=\"docx-pagebreak\">"
            }
            if hasBottomBorder { return prefix + "<hr>" + suffix }
            return prefix + "<p class=\"docx-empty\"></p>" + suffix
        }

        var stylesCSS: [String] = []
        let jc = pPr.flatMap({ firstChild($0, "jc") }).flatMap({ attr($0, "val") })?.lowercased()
            ?? (forPDF ? resolveStyleProp(styleId, { $0.jc }) : nil)
        if let jc {
            switch jc {
            case "center": stylesCSS.append("text-align:center")
            case "right", "end": stylesCSS.append("text-align:right")
            case "both", "distribute": stylesCSS.append("text-align:justify")
            default: break
            }
        }

        let ind = pPr.flatMap { firstChild($0, "ind") }
        let leftPt = ind.flatMap { attr($0, "left") ?? attr($0, "start") }.flatMap(Double.init).map { $0 / 20.0 }
            ?? (forPDF ? resolveStyleProp(styleId, { $0.leftIndentPt }) : nil)
        if let lpt = leftPt, lpt > 3.0 {
            if forPDF {
                stylesCSS.append(String(format: "margin-left:%.1fpt", min(120, lpt)))
            } else {
                let px = min(140, Int(round(lpt * 1.33)))
                stylesCSS.append("margin-left:\(px)px")
            }
        }
        if forPDF, let rStr = ind.flatMap({ attr($0, "right") ?? attr($0, "end") }), let rTwip = Double(rStr), rTwip > 60 {
            stylesCSS.append(String(format: "margin-right:%.1fpt", min(120, rTwip / 20.0)))
        }
        if hLevel == nil && !inner.onlyImage {
            let fl = parseFirstLineCSS(ind) ?? (forPDF ? resolveStyleProp(styleId, { $0.firstLineCSS }) : nil)
            if let fl { stylesCSS.append("text-indent:\(fl)") }
        }

        if forPDF {
            let sp = parseSpacingCSS(pPr.flatMap { firstChild($0, "spacing") })
            let beforePt = sp.beforePt ?? resolveStyleProp(styleId, { $0.spaceBeforePt })
            let afterPt = sp.afterPt ?? resolveStyleProp(styleId, { $0.spaceAfterPt })
            let lh = sp.lineHeightCSS ?? resolveStyleProp(styleId, { $0.lineHeightCSS })
            if let b = beforePt { stylesCSS.append(String(format: "margin-top:%.1fpt", b)) }
            if let a = afterPt { stylesCSS.append(String(format: "margin-bottom:%.1fpt", a)) }
            if let lh { stylesCSS.append("line-height:\(lh)") }

            if hLevel == nil {
                if let sz = resolveStyleProp(styleId, { $0.fontSizePt }), abs(sz - defaultFontSizePt) > 0.3 {
                    stylesCSS.append(String(format: "font-size:%.1fpt", min(48, max(7.5, sz))))
                }
                if let fam = resolveStyleProp(styleId, { $0.fontFamily }) {
                    stylesCSS.append("font-family:\(fam)")
                }
                if resolveStyleProp(styleId, { $0.bold }) == true {
                    stylesCSS.append("font-weight:700")
                }
            }
        }

        if hasBottomBorder && hLevel == nil {
            let bColor = forPDF ? "#888888" : "color-mix(in srgb,currentColor 18%,transparent)"
            stylesCSS.append("padding-bottom:6px;border-bottom:1px solid \(bColor)")
        }

        let styleAttr = stylesCSS.isEmpty ? "" : " style=\"\(stylesCSS.joined(separator: ";"))\""
        let anchorId = inner.bookmarkId

        if let lvl = hLevel, !inner.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let tag = "h\(min(6, max(1, lvl)))"
            let secId = anchorId ?? "sec-\(headings.count + 1)"
            let cleanTitle = inner.plain.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            headings.append(DocxHeading(id: secId, level: lvl, text: String(cleanTitle.prefix(64))))
            return "\(prefix)<\(tag) id=\"\(escAttr(secId))\"\(styleAttr)>\(inner.html)</\(tag)>\(suffix)"
        }

        let idAttr = anchorId.map { " id=\"\(escAttr($0))\"" } ?? ""
        let clsAttr = inner.onlyImage ? " class=\"docx-img-p\"" : ""
        return "\(prefix)<p\(idAttr)\(clsAttr)\(styleAttr)>\(inner.html)</p>\(suffix)"
    }

    struct InlineResult {
        var html = ""
        var plain = ""
        var hasVisual = false
        var hasPageBreak = false
        var hasSoftBreak = false
        var onlyImage = false
        var bookmarkId: String? = nil
    }

    func renderParagraphInner(_ p: XMLElement) -> InlineResult {
        var res = InlineResult()
        var imgCount = 0
        for node in p.children ?? [] {
            guard let el = node as? XMLElement else { continue }
            let lname = el.localName ?? el.name ?? ""
            switch lname {
            case "pPr":
                continue
            case "bookmarkStart":
                if res.bookmarkId == nil, let name = attr(el, "name"), !name.isEmpty, !name.hasPrefix("_") {
                    res.bookmarkId = name
                }
            case "r":
                let r = renderRun(el)
                res.html += r.html
                res.plain += r.plain
                if r.hasVisual { res.hasVisual = true }
                if r.hasPageBreak { res.hasPageBreak = true }
                if r.hasSoftBreak { res.hasSoftBreak = true }
                if r.hasImage { imgCount += 1 }
            case "hyperlink":
                let linkRes = renderHyperlink(el)
                res.html += linkRes.html
                res.plain += linkRes.plain
                if linkRes.hasVisual { res.hasVisual = true }
            case "oMathPara":
                var mathHTML = ""
                for child in el.children ?? [] {
                    if let ce = child as? XMLElement, (ce.localName ?? ce.name) == "oMath" {
                        mathHTML += "<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\">\(renderOMMLChildren(ce))</math>"
                    }
                }
                if !mathHTML.isEmpty {
                    res.html += mathHTML
                    res.hasVisual = true
                }
            case "oMath":
                let body = renderOMMLChildren(el)
                if !body.isEmpty {
                    res.html += "<math xmlns=\"http://www.w3.org/1998/Math/MathML\">\(body)</math>"
                    res.hasVisual = true
                }
            case "AlternateContent":
                let sub = renderAlternateContent(el)
                res.html += sub.html
                res.plain += sub.plain
                if sub.hasVisual { res.hasVisual = true }
                if sub.hasPageBreak { res.hasPageBreak = true }
                if sub.hasSoftBreak { res.hasSoftBreak = true }
                if sub.onlyImage { imgCount += 1 }
            case "ins", "smartTag", "sdt":
                let target = lname == "sdt" ? (firstChild(el, "sdtContent") ?? el) : el
                let sub = renderParagraphInner(target)
                res.html += sub.html
                res.plain += sub.plain
                if sub.hasVisual { res.hasVisual = true }
                if sub.hasPageBreak { res.hasPageBreak = true }
                if sub.hasSoftBreak { res.hasSoftBreak = true }
            default:
                break
            }
        }
        res.onlyImage = imgCount > 0 && res.plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return res
    }

    // 防止 DrawingML + VML 双分支同时渲染导致图片或文本框重复
    func renderAlternateContent(_ el: XMLElement) -> InlineResult {
        if let choice = firstChild(el, "Choice") {
            let sub = renderParagraphInner(choice)
            if !sub.html.isEmpty || sub.hasVisual { return sub }
        }
        if let fallback = firstChild(el, "Fallback") {
            return renderParagraphInner(fallback)
        }
        return InlineResult()
    }

    func renderHyperlink(_ el: XMLElement) -> InlineResult {
        var inner = InlineResult()
        for child in el.children ?? [] {
            guard let ce = child as? XMLElement else { continue }
            if (ce.localName ?? ce.name) == "r" {
                let r = renderRun(ce)
                inner.html += r.html
                inner.plain += r.plain
                if r.hasVisual { inner.hasVisual = true }
            }
        }
        if inner.html.isEmpty { return inner }
        if let anchor = attr(el, "anchor"), !anchor.isEmpty {
            inner.html = "<a href=\"#\(escAttr(anchor))\">\(inner.html)</a>"
            return inner
        }
        if let rId = attr(el, "id"), let rel = rels[rId], rel.isExternal {
            let lower = rel.target.lowercased()
            if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix("mailto:") {
                inner.html = "<a href=\"\(escAttr(rel.target))\">\(inner.html)</a>"
            }
        }
        return inner
    }

    struct RunResult {
        var html = ""
        var plain = ""
        var hasVisual = false
        var hasPageBreak = false
        var hasSoftBreak = false
        var hasImage = false
    }

    func renderRun(_ r: XMLElement) -> RunResult {
        var res = RunResult()
        let rPr = firstChild(r, "rPr")
        var content = ""

        for node in r.children ?? [] {
            guard let el = node as? XMLElement else { continue }
            let lname = el.localName ?? el.name ?? ""
            switch lname {
            case "rPr":
                continue
            case "t":
                let txt = el.stringValue ?? ""
                content += escHTML(txt)
                res.plain += txt
            case "delText", "instrText":
                continue
            case "tab":
                content += "&emsp;"
                res.plain += "\t"
            case "lastRenderedPageBreak":
                res.hasSoftBreak = true
            case "br", "cr":
                if attr(el, "type")?.lowercased() == "page" {
                    res.hasPageBreak = true
                } else {
                    content += "<br>"
                    res.plain += "\n"
                }
            case "noBreakHyphen":
                content += "&#8209;"
                res.plain += "-"
            case "AlternateContent":
                if let choice = firstChild(el, "Choice"), let chunk = extractVisualFromContainer(choice) {
                    content += chunk.html
                    res.plain += chunk.plain
                    res.hasVisual = true
                    if chunk.isImage { res.hasImage = true }
                } else if let fb = firstChild(el, "Fallback"), let chunk = extractVisualFromContainer(fb) {
                    content += chunk.html
                    res.plain += chunk.plain
                    res.hasVisual = true
                    if chunk.isImage { res.hasImage = true }
                }
            case "drawing", "pict":
                if let img = extractEmbeddedImage(from: el) {
                    content += img
                    res.hasVisual = true
                    res.hasImage = true
                } else if let box = extractTextBox(from: el) {
                    content += box.html
                    res.plain += box.plain
                    res.hasVisual = true
                }
            case "footnoteReference":
                if let fnId = attr(el, "id"), footnotes[fnId] != nil {
                    let num: Int
                    if let existing = usedFootnotes.first(where: { $0.id == fnId }) {
                        num = existing.num
                    } else {
                        num = usedFootnotes.count + 1
                        usedFootnotes.append((fnId, num))
                    }
                    content += "<sup class=\"docx-fn\"><a href=\"#fn-\(escAttr(fnId))\">[\(num)]</a></sup>"
                    res.plain += "[\(num)]"
                }
            default:
                break
            }
        }

        if content.isEmpty { return res }
        var styled = content

        if let rPr {
            var spanCSS: [String] = []
            if let col = firstChild(rPr, "color").flatMap({ attr($0, "val") })?.trimmingCharacters(in: .whitespaces),
               col.count == 6,
               col.range(of: "^[0-9A-Fa-f]{6}$", options: .regularExpression) != nil {
                let up = col.uppercased()
                let isNearBlack = (up == "000000" || up == "0D0D0D" || up == "111111" || up == "1A1A1A" || up == "222222")
                if forPDF || !isNearBlack {
                    spanCSS.append("color:#\(up)")
                }
            }
            if forPDF {
                if let sz = firstChild(rPr, "sz").flatMap({ attr($0, "val") }).flatMap(Double.init), sz >= 14 {
                    let pt = min(56, max(7.0, sz / 2.0))
                    if abs(pt - defaultFontSizePt) > 0.3 {
                        spanCSS.append(String(format: "font-size:%.1fpt", pt))
                    }
                }
                if let fam = extractFontFamily(from: rPr) {
                    spanCSS.append("font-family:\(fam)")
                }
            }
            if let hl = firstChild(rPr, "highlight").flatMap({ attr($0, "val") })?.lowercased(),
               let bg = wordHighlightColor(hl) {
                spanCSS.append("background:\(bg);border-radius:2px;padding:0 2px")
            } else if let fill = firstChild(rPr, "shd").flatMap({ attr($0, "fill") })?.uppercased(),
                      fill.count == 6, fill != "FFFFFF" && fill != "000000",
                      fill.range(of: "^[0-9A-F]{6}$", options: .regularExpression) != nil {
                let bg = forPDF ? "#\(fill)" : "color-mix(in srgb,#\(fill) 32%,transparent)"
                spanCSS.append("background:\(bg);border-radius:2px;padding:0 2px")
            }
            if !spanCSS.isEmpty {
                styled = "<span style=\"\(spanCSS.joined(separator: ";"))\">\(styled)</span>"
            }

            if isFlagOn(rPr, "b") { styled = "<strong>\(styled)</strong>" }
            if isFlagOn(rPr, "i") { styled = "<em>\(styled)</em>" }
            if let u = firstChild(rPr, "u") {
                let v = attr(u, "val")?.lowercased() ?? "single"
                if v != "none" && v != "false" && v != "0" { styled = "<u>\(styled)</u>" }
            }
            if isFlagOn(rPr, "strike") || isFlagOn(rPr, "dstrike") { styled = "<s>\(styled)</s>" }
            if let va = firstChild(rPr, "vertAlign").flatMap({ attr($0, "val") })?.lowercased() {
                if va == "superscript" { styled = "<sup>\(styled)</sup>" }
                else if va == "subscript" { styled = "<sub>\(styled)</sub>" }
            }
        }

        res.html = styled
        return res
    }

    func extractVisualFromContainer(_ container: XMLElement) -> (html: String, plain: String, isImage: Bool)? {
        if let img = extractEmbeddedImage(from: container) {
            return (img, "", true)
        }
        if let box = extractTextBox(from: container) {
            return (box.html, box.plain, false)
        }
        return nil
    }

    func extractTextBox(from el: XMLElement) -> (html: String, plain: String)? {
        var found: XMLElement? = nil
        func scan(_ node: XMLElement) {
            if found != nil { return }
            if (node.localName ?? node.name) == "txbxContent" {
                found = node
                return
            }
            for ch in node.children ?? [] {
                if let ce = ch as? XMLElement { scan(ce) }
            }
        }
        scan(el)
        guard let txbx = found else { return nil }
        let inner = renderBlocks(in: txbx)
        let plain = (txbx.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty else { return nil }
        return ("<div class=\"docx-textbox\">\(inner)</div>", plain)
    }

    func isFlagOn(_ parent: XMLElement, _ tag: String) -> Bool {
        guard let el = firstChild(parent, tag) else { return false }
        guard let v = attr(el, "val")?.lowercased() else { return true }
        return v != "0" && v != "false" && v != "none"
    }

    func wordHighlightColor(_ name: String) -> String? {
        switch name {
        case "yellow": return "rgba(255,224,71,0.46)"
        case "green": return "rgba(110,231,148,0.40)"
        case "cyan": return "rgba(103,232,249,0.40)"
        case "magenta": return "rgba(244,114,182,0.36)"
        case "blue": return "rgba(147,197,253,0.42)"
        case "red": return "rgba(252,165,165,0.42)"
        case "lightgray": return "rgba(180,180,180,0.34)"
        case "darkyellow": return "rgba(217,170,38,0.38)"
        default: return nil
        }
    }

    // MARK: - 嵌入图片处理

    func extractEmbeddedImage(from el: XMLElement) -> String? {
        var rId: String? = nil
        var widthPx: Int? = nil

        func scan(_ node: XMLElement) {
            let ln = node.localName ?? node.name ?? ""
            if ln == "blip", let embed = attr(node, "embed"), !embed.isEmpty {
                rId = embed
            } else if ln == "imagedata", let rid = attr(node, "id"), !rid.isEmpty {
                rId = rid
            } else if ln == "extent", widthPx == nil, let cxStr = attr(node, "cx"), let cx = Double(cxStr), cx > 0 {
                widthPx = max(12, Int(round(cx / 9525.0)))
            }
            for ch in node.children ?? [] {
                if let ce = ch as? XMLElement { scan(ce) }
            }
        }
        scan(el)

        guard let id = rId, let rel = rels[id], !rel.isExternal else { return nil }
        guard let dataURI = loadEmbeddedImageURI(target: rel.target) else { return nil }
        let maxW = forPDF ? Int(round(pageSpec.contentWidthPt * 4.0 / 3.0)) : 680
        let style: String
        if let w = widthPx, w <= maxW {
            style = " style=\"width:\(w)px;max-width:100%;height:auto\""
        } else {
            style = ""
        }
        return "<img src=\"\(dataURI)\" alt=\"\"\(style)>"
    }

    func loadEmbeddedImageURI(target: String) -> String? {
        if let cached = imageCache[target] { return cached }
        guard let imgURL = safeWordFile(target) else { return nil }
        guard let raw = try? Data(contentsOf: imgURL),
              !raw.isEmpty,
              raw.count <= maxSingleMediaBytes,
              totalMediaBytes + raw.count <= maxTotalMediaBytes else { return nil }

        let ext = imgURL.pathExtension.lowercased()
        let directMime: [String: String] = [
            "png": "image/png",
            "jpg": "image/jpeg",
            "jpeg": "image/jpeg",
            "gif": "image/gif",
            "webp": "image/webp",
            "svg": "image/svg+xml"
        ]
        let outBytes: Data
        let mime: String
        if let m = directMime[ext] {
            outBytes = raw
            mime = m
        } else if let img = NSImage(data: raw),
                  let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) {
            outBytes = png
            mime = "image/png"
        } else {
            return nil
        }

        totalMediaBytes += outBytes.count
        let uri = "data:\(mime);base64," + outBytes.base64EncodedString()
        imageCache[target] = uri
        return uri
    }

    // MARK: - 表格渲染（含 colspan / rowspan、列宽、底色、三线表与无边框表）

    func renderTable(_ tbl: XMLElement) -> String {
        struct CellModel {
            let html: String
            let colspan: Int
            var rowspan: Int
            let isHeader: Bool
            var skip: Bool
            let colIndex: Int
            let styleCSS: String
        }

        let rowEls = children(tbl, "tr")
        if rowEls.isEmpty { return "" }

        let tblPr = firstChild(tbl, "tblPr")
        var tblClasses: [String] = []
        var tblStyleCSS: [String] = []

        if let bdr = tblPr.flatMap({ firstChild($0, "tblBorders") }) {
            func isNone(_ name: String) -> Bool {
                guard let e = firstChild(bdr, name) else { return false }
                let v = attr(e, "val")?.lowercased() ?? ""
                return v == "none" || v == "nil"
            }
            func isVisible(_ name: String) -> Bool {
                guard let e = firstChild(bdr, name) else { return false }
                let v = attr(e, "val")?.lowercased() ?? ""
                return !v.isEmpty && v != "none" && v != "nil"
            }
            if isNone("top") && isNone("bottom") && isNone("left") && isNone("right") && isNone("insideH") && isNone("insideV") {
                tblClasses.append("docx-tbl-borderless")
            } else if forPDF && isVisible("top") && isVisible("bottom") && isNone("left") && isNone("right") && isNone("insideV") {
                tblClasses.append("docx-tbl-threeline")
            }
        }

        if let jc = tblPr.flatMap({ firstChild($0, "jc") }).flatMap({ attr($0, "val") })?.lowercased() {
            if jc == "center" { tblStyleCSS.append("margin-left:auto;margin-right:auto") }
            else if jc == "right" || jc == "end" { tblStyleCSS.append("margin-left:auto") }
        }

        var colgroupHTML = ""
        if forPDF, let gridEl = firstChild(tbl, "tblGrid") {
            let cols = children(gridEl, "gridCol").compactMap { attr($0, "w").flatMap(Double.init) }.filter { $0 > 0 }
            let sum = cols.reduce(0, +)
            if sum > 0 && cols.count > 1 {
                let tags = cols.map { String(format: "<col style=\"width:%.2f%%\">", $0 / sum * 100.0) }.joined()
                colgroupHTML = "<colgroup>\(tags)</colgroup>"
            }
        }

        var grid: [[CellModel]] = []
        for (rowIdx, tr) in rowEls.enumerated() {
            let trPr = firstChild(tr, "trPr")
            let isHeaderRow = trPr.flatMap { firstChild($0, "tblHeader") } != nil
            var cells: [CellModel] = []
            var colCursor = 0
            for tc in children(tr, "tc") {
                let tcPr = firstChild(tc, "tcPr")
                let span = tcPr.flatMap { firstChild($0, "gridSpan") }
                    .flatMap { attr($0, "val") }
                    .flatMap(Int.init) ?? 1
                let colspan = max(1, span)
                let vMergeEl = tcPr.flatMap { firstChild($0, "vMerge") }
                let isMergeContinue: Bool
                if let vm = vMergeEl {
                    let v = attr(vm, "val")?.lowercased() ?? "continue"
                    isMergeContinue = (v != "restart")
                } else {
                    isMergeContinue = false
                }

                if isMergeContinue && rowIdx > 0 {
                    for prevRow in stride(from: rowIdx - 1, through: 0, by: -1) {
                        if let idx = grid[prevRow].firstIndex(where: { !$0.skip && $0.colIndex == colCursor }) {
                            grid[prevRow][idx].rowspan += 1
                            break
                        }
                    }
                    cells.append(CellModel(html: "", colspan: colspan, rowspan: 1, isHeader: isHeaderRow, skip: true, colIndex: colCursor, styleCSS: ""))
                } else {
                    var cellCSS: [String] = []
                    if let fill = tcPr.flatMap({ firstChild($0, "shd") }).flatMap({ attr($0, "fill") })?.uppercased(),
                       fill.count == 6, fill != "FFFFFF" && fill != "AUTO",
                       fill.range(of: "^[0-9A-F]{6}$", options: .regularExpression) != nil {
                        cellCSS.append("background:#\(fill)")
                    }
                    if let va = tcPr.flatMap({ firstChild($0, "vAlign") }).flatMap({ attr($0, "val") })?.lowercased() {
                        if va == "center" { cellCSS.append("vertical-align:middle") }
                        else if va == "bottom" { cellCSS.append("vertical-align:bottom") }
                    }
                    let inner = renderBlocks(in: tc)
                    cells.append(CellModel(
                        html: inner,
                        colspan: colspan,
                        rowspan: 1,
                        isHeader: isHeaderRow,
                        skip: false,
                        colIndex: colCursor,
                        styleCSS: cellCSS.joined(separator: ";")
                    ))
                }
                colCursor += colspan
            }
            grid.append(cells)
        }

        var rowsHTML = ""
        for row in grid {
            var colsHTML = ""
            for cell in row where !cell.skip {
                let tag = cell.isHeader ? "th" : "td"
                var attrs = ""
                if cell.colspan > 1 { attrs += " colspan=\"\(cell.colspan)\"" }
                if cell.rowspan > 1 { attrs += " rowspan=\"\(cell.rowspan)\"" }
                if !cell.styleCSS.isEmpty { attrs += " style=\"\(cell.styleCSS)\"" }
                colsHTML += "<\(tag)\(attrs)>\(cell.html)</\(tag)>"
            }
            rowsHTML += "<tr>\(colsHTML)</tr>"
        }
        let clsAttr = tblClasses.isEmpty ? "" : " class=\"\(tblClasses.joined(separator: " "))\""
        let styAttr = tblStyleCSS.isEmpty ? "" : " style=\"\(tblStyleCSS.joined(separator: ";"))\""
        return "<div class=\"docx-table-wrap\"><table\(clsAttr)\(styAttr)>\(colgroupHTML)<tbody>\(rowsHTML)</tbody></table></div>"
    }

    // MARK: - Word 数学公式 OMML -> 静态 MathML

    func renderOMMLChildren(_ parent: XMLElement) -> String {
        var out = ""
        for node in parent.children ?? [] {
            guard let el = node as? XMLElement else { continue }
            out += renderOMMLElement(el)
        }
        return out
    }

    func renderOMMLElement(_ el: XMLElement) -> String {
        let name = el.localName ?? el.name ?? ""
        switch name {
        case "r":
            var text = ""
            for ch in el.children ?? [] {
                if let ce = ch as? XMLElement, (ce.localName ?? ce.name) == "t" {
                    text += ce.stringValue ?? ""
                }
            }
            return wrapMathTokens(text)
        case "f":
            let num = firstChild(el, "num").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let den = firstChild(el, "den").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<mfrac>\(num)\(den)</mfrac>"
        case "rad":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            if let deg = firstChild(el, "deg") {
                let degHTML = renderOMMLChildren(deg)
                if !degHTML.isEmpty { return "<mroot>\(base)<mrow>\(degHTML)</mrow></mroot>" }
            }
            return "<msqrt>\(base)</msqrt>"
        case "sSup":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sup = firstChild(el, "sup").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<msup>\(base)\(sup)</msup>"
        case "sSub":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sub = firstChild(el, "sub").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<msub>\(base)\(sub)</msub>"
        case "sSubSup":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sub = firstChild(el, "sub").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sup = firstChild(el, "sup").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<msubsup>\(base)\(sub)\(sup)</msubsup>"
        case "sPre":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sub = firstChild(el, "sub").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let sup = firstChild(el, "sup").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<mmultiscripts>\(base)<mprescripts/>\(sub)\(sup)</mmultiscripts>"
        case "nary":
            let chr = firstChild(el, "naryPr").flatMap { firstChild($0, "chr") }.flatMap { attr($0, "val") } ?? "∫"
            let sub = firstChild(el, "sub").map { renderOMMLChildren($0) } ?? ""
            let sup = firstChild(el, "sup").map { renderOMMLChildren($0) } ?? ""
            let body = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? ""
            let op: String
            if !sub.isEmpty && !sup.isEmpty {
                op = "<msubsup><mo>\(escHTML(chr))</mo><mrow>\(sub)</mrow><mrow>\(sup)</mrow></msubsup>"
            } else if !sub.isEmpty {
                op = "<msub><mo>\(escHTML(chr))</mo><mrow>\(sub)</mrow></msub>"
            } else if !sup.isEmpty {
                op = "<msup><mo>\(escHTML(chr))</mo><mrow>\(sup)</mrow></msup>"
            } else {
                op = "<mo>\(escHTML(chr))</mo>"
            }
            return "<mrow>\(op)\(body)</mrow>"
        case "d":
            let dPr = firstChild(el, "dPr")
            let beg = dPr.flatMap { firstChild($0, "begChr") }.flatMap { attr($0, "val") } ?? "("
            let end = dPr.flatMap { firstChild($0, "endChr") }.flatMap { attr($0, "val") } ?? ")"
            let sep = dPr.flatMap { firstChild($0, "sepChr") }.flatMap { attr($0, "val") } ?? ","
            let items = children(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" }
            let joined = items.joined(separator: "<mo>\(escHTML(sep))</mo>")
            return "<mrow>\(beg.isEmpty ? "" : "<mo>\(escHTML(beg))</mo>")\(joined)\(end.isEmpty ? "" : "<mo>\(escHTML(end))</mo>")</mrow>"
        case "m":
            let rows = children(el, "mr").map { mr in
                let cols = children(mr, "e").map { "<mtd>\(renderOMMLChildren($0))</mtd>" }.joined()
                return "<mtr>\(cols)</mtr>"
            }.joined()
            return "<mtable>\(rows)</mtable>"
        case "acc":
            let chr = firstChild(el, "accPr").flatMap { firstChild($0, "chr") }.flatMap { attr($0, "val") } ?? "̂"
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<mover accent=\"true\">\(base)<mo>\(escHTML(chr))</mo></mover>"
        case "bar":
            let pos = firstChild(el, "barPr").flatMap { firstChild($0, "pos") }.flatMap { attr($0, "val") }?.lowercased() ?? "top"
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return pos == "bot" ? "<munder>\(base)<mo>‾</mo></munder>" : "<mover>\(base)<mo>‾</mo></mover>"
        case "limLow":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let lim = firstChild(el, "lim").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<munder>\(base)\(lim)</munder>"
        case "limUpp":
            let base = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            let lim = firstChild(el, "lim").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? "<mrow></mrow>"
            return "<mover>\(base)\(lim)</mover>"
        case "func":
            let fname = firstChild(el, "fName").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? ""
            let arg = firstChild(el, "e").map { "<mrow>\(renderOMMLChildren($0))</mrow>" } ?? ""
            return "<mrow>\(fname)\(arg)</mrow>"
        case "eqArr":
            let rows = children(el, "e").map { "<mtr><mtd>\(renderOMMLChildren($0))</mtd></mtr>" }.joined()
            return "<mtable>\(rows)</mtable>"
        case "box", "borderBox", "groupChr", "e", "oMath":
            return "<mrow>\(renderOMMLChildren(el))</mrow>"
        case "rPr", "fPr", "radPr", "sSupPr", "sSubPr", "sSubSupPr", "naryPr", "dPr", "mPr", "accPr", "barPr", "ctrlPr":
            return ""
        default:
            return renderOMMLChildren(el)
        }
    }

    func wrapMathTokens(_ text: String) -> String {
        if text.isEmpty { return "" }
        let ops = Set("+-=×÷·⋅±∓<>≤≥≠≈≡∝∞∂∇∈∉⊂⊃∪∩→←↔⇒⇔()[]{}|,;:!^_/*′°")
        var out = ""
        var buf = ""
        var kind = 0 // 1: num, 2: ident
        func flush() {
            if buf.isEmpty { return }
            out += kind == 1 ? "<mn>\(escHTML(buf))</mn>" : "<mi>\(escHTML(buf))</mi>"
            buf = ""
            kind = 0
        }
        for ch in text {
            if ch.isWhitespace {
                flush()
                continue
            }
            if ops.contains(ch) {
                flush()
                if "()[]{}".contains(ch) {
                    out += "<mo stretchy=\"false\">\(escHTML(String(ch)))</mo>"
                } else {
                    out += "<mo>\(escHTML(String(ch)))</mo>"
                }
            } else if ch.isNumber || (ch == "." && kind == 1) {
                if kind != 1 { flush(); kind = 1 }
                buf.append(ch)
            } else {
                if kind != 2 { flush(); kind = 2 }
                buf.append(ch)
            }
        }
        flush()
        return out
    }

    // MARK: - XML 与转义工具

    func children(_ el: XMLElement, _ localName: String) -> [XMLElement] {
        (el.children ?? []).compactMap { node in
            guard let ce = node as? XMLElement else { return nil }
            return (ce.localName ?? ce.name) == localName ? ce : nil
        }
    }

    func firstChild(_ el: XMLElement, _ localName: String) -> XMLElement? {
        for node in el.children ?? [] {
            if let ce = node as? XMLElement, (ce.localName ?? ce.name) == localName {
                return ce
            }
        }
        return nil
    }

    func attr(_ el: XMLElement, _ localName: String) -> String? {
        for a in el.attributes ?? [] {
            if (a.localName ?? a.name) == localName {
                return a.stringValue
            }
        }
        return nil
    }

    func escHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }

    func escAttr(_ s: String) -> String {
        escHTML(s).replacingOccurrences(of: "\"", with: "&quot;")
    }
}

// 零依赖 DOCX 高保真多页矢量 PDF 渲染引擎（含纸张规格、分页符对齐、页眉页脚与 PDFOutline 目录）
final class DocxPDFJob: NSObject, WKNavigationDelegate {
    private var web: WKWebView!
    private var rendered: DocxRendered!
    private var completion: ((Result<Data, Error>) -> Void)?

    func run(_ doc: DocxRendered, _ done: @escaping (Result<Data, Error>) -> Void) {
        rendered = doc
        completion = done
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript = false
        let viewW = max(320, ceil(doc.page.contentWidthPt * 4.0 / 3.0))
        let viewH = max(420, ceil(doc.page.contentHeightPt * 4.0 / 3.0))
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: viewW, height: viewH), configuration: cfg)
        web.navigationDelegate = self
        web.loadHTMLString(doc.html, baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { [weak self] in
            self?.finish(.failure(docxFail("Word 文档分页排版超时，请稍后重试。")))
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        let cb = completion
        completion = nil
        web?.navigationDelegate = nil
        cb?(result)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let spec = rendered.page
        let ratioWH = Double(spec.contentHeightPt / spec.contentWidthPt)
        let headingIDs = rendered.headings.map(\.id)

        let script = """
        await document.fonts.ready
        await Promise.all([...document.images].map(img => img.complete ? Promise.resolve() : img.decode().catch(() => {})))
        const paper = document.querySelector('.docx-paper') || document.body
        const W = Math.max(240, Math.round(paper.scrollWidth || document.documentElement.scrollWidth))
        const span = Math.max(180, Math.floor(W * ratioWH))
        const blocks = []
        const range = document.createRange()
        const tw = document.createTreeWalker(paper, NodeFilter.SHOW_TEXT)
        let maxBottom = 0
        for (let n; (n = tw.nextNode()); ) {
          if (!n.textContent || !n.textContent.trim()) continue
          if (n.parentElement && n.parentElement.closest('style,script')) continue
          range.selectNodeContents(n)
          for (const r of range.getClientRects()) {
            if (r.height > 0.5) {
              const a = Math.floor(r.top), b = Math.ceil(r.bottom)
              if (b > maxBottom) maxBottom = b
              if (b - a < span * 0.92) blocks.push([a, b])
            }
          }
        }
        for (const el of paper.querySelectorAll('math,img,svg,tr,.docx-textbox,hr,h1,h2,h3,h4,h5,h6')) {
          const r = el.getBoundingClientRect()
          if (r.height > 0.5) {
            const a = Math.floor(r.top), b = Math.ceil(r.bottom)
            if (b > maxBottom) maxBottom = b
            if (b - a < span * 0.92) blocks.push([a, b])
          }
        }
        const H = Math.max(1, Math.min(Math.ceil(paper.scrollHeight), Math.max(maxBottom + 4, 1)))
        const headingTops = {}
        const headingRanges = []
        for (const id of headingIDs) {
          const el = document.getElementById(id)
          if (!el) continue
          const r = el.getBoundingClientRect()
          const a = Math.max(0, Math.floor(r.top)), b = Math.ceil(r.bottom)
          headingTops[id] = a
          headingRanges.push([a, b])
        }
        const collectBreaks = (kind) => {
          const arr = []
          for (const el of paper.querySelectorAll('[data-break="' + kind + '"]')) {
            const top = Math.floor(el.getBoundingClientRect().top)
            if (top > 4 && top < H - 4) arr.push(top)
          }
          return [...new Set(arr)].sort((a, b) => a - b)
        }
        const hardBreaks = collectBreaks('hard')
        const softBreaks = collectBreaks('soft')

        const cuts = [0]
        for (let y = 0; y < H; ) {
          const cap = Math.min(H, y + span)
          const hb = hardBreaks.find((t) => t > y + 8 && t <= cap)
          if (hb !== undefined) {
            cuts.push(hb)
            y = hb
            continue
          }
          const sb = softBreaks.find((t) => t >= y + span * 0.55 && t <= cap)
          let end = sb !== undefined ? sb : cap
          if (end < H) {
            for (let step = 0; step < 48; step++) {
              const prev = end
              for (const [a, b] of blocks) {
                if (a < end && b > end) end = a
              }
              for (const [ha, hb2] of headingRanges) {
                if (ha > y + span * 0.45 && ha < end && end - ha < 56 && hb2 < H - 8) {
                  end = ha
                }
              }
              if (prev === end) break
            }
          }
          const nextY = (end > y + span * 0.30 || end === H) ? end : cap
          const safeY = nextY > y ? nextY : cap
          cuts.push(safeY)
          y = safeY
        }
        return { W, cuts, headingTops }
        """

        web.callAsyncJavaScript(
            script,
            arguments: ["ratioWH": ratioWH, "headingIDs": headingIDs],
            in: nil,
            in: .defaultClient
        ) { [self] result in
            guard self.completion != nil else { return }
            guard case .success(let raw) = result,
                  let dict = raw as? [String: Any],
                  let wNum = dict["W"] as? NSNumber,
                  let cutNums = dict["cuts"] as? [NSNumber],
                  cutNums.count >= 2 else {
                self.finish(.failure(docxFail("无法计算 Word 文档的分页结构。")))
                return
            }

            let width = CGFloat(wNum.doubleValue)
            let cuts = cutNums.map { CGFloat($0.doubleValue) }
            let rawTops = (dict["headingTops"] as? [String: NSNumber]) ?? [:]
            let headingTops = rawTops.mapValues { CGFloat($0.doubleValue) }

            let data = NSMutableData()
            var mediaBox = CGRect(x: 0, y: 0, width: spec.widthPt, height: spec.heightPt)
            guard let sink = CGDataConsumer(data: data),
                  let out = CGContext(consumer: sink, mediaBox: &mediaBox, nil) else {
                self.finish(.failure(docxFail("无法创建 PDF 文档流。")))
                return
            }

            let totalPages = cuts.count - 1
            let ratio = spec.contentWidthPt / width

            func drawRunningText(_ template: String, pageNum: Int, rect: CGRect, isHeader: Bool) {
                let text = template
                    .replacingOccurrences(of: "{{PAGE}}", with: "\(pageNum)")
                    .replacingOccurrences(of: "{{NUMPAGES}}", with: "\(totalPages)")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.lineBreakMode = .byTruncatingTail
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 9.0),
                    .foregroundColor: NSColor(white: 0.42, alpha: 1.0),
                    .paragraphStyle: para
                ]
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: out, flipped: false)
                (text as NSString).draw(in: rect, withAttributes: attrs)
                if isHeader {
                    NSColor(white: 0.84, alpha: 1.0).setStroke()
                    let line = NSBezierPath()
                    line.lineWidth = 0.5
                    line.move(to: NSPoint(x: rect.minX, y: rect.minY - 2))
                    line.line(to: NSPoint(x: rect.maxX, y: rect.minY - 2))
                    line.stroke()
                }
                NSGraphicsContext.restoreGraphicsState()
            }

            func drawPage(_ i: Int) {
                guard self.completion != nil else { return }
                if i >= totalPages {
                    out.closePDF()
                    let finalBytes = self.attachOutlineAndMetadata(
                        pdfData: data as Data,
                        cuts: cuts,
                        ratio: ratio,
                        headingTops: headingTops
                    )
                    self.finish(.success(finalBytes))
                    return
                }
                let sliceH = max(1, cuts[i + 1] - cuts[i])
                let cfg = WKPDFConfiguration()
                cfg.rect = CGRect(x: 0, y: cuts[i], width: width, height: sliceH)
                self.web.createPDF(configuration: cfg) { res in
                    guard self.completion != nil else { return }
                    guard case .success(let bytes) = res,
                          let provider = CGDataProvider(data: bytes as CFData),
                          let pdf = CGPDFDocument(provider),
                          let part = pdf.page(at: 1) else {
                        self.finish(.failure(docxFail("无法渲染 Word 文档第 \(i + 1) 页。")))
                        return
                    }
                    let size = part.getBoxRect(.mediaBox)
                    let scale = spec.contentWidthPt / max(1, size.width)
                    let drawnH = size.height * scale

                    out.beginPDFPage(nil)
                    // 纸面纯白底色，还原 WPS / Word 页面视图
                    out.setFillColor(NSColor.white.cgColor)
                    out.fill(mediaBox)

                    out.saveGState()
                    out.translateBy(x: spec.marginLeftPt, y: spec.heightPt - spec.marginTopPt - drawnH)
                    out.scaleBy(x: scale, y: scale)
                    out.clip(to: size)
                    out.drawPDFPage(part)
                    out.restoreGState()

                    if let hdr = self.rendered.headerText, !hdr.isEmpty {
                        let y = min(spec.heightPt - 18, spec.heightPt - max(18, spec.headerPt) - 12)
                        let rect = CGRect(x: spec.marginLeftPt, y: y, width: spec.contentWidthPt, height: 14)
                        drawRunningText(hdr, pageNum: i + 1, rect: rect, isHeader: true)
                    }
                    if let ftr = self.rendered.footerText, !ftr.isEmpty {
                        let y = max(14, min(spec.marginBottomPt - 18, spec.footerPt - 10))
                        let rect = CGRect(x: spec.marginLeftPt, y: y, width: spec.contentWidthPt, height: 14)
                        drawRunningText(ftr, pageNum: i + 1, rect: rect, isHeader: false)
                    }

                    out.endPDFPage()
                    drawPage(i + 1)
                }
            }
            drawPage(0)
        }
    }

    private func attachOutlineAndMetadata(
        pdfData: Data,
        cuts: [CGFloat],
        ratio: CGFloat,
        headingTops: [String: CGFloat]
    ) -> Data {
        guard let pdf = PDFDocument(data: pdfData), pdf.pageCount > 0 else { return pdfData }
        var attrs = pdf.documentAttributes ?? [:]
        attrs[PDFDocumentAttribute.titleAttribute] = rendered.title
        pdf.documentAttributes = attrs

        if !rendered.headings.isEmpty {
            let root = PDFOutline()
            var stack: [(level: Int, node: PDFOutline)] = [(0, root)]
            let spec = rendered.page
            let pageCount = pdf.pageCount

            for h in rendered.headings {
                guard let topPx = headingTops[h.id] else { continue }
                var pageIdx = 0
                for idx in 0..<(cuts.count - 1) {
                    if topPx >= cuts[idx] - 1 && topPx < cuts[idx + 1] - 1 {
                        pageIdx = idx
                        break
                    }
                    if idx == cuts.count - 2 && topPx >= cuts[idx] - 1 {
                        pageIdx = idx
                    }
                }
                pageIdx = min(max(0, pageIdx), pageCount - 1)
                guard let page = pdf.page(at: pageIdx) else { continue }
                let localY = max(0, topPx - cuts[pageIdx]) * ratio
                let pdfY = min(spec.heightPt - 16, max(spec.marginBottomPt, spec.heightPt - spec.marginTopPt - localY + 14))
                let item = PDFOutline()
                item.label = h.text
                item.destination = PDFDestination(page: page, at: CGPoint(x: spec.marginLeftPt, y: pdfY))
                while stack.count > 1 && stack.last!.level >= h.level {
                    stack.removeLast()
                }
                let parent = stack.last!.node
                parent.insertChild(item, at: parent.numberOfChildren)
                stack.append((h.level, item))
            }
            if root.numberOfChildren > 0 {
                pdf.outlineRoot = root
            }
        }
        return pdf.dataRepresentation() ?? pdfData
    }
}
