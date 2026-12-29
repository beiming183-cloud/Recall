import Cocoa
import PDFKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

// A separate, non-scriptable web view paginates static HTML with WebKit.
final class PrintJob:NSObject,WKNavigationDelegate {
    let page:WKWebView
    var completion:((Result<Data,Error>)->Void)?
    override init(){
        let cfg=WKWebViewConfiguration();cfg.websiteDataStore = .nonPersistent()
        cfg.defaultWebpagePreferences.allowsContentJavaScript=false
        page=WKWebView(frame:NSRect(x:0,y:0,width:720,height:1030),configuration:cfg)
        super.init();page.navigationDelegate=self
    }
    func run(_ html:String, _ done:@escaping(Result<Data,Error>)->Void){
        completion=done;page.loadHTMLString(html,baseURL:nil)
        DispatchQueue.main.asyncAfter(deadline:.now()+55){[weak self] in self?.finish(.failure(fail("排版超时，请尝试导出 HTML")))}
    }
    func finish(_ result:Result<Data,Error>){let cb=completion;completion=nil;cb?(result)}
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error){finish(.failure(error))}
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error){finish(.failure(error))}
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!){
        // Calculate page cuts after fonts settle. Avoid bisecting lines, equations and boxes.
        let layout="""
        await document.fonts.ready
        for(const eq of document.querySelectorAll('.eq')){
          if(eq.clientWidth>0 && eq.scrollWidth>eq.clientWidth)eq.style.fontSize=(parseFloat(getComputedStyle(eq).fontSize)*(eq.clientWidth-3)/eq.scrollWidth)+'px'
        }
        const root=document.documentElement,W=Math.max(720,root.scrollWidth),H=root.scrollHeight,
          span=Math.floor(W*777/531),blocks=[],cuts=[0],range=document.createRange(),tw=document.createTreeWalker(document.body,4)
        for(let n;n=tw.nextNode();){
          if(!n.textContent.trim()||n.parentElement.closest('.katex,style,script'))continue
          range.selectNodeContents(n)
          for(const r of range.getClientRects())if(r.height)blocks.push([Math.floor(r.top),Math.ceil(r.bottom)])
        }
        for(const el of document.querySelectorAll('.eq,.katex,img,svg,figure,tr,.shelf-textbox,.shelf-notebook article')){
          const r=el.getBoundingClientRect();if(r.height&&r.height<span)blocks.push([Math.floor(r.top),Math.ceil(r.bottom)])
        }
        const notes=document.querySelector('.shelf-notebook'),split=notes?Math.floor(notes.getBoundingClientRect().top):0
        for(let y=0;y<H;){
          const cap=Math.min(H,y+span);let end=cap
          if(split>y+60&&split<cap)end=split
          if(end<H)for(let step=0;step<40;step++){
            const prev=end;for(const [a,b] of blocks)if(a<end&&b>end)end=a
            if(prev===end)break
          }
          y=end>y+span*.35||end===H?end:cap;cuts.push(y)
        }
        return [W,...cuts]
        """
        page.callAsyncJavaScript(layout,arguments:[:],in:nil,in:.defaultClient){[self] result in
            guard case .success(let values)=result,let v=values as? [NSNumber],v.count>=3 else{finish(.failure(fail("无法计算文档的分页")));return}
            let width=CGFloat(v[0].doubleValue),cuts=v.dropFirst().map{CGFloat($0.doubleValue)}
            let data=NSMutableData();var box=CGRect(x:0,y:0,width:595,height:841)
            guard let sink=CGDataConsumer(data:data),let out=CGContext(consumer:sink,mediaBox:&box,nil) else{finish(.failure(fail("无法创建 PDF")));return}
            func draw(_ i:Int){
                guard self.completion != nil else{return}
                if i+1==cuts.count {out.closePDF();self.finish(.success(data as Data));return}
                let cfg=WKPDFConfiguration();cfg.rect=CGRect(x:0,y:cuts[i],width:width,height:cuts[i+1]-cuts[i])
                self.page.createPDF(configuration:cfg){result in
                    guard case .success(let bytes)=result,let provider=CGDataProvider(data:bytes as CFData),let pdf=CGPDFDocument(provider),let part=pdf.page(at:1) else{self.finish(.failure(fail("无法导出第 \(i+1) 页")));return}
                    let size=part.getBoxRect(.mediaBox),ratio=531/size.width
                    out.beginPDFPage(nil);out.saveGState();out.translateBy(x:32,y:809-size.height*ratio);out.scaleBy(x:ratio,y:ratio)
                    out.clip(to:size);out.drawPDFPage(part);out.restoreGState();out.endPDFPage();draw(i+1)
                }
            }
            draw(0)
        }
    }
}

extension Shelf {
    func publish(_ m:Dict,_ reply:@escaping(Any?,String?)->Void)throws{
        guard let ext=m["format"] as? String,["pdf","html","md","json"].contains(ext),let html=m["text"] as? String else{throw fail("无效的导出格式")}
        let name=((m["name"] as? String ?? "复习笔记."+ext) as NSString).lastPathComponent
        var original:Data?
        if let id=m["id"] as? String,!id.isEmpty {
            guard id==viewer.docID,let bytes=viewer.document?.dataRepresentation() else{throw fail("请重新打开文档再导出")}
            original=bytes
        }
        func write(_ url:URL){
            let path=url.resolvingSymlinksInPath().standardizedFileURL.path
            guard !path.hasPrefix(root.resolvingSymlinksInPath().path+"/") else{reply(nil,"请将导出文件保存在资料库以外");return}
            func store(_ bytes:Data){
                do {try bytes.write(to:url,options:.atomic);reply(true,nil)}catch{reply(nil,error.localizedDescription)}
            }
            if ext != "pdf" {
                var text=html
                if let bytes=original {
                    let embed="<object type=\"application/pdf\" style=\"display:block;width:100%;height:92vh;border:0\" data=\"data:application/pdf;base64,"+bytes.base64EncodedString()+"\">请用支持内嵌 PDF 的浏览器打开此文件。</object>"
                    text=html.replacingOccurrences(of:"<body>",with:"<body>"+embed)
                }
                store(Data(text.utf8));return
            }
            if let bytes=original,m["includeNotes"] as? Bool != true {store(bytes);return}
            let job=PrintJob()
            job.run(html){[job] result in
                _=job
                do {
                    let appendix=try result.get()
                    guard let bytes=original else{store(appendix);return}
                    guard let pdf=PDFDocument(data:bytes),let notes=PDFDocument(data:appendix) else{throw fail("不能添加笔记页")}
                    for i in 0..<notes.pageCount {if let p=notes.page(at:i){pdf.insert(p,at:pdf.pageCount)}}
                    guard let data=pdf.dataRepresentation() else{throw fail("无法写入 PDF")};store(data)
                } catch {reply(nil,error.localizedDescription)}
            }
        }
        #if VERIFY
        let dir=root.deletingLastPathComponent().appendingPathComponent("export-tests")
        try fm.createDirectory(at:dir,withIntermediateDirectories:true);write(dir.appendingPathComponent(name))
        #else
        let panel=NSSavePanel();panel.allowedContentTypes=[ext=="pdf" ? .pdf:ext=="html" ? .html:UTType(filenameExtension:"md") ?? .plainText]
        panel.nameFieldStringValue=name
        panel.beginSheetModal(for:win){response in
            guard response == .OK,let url=panel.url else{reply(false,nil);return}
            write(url)
        }
        #endif
    }
}
