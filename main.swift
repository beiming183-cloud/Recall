import Cocoa
@preconcurrency import WebKit
import PDFKit
import CryptoKit
import UniformTypeIdentifiers

typealias Dict = [String:Any]
let fm = FileManager.default
let res = Bundle.main.resourceURL!
#if VERIFY
let courseFixture=ProcessInfo.processInfo.environment["COURSE_HTML"]
let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(courseFixture == nil ? "build/test-library" : "build/course-library")
#else
let root = fm.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("RecallReader")
#endif
let store = root.appendingPathComponent("library.json")
let progressFile=root.appendingPathComponent("progress.json")
let books = root.appendingPathComponent("Books")
let shots = root.appendingPathComponent("Shots")
let notesDir = root.appendingPathComponent("Notes")
let inboxDir = root.appendingPathComponent("Inbox")
let names = ["材料工程基础例题复习册.html","高级英语听力练习.html","高级英语听力题册.pdf"]
func fail(_ msg:String)->NSError { NSError(domain:"Shelf",code:1,userInfo:[NSLocalizedDescriptionKey:msg]) }
func digest(_ bytes:Data)->String { SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined() }
func shotURL(_ name:String) throws -> URL {
    guard name.range(of:"^[a-f0-9]{64}\\.png$",options:.regularExpression) != nil else { throw fail("截图编号无效") }
    return shots.appendingPathComponent(name)
}
func storeShotData(_ raw:Data) throws -> Dict {
    guard let srcRep=NSBitmapImageRep(data:raw) ?? NSImage(data:raw)?.tiffRepresentation.flatMap({NSBitmapImageRep(data:$0)}) else {
        throw fail("无法解析图片格式")
    }
    let w=srcRep.pixelsWide, h=srcRep.pixelsHigh
    guard w>0 && h>0 else { throw fail("图片尺寸无效") }
    let maxSide=1400
    let outPNG:Data
    if max(w,h) <= maxSide, let direct=srcRep.representation(using:.png,properties:[:]) {
        outPNG=direct
    } else {
        let ratio=Double(maxSide)/Double(max(w,h))
        let nw=max(1,Int(round(Double(w)*ratio))), nh=max(1,Int(round(Double(h)*ratio)))
        guard let dst=NSBitmapImageRep(
            bitmapDataPlanes:nil,pixelsWide:nw,pixelsHigh:nh,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
            colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0
        ), let ctx=NSGraphicsContext(bitmapImageRep:dst) else { throw fail("无法缩放截图") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=ctx
        ctx.imageInterpolation = .high
        srcRep.draw(in:NSRect(x:0,y:0,width:nw,height:nh))
        NSGraphicsContext.restoreGraphicsState()
        guard let encoded=dst.representation(using:.png,properties:[:]) else { throw fail("无法编码截图") }
        outPNG=encoded
    }
    try fm.createDirectory(at:shots,withIntermediateDirectories:true)
    let file=digest(outPNG)+".png"
    let dst=try shotURL(file)
    if !fm.fileExists(atPath:dst.path) { try outPNG.write(to:dst,options:.atomic) }
    return ["file":file,"dataURL":"data:image/png;base64,"+outPNG.base64EncodedString()]
}
func source(_ id:String) throws ->URL {
    guard id.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw fail("资料编号无效") }
    return books.appendingPathComponent(id)
}
let docxContentType = UTType(filenameExtension: "docx") ?? UTType("org.openxmlformats.wordprocessingml.document") ?? .data
let pptxContentType = UTType(filenameExtension: "pptx") ?? UTType("org.openxmlformats.presentationml.presentation") ?? .data
let mdContentType = UTType(filenameExtension: "md") ?? UTType("net.daringfireball.markdown") ?? .plainText
enum ListeningPack {
    private static let csp = Data("<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; media-src data:; img-src data:\">".utf8)
    private static let bankTag = Data("<script id=\"bank\" type=\"application/json\">".utf8)
    private static let textsTag = Data("<script id=\"texts\" type=\"application/json\">".utf8)
    private static let audioSrcOld = "audio.src='data:audio/mpeg;base64,'+$('m'+clip).textContent;audio.load();updateTime()"
    private static let playOld = "function play(){audio.play()"
    private static let gradeOld = "save();menu();showText();draw();window.scrollTo(0,0)"
    private static let doneOld = "(done?'disabled':'')"
    private static let getOld = "localStorage.getItem(storageKey)"
    private static let setOld = "localStorage.setItem(storageKey,JSON.stringify(s))"
    private static let tailMarkers: [Data] = [
        Data(audioSrcOld.utf8), Data(playOld.utf8), Data(gradeOld.utf8),
        Data(doneOld.utf8), Data(getOld.utf8), Data(setOld.utf8)
    ]

    static func isListeningPack(_ bytes: Data) -> Bool {
        guard bytes.count >= 2000 else { return false }
        let headEnd = bytes.index(bytes.startIndex, offsetBy: min(bytes.count, 16_384))
        guard bytes.range(of: csp, in: bytes.startIndex..<headEnd) != nil else { return false }
        let tailStart = bytes.index(bytes.endIndex, offsetBy: -min(bytes.count, 32_768))
        for marker in tailMarkers {
            if bytes.range(of: marker, in: tailStart..<bytes.endIndex) == nil { return false }
        }
        let metaEnd = bytes.index(bytes.startIndex, offsetBy: min(bytes.count, 2_000_000))
        return bytes.range(of: bankTag, in: bytes.startIndex..<metaEnd) != nil &&
               bytes.range(of: textsTag, in: bytes.startIndex..<metaEnd) != nil
    }

    static func prepare(_ bytes: Data) -> (html: String, tracks: [String: [Int]])? {
        guard isListeningPack(bytes) else { return nil }
        let closeBytes: [UInt8] = Array("</script>".utf8)
        let openBytes: [UInt8] = Array("<script".utf8)
        var stripped = Data()
        stripped.reserveCapacity(min(bytes.count, 512_000))
        var tracks: [String: [Int]] = [:]
        bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Void in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let rawBase = UnsafeRawPointer(base)
            let n = raw.count
            var cursor = 0
            var pos = 0
            while pos < n {
                guard let hit = memchr(base + pos, 0x3C, n - pos) else { break }
                let tagStart = rawBase.distance(to: UnsafeRawPointer(hit))
                if tagStart + openBytes.count <= n && memcmp(base + tagStart, openBytes, openBytes.count) == 0 {
                    guard let gt = memchr(base + tagStart, 0x3E, n - tagStart) else { break }
                    let tagEnd = rawBase.distance(to: UnsafeRawPointer(gt))
                    let header = String(decoding: UnsafeBufferPointer(start: base + tagStart, count: tagEnd - tagStart + 1), as: UTF8.self)
                    if let r = header.range(of: #"id="m([0-9-]+)""#, options: .regularExpression) {
                        let bodyStart = tagEnd + 1
                        if bodyStart < n, let nextLt = memchr(base + bodyStart, 0x3C, n - bodyStart) {
                            let bodyEnd = rawBase.distance(to: UnsafeRawPointer(nextLt))
                            if bodyEnd > bodyStart && bodyEnd + closeBytes.count <= n &&
                               memcmp(base + bodyEnd, closeBytes, closeBytes.count) == 0 {
                                let clipId = String(header[r].dropFirst(5).dropLast(1))
                                tracks[clipId] = [bodyStart, bodyEnd - bodyStart]
                                if tagStart > cursor {
                                    stripped.append(base + cursor, count: tagStart - cursor)
                                }
                                cursor = bodyEnd + closeBytes.count
                                pos = cursor
                                continue
                            }
                        }
                    }
                    pos = tagEnd + 1
                } else {
                    pos = tagStart + 1
                }
            }
            if cursor < n { stripped.append(base + cursor, count: n - cursor) }
        }
        guard !tracks.isEmpty, var html = String(data: stripped, encoding: .utf8) else { return nil }
        let patches: [(String, String)] = [
            (audioSrcOld, """
audio.removeAttribute('src');audio.load();updateTime();
 const requested=clip;
 parent.studyAudio(clip).then(src=>{
 if(clip!==requested)return;
 audio.src=src;audio.load();audio.playbackRate=+s.rate;updateTime()
 }).catch(()=>msg('音频未能加载，请重新打开练习。'))
"""),
            (playOld, """
function play(){
 if(!audio.hasAttribute("src")){const id=clip; audio.addEventListener('loadedmetadata',()=>{if(clip===id)play()},{once:true});return}
 audio.play()
"""),
            (gradeOld, "save();menu();draw();window.scrollTo(0,0)"),
            (doneOld, "(done?'aria-disabled=\"true\"':'')")
        ]
        for (old, new) in patches {
            guard let first = html.range(of: old),
                  html.range(of: old, range: first.upperBound..<html.endIndex) == nil else { return nil }
            html.replaceSubrange(first, with: new)
        }
        return (html, tracks)
    }
}
func add(_ url:URL) throws -> Dict {
    let ext = url.pathExtension.lowercased()
    let pdf = ext == "pdf"
    let bytes: Data
    var kind = pdf ? "pdf" : "html"
    if ext == "docx" {
        bytes = try convertDocxToHTML(url)
    } else if ext == "txt" {
        bytes = try convertTxtToHTML(url)
    } else if ext == "md" || ext == "markdown" {
        bytes = try convertMarkdownToHTML(url)
    } else {
        bytes = try Data(contentsOf:url,options:.mappedIfSafe)
        if pdf {
            guard let file=PDFDocument(data:bytes), !file.isLocked, file.pageCount>0 else { throw fail("请使用未加密、可打开的 PDF。") }
        } else {
            guard String(data:bytes,encoding:.utf8) != nil else { throw fail("请使用 UTF-8 编码的 HTML。") }
            if ListeningPack.isListeningPack(bytes) { kind = "audio" }
        }
    }
    let stored = try ShelfImport.store(bytes, digest: digest, source: source)
    return ["id": stored.id, "fileHash": stored.fileHash, "title": url.deletingPathExtension().lastPathComponent,
            "kind": kind, "course": "其他资料"]
}
class Shelf:NSObject, NSApplicationDelegate, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    var web:StudyWebView!
    var win:NSWindow!
    let viewer=StudyPDF(frame:.zero)
    let storage=DispatchQueue(label:"local.review.shelf.data",qos:.userInitiated)
    lazy var manifest=(try? JSONSerialization.jsonObject(with:Data(contentsOf:res.appendingPathComponent("manifest.json")))) as? [String:String] ?? [:]
    lazy var offsets=(try? JSONSerialization.jsonObject(with:Data(contentsOf:res.appendingPathComponent("tracks.json")))) as? [String:[Int]] ?? [:]
    var dynamicTracks:[String:[String:[Int]]]=[:]
    var htmlCache=NSCache<NSString,NSString>()
    var notePackHashes=[String:String]()
    var htmlWatcher:DispatchSourceFileSystemObject?
    var watchedDocID=""
    var watchedFD:Int32 = -1
    var watchedStamp=""
    var watchDebounce:DispatchWorkItem?
    var inboxWatcher:DispatchSourceFileSystemObject?
    var inboxFD:Int32 = -1
    var inboxDebounce:DispatchWorkItem?
    private static let packInkNames=["黄色","绿色","蓝色","粉色","红色","橙色","紫色","青色"]
    private func fileStamp(_ url:URL)->String {
        guard let attrs=try? fm.attributesOfItem(atPath:url.path) else { return "" }
        let mtime=(attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size=(attrs[.size] as? NSNumber)?.int64Value ?? 0
        return "\(Int64(mtime * 1000)):\(size)"
    }
    func stopWatchingHTML(){
        watchDebounce?.cancel();watchDebounce=nil
        if let src=htmlWatcher { htmlWatcher=nil; src.cancel() }
        else if watchedFD >= 0 { close(watchedFD); watchedFD = -1 }
        watchedDocID="";watchedStamp=""
    }
    func watchHTML(id:String){
        stopWatchingHTML()
        guard !id.isEmpty, id != manifest[names[1]], let url=try? source(id) else { return }
        watchedDocID=id
        watchedStamp=fileStamp(url)
        attachHTMLWatcher(id:id, url:url)
    }
    private func attachHTMLWatcher(id:String, url:URL){
        guard watchedDocID == id else { return }
        let fd=open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        watchedFD=fd
        let src=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd, eventMask:[.write,.rename,.delete,.attrib,.extend], queue:storage)
        src.setEventHandler { [weak self] in
            guard let self=self else { return }
            let flags=src.data
            let replaced=flags.contains(.delete) || flags.contains(.rename)
            DispatchQueue.main.async {
                guard self.watchedDocID == id else { return }
                if replaced {
                    if let cur=self.htmlWatcher { self.htmlWatcher=nil; cur.cancel() }
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.18) { [weak self] in
                        guard let self=self, self.watchedDocID == id else { return }
                        self.attachHTMLWatcher(id:id, url:url)
                    }
                }
                self.watchDebounce?.cancel()
                let work=DispatchWorkItem { [weak self] in
                    guard let self=self, self.watchedDocID == id else { return }
                    let stamp=self.fileStamp(url)
                    guard !stamp.isEmpty, stamp != self.watchedStamp else { return }
                    self.watchedStamp=stamp
                    self.dynamicTracks.removeValue(forKey:id)
                    self.htmlCache.removeAllObjects()
                    self.emit("htmlChanged", ["doc": id])
                }
                self.watchDebounce=work
                DispatchQueue.main.asyncAfter(deadline:.now()+0.26, execute:work)
            }
        }
        src.setCancelHandler {
            close(fd)
        }
        htmlWatcher=src
        src.resume()
    }
    func stopWatchingInbox(){
        inboxDebounce?.cancel();inboxDebounce=nil
        if let src=inboxWatcher { inboxWatcher=nil; src.cancel() }
        else if inboxFD >= 0 { close(inboxFD); inboxFD = -1 }
    }
    func watchInbox(){
        stopWatchingInbox()
        try? fm.createDirectory(at:inboxDir, withIntermediateDirectories:true)
        let fd=open(inboxDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        inboxFD=fd
        let src=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd, eventMask:[.write,.rename,.extend,.attrib], queue:storage)
        src.setEventHandler { [weak self] in
            guard let self=self else { return }
            self.inboxDebounce?.cancel()
            let work=DispatchWorkItem { [weak self] in
                DispatchQueue.main.async {
                    guard let self=self, self.ready else { return }
                    self.emit("aiInbox", [:])
                }
            }
            self.inboxDebounce=work
            self.storage.asyncAfter(deadline:.now()+0.25, execute:work)
        }
        src.setCancelHandler { [weak self] in
            close(fd)
            if self?.inboxFD == fd { self?.inboxFD = -1 }
        }
        inboxWatcher=src
        src.resume()
    }
    private func pruneArchiveDir(_ dir:URL, keep:Int=20){
        guard let list=try? fm.contentsOfDirectory(at:dir, includingPropertiesForKeys:[.contentModificationDateKey], options:[.skipsHiddenFiles]),
              list.count > keep else { return }
        let sorted=list.sorted {
            let d0=(try? $0.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let d1=(try? $1.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return d0 > d1
        }
        for old in sorted.dropFirst(keep) { try? fm.removeItem(at:old) }
    }
    private func archiveInboxFile(_ url:URL, subdir:String, errorText:String?=nil){
        let dir=inboxDir.appendingPathComponent(subdir)
        try? fm.createDirectory(at:dir, withIntermediateDirectories:true)
        let stamp=Int(Date().timeIntervalSince1970)
        let base=url.deletingPathExtension().lastPathComponent
        let dst=dir.appendingPathComponent("\(stamp)-\(base).json")
        do {
            try fm.moveItem(at:url, to:dst)
        } catch {
            try? fm.removeItem(at:url)
        }
        if let err=errorText, !err.isEmpty {
            let errURL=dir.appendingPathComponent("\(stamp)-\(base).error.txt")
            try? err.data(using:.utf8)?.write(to:errURL, options:.atomic)
        }
        pruneArchiveDir(dir, keep:24)
    }
    private func pdfBoxRect(_ box:Dict, on page:PDFPage)->CGRect? {
        let num:(Any?)->CGFloat? = { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } }
        guard let x0=num(box["x"]), let y0=num(box["y"]), let w0=num(box["w"]), let h0=num(box["h"]) else { return nil }
        let x=max(0, min(1, x0)), y=max(0, min(1, y0))
        let w=max(0, min(1 - x, w0)), h=max(0, min(1 - y, h0))
        guard w >= 0.005 && h >= 0.005 else { return nil }
        let disp=page.bounds(for:.cropBox).applying(page.transform(for:.cropBox))
        let r=CGRect(x:disp.minX + x*disp.width, y:disp.maxY - (y + h)*disp.height, width:w*disp.width, height:h*disp.height).intersection(disp)
        return (r.width >= 2 && r.height >= 2) ? r : nil
    }
    private func cropPDFBoxOffline(page:PDFPage, box:Dict) throws -> (file:String, caption:String) {
        guard let crop=pdfBoxRect(box, on:page) else { throw fail("PDF 框选矩形无效") }
        let tr=page.transform(for:.cropBox)
        let disp=page.bounds(for:.cropBox).applying(tr)
        let scale=max(1.0, min(3.0, min(1400.0/crop.width, 1400.0/crop.height)))
        let pxW=max(1, Int(ceil(crop.width*scale))), pxH=max(1, Int(ceil(crop.height*scale)))
        guard let rep=NSBitmapImageRep(
            bitmapDataPlanes:nil, pixelsWide:pxW, pixelsHigh:pxH,
            bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
            colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0
        ), let ctx=NSGraphicsContext(bitmapImageRep:rep) else { throw fail("无法创建 PDF 框选截图画布") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current=ctx
        let cg=ctx.cgContext
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(x:0, y:0, width:CGFloat(pxW), height:CGFloat(pxH)))
        cg.scaleBy(x:scale, y:scale)
        cg.translateBy(x:-(crop.minX - disp.minX), y:-(crop.minY - disp.minY))
        page.draw(with:.cropBox, to:cg)
        NSGraphicsContext.restoreGraphicsState()
        guard let png=rep.representation(using:.png, properties:[:]) else { throw fail("无法编码 PDF 框选截图") }
        let saved=try storeShotData(png)
        let file=saved["file"] as? String ?? ""
        let pageCrop=crop.applying(tr.inverted())
        let rawCap=(page.selection(for:pageCrop)?.string ?? "").replacingOccurrences(of:"\\s+", with:" ", options:.regularExpression).trimmingCharacters(in:.whitespacesAndNewlines)
        return (file, String(rawCap.prefix(80)))
    }
    private func collapseWhitespace(_ s:String)->(text:String, map:[Int]) {
        var out=""
        var map:[Int]=[]
        var prevSpace=false
        let utf16=Array(s.utf16)
        for (i, u) in utf16.enumerated() {
            let isSpace=(u == 32 || u == 9 || u == 10 || u == 13 || u == 0x00A0 || u == 0x3000)
            if isSpace {
                if !prevSpace && !out.isEmpty {
                    out.append(" ")
                    map.append(i)
                }
                prevSpace=true
            } else {
                if let sc=UnicodeScalar(u) {
                    out.append(Character(sc))
                    map.append(i)
                }
                prevSpace=false
            }
        }
        return (out, map)
    }
    private func partsFromPDFSelection(_ sel:PDFSelection, pdf:PDFDocument)->(page:Int, parts:[Dict])? {
        var parts:[Dict]=[]
        var firstPage=0
        for line in sel.selectionsByLine() {
            guard let pg=line.pages.first else { continue }
            let idx=pdf.index(for:pg)
            guard idx != NSNotFound else { continue }
            let pno=idx + 1
            let r=line.bounds(for:pg)
            guard r.width >= 0.5 && r.height >= 0.5 else { continue }
            if firstPage == 0 { firstPage=pno }
            parts.append(["num":pno, "x":Double(r.minX), "y":Double(r.minY), "w":Double(r.width), "h":Double(r.height)])
        }
        return parts.isEmpty ? nil : (firstPage, parts)
    }
    private func locatePDFQuote(pdf:PDFDocument, quote:String, pageHint:Int?, prefix:String, suffix:String)->(page:Int, parts:[Dict])? {
        let trimmed=quote.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        func matchOnPage(_ pno:Int)->(page:Int, parts:[Dict])? {
            guard pno >= 1 && pno <= pdf.pageCount, let pg=pdf.page(at:pno - 1), let text=pg.string, !text.isEmpty else { return nil }
            let ns=text as NSString
            let direct=ns.range(of:trimmed, options:[.caseInsensitive])
            if direct.location != NSNotFound, let sel=pg.selection(for:direct), let res=partsFromPDFSelection(sel, pdf:pdf) {
                return res
            }
            let normDoc=collapseWhitespace(text)
            let normQ=collapseWhitespace(trimmed).text
            guard !normQ.isEmpty else { return nil }
            let nns=normDoc.text as NSString
            let hit=nns.range(of:normQ, options:[.caseInsensitive])
            if hit.location != NSNotFound && hit.location + hit.length <= normDoc.map.count {
                let lo=normDoc.map[hit.location]
                let hi=normDoc.map[hit.location + hit.length - 1] + 1
                if hi > lo && hi <= ns.length,
                   let sel=pg.selection(for:NSRange(location:lo, length:hi - lo)),
                   let res=partsFromPDFSelection(sel, pdf:pdf) {
                    return res
                }
            }
            return nil
        }
        if let hint=pageHint, let res=matchOnPage(hint) { return res }
        let hits=pdf.findString(trimmed, withOptions:[.caseInsensitive])
        if !hits.isEmpty {
            var bestSel=hits[0]
            if !prefix.isEmpty || !suffix.isEmpty {
                var bestScore = -1
                for h in hits {
                    guard let pg=h.pages.first, let full=pg.string else { continue }
                    let r=(full as NSString).range(of:h.string ?? trimmed, options:[.caseInsensitive])
                    var score=0
                    if r.location != NSNotFound {
                        let preLo=max(0, r.location - 40)
                        let pre=(full as NSString).substring(with:NSRange(location:preLo, length:r.location - preLo))
                        let sufEnd=min((full as NSString).length, r.location + r.length + 40)
                        let suf=(full as NSString).substring(with:NSRange(location:r.location + r.length, length:sufEnd - (r.location + r.length)))
                        if !prefix.isEmpty && pre.contains(prefix.suffix(min(12, prefix.count))) { score += 2 }
                        if !suffix.isEmpty && suf.contains(suffix.prefix(min(12, suffix.count))) { score += 2 }
                    }
                    if let hint=pageHint, pdf.index(for:pg) + 1 == hint { score += 1 }
                    if score > bestScore { bestScore=score; bestSel=h }
                }
            }
            if let res=partsFromPDFSelection(bestSel, pdf:pdf) { return res }
        }
        for pno in 1...pdf.pageCount {
            if let res=matchOnPage(pno) { return res }
        }
        return nil
    }
    private func drainAiInbox(docs:[Dict])->[Dict] {
        try? fm.createDirectory(at:inboxDir, withIntermediateDirectories:true)
        guard let urls=try? fm.contentsOfDirectory(at:inboxDir, includingPropertiesForKeys:[.isRegularFileKey,.fileSizeKey], options:[.skipsHiddenFiles]) else {
            return []
        }
        let jsonURLs=urls.filter { url in
            guard url.pathExtension.lowercased() == "json", !url.lastPathComponent.hasSuffix(".tmp") else { return false }
            let vals=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
            return vals?.isRegularFile == true && (vals?.fileSize ?? 0) <= 10 * 1024 * 1024
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var resolvedPacks:[Dict]=[]
        var pdfCache=[String:PDFDocument]()
        for url in jsonURLs {
            guard let raw=try? Data(contentsOf:url),
                  let obj=try? JSONSerialization.jsonObject(with:raw) as? Dict else {
                archiveInboxFile(url, subdir:"failed", errorText:"JSON 解析失败")
                continue
            }
            guard (obj["schema"] as? String) == "recall-ai-annotations/v1",
                  let rawItems=obj["items"] as? [Dict], !rawItems.isEmpty else {
                archiveInboxFile(url, subdir:"failed", errorText:"缺少 schema=recall-ai-annotations/v1 或 items 为空")
                continue
            }
            let reqID=(obj["docId"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            let reqTitle=(obj["docTitle"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
            let targetDoc:Dict? = docs.first { ($0["id"] as? String) == reqID && !reqID.isEmpty }
                ?? docs.first { !reqTitle.isEmpty && ($0["title"] as? String) == reqTitle }
            guard let doc=targetDoc, let docID=doc["id"] as? String else {
                archiveInboxFile(url, subdir:"failed", errorText:"书架中未找到目标文档（docId=\(reqID), docTitle=\(reqTitle)）")
                continue
            }
            let kind=doc["kind"] as? String ?? "html"
            let batch=(obj["batch"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines)
            let batchID=(batch?.isEmpty == false ? batch! : url.deletingPathExtension().lastPathComponent)
            var outItems:[Dict]=[]
            for item in rawItems {
                var enriched=item
                let type=((item["type"] as? String) ?? (item["style"] as? String) ?? "highlight").lowercased()
                if kind == "pdf" {
                    let pdf:PDFDocument? = pdfCache[docID] ?? {
                        guard let srcURL=try? source(docID), let loaded=PDFDocument(url:srcURL) else { return nil }
                        pdfCache[docID]=loaded
                        return loaded
                    }()
                    if let pdf=pdf {
                        let pageHint=(item["page"] as? NSNumber)?.intValue
                        if type == "box", let rect=(item["rect"] as? Dict) ?? (item["box"] as? Dict) {
                            let pno=max(1, min(pdf.pageCount, pageHint ?? 1))
                            if let pg=pdf.page(at:pno - 1) {
                                let normNum:(Any?)->Double = { ($0 as? NSNumber)?.doubleValue ?? 0 }
                                let bx=max(0, min(1, normNum(rect["x"])))
                                let by=max(0, min(1, normNum(rect["y"])))
                                let bw=max(0, min(1 - bx, normNum(rect["w"])))
                                let bh=max(0, min(1 - by, normNum(rect["h"])))
                                if bw >= 0.005 && bh >= 0.005 {
                                    let normBox:Dict=["x":bx, "y":by, "w":bw, "h":bh]
                                    enriched["page"]=pno
                                    enriched["box"]=normBox
                                    if let shot=try? cropPDFBoxOffline(page:pg, box:normBox) {
                                        if !shot.file.isEmpty { enriched["image"]=shot.file }
                                        if (enriched["quote"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ?? true {
                                            enriched["quote"]=shot.caption.isEmpty ? "AI 框选" : shot.caption
                                        }
                                    }
                                }
                            }
                        } else if let quote=item["quote"] as? String, !quote.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                            let prefix=item["prefix"] as? String ?? ""
                            let suffix=item["suffix"] as? String ?? ""
                            if let loc=locatePDFQuote(pdf:pdf, quote:quote, pageHint:pageHint, prefix:prefix, suffix:suffix) {
                                enriched["page"]=loc.page
                                enriched["parts"]=loc.parts
                                enriched["geom"]=2
                            }
                        }
                    }
                }
                outItems.append(enriched)
            }
            resolvedPacks.append([
                "docId": docID,
                "kind": kind,
                "batch": batchID,
                "replaceBatch": (obj["replaceBatch"] as? Bool) ?? false,
                "file": url.lastPathComponent,
                "items": outItems
            ])
            archiveInboxFile(url, subdir:"processed")
        }
        return resolvedPacks
    }
    func syncPerDocNotePacks(_ lib:Dict, onlyDocID:String?=nil){
        guard let docs=lib["docs"] as? [Dict] else { return }
        let notes=lib["notes"] as? [Dict] ?? []
        try? fm.createDirectory(at:notesDir, withIntermediateDirectories:true)
        var byDoc=[String:[Dict]]()
        for n in notes {
            if let did=n["doc"] as? String { byDoc[did, default:[]].append(n) }
        }
        let iso=ISO8601DateFormatter()
        let nowISO=iso.string(from:Date())
        for d in docs {
            guard let id=d["id"] as? String, id.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { continue }
            if let target=onlyDocID, target != id { continue }
            if d["removed"] != nil { continue }
            let docNotes=byDoc[id] ?? []
            let countOf:(String)->Int = { lv in docNotes.filter{ ($0["mastery"] as? String ?? "") == lv }.count }
            let srcURL=books.appendingPathComponent(id)
            let noteURL=notesDir.appendingPathComponent(id+".json")
            let mappedNotes:[Dict]=docNotes.map { n in
                let range=n["range"] as? Dict
                let colorIdx=n["color"] as? Int ?? 0
                let colorName=(0..<Self.packInkNames.count).contains(colorIdx) ? Self.packInkNames[colorIdx] : ""
                let img=n["image"] as? String ?? ""
                let imgPath = !img.isEmpty ? shots.appendingPathComponent(img).path : ""
                let ts=(n["time"] as? NSNumber).map { iso.string(from:Date(timeIntervalSince1970:$0.doubleValue/1000.0)) } ?? ""
                var mapped:Dict=[
                    "id": n["id"] as? String ?? "",
                    "doc": id,
                    "label": n["label"] as? String ?? "",
                    "page": n["num"] ?? NSNull(),
                    "style": n["style"] as? String ?? "highlight",
                    "color": colorName,
                    "mastery": n["mastery"] as? String ?? "",
                    "quote": n["quote"] as? String ?? "",
                    "prefix": range?["prefix"] as? String ?? "",
                    "suffix": range?["suffix"] as? String ?? "",
                    "text": n["text"] as? String ?? "",
                    "tags": n["tags"] as? [String] ?? [],
                    "image": img,
                    "imagePath": imgPath,
                    "source": n["source"] as? String ?? "",
                    "time": ts
                ]
                if let batch=n["aiBatch"] as? String, !batch.isEmpty { mapped["aiBatch"]=batch }
                if let box=n["box"] as? Dict { mapped["box"]=box }
                if let aiBox=n["aiBox"] as? Dict { mapped["aiBox"]=aiBox }
                return mapped
            }
            let updatedAt=(d["updatedAt"] as? NSNumber).map { iso.string(from:Date(timeIntervalSince1970:$0.doubleValue/1000.0)) } ?? ""
            let body:Dict=[
                "schema": "recall-ai-pack/v1",
                "paths": [
                    "source": srcURL.path,
                    "notes": noteURL.path,
                    "shotsDir": shots.path,
                    "inboxDir": inboxDir.path
                ],
                "document": [
                    "id": id,
                    "title": d["title"] as? String ?? "",
                    "kind": d["kind"] as? String ?? "html",
                    "course": d["course"] as? String ?? "",
                    "tags": d["tags"] as? [String] ?? [],
                    "fileHash": d["fileHash"] as? String ?? id,
                    "updatedAt": updatedAt
                ],
                "summary": [
                    "total": docNotes.count,
                    "hard": countOf("hard"),
                    "fuzzy": countOf("fuzzy"),
                    "ok": countOf("ok"),
                    "unmarked": countOf("")
                ],
                "notes": mappedNotes
            ]
            guard let sigData=try? JSONSerialization.data(withJSONObject:body, options:[.sortedKeys]) else { continue }
            let h=digest(sigData)
            if onlyDocID == nil && notePackHashes[id] == h && fm.fileExists(atPath:noteURL.path) { continue }
            var full=body; full["exportedAt"]=nowISO
            if let pretty=try? JSONSerialization.data(withJSONObject:full, options:[.prettyPrinted,.sortedKeys]) {
                try? pretty.write(to:noteURL, options:.atomic)
                notePackHashes[id]=h
            }
        }
    }
    func emit(_ kind:String,_ value:Dict){
        web.callAsyncJavaScript("window.nativeAction?.(kind, data)",arguments:["kind":kind,"data":value],in:nil,in:.page,completionHandler:nil)
    }
    var modTracker=ModifierTapTracker()
    var boundKeys=Set<String>()
    var toolKeys=Set<String>()
    var recordingKeys=false
    private static let keyCodeNames:[Int:String]=[
        0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",
        11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",
        18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",24:"=",25:"9",26:"7",27:"-",28:"8",29:"0",
        30:"]",31:"O",32:"U",33:"[",34:"I",35:"P",37:"L",38:"J",39:"'",40:"K",41:";",42:"\\",43:",",44:"/",45:"N",46:"M",47:".",
        48:"Tab",49:"Space",50:"`",
        82:"Num0",83:"Num1",84:"Num2",85:"Num3",86:"Num4",87:"Num5",88:"Num6",89:"Num7",91:"Num8",92:"Num9",
        96:"F5",97:"F6",98:"F7",99:"F3",100:"F8",101:"F9",103:"F11",109:"F10",111:"F12",118:"F4",120:"F2",122:"F1"
    ]
    func keySpec(from e:NSEvent)->String?{
        guard let primary=Self.keyCodeNames[Int(e.keyCode)] else { return nil }
        let mods=e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var parts:[String]=[]
        if mods.contains(.control) { parts.append("Control") }
        if mods.contains(.option) { parts.append("Option") }
        if mods.contains(.shift) { parts.append("Shift") }
        if mods.contains(.command) { parts.append("Command") }
        parts.append(primary)
        return parts.joined(separator:"+")
    }
    func windowDidBecomeKey(_ n:Notification){if ready{emit("readingActive",["active":true])}}
    func windowDidResignKey(_ n:Notification){viewer.commitInlineEdit();viewer.cancelTextDrag();viewer.cancelGesture();modTracker.reset();if ready{emit("readingActive",["active":false])}}
    func event(_ e:NSEvent)->Bool{
        let mods=e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let sigScroll = e.type == .scrollWheel && e.momentumPhase.isEmpty && (e.phase == [] || e.phase == .began || e.phase == .changed) && (abs(e.scrollingDeltaX) > 1.5 || abs(e.scrollingDeltaY) > 1.5)
        if let modKey = modTracker.handle(type: e.type, modifierFlags: e.modifierFlags, boxActive: viewer.startBox != nil, significantScroll: sigScroll) {
            let blocked = !recordingKeys && !viewer.isHidden && (viewer.isEditingText || win.firstResponder is NSText)
            if !blocked {
                if !recordingKeys && !viewer.isHidden { viewer.flushSelectionIfNeeded() }
                emit("modifier", ["key": modKey])
            }
        }
        if e.type == .keyDown {
            let key=e.charactersIgnoringModifiers?.lowercased() ?? ""
            if recordingKeys {
                if !e.isARepeat {
                    if e.keyCode == 53 { emit("recordKey",["key":"Escape"]); return true }
                    if mods.contains(.command), let spec=keySpec(from:e) {
                        if spec == "Command+Q" { return false }
                        emit("recordKey",["key":spec]); return true
                    }
                }
                return false
            }
            if !e.isARepeat, let spec=keySpec(from:e) {
                let inPDF = (win.firstResponder as? NSView).map { $0 === viewer || $0.isDescendant(of: viewer) } ?? false
                if !viewer.isHidden, !viewer.isEditingText, !(win.firstResponder is NSText), inPDF {
                    if boundKeys.contains(spec), (!viewer.bubble.isHidden || viewer.hasActiveSelection) {
                        viewer.flushSelectionIfNeeded()
                        emit("modifier",["key":spec]); return true
                    }
                    if toolKeys.contains(spec) {
                        emit("modifier",["key":spec]); return true
                    }
                }
                if viewer.isHidden, boundKeys.contains(spec), mods.contains(.command), !["Command+B","Command+U"].contains(spec) {
                    emit("modifier",["key":spec]); return true
                }
            }
            if mods.contains(.command) && ["+","=","-","0"].contains(key) {
                emit("zoomKey",["key":key]);return true
            }
            // Tab switching: Ctrl+Tab / Ctrl+Shift+Tab or Shift+Cmd+[ / Shift+Cmd+]
            if (e.keyCode == 48 && mods.contains(.control) && !mods.contains(.command) && !mods.contains(.option)) ||
               (mods.contains(.command) && mods.contains(.shift) && !mods.contains(.control) && !mods.contains(.option) && (e.keyCode == 33 || e.keyCode == 30)) {
                let prev = (e.keyCode == 48 && mods.contains(.shift)) || e.keyCode == 33
                emit("tabStep",["prev":prev])
                return true
            }
            if mods.contains(.command),viewer.isHidden,["[","f","g"].contains(key) {
                if key=="[" { emit("htmlBack",[:]) }
                else if key=="f" { emit("htmlFind",["open":true]) }
                else if key=="g" { emit("htmlFind",["step":true,"shift":mods.contains(.shift)]) }
                return true
            }
            if mods.contains(.command),!viewer.isHidden,["[","]","f","g"].contains(key){
                if key=="f" {
                    win.makeFirstResponder(web)
                    emit("pdfKey",["key":"f"])
                } else if key=="g" {
                    emit("pdfKey",["key":"g","shift":mods.contains(.shift)])
                } else {
                    emit("pdfKey",["key":key])
                }
                return true
            }
            if e.keyCode==53 {
                if viewer.isEditingText { viewer.commitInlineEdit(); return true }
                viewer.cancelTextDrag();viewer.cancelGesture();emit("escape",[:])
            }
            if mods.contains(.command),key=="z",!viewer.isHidden,let target=win.firstResponder as? NSView,target.isDescendant(of:viewer) || target===viewer {
                if viewer.isEditingText || target is NSTextView { return false }
                emit("history",["redo":mods.contains(.shift)]);return true
            }
            let inPDFView = (win.firstResponder as? NSView).map { $0 === viewer || $0.isDescendant(of: viewer) } ?? false
            if !viewer.isHidden, !viewer.isEditingText, !(win.firstResponder is NSText), inPDFView {
                if viewer.handleNavigationKey(e.keyCode, mods: mods) { return true }
            }
        }
        guard [.leftMouseDown,.leftMouseDragged,.leftMouseUp,.magnify,.scrollWheel].contains(e.type) else{return false}
        let point=viewer.convert(e.locationInWindow,from:nil)
        let inside = !viewer.isHidden && viewer.bounds.contains(point)
        if !viewer.isHidden {
            if viewer.isEditingText {
                if viewer.draggingInline || (viewer.editorContains(e.locationInWindow) && [.leftMouseDown,.leftMouseDragged,.leftMouseUp].contains(e.type)) {
                    return false
                }
                if e.type == .leftMouseDown || e.type == .magnify || e.type == .scrollWheel {
                    viewer.commitInlineEdit()
                }
            }
            if e.type == .leftMouseDown && !viewer.bubble.isHidden && viewer.bubble.frame.contains(point) {return false}
            if e.type == .leftMouseDown || (e.type == .scrollWheel && !mods.contains(.command)){viewer.endPreview(instant:true)}
            switch e.type {
            case .leftMouseDown where inside:
                if !viewer.isEditingText, let responder = win.firstResponder as? NSView, responder.isDescendant(of: web) || responder === web {
                    emit("blurInput", [:])
                    win.makeFirstResponder(viewer)
                }
                if viewer.styleMode == "select" { viewer.bubble.isHidden = true }
                if viewer.styleMode.hasPrefix("symbol-") || ["box","textbox","ink","erase"].contains(viewer.styleMode) {
                    viewer.mouseDown(with:e);return true
                }
                if viewer.styleMode == "select", mods.contains(.option), viewer.beginBoxSelection(at:point) {return true}
                if viewer.startTextDrag(point) || viewer.beginMarkedSelection(point,clicks:e.clickCount) {return true}
            case .leftMouseDragged where viewer.erasing || viewer.selectingMark:viewer.mouseDragged(with:e);return true
            case .leftMouseUp where viewer.erasing || viewer.selectingMark:viewer.mouseUp(with:e);return true
            case .leftMouseDragged where viewer.draggingText:viewer.updateTextDrag(point);return true
            case .leftMouseUp where viewer.draggingText:viewer.finishTextDrag(point);return true
            case .leftMouseDragged where viewer.startBox != nil:viewer.mouseDragged(with:e);return true
            case .leftMouseUp where viewer.startBox != nil:viewer.mouseUp(with:e);return true
            case .leftMouseDragged where viewer.drawingInk:viewer.mouseDragged(with:e);return true
            case .leftMouseUp where viewer.drawingInk:viewer.mouseUp(with:e);return true
            default:break
            }
        }
        if e.type == .magnify || (e.type == .scrollWheel && mods.contains(.command)){
            let phase = e.type == .magnify ? e.phase : []
            let delta=e.type == .magnify ? e.magnification : e.scrollingDeltaY*(e.hasPreciseScrollingDeltas ? 0.006:0.085)
            let factor=exp(max(-0.48,min(0.48,delta)))
            if inside {
                viewer.previewZoom(viewer.liveScale*factor,at:point,phase:phase)
                viewer.emitLiveScaleIfNeeded(force: phase == .ended || phase == .cancelled)
                return true
            }
            if viewer.isHidden {
                let p=web.convert(e.locationInWindow,from:nil)
                let ended = phase == .ended || phase == .cancelled
                emit("gesture",["x":p.x,"y":web.isFlipped ? p.y:web.bounds.height-p.y,"factor":factor,"ended":ended])
                return true
            }
        }
        return false
    }
    var closed=false
    var quitting=false
    var ready=false
    var pendingOpen=[URL]()
    func replaceBookFile(id: String, url: URL, expectedKind: String, _ done: @escaping (Result<Dict, Error>) -> Void) {
        let ext = url.pathExtension.lowercased()
        if ext == "ppt" {
            done(.failure(fail("暂不支持旧版二进制 .ppt 格式，请在 WPS 或 PowerPoint 中另存为 .pptx 或导出 PDF。")))
            return
        }
        let wantPDF = expectedKind == "pdf"
        let isPDFInput = ext == "pdf" || ext == "docx" || ext == "pptx"
        if wantPDF != isPDFInput {
            done(.failure(fail(wantPDF ? "当前文档为 PDF，请选择 PDF、DOCX 或 PPTX 文件替换。" : "当前文档为网页/文本，请选择 HTML、MD 或 TXT 文件替换。")))
            return
        }
        let finishWrite: (Data, String) -> Void = { newBytes, newKind in
            self.storage.async {
                do {
                    let dst = try source(id)
                    let histDir = books.appendingPathComponent("history")
                    var backupName = ""
                    if fm.fileExists(atPath: dst.path) {
                        try fm.createDirectory(at: histDir, withIntermediateDirectories: true)
                        backupName = "\(id.prefix(12))-\(Int(Date().timeIntervalSince1970))"
                        let backupURL = histDir.appendingPathComponent(backupName)
                        try? fm.removeItem(at: backupURL)
                        try fm.copyItem(at: dst, to: backupURL)
                    }
                    try newBytes.write(to: dst, options: .atomic)
                    self.dynamicTracks.removeValue(forKey: id)
                    self.htmlCache.removeAllObjects()
                    let newStamp = self.fileStamp(dst)
                    let hash = digest(newBytes)
                    let ts = Int(Date().timeIntervalSince1970 * 1000)
                    DispatchQueue.main.async {
                        if self.watchedDocID == id { self.watchedStamp = newStamp }
                        done(.success(["id": id, "fileHash": hash, "kind": newKind, "updatedAt": ts, "backup": backupName]))
                    }
                } catch {
                    DispatchQueue.main.async { done(.failure(error)) }
                }
            }
        }
        if ext == "docx" || ext == "pptx" {
            let isPptx = ext == "pptx"
            storage.async {
                do {
                    let rendered = isPptx ? try renderPptxForPDF(url) : try renderDocxForPDF(url)
                    DispatchQueue.main.async {
                        let job = DocxPDFJob()
                        job.run(rendered) { [job] res in
                            _ = job
                            switch res {
                            case .failure(let err): done(.failure(err))
                            case .success(let pdfBytes):
                                guard let check = PDFDocument(data: pdfBytes), !check.isLocked, check.pageCount > 0 else {
                                    done(.failure(fail("生成的 PDF 内容无效，请检查原文档。"))); return
                                }
                                finishWrite(pdfBytes, "pdf")
                            }
                        }
                    }
                } catch {
                    DispatchQueue.main.async { done(.failure(error)) }
                }
            }
            return
        }
        storage.async {
            do {
                let bytes: Data
                var newKind = wantPDF ? "pdf" : "html"
                if ext == "txt" {
                    bytes = try convertTxtToHTML(url)
                } else if ext == "md" || ext == "markdown" {
                    bytes = try convertMarkdownToHTML(url)
                } else {
                    bytes = try Data(contentsOf: url, options: .mappedIfSafe)
                    if wantPDF {
                        guard let file = PDFDocument(data: bytes), !file.isLocked, file.pageCount > 0 else {
                            throw fail("请使用未加密、可打开的 PDF。")
                        }
                    } else {
                        guard String(data: bytes, encoding: .utf8) != nil else {
                            throw fail("请使用 UTF-8 编码的 HTML。")
                        }
                        if ListeningPack.isListeningPack(bytes) { newKind = "audio" }
                    }
                }
                finishWrite(bytes, newKind)
            } catch {
                DispatchQueue.main.async { done(.failure(error)) }
            }
        }
    }
    func importBooks(_ urls:[URL], _ done:@escaping(Result<[Dict],Error>)->Void) {
        var out:[Dict]=[]
        func step(_ idx:Int) {
            if idx >= urls.count { done(.success(out)); return }
            let url = urls[idx]
            let ext = url.pathExtension.lowercased()
            if ext == "ppt" {
                done(.failure(fail("暂不支持旧版二进制 .ppt 格式，请在 WPS 或 PowerPoint 中另存为 .pptx 或导出 PDF 后导入。")))
                return
            }
            if ext == "docx" || ext == "pptx" {
                let isPptx = ext == "pptx"
                storage.async {
                    do {
                        let raw = try Data(contentsOf: url, options: .mappedIfSafe)
                        var key = Data((isPptx ? "pptx-pdf-v1:" : "docx-pdf-v2:").utf8)
                        key.append(raw)
                        let id = digest(key)
                        let dst = try source(id)
                        let title = url.deletingPathExtension().lastPathComponent
                        if fm.fileExists(atPath: dst.path),
                           let cached = PDFDocument(url: dst),
                           !cached.isLocked, cached.pageCount > 0 {
                            out.append(["id": id, "title": title, "kind": "pdf", "course": "其他资料"])
                            DispatchQueue.main.async { step(idx + 1) }
                            return
                        }
                        let rendered = isPptx ? try renderPptxForPDF(url) : try renderDocxForPDF(url)
                        DispatchQueue.main.async {
                            let job = DocxPDFJob()
                            job.run(rendered) { [job] res in
                                _ = job
                                switch res {
                                case .failure(let err):
                                    done(.failure(err))
                                case .success(let pdfBytes):
                                    self.storage.async {
                                        do {
                                            guard let check = PDFDocument(data: pdfBytes), !check.isLocked, check.pageCount > 0 else {
                                                throw fail("生成的 PDF 内容无效，请检查原文档。")
                                            }
                                            try pdfBytes.write(to: dst, options: .atomic)
                                            out.append(["id": id, "title": title, "kind": "pdf", "course": "其他资料"])
                                            DispatchQueue.main.async { step(idx + 1) }
                                        } catch {
                                            DispatchQueue.main.async { done(.failure(error)) }
                                        }
                                    }
                                }
                            }
                        }
                    } catch {
                        DispatchQueue.main.async { done(.failure(error)) }
                    }
                }
            } else {
                storage.async {
                    do {
                        let item = try add(url)
                        out.append(item)
                        DispatchQueue.main.async { step(idx + 1) }
                    } catch {
                        DispatchQueue.main.async { done(.failure(error)) }
                    }
                }
            }
        }
        step(0)
    }
    private static let supportedImportExts: Set<String> = ["html","htm","pdf","docx","pptx","ppt","md","markdown","txt"]
    private func normalizePathLine(_ rawLine: String) -> URL? {
        var s = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        for prefix in ["- ", "* ", "• "] {
            if s.hasPrefix(prefix) {
                s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        if let open = s.range(of: "]("), s.hasPrefix("["), s.hasSuffix(")") {
            s = String(s[open.upperBound..<s.index(before: s.endIndex)]).trimmingCharacters(in: .whitespaces)
        }
        while s.count >= 2 && ((s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) || (s.hasPrefix("`") && s.hasSuffix("`"))) {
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
    func importFiles(_ urls:[URL]) {
        let accepted=urls.filter{
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: $0.path, isDirectory: &isDir) && !isDir.boolValue && Self.supportedImportExts.contains($0.pathExtension.lowercased())
        }
        guard !accepted.isEmpty else{
            if !urls.isEmpty {
                emit("message", ["text": "请拖入支持的文件格式（HTML、PDF、Word、PPT、Markdown 或 TXT）"])
            }
            return
        }
        if accepted.contains(where: { ["docx","pptx"].contains($0.pathExtension.lowercased()) }) {
            emit("message", ["text": "正在排版文档，请稍候…"])
        }
        importBooks(accepted) { result in
            switch result {
            case .success(let items):
                self.web.callAsyncJavaScript("return await window.addImportedBooks(items, true)",arguments:["items":items],in:nil,in:.page,completionHandler:nil)
            case .failure(let error):
                self.emit("message",["text":error.localizedDescription])
            }
        }
    }
    func application(_ app:NSApplication,open urls:[URL]) {
        if !ready { pendingOpen.append(contentsOf:urls) } else { importFiles(urls) }
    }
    func applicationDidFinishLaunching(_ n:Notification){
        let menu=NSMenu()
        func submenu(_ title:String,_ list:[(String,String,String)]) {
            let m=NSMenu(title:title)
            menu.addItem(withTitle:title,action:nil,keyEquivalent:"").submenu=m
            for (name,action,key) in list {m.addItem(withTitle:name,action:NSSelectorFromString(action),keyEquivalent:key)}
        }
        submenu("Recall",[("隐藏Recall","hide:","h"),("退出Recall","terminate:","q")])
        submenu("文件",[("导入资料…","importBook","o"),("从路径导入…","importPath","O"),("关闭窗口","performClose:","w")])
        submenu("编辑",[("撤销","undo:","z"),("重做","redo:","Z"),("剪切","cut:","x"),("复制","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")])
        submenu("窗口",[("最小化","performMiniaturize:","m"),("缩放","performZoom:","")])
        submenu("帮助",[("使用指南","showManual",""),("快捷键","showBacklog","")])
        NSApp.mainMenu=menu
        if let icns = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: icns) {
            NSApp.applicationIconImage = img
        }
        let cfg=WKWebViewConfiguration()
        cfg.userContentController.addScriptMessageHandler(self,contentWorld:.page,name:"shelf")
        cfg.mediaTypesRequiringUserActionForPlayback=[]
        web=StudyWebView(frame:NSRect(x:0,y:0,width:1210,height:785),configuration:cfg)
        web.navigationDelegate=self
        web.uiDelegate=self
        web.registerForDraggedTypes([.fileURL])
        win=StudyWindow(contentRect:web.frame,styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        win.title="Recall"
        win.acceptsMouseMovedEvents=true
        win.contentMinSize=NSSize(width:850,height:550)
        let host=NSView(frame:web.frame)
        win.contentView=host
        web.autoresizingMask=[.width,.height]
        host.addSubview(web)
        viewer.isHidden=true
        host.addSubview(viewer)
        viewer.setup()
        viewer.send={ [weak self] kind,data in self?.emit(kind,data) }
        (win as? StudyWindow)?.route={ [weak self] e in self?.event(e) ?? false }
        htmlCache.totalCostLimit=6*1024*1024
        win.isReleasedWhenClosed=false
        win.delegate=self
        win.registerForDraggedTypes([.fileURL])
        viewer.registerForDraggedTypes([.fileURL])
        let onDrop: ([URL]) -> Void = { [weak self] urls in self?.importFiles(urls) }
        watchInbox()
        let onDragState: (Bool) -> Void = { [weak self] active in
            self?.emit("dragOverlay", ["active": active])
        }
        (win as? StudyWindow)?.dropHandler = onDrop
        (win as? StudyWindow)?.dragStateHandler = onDragState
        web.dropHandler = onDrop
        web.dragStateHandler = onDragState
        viewer.dropHandler = onDrop
        viewer.dragStateHandler = onDragState
        #if VERIFY
        showManual();showBacklog();precondition(helpWindows.count==2)
        win.setFrameOrigin(NSPoint(x:-9000,y:-9000))
        win.orderBack(nil)
        #else
        if let screen=NSScreen.main {
            let frame=screen.visibleFrame
            win.setContentSize(NSSize(width:min(1210,frame.width-48),height:min(785,frame.height-64)))
        }
        win.center()
        win.setFrameAutosaveName("RecallReader")
        win.makeKeyAndOrderFront(nil)
        #endif
        web.loadFileURL(res.appendingPathComponent("index.html"),allowingReadAccessTo:res)
    }
    private var helpWindows = [String:NSWindow]()
    private func showDocument(_ name:String) {
        if let panel=helpWindows[name] {panel.makeKeyAndOrderFront(nil);return}
        let url=res.appendingPathComponent(name+".md")
        // Show the bundled text read-only so the code signature stays intact.
        guard let text=try? String(contentsOf:url,encoding:.utf8) else { NSSound.beep();return }
        let panel=NSWindow(contentRect:NSRect(x:0,y:0,width:720,height:650),styleMask:[.titled,.closable,.resizable,.miniaturizable],backing:.buffered,defer:false)
        panel.title=name
        panel.isReleasedWhenClosed=false
        helpWindows[name]=panel
        let scroll=NSTextView.scrollableTextView()
        guard let view=scroll.documentView as? NSTextView else{return}
        view.isEditable=false;view.isSelectable=true
        view.textContainerInset=NSSize(width:22,height:22)
        view.font=NSFont.systemFont(ofSize:15)
        let paragraph=NSMutableParagraphStyle();paragraph.lineSpacing=5;paragraph.paragraphSpacing=5
        let output=NSMutableAttributedString()
        var code=false
        for line in text.components(separatedBy:"\n") {
            if line.hasPrefix("```") {code.toggle();continue}
            if line.hasPrefix("| ---") {continue}
            var str=line
            let title = !code && line.hasPrefix("#")
            if title {str=String(str.drop(while:{$0=="#" || $0==" "}))}
            if !code {str=str.replacingOccurrences(of:"`",with:"").replacingOccurrences(of:"**",with:"")}
            if str.hasPrefix("| ") {str=String(str.dropFirst(2).dropLast(2)).replacingOccurrences(of:" | ",with:"　　")}
            let font:NSFont = code ? .monospacedSystemFont(ofSize:13,weight:.regular) : title ? .boldSystemFont(ofSize:line.hasPrefix("# ") ? 23:18) : .systemFont(ofSize:15)
            output.append(NSAttributedString(string:str+"\n",attributes:[.font:font,.foregroundColor:NSColor.textColor,.paragraphStyle:paragraph]))
        }
        view.textStorage?.setAttributedString(output)
        panel.contentView=scroll
        #if VERIFY
        precondition(!view.isEditable && view.string.contains(name))
        #else
        panel.center();panel.makeKeyAndOrderFront(nil)
        #endif
    }
    @objc func showManual(){showDocument("Guide")}
    @objc func showBacklog(){showDocument("RecallShortcuts")}
    @objc func importBook(){web.evaluateJavaScript("document.getElementById('add').click()")}
    @objc func importPath(){emit("importPath",[:])}
    func webView(_ w:WKWebView,decidePolicyFor a:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        let u=a.request.url
        let ok = (a.targetFrame?.isMainFrame == true && u?.path == res.appendingPathComponent("index.html").path) || u?.scheme=="about"
        decisionHandler(ok ? .allow:.cancel)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        #if VERIFY
        completionHandler()
        #else
        let a = NSAlert()
        a.messageText = "页面提示"
        a.informativeText = String(message.prefix(1000))
        a.addButton(withTitle: "好")
        a.beginSheetModal(for: win) { _ in completionHandler() }
        #endif
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        #if VERIFY
        completionHandler(true)
        #else
        let a = NSAlert()
        a.messageText = "页面确认"
        a.informativeText = String(message.prefix(1000))
        a.addButton(withTitle: "确定")
        a.addButton(withTitle: "取消")
        a.beginSheetModal(for: win) { res in completionHandler(res == .alertFirstButtonReturn) }
        #endif
    }
    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        #if VERIFY
        completionHandler(defaultText ?? "")
        #else
        let a = NSAlert()
        a.messageText = String(prompt.prefix(300))
        a.addButton(withTitle: "确定")
        a.addButton(withTitle: "取消")
        let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        input.stringValue = defaultText ?? ""
        a.accessoryView = input
        a.beginSheetModal(for: win) { res in completionHandler(res == .alertFirstButtonReturn ? input.stringValue : nil) }
        #endif
    }
    func webView(_ w:WKWebView,didFinish navigation:WKNavigation!){
        ready=true
        if !pendingOpen.isEmpty {
            let urls=pendingOpen
            pendingOpen.removeAll()
            importFiles(urls)
        }
        #if VERIFY
        guard let script=try? String(contentsOfFile:courseFixture != nil ? "Tests/course-wk.js" : ProcessInfo.processInfo.environment["PUBLISH"] == "1" ? "Tests/publish.js" : ProcessInfo.processInfo.environment["REOPEN"] == "1" ? "Tests/reopen.js":"Tests/check.js",encoding:.utf8) else{exit(2)}
        web.callAsyncJavaScript(script,arguments:[:],in:nil,in:.page){result in
            print(result)
            if case .failure = result {exit(1)}
            exit(0)
        }
        #endif
    }
    func windowShouldClose(_ sender:NSWindow)->Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if !ready || closed {stopWatchingHTML();stopWatchingInbox();return .terminateNow}
        if quitting {return .terminateLater}
        stopWatchingHTML()
        stopWatchingInbox()
        quitting=true
        web.callAsyncJavaScript("return await window.finishSession?.()",arguments:[:],in:nil,in:.page){result in
            var ok=false
            if case .success(let flag)=result {ok=(flag as? Bool) ?? true}
            if !ok {
                let a=NSAlert();a.messageText="未能保存最新进度";a.informativeText="可以返回书架重试，或放弃未保存的改动并退出。"
                a.addButton(withTitle:"返回");a.addButton(withTitle:"仍然退出")
                ok=a.runModal() == .alertSecondButtonReturn
            }
            self.quitting=false;self.closed=ok;sender.reply(toApplicationShouldTerminate:ok)
        }
        return .terminateLater
    }
    func userContentController(_ controller:WKUserContentController,didReceive message:WKScriptMessage,replyHandler:@escaping(Any?,String?)->Void){
        guard message.frameInfo.isMainFrame,let m=message.body as? Dict, let cmd=m["cmd"] as? String else {replyHandler(nil,"无效消息");return}
        let id=m["id"] as? String ?? ""
        do {
            switch cmd {
            case "pdf":
                if m["op"] as? String == "cropBox" {
                    let png=try viewer.cropPageBox(m)
                    storage.async {
                        do {
                            let saved=try storeShotData(png)
                            DispatchQueue.main.async { replyHandler(saved,nil) }
                        } catch {
                            DispatchQueue.main.async { replyHandler(nil,error.localizedDescription) }
                        }
                    }
                } else {
                    replyHandler(try viewer.command(m),nil)
                }
            case "saveShot":
                guard var b64=m["data"] as? String,!b64.isEmpty else { throw fail("图片内容为空") }
                if let comma=b64.firstIndex(of:",") { b64=String(b64[b64.index(after:comma)...]) }
                guard let bytes=Data(base64Encoded:b64,options:.ignoreUnknownCharacters) else { throw fail("图片编码无效") }
                storage.async {
                    do {
                        let saved=try storeShotData(bytes)
                        DispatchQueue.main.async { replyHandler(saved,nil) }
                    } catch {
                        DispatchQueue.main.async { replyHandler(nil,error.localizedDescription) }
                    }
                }
            case "loadShot":
                let requested=(m["files"] as? [String]) ?? ((m["file"] as? String).map{[$0]} ?? [])
                storage.async {
                    var out:Dict=[:]
                    for name in Set(requested) {
                        if let url=try? shotURL(name), let bytes=try? Data(contentsOf:url,options:.mappedIfSafe) {
                            out[name]="data:image/png;base64,"+bytes.base64EncodedString()
                        }
                    }
                    DispatchQueue.main.async { replyHandler(out,nil) }
                }
            case "cropWebShot":
                let numVal:(Any?)->CGFloat = { v in (v as? NSNumber).map{CGFloat($0.doubleValue)} ?? 0 }
                let rx=max(0,numVal(m["x"])), ry=max(0,numVal(m["y"]))
                let rw=max(4,min(max(4,web.bounds.width-rx),numVal(m["w"])))
                let rh=max(4,min(max(4,web.bounds.height-ry),numVal(m["h"])))
                let cfg=WKSnapshotConfiguration()
                cfg.rect=CGRect(x:rx,y:ry,width:rw,height:rh)
                cfg.snapshotWidth=NSNumber(value:Double(min(1400,max(rw*2,rw))))
                web.takeSnapshot(with:cfg){image,err in
                    guard let tiff=image?.tiffRepresentation else {
                        replyHandler(nil,err?.localizedDescription ?? "页面截图失败");return
                    }
                    self.storage.async {
                        do {
                            let saved=try storeShotData(tiff)
                            DispatchQueue.main.async { replyHandler(saved,nil) }
                        } catch {
                            DispatchQueue.main.async { replyHandler(nil,error.localizedDescription) }
                        }
                    }
                }
            case "keys":
                boundKeys=Set((m["keys"] as? [String]) ?? [])
                toolKeys=Set((m["toolKeys"] as? [String]) ?? [])
                recordingKeys=(m["recording"] as? Bool) ?? false
                replyHandler(true,nil)
            case "load":
                try fm.createDirectory(at:books,withIntermediateDirectories:true)
                if fm.fileExists(atPath:store.path) {
                    let bytes=try Data(contentsOf:store)
                    guard var lib=try JSONSerialization.jsonObject(with:bytes) as? Dict else{throw fail("资料库格式错误")}
                    if let key=lib["storageID"] as? String,let data=try? Data(contentsOf:progressFile),
                       let state=try? JSONSerialization.jsonObject(with:data) as? Dict,state["storageID"] as? String==key,
                       state["docs"] is [Dict] { for (k,v) in state where k != "notes" {lib[k]=v} }
                    if var docs = lib["docs"] as? [Dict] {
                        var upgraded = false
                        for i in docs.indices {
                            if (docs[i]["kind"] as? String) == "html",
                               let docId = docs[i]["id"] as? String,
                               let docURL = try? source(docId),
                               let mapped = try? Data(contentsOf: docURL, options: .mappedIfSafe),
                               ListeningPack.isListeningPack(mapped) {
                                docs[i]["kind"] = "audio"
                                upgraded = true
                            }
                        }
                        if upgraded { lib["docs"] = docs }
                    }
                    let snap=root.appendingPathComponent("上次打开时的记录.json")
                    let original=root.appendingPathComponent("升级前的记录.json")
                    if !fm.fileExists(atPath:original.path){try bytes.write(to:original,options:.atomic)}
                    try JSONSerialization.data(withJSONObject:lib).write(to:snap,options:.atomic)
                    storage.async { [weak self] in self?.syncPerDocNotePacks(lib) }
                    replyHandler(lib,nil)
                } else {
                    let docs: [Dict] = []
                    replyHandler(["docs":docs,"notes":[]],nil)
                }
            case "save","progress":
                guard let data=m["data"] as? Dict else {throw fail("保存内容无效")}
                storage.async { [weak self] in
                    do {
                        try JSONSerialization.data(withJSONObject:data).write(to:cmd=="progress" ? progressFile:store,options:.atomic)
                        if cmd == "save" { self?.syncPerDocNotePacks(data) }
                        DispatchQueue.main.async{replyHandler(true,nil)}
                    }catch{DispatchQueue.main.async{replyHandler(nil,error.localizedDescription)}}
                }
            case "docPaths":
                let srcURL=try source(id)
                let noteURL=notesDir.appendingPathComponent(id+".json")
                let editable = id != manifest[names[1]]
                storage.async { [weak self] in
                    if let self=self, !fm.fileExists(atPath:noteURL.path),
                       let raw=try? Data(contentsOf:store),
                       let lib=try? JSONSerialization.jsonObject(with:raw) as? Dict {
                        self.syncPerDocNotePacks(lib, onlyDocID:id)
                    }
                    DispatchQueue.main.async {
                        replyHandler([
                            "source": srcURL.path,
                            "notes": noteURL.path,
                            "shotsDir": shots.path,
                            "inboxDir": inboxDir.path,
                            "editable": editable
                        ], nil)
                    }
                }
            case "pollInbox":
                let docs=(m["docs"] as? [Dict]) ?? []
                storage.async { [weak self] in
                    let packs=self?.drainAiInbox(docs:docs) ?? []
                    DispatchQueue.main.async { replyHandler(packs, nil) }
                }
            case "revealFile":
                let srcURL=try source(id)
                guard fm.fileExists(atPath:srcURL.path) else { throw fail("找不到原文件") }
                #if !VERIFY
                NSWorkspace.shared.activateFileViewerSelecting([srcURL])
                #endif
                replyHandler(true,nil)
            case "watchHTML":
                if id.isEmpty { stopWatchingHTML() } else { watchHTML(id:id) }
                replyHandler(true,nil)
            case "track":
                guard id.range(of:"^[0-9]+-[0-9]+$",options:.regularExpression) != nil else{throw fail("录音编号无效")}
                let docId = m["doc"] as? String ?? ""
                let isCustom = !docId.isEmpty && docId != manifest[names[1]]
                let customURL: URL? = isCustom ? try source(docId) : nil
                storage.async { [weak self] in
                    do {
                        guard let self = self else { return }
                        let trackURL: URL
                        let range: [Int]
                        if let u = customURL {
                            if self.dynamicTracks[docId] == nil {
                                let mapped = try Data(contentsOf: u, options: .mappedIfSafe)
                                if let prepared = ListeningPack.prepare(mapped) {
                                    self.dynamicTracks[docId] = prepared.tracks
                                }
                            }
                            guard let r = self.dynamicTracks[docId]?[id], r.count == 2 else { throw fail("该录音没有索引") }
                            trackURL = u; range = r
                        } else {
                            guard let r = self.offsets[id], r.count == 2 else { throw fail("该录音没有索引") }
                            trackURL = res.appendingPathComponent("Books/"+names[1]); range = r
                        }
                        let file=try FileHandle(forReadingFrom:trackURL)
                        defer {try? file.close()}
                        try file.seek(toOffset:UInt64(range[0]))
                        guard let bytes=try file.read(upToCount:range[1]),bytes.count==range[1],let base64=String(data:bytes,encoding:.ascii) else{throw fail("录音片段不完整")}
                        let str="data:audio/mpeg;base64,"+base64
                        DispatchQueue.main.async{replyHandler(str,nil)}
                    }catch{DispatchQueue.main.async{replyHandler(nil,error.localizedDescription)}}
                }
            case "html":
                let audio=id==manifest[names[1]]
                let url=audio ? res.appendingPathComponent("listening.html") : try source(id)
                let attrs = try? fm.attributesOfItem(atPath: url.path)
                let mtime = (attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                let fsize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                let cacheKey = "\(id):\(Int64(mtime * 1000)):\(fsize)" as NSString
                if let cached=htmlCache.object(forKey:cacheKey){replyHandler(cached as String,nil);return}
                storage.async { [weak self] in
                    do {
                        let bytes=try Data(contentsOf:url,options:.mappedIfSafe)
                        let html: String
                        if !audio, let prepared = ListeningPack.prepare(bytes) {
                            self?.dynamicTracks[id] = prepared.tracks
                            html = prepared.html
                        } else {
                            guard let raw = String(data:bytes,encoding:.utf8) else { throw fail("资料编码无效（非 UTF-8），请检查文件。") }
                            html = raw
                        }
                        self?.htmlCache.setObject(html as NSString,forKey:cacheKey,cost:html.utf8.count)
                        DispatchQueue.main.async{replyHandler(html,nil)}
                    }catch{DispatchQueue.main.async{replyHandler(nil,error.localizedDescription)}}
                }
            case "replaceFile":
                guard id != manifest[names[1]] else { throw fail("内置听力包不支持原地替换。") }
                let expectedKind = (m["kind"] as? String) ?? "html"
                let panel = NSOpenPanel()
                panel.allowedContentTypes = expectedKind == "pdf"
                    ? [.pdf, docxContentType, pptxContentType]
                    : [.html, mdContentType, .plainText]
                panel.allowsMultipleSelection = false
                panel.message = "选择新版本文件以原地替换（旧版将自动备份，笔记与标注全部保留）"
                panel.beginSheetModal(for: win) { result in
                    guard result == .OK, let url = panel.urls.first else { replyHandler(false, nil); return }
                    let ext = url.pathExtension.lowercased()
                    if ext == "docx" || ext == "pptx" {
                        self.emit("message", ["text": "正在排版新版本文档，请稍候…"])
                    }
                    self.replaceBookFile(id: id, url: url, expectedKind: expectedKind) { res in
                        switch res {
                        case .success(let info): replyHandler(info, nil)
                        case .failure(let err): replyHandler(nil, err.localizedDescription)
                        }
                    }
                }
            case "importPaths":
                guard let rawText = m["text"] as? String else { throw fail("请输入文件路径") }
                let urls = rawText
                    .components(separatedBy: .newlines)
                    .compactMap { normalizePathLine($0) }
                guard !urls.isEmpty else { throw fail("未识别到有效的文件路径") }
                var valid: [URL] = []
                for u in urls {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else {
                        throw fail("找不到文件：\(u.path)")
                    }
                    guard !isDir.boolValue else {
                        throw fail("不能直接导入文件夹，请输入具体文件路径：\(u.lastPathComponent)")
                    }
                    guard Self.supportedImportExts.contains(u.pathExtension.lowercased()) else {
                        throw fail("不支持的文件格式：\(u.lastPathComponent)（支持 HTML、PDF、Word、PPT、Markdown、TXT）")
                    }
                    valid.append(u)
                }
                if valid.contains(where: { ["docx","pptx"].contains($0.pathExtension.lowercased()) }) {
                    self.emit("message", ["text": "正在排版文档，请稍候…"])
                }
                self.importBooks(valid) { res in
                    switch res {
                    case .success(let items): replyHandler(items, nil)
                    case .failure(let err): replyHandler(nil, err.localizedDescription)
                    }
                }
            case "import","old":
                let panel=NSOpenPanel()
                panel.allowedContentTypes=cmd=="old" ? [.json]:[.html,.pdf,docxContentType,pptxContentType,mdContentType,.plainText]
                panel.allowsMultipleSelection=cmd=="import"
                panel.beginSheetModal(for:win){ result in
                    guard result == .OK else {replyHandler(false,nil);return}
                    do {
                        if cmd=="old"{replyHandler(try String(contentsOf:panel.urls[0],encoding:.utf8),nil)}
                        else {
                            let urls=panel.urls
                            if urls.contains(where: { $0.pathExtension.lowercased() == "docx" }) {
                                self.emit("message", ["text": "正在排版 Word 文档，请稍候…"])
                            }
                            self.importBooks(urls) { res in
                                switch res {
                                case .success(let items): replyHandler(items, nil)
                                case .failure(let err): replyHandler(nil, err.localizedDescription)
                                }
                            }
                        }
                    }catch {replyHandler(nil,error.localizedDescription)}
                }
            case "publish":try publish(m,replyHandler)
            case "export":
                let rawName = ((m["name"] as? String) ?? "复习笔记.md").trimmingCharacters(in: .whitespacesAndNewlines)
                let safeName = (rawName as NSString).lastPathComponent
                let finalName = safeName.isEmpty || safeName == "." || safeName == ".." ? "导出文件.txt" : safeName
                let payloadData: Data
                if let b64 = m["base64"] as? String {
                    guard b64.utf8.count <= 36_000_000, let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else {
                        throw fail("导出文件内容无效或过大")
                    }
                    payloadData = decoded
                } else {
                    payloadData = Data((m["text"] as? String ?? "").utf8)
                }
                let panel=NSSavePanel();panel.nameFieldStringValue=finalName
                panel.beginSheetModal(for:win){result in
                    guard result == .OK,let url=panel.url else {replyHandler(false,nil);return}
                    do{try payloadData.write(to:url,options:.atomic);replyHandler(true,nil)}
                    catch{replyHandler(nil,error.localizedDescription)}
                }
            case "copyText":
                guard let text = m["text"] as? String, text.utf8.count <= 524_288 else { throw fail("复制内容无效或过大") }
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(text, forType: .string)
                replyHandler(true, nil)
            case "courseLink":
                guard let raw=m["url"] as? String,let url=URL(string:raw),url.scheme=="https",
                      let host=url.host,["whut.ai-augmented.com","www.maruwa-g.com"].contains(host),
                      url.user==nil,url.password==nil,url.port==nil else{throw fail("无效的课程链接")}
                #if !VERIFY
                guard NSWorkspace.shared.open(url) else{throw fail("无法打开课程链接")}
                #endif
                replyHandler(true,nil)
            case "folder":NSWorkspace.shared.open(root);replyHandler(true,nil)
            #if VERIFY
            case "gestureFixture":
                let mid=CGPoint(x:viewer.bounds.midX,y:viewer.bounds.midY)
                let vertical=m["vertical"] as? Bool == true
                let offsets:[CGFloat]=vertical ? [-30,0,30]:[-80,0,80]
                for (index,delta) in offsets.enumerated(){
                    let local=CGPoint(x:mid.x+(vertical ? 0:delta),y:mid.y+(vertical ? delta:0))
                    let loc=viewer.convert(local,to:nil)
                    let e=NSEvent.mouseEvent(with:[.leftMouseDown,.leftMouseDragged,.leftMouseUp][index],location:loc,modifierFlags:[],timestamp:0,windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
                    guard event(e) else{throw fail("原生工具未收到输入")}
                }
                replyHandler(true,nil)
            case "checkPreset":
                let bar=viewer.bubble
                bar.layoutSubtreeIfNeeded()
                let buttons=bar.arrangedSubviews.compactMap{$0 as? NSButton}.filter{$0.imagePosition == .imageOnly && $0.image != nil}
                guard !bar.isHidden,buttons.count==8,bar.frame.width<=viewer.bounds.width else{throw fail("原生选区菜单未能展开")}
                if let rep=bar.bitmapImageRepForCachingDisplay(in:bar.bounds){
                    bar.cacheDisplay(in:bar.bounds,to:rep)
                    try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"build/presets41.png"))
                }
                buttons[2].performClick(nil);replyHandler(true,nil)
            case "shot":
                web.takeSnapshot(with:nil){image,error in
                    if let t=image?.tiffRepresentation,let b=NSBitmapImageRep(data:t){try? b.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"build/"+id+".png"))}
                    replyHandler(true,nil)
                }
            case "courseFixture":
                guard let path=courseFixture else{throw fail("未选择测试文件")}
                replyHandler(try add(URL(fileURLWithPath:path)),nil)
            case "fixture":replyHandler(try add(URL(fileURLWithPath:"Tests/import.html")),nil)
            #endif
            default:throw fail("不支持此操作")
            }
        } catch {replyHandler(nil,error.localizedDescription)}
    }
}
let app=NSApplication.shared
let shelf=Shelf()
app.delegate=shelf
#if VERIFY
app.setActivationPolicy(.prohibited)
#else
app.setActivationPolicy(.regular)
#endif
app.run()
