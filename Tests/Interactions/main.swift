import Cocoa
import PDFKit
setbuf(stdout,nil)
typealias Dict = [String:Any]
func fail(_ s:String)->NSError{NSError(domain:s,code:1)}
func source(_ id:String)throws->URL { URL(fileURLWithPath:"Books/高级英语听力题册.pdf") }
let app=NSApplication.shared
app.setActivationPolicy(.prohibited)
let host=NSView(frame:NSRect(x:0,y:0,width:1000,height:800))
let win=StudyWindow(contentRect:host.frame,styleMask:[.borderless],backing:.buffered,defer:false)
win.contentView=host
let v=StudyPDF(frame:host.bounds); host.addSubview(v); v.setup()
_=try v.command(["id":"audit","op":"open","x":0,"y":0,"w":1000,"h":800,"pos":["fit":"page"]])
let p=v.document!.page(at:0)!
var events=[String]()
v.send={kind,payload in events.append(kind)}
func event(_ type:NSEvent.EventType, _ x:CGFloat, _ y:CGFloat)->NSEvent {
 let at=v.convert(v.convert(CGPoint(x:x,y:y),from:v.document!.page(at:0)!),to:nil)
 return NSEvent.mouseEvent(with:type, location:at, modifierFlags:[], timestamp:0,windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
}
var failures=0
func check(_ ok:Bool,_ s:String){print(ok ? "PASS":"FAIL",s);if !ok { failures+=1 }}
v.render([["id":"q","style":"symbol","symbol":"？","text":"？","frame":["x":120,"y":450],"num":1,"pagePoint":true],["id":"s","style":"symbol","symbol":"易错","symbolSize":32,"symbolColor":2,"text":"","frame":["x":200,"y":450],"num":1,"pagePoint":true]])
let bigMark=v.regions[0].1
let mark=v.regions[1].1
check(mark.color.alphaComponent==0,"symbol background should be clear, actual \(mark.color) \(mark.bounds)")
check(bigMark.bounds.width>50 && bigMark.bounds.height>=50,"32pt multi-char symbol expands bounds without clipping, actual \(bigMark.bounds)")
let oldW=mark.bounds.width, oldH=mark.bounds.height
v.scaleFactor=2.5;v.layoutDocumentView()
check(mark.bounds.width==oldW && mark.bounds.height==oldH,"symbol keeps fixed bounds at 2.5x zoom, actual \(mark.bounds)")
v.scaleFactor=0.5;v.layoutDocumentView()
check(mark.bounds.width==oldW && mark.bounds.height==oldH,"symbol keeps fixed bounds at 0.5x zoom, actual \(mark.bounds)")
v.scaleFactor=4.0;v.layoutDocumentView()
check(mark.bounds.width==oldW && mark.bounds.height==oldH,"symbol keeps fixed bounds at 4.0x zoom, actual \(mark.bounds)")
v.fit("page");v.go(to:p);v.layoutDocumentView()
// Ink width and alpha persist into PDFAnnotation
v.render([["id":"thick","style":"ink","num":1,"color":4,"width":10,"alpha":0.4,"stroke":[["x":100,"y":300],["x":240,"y":300]]]])
let thickInk=v.regions[0].1
check(thickInk.border?.lineWidth==10 && abs(thickInk.color.alphaComponent-0.4)<0.05,"ink keeps width=10 and alpha=0.4, got \(String(describing: thickInk.border?.lineWidth)) \(thickInk.color.alphaComponent)")
// Option box selection persists boxLayer above scrollView and tracks zoom until cleared
v.cacheDisplay(in:v.bounds,to:v.bitmapImageRepForCachingDisplay(in:v.bounds)!)
let boxStart=v.convert(CGPoint(x:120,y:400),from:p)
check(v.beginBoxSelection(at:boxStart),"beginBoxSelection starts on page")
v.mouseDragged(with:event(.leftMouseDragged,280,450))
v.mouseUp(with:event(.leftMouseUp,280,450))
v.layout()
check(v.boxLayer.path != nil,"boxLayer stays visible after drag before color pick")
if let layers=v.layer?.sublayers, let bi=layers.firstIndex(of:v.boxLayer), let ci=layers.firstIndex(where:{$0 === v.scroll?.layer}) {
 check(bi>ci && v.boxLayer.zPosition>0 && (v.bubble.layer?.zPosition ?? 0) > v.boxLayer.zPosition,"boxLayer stays strictly above PDFScrollView and below bubble, indices \(bi) vs \(ci) z=\(v.boxLayer.zPosition) bubbleZ=\(v.bubble.layer?.zPosition ?? -1)")
} else { check(false,"boxLayer ordering not inspectable") }
let boxBeforeScroll=v.boxLayer.path?.boundingBox ?? .null
v.zoom(1.5)
let boxAfterZoom=v.boxLayer.path?.boundingBox ?? .null
check(!boxAfterZoom.isNull && abs(boxAfterZoom.width-boxBeforeScroll.width)>10,"boxLayer tracks zoom: \(boxBeforeScroll) -> \(boxAfterZoom)")
v.fit("page");v.go(to:p);v.layoutDocumentView()
_ = try v.command(["id":"audit","op":"clear"])
check(v.boxLayer.path == nil,"clear removes boxLayer")
v.render([["id":"A","style":"highlight","parts":[["num":1,"x":90,"y":400,"w":200,"h":30]]]])
v.mouseDown(with:event(.leftMouseDown,120,415)); check(!events.contains("hit"),"highlight should not fire hit before dragging; actual \(events)")
v.render([]);events=[];v.styleMode="ink"
func shot()->Data { let r=v.bitmapImageRepForCachingDisplay(in:v.bounds)!;v.cacheDisplay(in:v.bounds,to:r);return r.representation(using:.png,properties:[:])! }
let penAt=v.convert(CGPoint(x:100,y:400),from:p)
let initial=shot();v.mouseDown(with:event(.leftMouseDown,100,400));v.mouseDragged(with:event(.leftMouseDragged,180,410));v.mouseDragged(with:event(.leftMouseDragged,230,440));let during=shot();check(initial != during,"pixels change during pen drag, samples=\(v.inkPoints.count) penAt=\(penAt) bounds=\(v.bounds) before mouse-up")
v.mouseUp(with:event(.leftMouseUp,240,450));check(events.contains("placeInk"),"pen commits on mouse-up")
v.render([["id":"ink","style":"ink","num":1,"stroke":[["x":100,"y":400],["x":240,"y":450]]]])
events=[];v.styleMode="erase";v.mouseDown(with:event(.leftMouseDown,380,150));check(!events.contains("hit"),"eraser far away should miss; actual \(events), annotation bounds \(v.regions[0].1.bounds)")
// Drag-to-erase across highlight and symbol emits targets during move phase
var eraseTargets=Set<String>()
v.send={kind,payload in
 events.append(kind)
 if kind=="erasePoint",let ts=payload["targets"] as? [String] {eraseTargets.formUnion(ts)}
}
v.render([["id":"hl1","style":"highlight","parts":[["num":1,"x":90,"y":400,"w":200,"h":30]]],["id":"sym1","style":"symbol","symbol":"？","text":"？","frame":["x":320,"y":415],"num":1,"pagePoint":true]])
v.mouseDown(with:event(.leftMouseDown,50,415))
v.mouseDragged(with:event(.leftMouseDragged,200,415))
v.mouseDragged(with:event(.leftMouseDragged,350,415))
v.mouseUp(with:event(.leftMouseUp,360,415))
check(eraseTargets.contains("hl1") && eraseTargets.contains("sym1"),"drag-to-erase collects highlight and symbol targets: \(eraseTargets)")
v.send={kind,payload in events.append(kind)}

v.cancelGesture();v.styleMode="select";events=[]
// A visible box centred at (0.5, 0.25) from the top left must pick the
// same marker after rotation, not just produce a bitmap of the right size.
do {
 let surface=StudyPDF(frame:host.bounds)
 surface.displayBox = .cropBox
 let box:Dict=["x":0.25,"y":0.125,"w":0.5,"h":0.25]
 for (rotation,marker) in [(0,CGPoint(x:288,y:672)), (90,CGPoint(x:144,y:448)),
                            (180,CGPoint(x:288,y:224)), (270,CGPoint(x:432,y:448))] {
  let data=NSMutableData()
  var media=CGRect(x:0,y:0,width:576,height:896)
  let gc=CGContext(consumer:CGDataConsumer(data:data as CFMutableData)!,mediaBox:&media,nil)!
  gc.beginPDFPage(nil)
  gc.setFillColor(CGColor(red:0,green:1,blue:0,alpha:1))
  gc.fill(CGRect(x:marker.x-20,y:marker.y-20,width:40,height:40))
  gc.endPDFPage();gc.closePDF()
  let doc=PDFDocument(data:data as Data)!, page=doc.page(at:0)!
  page.rotation=rotation
  surface.document=doc
  let bytes=try surface.cropPageBox(["num":1,"box":box])
  guard let image=NSBitmapImageRep(data:bytes) else { check(false,"decode crop");continue }
  let landscape=rotation % 180 == 90
  check(abs(image.pixelsWide - (landscape ? 1344 : 864)) <= 1 && abs(image.pixelsHigh - (landscape ? 432 : 672)) <= 1,
        "crop dimensions at \(rotation) degrees")
  let center=image.colorAt(x:image.pixelsWide/2,y:image.pixelsHigh/2)?.usingColorSpace(.deviceRGB)
  check((center?.greenComponent ?? 0)>0.8 && (center?.redComponent ?? 1)<0.2,"visible marker at \(rotation) degrees")
  let region=try renderPDFBox(box,on:page,displayBox:.cropBox).pageCrop
  check(abs(region.midX-marker.x)<0.01 && abs(region.midY-marker.y)<0.01,"caption region at \(rotation) degrees")
 }
}

let data=NSMutableData();var media=CGRect(x:0,y:0,width:510,height:768)
let gc=CGContext(consumer:CGDataConsumer(data:data as CFMutableData)!,mediaBox:&media,nil)!
gc.beginPDFPage(nil);NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:gc,flipped:false)
("The nearest neighbor in the lattice" as NSString).draw(at:CGPoint(x:50,y:430),withAttributes:[.font:NSFont.systemFont(ofSize:22)])
NSGraphicsContext.restoreGraphicsState();gc.endPDFPage();gc.closePDF()
let sample=PDFDocument(data:data as Data)!, textPage=sample.page(at:0)!
let original=v.document!;v.document=sample;v.fit("page");v.go(to:textPage);v.layoutDocumentView()
let visibleText=(textPage.string ?? "") as NSString
print("characters",visibleText.length)
if let range=(textPage.string ?? "").range(of:"[A-Za-z]{5,}",options:.regularExpression),let text=textPage.string {
 let word=String(text[range]), span=NSRange(range,in:text)
 let wordBounds=textPage.selection(for:span)!.bounds(for:textPage)
 let area=wordBounds.insetBy(dx:-50,dy:-3)
 v.render([["id":"outer","style":"highlight","parts":[["num":1,"x":area.minX,"y":area.minY,"w":area.width,"h":area.height] as Dict]]])
 let point=v.convert(CGPoint(x:wordBounds.minX+1,y:wordBounds.midY),from:textPage)
 print("testing start",point,area,v.regions.count,v.page(for:point,nearest:false)===textPage)
 guard v.beginMarkedSelection(point,clicks:1) else {print("no highlight hit");exit(2)}
 v.mouseDragged(with:event(.leftMouseDragged,wordBounds.maxX-1,wordBounds.midY))
 v.mouseUp(with:event(.leftMouseUp,wordBounds.maxX-1,wordBounds.midY))
 print("Drag selected",v.currentSelection?.string ?? "-",word)
 check(v.currentSelection?.string==word && !events.contains("hit"),"drag from existing PDF annotation selects text")
} else { check(false,"no text fixture") }
// Multi-line CJK PDF marked selection drift regression
let cjkData=NSMutableData();var cjkMedia=CGRect(x:0,y:0,width:595,height:842)
let cjkGC=CGContext(consumer:CGDataConsumer(data:cjkData as CFMutableData)!,mediaBox:&cjkMedia,nil)!
cjkGC.beginPDFPage(nil);NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:cjkGC,flipped:false)
let cjkFont=NSFont(name:"Songti SC",size:14) ?? NSFont.systemFont(ofSize:14)
let cjkLines=[
 "18. 色心--晶体内能够吸收可见光的点缺陷，束缚电子。",
 "19. 近邻近似--在晶格振动中，只考虑最近邻的原子间的相互作用。",
 "20. 爱因斯坦模型：在晶格振动中，假设所有原子独立地以相同频率振动。"
]
for (idx,line) in cjkLines.enumerated() {
 (line as NSString).draw(at:CGPoint(x:50,y:600-CGFloat(idx)*26),withAttributes:[.font:cjkFont])
}
NSGraphicsContext.restoreGraphicsState();cjkGC.endPDFPage();cjkGC.closePDF()
let cjkDoc=PDFDocument(data:cjkData as Data)!, cjkPage=cjkDoc.page(at:0)!
v.render([]);v.document=cjkDoc;v.fit("page");v.go(to:cjkPage);v.layoutDocumentView()
let cjkStr=(cjkPage.string ?? "") as NSString
let hitPos=cjkStr.range(of:"独")
let targetRange = hitPos.location != NSNotFound ? NSRange(location:hitPos.location,length:2) : hitPos
if targetRange.location != NSNotFound {
 let expected=cjkStr.substring(with:targetRange)
 let tb=cjkPage.selection(for:targetRange)!.bounds(for:cjkPage)
 let hl=tb.insetBy(dx:-40,dy:-2)
 v.render([["id":"cjk-outer","style":"highlight","parts":[["num":1,"x":hl.minX,"y":hl.minY,"w":hl.width,"h":hl.height] as Dict]]])
 events=[]
 let pL=v.convert(CGPoint(x:tb.minX+1,y:tb.midY),from:cjkPage)
 guard v.beginMarkedSelection(pL,clicks:1) else {print("no cjk highlight hit");exit(2)}
 v.mouseDragged(with:event(.leftMouseDragged,tb.maxX-1,tb.midY))
 v.mouseUp(with:event(.leftMouseUp,tb.maxX-1,tb.midY))
 check(v.currentSelection?.string==expected && !events.contains("hit"),"CJK L->R drag selects \(expected), got \(v.currentSelection?.string ?? "nil")")
 // Reverse R->L drag
 let pR=v.convert(CGPoint(x:tb.maxX-1,y:tb.midY),from:cjkPage)
 guard v.beginMarkedSelection(pR,clicks:1) else {print("no cjk highlight hit reverse");exit(2)}
 v.mouseDragged(with:event(.leftMouseDragged,tb.minX+1,tb.midY))
 v.mouseUp(with:event(.leftMouseUp,tb.minX+1,tb.midY))
 check(v.currentSelection?.string==expected,"CJK R->L drag selects \(expected), got \(v.currentSelection?.string ?? "nil")")
 // Double-click inside highlight must stay on target line/bounds
 let pMid=v.convert(CGPoint(x:tb.midX,y:tb.midY),from:cjkPage)
 guard v.beginMarkedSelection(pMid,clicks:2) else {print("no cjk double click");exit(2)}
 let dblBounds=v.currentSelection?.bounds(for:cjkPage) ?? .zero
 check(dblBounds.insetBy(dx:-6,dy:-6).contains(CGPoint(x:tb.midX,y:tb.midY)),"CJK double-click stays near click, got \(v.currentSelection?.string ?? "nil") \(dblBounds)")
 // Same-page drag emits selection immediately on mouseUp without waiting for 12ms timer
 events=[]
 guard v.beginMarkedSelection(pL,clicks:1) else {print("no cjk immediate test hit");exit(2)}
 v.mouseDragged(with:event(.leftMouseDragged,tb.maxX-1,tb.midY))
 v.mouseUp(with:event(.leftMouseUp,tb.maxX-1,tb.midY))
 check(events.contains("selection"),"mouseUp emits selection immediately without timer: \(events)")
 // flushSelectionIfNeeded emits pending selection when bubble is hidden
 check(v.bubble.isHidden && v.hasActiveSelection,"hasActiveSelection stays true while bubble is hidden")
 events=[]
 let testSel=cjkPage.selection(for:targetRange)!
 v.setCurrentSelection(testSel,animate:false)
 v.flushSelectionIfNeeded()
 check(events.contains("selection"),"flushSelectionIfNeeded emits selection immediately: \(events)")
 // Atomic append with clear & replace
 events=[]
 let note1:Dict=["id":"atom1","style":"highlight","color":0,"parts":[["num":1,"x":hl.minX,"y":hl.minY,"w":hl.width,"h":hl.height] as Dict]]
 _=try v.command(["id":"audit","op":"append","note":note1,"clear":true])
 check(v.currentSelection == nil && v.regions.contains(where:{$0.2=="atom1"}),"atomic append adds note and clears selection")
 let note1Recolor:Dict=["id":"atom1","style":"highlight","color":4,"parts":[["num":1,"x":hl.minX,"y":hl.minY,"w":hl.width,"h":hl.height] as Dict]]
 _=try v.command(["id":"audit","op":"append","note":note1Recolor,"replace":"atom1","clear":true])
 check(v.regions.filter({$0.2=="atom1"}).count == 1,"atomic append replace swaps existing highlight without duplicate")
 // Unmarked text double-click word & triple-click whole visual line + multi-line bubble non-occlusion
 v.render([]); events=[]
 check(v.beginMarkedSelection(pMid,clicks:2) && events.contains("selection"),"double-click on unmarked CJK text selects token and emits selection")
 events=[]
 check(v.beginMarkedSelection(pMid,clicks:3) && events.contains("selection"),"triple-click on unmarked CJK text selects visual row")
 let rowQuote=(v.selectedMark()?["quote"] as? String) ?? ""
 check(rowQuote.contains("爱因斯坦模型") && rowQuote.contains("相同频率振动"),"triple-click visual row covers full line, got \(rowQuote)")
 let fullSel=cjkPage.selection(for:NSRange(location:0,length:cjkStr.length))!
 v.setCurrentSelection(fullSel,animate:false)
 v.showMenu(v.selectedMark()!,color:0)
 let selViewRect=v.convert(fullSel.bounds(for:cjkPage),from:cjkPage)
 check(!v.bubble.isHidden && (v.bubble.frame.minY >= selViewRect.maxY - 2 || v.bubble.frame.maxY <= selViewRect.minY + 2),"multi-line bubble placed outside selection bounds: bubble=\(v.bubble.frame) sel=\(selViewRect)")
 v.bubble.isHidden=true; v.clearSelection()
} else {
 check(false,"CJK fixture missing 独立 in extracted string: \(cjkStr)")
}
v.render([]);v.document=original;v.go(to:p);v.layoutDocumentView()
// Multi-match PDF find: forward step, reverse step, no orange/yellow paint or selection bubble, clear
events=[]
let find1 = (try v.command(["id":"audit","op":"find","value":"the","reverse":false]) as? Dict)?["match"] as? Dict ?? [:]
let total1 = find1["total"] as? Int ?? 0
let pos1 = v.currentSelection?.pages.first.map { v.currentSelection!.bounds(for: $0) } ?? .zero
let find2 = (try v.command(["id":"audit","op":"find","value":"the","reverse":false]) as? Dict)?["match"] as? Dict ?? [:]
let pos2 = v.currentSelection?.pages.first.map { v.currentSelection!.bounds(for: $0) } ?? .zero
let find3 = (try v.command(["id":"audit","op":"find","value":"the","reverse":false]) as? Dict)?["match"] as? Dict ?? [:]
let pos3 = v.currentSelection?.pages.first.map { v.currentSelection!.bounds(for: $0) } ?? .zero
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
check(total1 >= 3 && (find1["index"] as? Int) == 1 && (find2["index"] as? Int) == 2 && (find3["index"] as? Int) == 3, "find forward advances 1->2->3 (total=\(total1), got \(find1["index"] ?? -1),\(find2["index"] ?? -1),\(find3["index"] ?? -1))")
check(v.highlightedSelections == nil, "find does not paint highlightedSelections blocks")
check(!events.contains("selection") && v.bubble.isHidden, "find suppresses selection bubble: \(events)")
check(pos1 != pos2 && pos2 != pos3, "find moves currentSelection between matches")
let findBack = (try v.command(["id":"audit","op":"find","value":"the","reverse":true]) as? Dict)?["match"] as? Dict ?? [:]
check((findBack["index"] as? Int) == 2, "find reverse returns to 2, got \(findBack["index"] ?? -1)")
let findClear = (try v.command(["id":"audit","op":"find","value":""]) as? Dict)?["match"] as? Dict ?? [:]
check(v.currentSelection == nil && v.highlightedSelections == nil && (findClear["total"] as? Int) == 0, "find empty string clears selection and resets total")
// Navigation key passthrough (PageDown = 121, Home = 115)
let navDown = (try v.command(["id":"audit","op":"navKey","keyCode":121,"shift":false]) as? Dict) ?? [:]
check((navDown["num"] as? Int ?? 1) >= 2, "navKey PageDown advances page from 1, got \(navDown["num"] ?? -1)")
let navHome = (try v.command(["id":"audit","op":"navKey","keyCode":115,"shift":false]) as? Dict) ?? [:]
check((navHome["num"] as? Int) == 1, "navKey Home returns to page 1, got \(navHome["num"] ?? -1)")
let mathParts:[Dict]=[
 ["num":1,"x":100,"y":400,"w":40,"h":16],
 ["num":1,"x":112,"y":395,"w":12,"h":10],
 ["num":1,"x":140,"y":400,"w":55,"h":16],
 ["num":1,"x":170,"y":411,"w":42,"h":10],
 ["num":1,"x":212,"y":400,"w":48,"h":16]
]
v.render([["id":"math-eq","style":"highlight","color":4,"parts":mathParts]])
let mathRegions=v.regions.filter{$0.2 == "math-eq"}
check(mathRegions.count == 1,"math superscript/subscript fragments merge into 1 band, got \(mathRegions.count)")
let twoLines:[Dict]=[
 ["num":1,"x":100,"y":450,"w":180,"h":20],
 ["num":1,"x":100,"y":431,"w":160,"h":20]
]
v.render([["id":"two-lines","style":"highlight","color":0,"parts":twoLines]])
let lineRegions=v.regions.filter{$0.2 == "two-lines"}
check(lineRegions.count == 2 && !lineRegions[0].1.bounds.intersects(lineRegions[1].1.bounds),"adjacent text lines stay separate, got \(lineRegions.count)")
// Tightly-spaced mixed-height CJK/Latin lines (e.g. PPT slides: 40pt Latin+CJK line grazing 27.9pt CJK line) must never fuse into one giant rect.
let mixedTightLines:[Dict]=[
 ["num":1,"x":146,"y":219.7,"w":527.1,"h":40.0],
 ["num":1,"x":34.2,"y":192.7,"w":112.0,"h":27.9]
]
v.render([["id":"mixed-tight","style":"highlight","color":4,"parts":mixedTightLines]])
let mixedRegions=v.regions.filter{$0.2 == "mixed-tight"}
check(mixedRegions.count == 2,"tight mixed-height adjacent lines stay separate, got \(mixedRegions.count)")
v.go(to:p);v.layoutDocumentView()
let line:Dict=["id":"s1","num":1,"style":"ink","color":4,"stroke":[["x":120,"y":400],["x":290,"y":400]]]
v.render([line,["id":"symbol","num":1,"style":"symbol","symbol":"？","frame":["x":200,"y":470],"text":"？"]])
func checkPDF(_ page:PDFPage,_ name:String){
 let img=page.thumbnail(of:NSSize(width:1016,height:1536),for:.cropBox)
 let b=NSBitmapImageRep(data:img.tiffRepresentation!)!
 try? b.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/"+name+".png"))
 var count=0
 for y in 726...747 {for x in 241...575 {if let color=b.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB),color.redComponent-color.greenComponent>0.35 {count+=1}}}
 check(count>300,"red line visible where drawn in \(name): \(count)")
}
checkPDF(p,"live-043")
if let bytes=v.document?.dataRepresentation(),let doc=PDFDocument(data:bytes),let page=doc.page(at:0){checkPDF(page,"export-043")}
if let cropped=try? v.cropPageBox(["num":1,"box":["x":0.12,"y":0.15,"w":0.45,"h":0.22]]),
   let cropRep=NSBitmapImageRep(data:cropped){
 check(cropped.count>200 && cropRep.pixelsWide>100 && cropRep.pixelsHigh>50,"cropPageBox renders crisp PNG crop (\(cropRep.pixelsWide)x\(cropRep.pixelsHigh))")
 check(v.regions.allSatisfy{$0.1.shouldDisplay},"cropPageBox restores annotation visibility")
}else{
 check(false,"cropPageBox failed to produce PNG bitmap")
}
// Paper two-column search order, [12] citation jump & return stack, Fig caption auto-detect, cloze & theme
let paperData=NSMutableData();var paperMedia=CGRect(x:0,y:0,width:612,height:792)
let paperGC=CGContext(consumer:CGDataConsumer(data:paperData as CFMutableData)!,mediaBox:&paperMedia,nil)!
let paperFont=NSFont.systemFont(ofSize:10.5)
paperGC.beginPDFPage(nil);NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:paperGC,flipped:false)
("Lattice Dynamics and Phonon Dispersion in Diatomic Crystals" as NSString).draw(at:CGPoint(x:92,y:736),withAttributes:[.font:NSFont.boldSystemFont(ofSize:14)])
let leftRows=[
 "Phonon modes in lattices [12] govern heat.",
 "Acoustic branches vanish near zone center.",
 "Optical modes split by ionic mass ratio.",
 "Anharmonicity limits thermal transport.",
 "Umklapp scattering relaxes crystal momentum."
]
let rightRows=[
 "Neutron scattering confirms the dispersion.",
 "Born-von Karman rules quantize wavevectors.",
 "Group velocity vanishes at zone boundaries.",
 "Heat capacity reaches Dulong-Petit limit.",
 "Isotope disorder adds Rayleigh scattering."
]
for idx in 0..<leftRows.count {
 let yPos=CGFloat(680 - idx*22)
 (leftRows[idx] as NSString).draw(at:CGPoint(x:42,y:yPos),withAttributes:[.font:paperFont])
 (rightRows[idx] as NSString).draw(at:CGPoint(x:324,y:yPos),withAttributes:[.font:paperFont])
}
("Fig. 3. Acoustic and optical phonon dispersion curves." as NSString).draw(at:CGPoint(x:42,y:320),withAttributes:[.font:paperFont])
NSGraphicsContext.restoreGraphicsState();paperGC.endPDFPage()
paperGC.beginPDFPage(nil);NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:paperGC,flipped:false)
("References" as NSString).draw(at:CGPoint(x:42,y:720),withAttributes:[.font:NSFont.boldSystemFont(ofSize:14)])
("[12] M. Born and K. Huang, Dynamical Theory of Crystal Lattices (1954)." as NSString).draw(at:CGPoint(x:42,y:688),withAttributes:[.font:paperFont])
NSGraphicsContext.restoreGraphicsState();paperGC.endPDFPage();paperGC.closePDF()
let paperDoc=PDFDocument(data:paperData as Data)!, paperP1=paperDoc.page(at:0)!
v.render([]);v.document=paperDoc;v.fit("page");v.go(to:paperP1);v.layoutDocumentView()
// Search term appearing in left row 1 (y=680), right row 1 (y=680), left row 3 (y=632)
// Wait: "dispersion" appears in leftRows[0] (x=42,y=680), rightRows[0] (x=326,y=680), and Fig. 3 (x=42,y=320)!
// Even better: "scattering" appears in leftRows[4] (x=42, y=584), rightRows[0] (x=326, y=680), rightRows[4] (x=326, y=584)!
// In naive Y-descending order, rightRows[0] (y=680) would come BEFORE leftRows[4] (y=584).
// In two-column order, leftRows[4] (x<mid) MUST come first, followed by rightRows[0] and rightRows[4]!
_ = try v.command(["id":"audit","op":"find","value":""])
_ = try v.command(["id":"audit","op":"find","value":"scattering","reverse":false])
let hitCol1 = v.currentSelection?.bounds(for:paperP1) ?? .zero
_ = try v.command(["id":"audit","op":"find","value":"scattering","reverse":false])
let hitCol2 = v.currentSelection?.bounds(for:paperP1) ?? .zero
check(hitCol1.minX < 280 && hitCol2.minX > 300 && hitCol1.midY < hitCol2.midY,
      "two-column find traverses left column before higher-Y right column: first=\(hitCol1) second=\(hitCol2)")
_ = try v.command(["id":"audit","op":"find","value":""])
// Figure caption auto-detection below cropped figure box
let detectedCap = v.detectBoxCaption(on:paperP1, pageBox:CGRect(x:42,y:345,width:220,height:110))
check(detectedCap?.hasPrefix("Fig. 3.") == true, "detectBoxCaption extracts figure caption below box, got \(detectedCap ?? "nil")")
// Citation [12] click jumps to page 2 reference and op:back returns to page 1
if let p1Str=paperP1.string as NSString? {
 let citeRange=p1Str.range(of:"[12]")
 if citeRange.location != NSNotFound, let citeSel=paperP1.selection(for:citeRange) {
  let citeBounds=citeSel.bounds(for:paperP1)
  let jumped=v.tryJumpCitation(at:CGPoint(x:citeBounds.midX,y:citeBounds.midY), on:paperP1)
  let stAfterJump=v.state()
  check(jumped && (stAfterJump["num"] as? Int) == 2 && (stAfterJump["returnLabel"] as? String) == "第 1 页",
        "tryJumpCitation jumps from [12] on page 1 to reference on page 2 with returnLabel, state=\(stAfterJump)")
  let stAfterBack = (try v.command(["id":"audit","op":"back"]) as? Dict) ?? [:]
  check((stAfterBack["num"] as? Int) == 1 && ((stAfterBack["returnLabel"] as? String) ?? "").isEmpty,
        "op:back returns from reference to page 1 and pops jumpStack, state=\(stAfterBack)")
 } else {
  check(false,"synthetic paper missing [12] token")
 }
}
// Theme & dedicated cloze color commands
_ = try v.command(["id":"audit","op":"theme","value":"sepia"])
_ = try v.command(["id":"audit","op":"theme","value":"dark"])
check(v.bubble.darkTheme == true, "dark theme updates native bubble darkTheme")
_ = try v.command(["id":"audit","op":"theme","value":"light"])
check(v.bubble.darkTheme == false, "light theme restores native bubble light appearance")
v.render([
 ["id":"cloze-green","style":"highlight","color":1,"parts":[["num":1,"x":42,"y":700,"w":120,"h":16]]],
 ["id":"cloze-1","style":"highlight","color":7,"parts":[["num":1,"x":42,"y":676,"w":140,"h":16]]],
 ["id":"cloze-2","style":"highlight","color":7,"parts":[["num":1,"x":42,"y":648,"w":120,"h":16]]],
])
_ = try v.command(["id":"audit","op":"cloze","enabled":true,"color":7])
check(v.clozeColor == 7 && v.revealedClozeIDs.isEmpty, "cloze starts with dedicated color masked")
_ = try v.command(["id":"audit","op":"clozeAll","reveal":true])
check(v.revealedClozeIDs == Set(["cloze-1","cloze-2"]), "clozeAll reveal targets only dedicated cloze color, preserving green highlight")
_ = try v.command(["id":"audit","op":"clozeAll","reveal":false])
check(v.revealedClozeIDs.isEmpty, "clozeAll hide masks dedicated cloze items")
v.toggleClozeReveal("cloze-1")
check(v.revealedClozeIDs == Set(["cloze-1"]), "single toggle reveals one item after hide-all")
v.toggleClozeReveal("cloze-1")
check(v.revealedClozeIDs.isEmpty, "second toggle re-masks single item")
_ = try v.command(["id":"audit","op":"clozeColor","color":1])
_ = try v.command(["id":"audit","op":"clozeAll","reveal":true])
check(v.clozeColor == 1 && v.revealedClozeIDs == Set(["cloze-green"]), "switching clozeColor dynamically switches masked highlights")
_ = try v.command(["id":"audit","op":"cloze","enabled":false,"color":7])
// ModifierTapTracker regression: arrow keys (.function) & stale dirty never eat the first Option tap
do {
 var tracker = ModifierTapTracker()
 // 1. Arrow keyDown carries .function + .numericPad on macOS without a flagsChanged release
 _ = tracker.handle(type: .keyDown, modifierFlags: [.function, .numericPad])
 check(tracker.dirty == false, "arrow keyDown with .function does not stick dirtyMods")
 check(tracker.handle(type: .flagsChanged, modifierFlags: [.option]) == nil, "Option down waits for release")
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == "Option", "first Option tap after arrow key fires immediately")
 // 2. Option+Z combo must NOT fire standalone Option on release
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.option])
 _ = tracker.handle(type: .keyDown, modifierFlags: [.option])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == nil, "Option+Z suppresses standalone Option")
 // 3. Next standalone Option fires immediately on first tap
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.option])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == "Option", "Option after Option+Z fires on first tap")
 // 4. Control+Option combo fires on full release
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.control])
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.control, .option])
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.control])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == "Control+Option", "Control+Option combo fires cleanly")
 // 5. Stale dirty state (e.g. swallowed Cmd/input-source switch) self-heals on plain mouse selection
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.command])
 check(tracker.dirty == true, "Command marks dirty")
 _ = tracker.handle(type: .leftMouseDown, modifierFlags: [])
 _ = tracker.handle(type: .leftMouseUp, modifierFlags: [])
 check(tracker.dirty == false, "plain mouse selection clears stale dirty state")
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.option])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == "Option", "Option fires on first tap after stale dirty self-heal")
 // 6. Option+drag box selection does not fire Option highlight on release
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.option])
 _ = tracker.handle(type: .leftMouseDown, modifierFlags: [.option])
 _ = tracker.handle(type: .leftMouseDragged, modifierFlags: [.option], boxActive: true)
 _ = tracker.handle(type: .leftMouseUp, modifierFlags: [.option])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == nil, "Option box-drag never misfires Option tap")
 // 7. Pressing Option slightly before mouseUp during plain drag still fires on Option release
 _ = tracker.handle(type: .leftMouseDown, modifierFlags: [])
 _ = tracker.handle(type: .flagsChanged, modifierFlags: [.option])
 _ = tracker.handle(type: .leftMouseDragged, modifierFlags: [.option], boxActive: false)
 _ = tracker.handle(type: .leftMouseUp, modifierFlags: [.option])
 check(tracker.handle(type: .flagsChanged, modifierFlags: []) == "Option", "early Option press before mouseUp still fires on release")
}
// ArrowLeft / ArrowRight page navigation preserves zoom scale and relative viewport anchor
do {
 func makeMultiPageSlides() -> PDFDocument {
  let doc = PDFDocument()
  let box = CGRect(x: 0, y: 0, width: 960, height: 540)
  for i in 1...4 {
   let d = NSMutableData()
   guard let c = CGDataConsumer(data: d as CFMutableData) else { continue }
   var r = box
   guard let ctx = CGContext(consumer: c, mediaBox: &r, nil) else { continue }
   ctx.beginPDFPage(nil)
   ctx.setFillColor(NSColor.white.cgColor); ctx.fill(box)
   ctx.setStrokeColor(NSColor.systemBlue.cgColor); ctx.setLineWidth(4)
   ctx.stroke(box.insetBy(dx: 20, dy: 20))
   ctx.endPDFPage(); ctx.closePDF()
   if let page = PDFDocument(data: d as Data)?.page(at: 0) { doc.insert(page, at: i - 1) }
  }
  return doc
 }
 let slides = makeMultiPageSlides()
 v.displayMode = .singlePageContinuous
 v.document = slides
 v.autoScales = false
 v.scaleFactor = 1.6
 v.layoutDocumentView()
 // Center page 2 in viewport at 1.6x zoom (page is larger than viewport both horizontally & vertically)
 if let p2 = slides.page(at: 1) {
  let r2 = v.convert(p2.bounds(for: v.displayBox), from: p2)
  v.move(CGPoint(x: r2.midX, y: r2.midY), to: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
  let scaleBefore = v.scaleFactor
  let handledRight = v.handleNavigationKey(124, mods: [])
  check(handledRight, "ArrowRight handled in continuous PDF view")
  check(abs(v.scaleFactor - scaleBefore) < 0.001, "ArrowRight preserves zoom scale")
  let center = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
  let afterRightPage = v.page(for: center, nearest: true)
  let afterRightIdx = afterRightPage.map { slides.index(for: $0) } ?? -1
  check(afterRightIdx == 2, "ArrowRight jumps from page 2 to page 3, got index \(afterRightIdx)")
  if let p3 = slides.page(at: 2) {
   let r3 = v.convert(p3.bounds(for: v.displayBox), from: p3)
   let relX = (center.x - r3.minX) / max(r3.width, 1)
   let relY = (center.y - r3.minY) / max(r3.height, 1)
   check(abs(relX - 0.5) < 0.03 && abs(relY - 0.5) < 0.03, "ArrowRight keeps centered viewport on next page, got rel=(\(relX), \(relY))")
  }
  // Move off-center (relX ~ 0.28, relY ~ 0.70) on page 3, then press ArrowLeft back to page 2
  if let p3 = slides.page(at: 2) {
   let r3 = v.convert(p3.bounds(for: v.displayBox), from: p3)
   v.move(CGPoint(x: r3.minX + 0.28 * r3.width, y: r3.minY + 0.70 * r3.height), to: center)
   let handledLeft = v.handleNavigationKey(123, mods: [])
   check(handledLeft, "ArrowLeft handled in continuous PDF view")
   let afterLeftPage = v.page(for: center, nearest: true)
   let afterLeftIdx = afterLeftPage.map { slides.index(for: $0) } ?? -1
   check(afterLeftIdx == 1, "ArrowLeft jumps from page 3 back to page 2, got index \(afterLeftIdx)")
   let r2After = v.convert(p2.bounds(for: v.displayBox), from: p2)
   let relX = (center.x - r2After.minX) / max(r2After.width, 1)
   let relY = (center.y - r2After.minY) / max(r2After.height, 1)
   check(abs(relX - 0.28) < 0.03 && abs(relY - 0.70) < 0.03, "ArrowLeft keeps off-center viewport on previous page, got rel=(\(relX), \(relY))")
  }
 }
}
// Pure GPU previewZoom must transform documentView.layer, never clipView.layer
do {
 v.document = original
 v.displayMode = .singlePageContinuous
 v.scaleFactor = 1.0
 v.layoutDocumentView()
 let pivot = CGPoint(x: v.bounds.midX * 0.8, y: v.bounds.midY * 0.6)
 let clipBefore = v.scroll?.contentView.layer?.transform ?? CATransform3DIdentity
 v.previewZoom(1.5, at: pivot, phase: .began)
 if let cl = v.scroll?.contentView.layer {
  check(CATransform3DEqualToTransform(cl.transform, clipBefore), "previewZoom leaves clipView.layer.transform untouched")
 }
 if let dv = v.scroll?.documentView, let dl = dv.layer {
  check(!CATransform3DIsIdentity(dl.transform), "previewZoom applies GPU transform on documentView.layer")
  let pDoc = dv.convert(pivot, from: v)
  let lb = dl.bounds, ap = dl.anchorPoint
  let cx = lb.origin.x + ap.x * lb.size.width
  let cy = lb.origin.y + ap.y * lb.size.height
  let px = pDoc.x
  let py = (dv.isFlipped != dl.isGeometryFlipped) ? (lb.origin.y + lb.size.height - (pDoc.y - lb.origin.y)) : pDoc.y
  let t = dl.transform
  let vx = px - cx, vy = py - cy
  let nx = cx + t.m11 * vx + t.m21 * vy + t.m41
  let ny = cy + t.m12 * vx + t.m22 * vy + t.m42
  check(abs(nx - px) < 0.01 && abs(ny - py) < 0.01, "previewZoom keeps pivot stationary, got (\(nx),\(ny)) vs (\(px),\(py))")
 }
 v.endPreview(commit: true, instant: true)
 if let cl = v.scroll?.contentView.layer {
  check(abs(cl.transform.m11 - 1.5) < 0.01 && abs(cl.transform.m22 - 1.5) < 0.01, "PDFKit owns clipView.layer.transform scale 1.5, got (\(cl.transform.m11), \(cl.transform.m22))")
 }
 if let dl = v.scroll?.documentView?.layer {
  check(CATransform3DIsIdentity(dl.transform), "endPreview resets documentView.layer.transform to identity")
 }
 check(abs(v.scaleFactor - 1.5) < 0.01, "endPreview commits scaleFactor 1.5, got \(v.scaleFactor)")
}
// Build 20 regression: tight-leading selection bands, live CAShapeLayer overlay, atomic commit, legacy normalisation
do {
 let tightData=NSMutableData();var tightMedia=CGRect(x:0,y:0,width:612,height:792)
 let tightGC=CGContext(consumer:CGDataConsumer(data:tightData as CFMutableData)!,mediaBox:&tightMedia,nil)!
 tightGC.beginPDFPage(nil);NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:tightGC,flipped:false)
 let tightFont=NSFont(name:"Songti SC",size:28) ?? NSFont.systemFont(ofSize:28)
 let tightLines=[
  "荧光效应即X射线光致发光现象外层电子",
  "补空位时将多余的能量用来辐射次级特征",
  "线这种由X射线激发出的次级X射线称为荧",
  "射线在一般的衍射工作中荧光X射线增加衍",
  "射花样的背影是有害因素但荧光X射线的波",
  "长只取决于物质中原子的种类由定律决定"
 ]
 for (i,l) in tightLines.enumerated() { (l as NSString).draw(at:CGPoint(x:60,y:600-CGFloat(i)*30.2),withAttributes:[.font:tightFont]) }
 NSGraphicsContext.restoreGraphicsState();tightGC.endPDFPage();tightGC.closePDF()
 let tightDoc=PDFDocument(data:tightData as Data)!, tightPage=tightDoc.page(at:0)!
 v.render([]);v.document=tightDoc;v.fit("page");v.go(to:tightPage);v.layoutDocumentView()
 guard let tightSelection=tightPage.selection(for:tightPage.bounds(for:.cropBox)) else { print("missing tight selection");exit(1) }
 let rawLines=tightSelection.selectionsByLine().map{$0.bounds(for:tightPage)}
 let rawOverlap=rawLines.count==6 ? rawLines[0].intersection(rawLines[1]).height : 0
 check(rawLines.count==6 && rawOverlap>5,"tight fixture reproduces overlapping PDFKit line boxes: count=\(rawLines.count) overlap=\(rawOverlap)")
 guard rawLines.count==6 else { print("failed checks",failures);exit(1) }
 let imported = StudyPDF.normalizedParts(tightSelection)
 let gaps = zip(imported, imported.dropFirst()).map { $0.rect.minY - $1.rect.maxY }
 check(imported.count == 6 && gaps.allSatisfy { $0 > 0 }, "imported tight lines have disjoint final bands")
 func ev(_ type:NSEvent.EventType,_ pt:CGPoint)->NSEvent {
  let at=v.convert(v.convert(pt,from:tightPage),to:nil)
  return NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],timestamp:0,windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
 }
 events=[]
 let start=CGPoint(x:rawLines[0].minX+2,y:rawLines[0].midY)
 let end=CGPoint(x:rawLines[5].maxX-2,y:rawLines[5].midY)
 v.mouseDown(with:ev(.leftMouseDown,start))
 var revs=[Int]();var livePath=true
 for k in 1...6 {
  let t=CGFloat(k)/6
  v.mouseDragged(with:ev(.leftMouseDragged,CGPoint(x:start.x+(end.x-start.x)*t,y:start.y+(end.y-start.y)*t)))
  revs.append(v.selectionRevision)
  if v.selectionLayer.path == nil { livePath=false }
 }
 check(events.isEmpty,"no selection emit before mouseUp on tight-line drag: \(events)")
 check(livePath,"selectionLayer draws live path during drag")
 check(zip(revs,revs.dropFirst()).allSatisfy{$0<=$1} && Set(revs).count>=2,"selectionRevision grows monotonically during drag: \(revs)")
 if let layers=v.layer?.sublayers, let si=layers.firstIndex(of:v.selectionLayer), let ci=layers.firstIndex(where:{$0 === v.scroll?.layer}) {
  check(si>ci,"selectionLayer stays above PDFScrollView, indices \(si) vs \(ci)")
 } else { check(false,"selectionLayer ordering not inspectable") }
 v.mouseUp(with:ev(.leftMouseUp,end))
 check(events == ["selection"],"mouseUp emits selection exactly once: \(events)")
 let tightMark=v.selectedMark() ?? [:]
 func num(_ v:Any?)->CGFloat { (v as? NSNumber)?.doubleValue ?? 0 }
 var tightParts=(tightMark["parts"] as? [Dict] ?? []).map{CGRect(x:num($0["x"]),y:num($0["y"]),width:num($0["w"]),height:num($0["h"]))}
 tightParts.sort{$0.maxY > $1.maxY}
 check(tightParts.count==6 && (tightMark["geom"] as? Int)==2,"tight drag mark has 6 band parts with geom 2, got \(tightParts.count) geom \(tightMark["geom"] ?? "nil")")
 var tightOverlap:CGFloat=0
 var tightGaps=[CGFloat]()
 for i in 1..<max(1,tightParts.count) {
  tightOverlap=max(tightOverlap,tightParts[i-1].intersection(tightParts[i]).height)
  tightGaps.append(tightParts[i-1].minY - tightParts[i].maxY)
 }
 check(tightParts.count==6 && tightOverlap<=0.01,"adjacent band rects do not overlap, max=\(tightOverlap)")
 let allHeights=tightParts.map(\.height)
 let heightSpread=(allHeights.max() ?? 0) - (allHeights.min() ?? 0)
 check(allHeights.count==6 && heightSpread<=1.5,"all 6 tight rows have uniform height (spread<=1.5pt): \(allHeights)")
 check(tightGaps.count==5 && tightGaps.allSatisfy{$0 >= 1.5 && $0 <= 4.5},"adjacent rows keep clean breathing gap: \(tightGaps)")
 // Mixed CJK + Latin tight PPT lines: Latin/digits must not produce uneven tall bands
 let mixedData=NSMutableData();var mixedMedia=CGRect(x:0,y:0,width:612,height:792)
 let mixedGC=CGContext(consumer:CGDataConsumer(data:mixedData as CFMutableData)!,mediaBox:&mixedMedia,nil)!
 mixedGC.beginPDFPage(nil)
 NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=NSGraphicsContext(cgContext:mixedGC,flipped:false)
 let mixedFont=NSFont(name:"PingFangSC-Regular",size:24) ?? NSFont.systemFont(ofSize:24)
 let mixedLines=["电子与阳极靶的碰撞，阳极靶产生X射线，","线通过用金属铍（厚度约为0.2mm）做成的","窗口射出，即可提供给实验所用并用于衍射。","这是纯中文测试行用于检查高度是否均匀对齐。","再次混入英文XRD与数字123进行跨行测试。","最后一行纯中文确保首尾行高过渡自然均匀。"]
 for (i,l) in mixedLines.enumerated() { (l as NSString).draw(at:CGPoint(x:50,y:620-CGFloat(i)*30.0),withAttributes:[.font:mixedFont]) }
 NSGraphicsContext.restoreGraphicsState();mixedGC.endPDFPage();mixedGC.closePDF()
 let mixedDoc=PDFDocument(data:mixedData as Data)!, mixedPage=mixedDoc.page(at:0)!
 if let mSel=mixedPage.selection(for:mixedPage.bounds(for:.cropBox)) {
  let rawMixed=mSel.selectionsByLine().map{$0.bounds(for:mixedPage)}
  v.document=mixedDoc;v.fit("page");v.go(to:mixedPage);v.layoutDocumentView()
  let mStart=CGPoint(x:rawMixed[0].minX+2,y:rawMixed[0].midY)
  let mEnd=CGPoint(x:rawMixed[5].maxX-2,y:rawMixed[5].midY)
  func mev(_ type:NSEvent.EventType,_ pt:CGPoint)->NSEvent {
   let at=v.convert(v.convert(pt,from:mixedPage),to:nil)
   return NSEvent.mouseEvent(with:type,location:at,modifierFlags:[],timestamp:0,windowNumber:win.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)!
  }
  v.mouseDown(with:mev(.leftMouseDown,mStart))
  v.mouseDragged(with:mev(.leftMouseDragged,mEnd))
  v.mouseUp(with:mev(.leftMouseUp,mEnd))
  let mParts=((v.selectedMark()?["parts"] as? [Dict]) ?? []).map{CGRect(x:num($0["x"]),y:num($0["y"]),width:num($0["w"]),height:num($0["h"]))}.sorted{$0.maxY > $1.maxY}
  let mHeights=mParts.map(\.height)
  let mSpread=(mHeights.max() ?? 0)-(mHeights.min() ?? 0)
  check(mParts.count==6 && mSpread<=2.5,"mixed CJK/Latin lines normalize to uniform heights (spread<=2.5pt): \(mHeights)")
  // Restore tightDoc for subsequent assertions
  v.render([]);v.document=tightDoc;v.fit("page");v.go(to:tightPage);v.layoutDocumentView()
  v.mouseDown(with:ev(.leftMouseDown,start))
  v.mouseDragged(with:ev(.leftMouseDragged,end))
  v.mouseUp(with:ev(.leftMouseUp,end))
 }
 check(tightParts.allSatisfy{ r in rawLines.contains{ r.minY >= $0.minY-0.5 && r.maxY <= $0.maxY+0.5 } },"bands stay inside raw line boxes")
 check(v.currentSelection != nil && v.selectedText != nil && v.selectionLayer.path != nil,"model selection and overlay active after mouseUp")
 events=[]
 NotificationCenter.default.post(name:.PDFViewSelectionChanged,object:v)
 RunLoop.main.run(until:Date().addingTimeInterval(0.05))
 check(events.isEmpty && v.currentSelection != nil && v.selectionLayer.path != nil,"spurious selectionChanged during model is ignored: \(events)")
 v.zoom(1.6)
 let zoomExpected=tightParts.reduce(CGRect.null){ acc,r in
  let vr=v.convert(r,from:tightPage).intersection(v.bounds)
  return vr.isNull ? acc : acc.union(vr)
 }
 let zoomBB=v.selectionLayer.path?.boundingBox ?? .null
 check(v.selectionLayer.path != nil && abs(zoomBB.minX-zoomExpected.minX)<1 && abs(zoomBB.minY-zoomExpected.minY)<1 && abs(zoomBB.width-zoomExpected.width)<1 && abs(zoomBB.height-zoomExpected.height)<1,"overlay tracks geometry at 1.6x zoom: \(zoomBB) vs \(zoomExpected)")
 _=v.scrollBy(dy:60)
 let scrollExpected=tightParts.reduce(CGRect.null){ acc,r in
  let vr=v.convert(r,from:tightPage).intersection(v.bounds)
  return vr.isNull ? acc : acc.union(vr)
 }
 let scrollBB=v.selectionLayer.path?.boundingBox ?? .null
 check(v.selectionLayer.path != nil && abs(scrollBB.minY-scrollExpected.minY)<1 && abs(scrollBB.height-scrollExpected.height)<1,"overlay tracks geometry after scroll: \(scrollBB) vs \(scrollExpected)")
 v.previewZoom(1.3,at:CGPoint(x:v.bounds.midX,y:v.bounds.midY),phase:.began)
 check(v.selectionLayer.isHidden,"previewZoom hides selection overlay")
 v.endPreview(commit:true,instant:true)
 check(!v.selectionLayer.isHidden && v.selectionLayer.path != nil,"endPreview restores selection overlay")
 let commitParts=tightParts.map { r -> Dict in ["num":1,"x":r.minX,"y":r.minY,"w":r.width,"h":r.height] }
 let tightNote:Dict=["id":"tight-note","style":"highlight","color":4,"geom":2,"quote":"tight","num":1,"parts":commitParts]
 _=try v.command(["id":"audit","op":"append","note":tightNote,"clear":true])
 let tightRegions=v.regions.filter{$0.2=="tight-note"}
 check(v.currentSelection == nil && v.selectionLayer.path == nil && v.selectedText == nil,"atomic append clear:true clears model and overlay")
 var sameIDClipped=false
 for (_,a,_) in tightRegions {
  let b=a.bounds
  let matched=commitParts.contains { p -> Bool in
   let x=num(p["x"]),y=num(p["y"]),w=num(p["w"]),h=num(p["h"])
   return abs(x-b.minX)<0.01 && abs(y-b.minY)<0.01 && abs(w-b.width)<0.01 && abs(h-b.height)<0.01
  }
  if !matched { sameIDClipped=true }
 }
 check(tightRegions.count==6 && !sameIDClipped,"append stores 6 same-id parts without cross-clipping, got \(tightRegions.count)")
 let legacyParts=rawLines.prefix(2).map{["num":1,"x":$0.minX,"y":$0.minY,"w":$0.width,"h":$0.height] as Dict}
 v.render([["id":"legacy","style":"highlight","color":0,"parts":legacyParts]])
 let legacyRegions=v.regions.filter{$0.2=="legacy"}
 check(legacyRegions.count==2 && !legacyRegions[0].1.bounds.intersects(legacyRegions[1].1.bounds),"legacy overlapping line boxes normalize to disjoint bands: \(legacyRegions.map{$0.1.bounds})")
 // Disjoint-X cross-line selection (end of line 1 -> start of line 2) must still separate overlapping boxes
 let staggerLines:[CGRect]=[
  CGRect(x:418.75,y:336.11,width:289.8,height:41.95),
  CGRect(x:34.2,y:307.87,width:292.15,height:40.0)
 ]
 let staggerNorm=StudyPDF.normalizeLineRects(staggerLines)
 check(staggerNorm.count==2 && staggerNorm[0].minY > staggerNorm[1].maxY + 1.5,"staggered non-overlapping-X cross-line rects separate cleanly: \(staggerNorm)")
 // Consecutive inflated lines next to compact lines must propagate height normalization
 let cascadeLines:[CGRect]=[
  CGRect(x:372.8,y:365.5,width:326.6,height:40.0),
  CGRect(x:399.8,y:331.9,width:312.2,height:40.0),
  CGRect(x:399.8,y:305.0,width:309.5,height:27.9)
 ]
 let cascadeNorm=StudyPDF.normalizeLineRects(cascadeLines)
 let cascadeSpread=(cascadeNorm.map(\.height).max() ?? 0) - (cascadeNorm.map(\.height).min() ?? 0)
 check(cascadeNorm.count==3 && cascadeSpread < 2.0,"cascaded inflated rows normalize uniformly, heights=\(cascadeNorm.map(\.height))")
 // Single-line legacy inflated note snaps to page visual band rather than staying 37pt tall
 let singleParts:[Dict]=[["num":1,"x":rawLines[1].minX+20,"y":rawLines[1].minY,"w":120,"h":rawLines[1].height]]
 let singleLegacy:Dict=["id":"single-legacy","style":"highlight","color":4,"num":1,"parts":singleParts]
 v.render([singleLegacy])
 let singleRegion=v.regions.first{$0.2=="single-legacy"}
 check(singleRegion != nil && singleRegion!.1.bounds.height < rawLines[1].height - 5,"single-line legacy note snaps to compact visual band: \(singleRegion?.1.bounds.height ?? -1) vs raw \(rawLines[1].height)")
 // Bottom horizontal scrollbar stays hidden while horizontal panning still works at 1.6x zoom
 v.fit("width")
 check(v.scroll?.hasHorizontalScroller == false && (v.scroll?.horizontalScroller?.alphaValue ?? 0) == 0,"PDF horizontal scrollbar stays hidden")
 v.zoom(1.6)
 check(v.scroll?.hasHorizontalScroller == false && (v.scroll?.horizontalScroller?.alphaValue ?? 0) == 0,"PDF horizontal scrollbar stays hidden after zoom")
 let movedH=v.scrollBy(dx:20) || v.scrollBy(dx:-20)
 check(movedH && v.scroll?.hasHorizontalScroller == false,"horizontal panning still works while horizontal scrollbar stays hidden")
 v.render([]);events=[]
 if let staleSel=tightPage.selection(for:NSRange(location:0,length:4)) {
  v.setCurrentSelection(staleSel,animate:false)
  NotificationCenter.default.post(name:.PDFViewSelectionChanged,object:v)
  let one=CGPoint(x:rawLines[5].minX+2,y:rawLines[5].midY)
  let oneEnd=CGPoint(x:rawLines[5].midX,y:rawLines[5].midY)
  v.mouseDown(with:ev(.leftMouseDown,one))
  v.mouseDragged(with:ev(.leftMouseDragged,oneEnd))
  v.mouseUp(with:ev(.leftMouseUp,oneEnd))
  let afterNew=events
  RunLoop.main.run(until:Date().addingTimeInterval(0.06))
  let finalMark=v.selectedMark()
  check(afterNew.contains("selection") && v.currentSelection != nil && v.selectionLayer.path != nil && finalMark?["parts"] != nil,"stale debounced callback keeps newer selection: events=\(events) mark=\(finalMark != nil)")
 } else { check(false,"stale selection fixture missing") }
}
v.render([]);v.document=original;v.go(to:p);v.layoutDocumentView()
print("failed checks",failures);exit(failures>0 ? 1:0)
