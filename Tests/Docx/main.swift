import Cocoa
import Foundation
import PDFKit

var failed = 0
func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        failed += 1
    }
}

func makeZip(_ files: [String: Data], to dst: URL) throws {
    let stage = FileManager.default.temporaryDirectory
        .appendingPathComponent("docx-stage-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: stage) }
    for (rel, data) in files {
        let target = stage.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target)
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    proc.currentDirectoryURL = stage
    proc.arguments = ["-qr", dst.path, "."]
    try proc.run()
    proc.waitUntilExit()
    check(proc.terminationStatus == 0, "zip creation failed")
}

let tmp = FileManager.default.temporaryDirectory
    .appendingPathComponent("docx-test-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }

let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEklEQVR42mP8z8BQzwAEjDAGACdaAoO2f0K8AAAAAElFTkSuQmCC"
let pngData = Data(base64Encoded: pngBase64)!

let contentTypes = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Default Extension="png" ContentType="image/png"/>
</Types>
"""

let stylesXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
  <w:style w:type="paragraph" w:styleId="H2Custom"><w:name w:val="标题 2"/></w:style>
</w:styles>
"""

let numberingXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:abstractNum w:abstractNumId="1"><w:lvl w:ilvl="0"><w:numFmt w:val="decimal"/></w:lvl></w:abstractNum>
  <w:abstractNum w:abstractNumId="2"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/></w:lvl></w:abstractNum>
  <w:num w:numId="1"><w:abstractNumId w:val="1"/></w:num>
  <w:num w:numId="2"><w:abstractNumId w:val="2"/></w:num>
</w:numbering>
"""

let relsXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rIdImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/fig1.png"/>
  <Relationship Id="rIdLink" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink" Target="https://example.com/notes" TargetMode="External"/>
</Relationships>
"""

let footnotesXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:footnote w:type="separator" w:id="-1"><w:p/></w:footnote>
  <w:footnote w:id="1"><w:p><w:r><w:t>这是脚注说明内容。</w:t></w:r></w:p></w:footnote>
</w:footnotes>
"""

let documentXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
            xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
            xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
  <w:body>
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第一章 晶体结构</w:t></w:r></w:p>
    <w:p>
      <w:r><w:rPr><w:color w:val="000000"/></w:rPr><w:t>默认黑字与</w:t></w:r>
      <w:r><w:rPr><w:b/><w:color w:val="C62828"/></w:rPr><w:t>红色重点</w:t></w:r>
      <w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>2</w:t></w:r>
      <w:r><w:footnoteReference w:id="1"/></w:r>
    </w:p>
    <w:p><w:pPr><w:pStyle w:val="H2Custom"/></w:pPr><w:r><w:t>1.1 布拉格公式</w:t></w:r></w:p>
    <w:p>
      <m:oMathPara>
        <m:oMath>
          <m:f><m:num><m:r><m:t>nλ</m:t></m:r></m:num><m:den><m:rad><m:e><m:sSup><m:e><m:r><m:t>d</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:e></m:rad></m:den></m:f>
        </m:oMath>
      </m:oMathPara>
    </w:p>
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>有序条目一</w:t></w:r></w:p>
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr><w:r><w:t>有序条目二</w:t></w:r></w:p>
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="2"/></w:numPr></w:pPr><w:r><w:t>无序条目</w:t></w:r></w:p>
    <w:tbl>
      <w:tr><w:trPr><w:tblHeader/></w:trPr>
        <w:tc><w:tcPr><w:gridSpan w:val="2"/></w:tcPr><w:p><w:r><w:t>合并表头</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:tcPr><w:vMerge w:val="restart"/></w:tcPr><w:p><w:r><w:t>跨行项</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>行一</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:tcPr><w:vMerge/></w:tcPr><w:p/></w:tc>
        <w:tc><w:p><w:r><w:t>行二</w:t></w:r></w:p></w:tc>
      </w:tr>
    </w:tbl>
    <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1905000" cy="952500"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:blipFill><a:blip r:embed="rIdImg"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
  </w:body>
</w:document>
"""

let sampleDocx = tmp.appendingPathComponent("固体物理讲义.docx")
try makeZip([
    "[Content_Types].xml": Data(contentTypes.utf8),
    "word/styles.xml": Data(stylesXML.utf8),
    "word/numbering.xml": Data(numberingXML.utf8),
    "word/_rels/document.xml.rels": Data(relsXML.utf8),
    "word/footnotes.xml": Data(footnotesXML.utf8),
    "word/document.xml": Data(documentXML.utf8),
    "word/media/fig1.png": pngData
], to: sampleDocx)

let htmlData1 = try convertDocxToHTML(sampleDocx)
let htmlData2 = try convertDocxToHTML(sampleDocx)
check(htmlData1 == htmlData2, "deterministic output for SHA-256 dedup")

let html = String(data: htmlData1, encoding: .utf8) ?? ""
check(html.contains("<title>固体物理讲义</title>"), "title preserved")
check(html.contains("data-study-layout") && html.contains("data-study-sidebar"), "auto TOC sidebar for >=2 headings")
check(html.contains("<h1 id=\"sec-1\">第一章 晶体结构</h1>"), "h1 rendered")
check(html.contains("<h2 id=\"sec-2\">1.1 布拉格公式</h2>"), "h2 custom Chinese style rendered")
check(!html.contains("color:#000000"), "pure black omitted for dark mode compatibility")
check(html.contains("<strong><span style=\"color:#C62828\">红色重点</span></strong>"), "bold + non-black color preserved")
check(html.contains("<sup>2</sup>"), "superscript preserved")
check(html.contains("<math xmlns=\"http://www.w3.org/1998/Math/MathML\" display=\"block\">") && html.contains("<mfrac>") && html.contains("<msqrt>") && html.contains("<msup>"), "OMML math converted to static MathML")
check(html.contains("<ol><li>有序条目一</li><li>有序条目二</li></ol>"), "ordered list grouped")
check(html.contains("<ul><li>无序条目</li></ul>"), "unordered list grouped")
check(html.contains("<th colspan=\"2\">"), "table colspan header")
check(html.contains("<td rowspan=\"2\">"), "table rowspan vMerge")
check(html.contains("src=\"data:image/png;base64,\(pngBase64)\""), "embedded image inlined as data URI")
check(html.contains("href=\"#fn-1\"") && html.contains("这是脚注说明内容。"), "footnote rendered")

// 非法/损坏文件报错校验
let corruptDocx = tmp.appendingPathComponent("corrupt.docx")
try Data("not a zip".utf8).write(to: corruptDocx)
do {
    _ = try convertDocxToHTML(corruptDocx)
    check(false, "corrupt docx should throw")
} catch {}

let missingDocXML = tmp.appendingPathComponent("missing.docx")
try makeZip(["[Content_Types].xml": Data(contentTypes.utf8)], to: missingDocXML)
do {
    _ = try convertDocxToHTML(missingDocXML)
    check(false, "missing document.xml should throw")
} catch {}

// MARK: - 原生多页矢量 PDF 渲染 + 页眉页脚 + 目录大纲 + 纸张规格全链路验证

let richStylesXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:docDefaults>
    <w:rPrDefault><w:rPr><w:rFonts w:eastAsia="宋体"/><w:sz w:val="22"/></w:rPr></w:rPrDefault>
    <w:pPrDefault><w:pPr><w:spacing w:line="360" w:lineRule="auto" w:after="100"/></w:pPr></w:pPrDefault>
  </w:docDefaults>
  <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
  <w:style w:type="paragraph" w:styleId="Heading2"><w:name w:val="heading 2"/><w:pPr><w:outlineLvl w:val="1"/></w:pPr></w:style>
</w:styles>
"""

let richNumberingXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:abstractNum w:abstractNumId="10">
    <w:lvl w:ilvl="0"><w:start w:val="1"/><w:numFmt w:val="chineseCounting"/></w:lvl>
  </w:abstractNum>
  <w:num w:numId="10"><w:abstractNumId w:val="10"/></w:num>
</w:numbering>
"""

let richRelsXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rIdImg" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/fig1.png"/>
  <Relationship Id="rIdHdr" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
  <Relationship Id="rIdFtr" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
</Relationships>
"""

let header1XML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:p><w:r><w:t>固体物理期末复习提纲</w:t></w:r></w:p>
</w:hdr>
"""

let footer1XML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:p>
    <w:r><w:t>第 </w:t></w:r>
    <w:fldSimple w:instr=" PAGE "><w:r><w:t>99</w:t></w:r></w:fldSimple>
    <w:r><w:t> 页 / 共 </w:t></w:r>
    <w:r><w:fldChar w:fldCharType="begin"/></w:r>
    <w:r><w:instrText> NUMPAGES </w:instrText></w:r>
    <w:r><w:fldChar w:fldCharType="separate"/></w:r>
    <w:r><w:t>88</w:t></w:r>
    <w:r><w:fldChar w:fldCharType="end"/></w:r>
    <w:r><w:t> 页</w:t></w:r>
  </w:p>
</w:ftr>
"""

let richDocumentXML = """
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
            xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
            xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
            xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
            xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
            xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
  <w:body>
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第一章 晶体结合与能带基础</w:t></w:r></w:p>
    <w:p><w:pPr><w:ind w:firstLineChars="200"/></w:pPr><w:r><w:t>晶体由周期性排列的原子构成，其电子态满足布洛赫定理。以下给出核心三线表与公式示例，检验页边距、行距与矢量公式渲染效果。</w:t></w:r></w:p>
    <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>1.1 核心公式与文本框提示</w:t></w:r></w:p>
    <w:p>
      <m:oMathPara><m:oMath>
        <m:r><m:t>E(k)=</m:t></m:r>
        <m:f>
          <m:num><m:sSup><m:e><m:r><m:t>ℏ</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup><m:sSup><m:e><m:r><m:t>k</m:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:num>
          <m:den><m:r><m:t>2</m:t></m:r><m:sSub><m:e><m:r><m:t>m</m:t></m:r></m:e><m:sub><m:r><m:t>*</m:t></m:r></m:sub></m:sSub></m:den>
        </m:f>
      </m:oMath></m:oMathPara>
    </w:p>
    <w:p><w:r>
      <mc:AlternateContent>
        <mc:Choice><w:drawing><wp:inline><wp:extent cx="1524000" cy="762000"/><a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:blipFill><a:blip r:embed="rIdImg"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></mc:Choice>
        <mc:Fallback><w:drawing><wp:inline><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rIdImg"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></mc:Fallback>
      </mc:AlternateContent>
    </w:r></w:p>
    <w:p><w:r><w:drawing><w:txbxContent><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>考点提示：有效质量与能带二阶导数成反比。</w:t></w:r></w:p></w:txbxContent></w:drawing></w:r></w:p>
    <w:tbl>
      <w:tblPr>
        <w:tblBorders>
          <w:top w:val="single" w:sz="12"/><w:bottom w:val="single" w:sz="12"/>
          <w:left w:val="none"/><w:right w:val="none"/><w:insideV w:val="none"/>
        </w:tblBorders>
      </w:tblPr>
      <w:tblGrid><w:gridCol w:w="3000"/><w:gridCol w:w="6000"/></w:tblGrid>
      <w:tr><w:trPr><w:tblHeader/></w:trPr>
        <w:tc><w:tcPr><w:shd w:fill="EEF4F1"/></w:tcPr><w:p><w:r><w:t>晶体类型</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>典型物理性质</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:p><w:r><w:t>共价晶体</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>硬度高、熔点高、具有方向性与饱和性</w:t></w:r></w:p></w:tc>
      </w:tr>
    </w:tbl>
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="10"/></w:numPr></w:pPr><w:r><w:t>中文编号第一条</w:t></w:r></w:p>
    <w:p><w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="10"/></w:numPr></w:pPr><w:r><w:t>中文编号第二条</w:t></w:r></w:p>
    <w:p><w:pPr><w:pStyle w:val="Heading1"/><w:pageBreakBefore/></w:pPr><w:r><w:t>第二章 晶格振动与声子</w:t></w:r></w:p>
    <w:p><w:r><w:t>第二页正文内容：一维双原子链同时存在声学支与光学支色散关系。</w:t></w:r></w:p>
    <w:p><w:r><w:br w:type="page"/></w:r></w:p>
    <w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>第三章 自由电子费米气体</w:t></w:r></w:p>
    <w:p><w:r><w:rPr><w:rFonts w:ascii="Times New Roman" w:eastAsia="宋体"/></w:rPr><w:t>第三页正文内容：低温下电子比热容与温度成线性关系，拉曼位移 420 cm⁻¹ 对应 [AlO₆] 与 A</w:t></w:r><w:r><w:rPr><w:rFonts w:eastAsia="宋体"/><w:vertAlign w:val="subscript"/></w:rPr><w:t>1g</w:t></w:r><w:r><w:rPr><w:rFonts w:eastAsia="宋体"/></w:rPr><w:t> 模。</w:t></w:r></w:p>
    <w:sectPr>
      <w:headerReference w:type="default" r:id="rIdHdr"/>
      <w:footerReference w:type="default" r:id="rIdFtr"/>
      <w:pgSz w:w="11906" w:h="16838"/>
      <w:pgMar w:top="1440" w:right="1800" w:bottom="1440" w:left="1800" w:header="851" w:footer="992"/>
    </w:sectPr>
  </w:body>
</w:document>
"""

let richDocx = tmp.appendingPathComponent("固体物理提纲.docx")
try makeZip([
    "[Content_Types].xml": Data(contentTypes.utf8),
    "word/styles.xml": Data(richStylesXML.utf8),
    "word/numbering.xml": Data(richNumberingXML.utf8),
    "word/_rels/document.xml.rels": Data(richRelsXML.utf8),
    "word/header1.xml": Data(header1XML.utf8),
    "word/footer1.xml": Data(footer1XML.utf8),
    "word/document.xml": Data(richDocumentXML.utf8),
    "word/media/fig1.png": pngData
], to: richDocx)

let rendered = try renderDocxForPDF(richDocx)
check(abs(rendered.page.widthPt - 595.3) < 1.0 && abs(rendered.page.heightPt - 841.9) < 1.0, "A4 page size parsed")
check(abs(rendered.page.marginLeftPt - 90.0) < 0.5 && abs(rendered.page.marginTopPt - 72.0) < 0.5, "Word margins parsed")
check(rendered.headerText == "固体物理期末复习提纲", "header text parsed")
check(rendered.footerText == "第 {{PAGE}} 页 / 共 {{NUMPAGES}} 页", "footer PAGE/NUMPAGES placeholders parsed (got: \(rendered.footerText ?? "nil"))")
check(rendered.headings.count == 4, "4 headings extracted for PDFOutline")
check(rendered.html.contains("docx-tbl-threeline"), "three-line academic table detected")
check(rendered.html.contains("docx-textbox") && rendered.html.contains("考点提示"), "textbox content extracted")
check(rendered.html.contains("cjk-ideographic"), "Chinese numbering list-style applied")
check(rendered.html.contains("background:#ffffff"), "pure white paper background for PDF")
check(rendered.html.contains("@font-face{font-family:\"DocxScript\""), "DocxScript unicode-range font-face emitted for subscripts/superscripts")
check(rendered.html.contains(".docx-paper sub,.docx-paper sup{font-size:.68em;line-height:0;"), "sub/sup zero line-height rule prevents uneven line spacing")
check(rendered.html.contains("\"DocxScript\",\"Times New Roman\",Times,\"Songti SC\""), "Latin font paired ahead of CJK Songti")
let imgCount = rendered.html.components(separatedBy: "<img ").count - 1
check(imgCount == 1, "AlternateContent deduplicates embedded image (count=\(imgCount))")

// 启动 Cocoa RunLoop 运行真实的 DocxPDFJob 渲染原生多页 PDF
_ = NSApplication.shared
var pdfResult: Result<Data, Error>? = nil
let job = DocxPDFJob()
job.run(rendered) { res in
    pdfResult = res
}
let deadline = Date().addingTimeInterval(25)
while pdfResult == nil && Date() < deadline {
    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
}

if case .success(let pdfBytes) = pdfResult, let pdf = PDFDocument(data: pdfBytes) {
    let rawPDF = String(data: pdfBytes, encoding: .isoLatin1) ?? ""
    check(rawPDF.contains("STIXTwoText"), "Unicode sub/superscripts embedded with STIXTwoText instead of fullwidth Songti")
    check(rawPDF.contains("TimesNewRomanPSMT"), "Latin font TimesNewRomanPSMT embedded alongside Songti")
    check(!rawPDF.contains("LucidaGrande"), "no LucidaGrande fallback for cm⁻¹ minus sign")
    check(pdf.pageCount == 3, "hard page breaks produce 3 PDF pages (got \(pdf.pageCount))")
    if let p1 = pdf.page(at: 0), let p2 = pdf.page(at: 1), let p3 = pdf.page(at: 2) {
        let b1 = p1.bounds(for: .mediaBox)
        check(abs(b1.width - 595.3) < 1.0 && abs(b1.height - 841.9) < 1.0, "rendered PDF page 1 is A4")
        let t1 = (p1.string ?? "").precomposedStringWithCompatibilityMapping
        let t2 = (p2.string ?? "").precomposedStringWithCompatibilityMapping
        let t3 = (p3.string ?? "").precomposedStringWithCompatibilityMapping
        check(t1.contains("第一章") && t1.contains("有效质量") && t1.contains("第 1") && t1.contains("共 3"), "page 1 text & dynamic footer verified")
        check(t2.contains("第二章") && t2.contains("声学") && t2.contains("第 2") && t2.contains("共 3"), "page 2 text & dynamic footer verified")
        check(t3.contains("第三章") && t3.contains("电子") && t3.contains("第 3") && t3.contains("共 3"), "page 3 text & dynamic footer verified")
    }
    if let root = pdf.outlineRoot {
        check(root.numberOfChildren == 3, "3 top-level PDFOutline chapters (got \(root.numberOfChildren))")
        if let ch1 = root.child(at: 0), let ch2 = root.child(at: 1), let ch3 = root.child(at: 2) {
            check(ch1.numberOfChildren == 1, "chapter 1 has 1 nested subsection in PDFOutline")
            check(ch1.destination?.page === pdf.page(at: 0), "chapter 1 points to page 1")
            check(ch2.destination?.page === pdf.page(at: 1), "chapter 2 points to page 2")
            check(ch3.destination?.page === pdf.page(at: 2), "chapter 3 points to page 3")
        }
    } else {
        check(false, "PDFOutline root missing")
    }
    if let dumpDir = ProcessInfo.processInfo.environment["DOCX_DUMP_DIR"], !dumpDir.isEmpty {
        let dirURL = URL(fileURLWithPath: dumpDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        try? pdfBytes.write(to: dirURL.appendingPathComponent("docx_rendered.pdf"))
        for idx in 0..<min(2, pdf.pageCount) {
            if let page = pdf.page(at: idx) {
                let img = page.thumbnail(of: NSSize(width: 1190, height: 1684), for: .mediaBox)
                if let tiff = img.tiffRepresentation,
                   let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) {
                    try? png.write(to: dirURL.appendingPathComponent("docx_pdf_p\(idx + 1).png"))
                }
            }
        }
    }
} else {
    check(false, "DocxPDFJob failed: \(String(describing: pdfResult))")
}

// 4. Lightweight TXT, Markdown, and PPTX conversion tests
do {
    // 4a. TXT -> HTML
    let txtURL = tmp.appendingPathComponent("复习提纲.txt")
    let txtBody = "第一章 热力学定律\n\n能量守恒是核心规律。\n第二行同一段落。\n\n第二章 熵增原理\n孤立系统熵不减。\n"
    try txtBody.write(to: txtURL, atomically: true, encoding: .utf8)
    let txtHTML = String(data: try convertTxtToHTML(txtURL), encoding: .utf8) ?? ""
    check(txtHTML.contains("<h2 id=\"txt-h-1\">第一章 热力学定律</h2>"), "TXT detects chapter heading")
    check(txtHTML.contains("能量守恒是核心规律。<br>第二行同一段落。"), "TXT preserves paragraph breaks")

    // 4b. Markdown -> HTML
    let mdURL = tmp.appendingPathComponent("算法笔记.md")
    let mdBody = """
    # 动态规划复习

    #复习
    ####### 标题
    正文
    ######\t小节
    下一行
    ##标签

    - **状态定义**：`dp[i]`
    - *转移方程*：[参考资料](https://example.com)

    | 算法 | 复杂度 |
    | --- | --- |
    | 二分 | `O(log n)` |

    ```python
    def f(x):
        return x + 1
    ```
    """
    try mdBody.write(to: mdURL, atomically: true, encoding: .utf8)
    let mdHTML = String(data: try convertMarkdownToHTML(mdURL), encoding: .utf8) ?? ""
    check(mdHTML.contains("<h1 id=\"md-h-1\">动态规划复习</h1>"), "MD renders heading with id")
    check(mdHTML.contains("<strong>状态定义</strong>") && mdHTML.contains("<code>dp[i]</code>"), "MD renders bold & inline code")
    check(mdHTML.contains("<table><thead><tr><th>算法</th><th>复杂度</th></tr></thead>"), "MD renders GFM table")
    check(mdHTML.contains("<pre><code class=\"language-python\">"), "MD renders fenced code block")

    check(mdHTML.contains("<p>#复习<br>####### 标题<br>正文</p>"), "MD keeps non-heading hash lines as text")
    check(mdHTML.contains("<h6 id=\"md-h-2\">小节</h6>"), "MD recognizes a tab-separated heading after hash text")
    check(mdHTML.contains("<p>下一行<br>##标签</p>"), "MD keeps hashtags inside paragraphs")

    // 4c. PPTX -> 2-page 16:9 vector PDF via renderPptxForPDF + DocxPDFJob
    let pptPresXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
      <p:sldIdLst>
        <p:sldId id="256" r:id="rId1"/>
        <p:sldId id="257" r:id="rId2"/>
      </p:sldIdLst>
      <p:sldSz cx="12192000" cy="6858000"/>
    </p:presentation>
    """
    let pptRelsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide1.xml"/>
      <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/slide" Target="slides/slide2.xml"/>
    </Relationships>
    """
    let slide1XML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
           xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
      <p:cSld><p:spTree>
        <p:sp><p:nvSpPr><p:nvPr><p:ph type="ctrTitle"/></p:nvPr></p:nvSpPr>
          <p:txBody><a:p><a:r><a:t>第一讲 拉曼光谱基础</a:t></a:r></a:p></p:txBody></p:sp>
        <p:sp><p:nvSpPr><p:nvPr/></p:nvSpPr>
          <p:txBody><a:p><a:r><a:t>分子振动与非弹性散射</a:t></a:r></a:p></p:txBody></p:sp>
      </p:spTree></p:cSld>
    </p:sld>
    """
    let slide2XML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
           xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main">
      <p:cSld><p:spTree>
        <p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
          <p:txBody><a:p><a:r><a:t>第二页 特征峰归属</a:t></a:r></a:p></p:txBody></p:sp>
        <p:sp><p:nvSpPr><p:nvPr/></p:nvSpPr>
          <p:txBody><a:p><a:pPr lvl="1"/><a:r><a:t>主峰位于 420 cm-1</a:t></a:r></a:p></p:txBody></p:sp>
      </p:spTree></p:cSld>
    </p:sld>
    """
    let pptxURL = tmp.appendingPathComponent("拉曼课件.pptx")
    try makeZip([
        "ppt/presentation.xml": Data(pptPresXML.utf8),
        "ppt/_rels/presentation.xml.rels": Data(pptRelsXML.utf8),
        "ppt/slides/slide1.xml": Data(slide1XML.utf8),
        "ppt/slides/slide2.xml": Data(slide2XML.utf8),
    ], to: pptxURL)
    let pptRendered = try renderPptxForPDF(pptxURL)
    check(abs(pptRendered.page.widthPt - 960.0) < 1.0 && abs(pptRendered.page.heightPt - 540.0) < 1.0, "PPTX parses 16:9 slide size 960x540pt")
    check(pptRendered.headings.count == 2, "PPTX collects 2 slide headings")
    var pptPdfRes: Result<Data, Error>?
    let pptJob = DocxPDFJob()
    pptJob.run(pptRendered) { pptPdfRes = $0 }
    let pptDeadline = Date().addingTimeInterval(20)
    while pptPdfRes == nil && Date() < pptDeadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    if case .success(let pBytes) = pptPdfRes, let pDoc = PDFDocument(data: pBytes) {
        check(pDoc.pageCount == 2, "PPTX renders 2 PDF pages (got \(pDoc.pageCount))")
        let s1 = pDoc.page(at: 0)?.string ?? ""
        let s2 = pDoc.page(at: 1)?.string ?? ""
        check(s1.contains("拉曼光谱基础") && s2.contains("特征峰归属"), "PPTX slide text preserved across pages")
        check((pDoc.outlineRoot?.numberOfChildren ?? 0) == 2, "PPTX generates 2-entry PDFOutline")
    } else {
        check(false, "PPTX DocxPDFJob failed: \(String(describing: pptPdfRes))")
    }
}

if failed == 0 {
    print("DocxCheck PASS (all HTML + native multi-page PDF + PDFOutline assertions passed)")
} else {
    fputs("DocxCheck FAILED: \(failed)\n", stderr)
    exit(1)
}
