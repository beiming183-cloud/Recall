'use strict'
const QUOTE_NORM_MAP = {
  '，': ',',
  '。': '.',
  '、': ',',
  '；': ';',
  '：': ':',
  '？': '?',
  '！': '!',
  '（': '(',
  '）': ')',
  '【': '[',
  '】': ']',
  '《': '<',
  '》': '>',
  '“': '"',
  '”': '"',
  '‘': "'",
  '’': "'",
  '—': '-',
  '–': '-',
  '－': '-',
  '·': '.',
}
function normalizeQuoteText(s) {
  let out = ''
  const map = []
  for (let i = 0; i < s.length; i++) {
    const ch = s[i]
    if (/\s/.test(ch)) continue
    const code = ch.charCodeAt(0)
    const mapped =
      QUOTE_NORM_MAP[ch] ||
      (code >= 0xff01 && code <= 0xff5e
        ? String.fromCharCode(code - 0xfee0)
        : ch)
    out += mapped.toLowerCase()
    map.push(i)
  }
  return { text: out, map }
}
function scoreQuoteContext(txt, pos, len, pre, suf) {
  let score = 0
  if (pre) {
    const before = txt.slice(Math.max(0, pos - pre.length), pos)
    for (let i = 1; i <= Math.min(pre.length, before.length); i++) {
      if (pre[pre.length - i] === before[before.length - i]) score++
      else break
    }
  }
  if (suf) {
    const after = txt.slice(pos + len, pos + len + suf.length)
    for (let i = 0; i < Math.min(suf.length, after.length); i++) {
      if (suf[i] === after[i]) score++
      else break
    }
  }
  return score
}
function locateQuote(txt, r) {
  if (!r?.raw) return null
  const len = r.raw.length
  if (r.start >= 0 && txt.slice(r.start, r.start + len) === r.raw)
    return { start: r.start, end: r.start + len }
  const pre = r.prefix || '',
    suf = r.suffix || ''
  const pickHit = (hay, needle, pCtx, sCtx) => {
    const hits = []
    let pos = hay.indexOf(needle)
    while (pos >= 0 && hits.length < 50) {
      hits.push(pos)
      pos = hay.indexOf(needle, pos + 1)
    }
    if (!hits.length) return -1
    if (hits.length === 1) return hits[0]
    if (!pCtx && !sCtx) return -1
    let best = -1,
      bestScore = 0
    for (const h of hits) {
      const score = scoreQuoteContext(hay, h, needle.length, pCtx, sCtx)
      if (score > bestScore) {
        bestScore = score
        best = h
      }
    }
    return bestScore > 0 ? best : -1
  }
  const exact = pickHit(txt, r.raw, pre, suf)
  if (exact >= 0) return { start: exact, end: exact + len }
  const normRaw = normalizeQuoteText(r.raw).text
  if (!normRaw) return null
  const normDoc = normalizeQuoteText(txt)
  const normPre = normalizeQuoteText(pre).text
  const normSuf = normalizeQuoteText(suf).text
  if (normRaw.length >= 2) {
    const normPos = pickHit(normDoc.text, normRaw, normPre, normSuf)
    if (normPos >= 0 && (normRaw.length >= 4 || normPre || normSuf))
      return {
        start: normDoc.map[normPos],
        end: normDoc.map[normPos + normRaw.length - 1] + 1,
      }
  }
  if (normPre.length >= 4 && normSuf.length >= 4) {
    const pTail = normPre.slice(-Math.min(8, normPre.length))
    const sHead = normSuf.slice(0, Math.min(8, normSuf.length))
    const minGap = Math.max(1, Math.floor(normRaw.length * 0.25))
    const maxGap = Math.max(Math.ceil(normRaw.length * 2.5) + 30, 80)
    let bestPair = null,
      bestDiff = Infinity,
      pPos = normDoc.text.indexOf(pTail),
      tries = 0
    while (pPos >= 0 && tries < 20) {
      tries++
      const innerStart = pPos + pTail.length
      const sPos = normDoc.text.indexOf(sHead, innerStart + minGap)
      if (sPos >= 0 && sPos - innerStart <= maxGap) {
        const diff = Math.abs(sPos - innerStart - normRaw.length)
        if (diff < bestDiff) {
          bestDiff = diff
          bestPair = [innerStart, sPos]
        }
      }
      pPos = normDoc.text.indexOf(pTail, pPos + 1)
    }
    if (bestPair) {
      const start = normDoc.map[bestPair[0]],
        end = normDoc.map[bestPair[1] - 1] + 1
      if (end > start) return { start, end }
    }
  }
  return null
}
function hasExecutableScript(raw) {
  if (!raw || !/<script\b/i.test(raw)) return false
  const re = /<script\b([^>]*)>([\s\S]*?)<\/script>/gi
  let m,
    found = false
  while ((m = re.exec(raw))) {
    const attrs = m[1] || ''
    const tm = attrs.match(
      /\btype\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/i,
    )
    const t = (tm?.[1] || tm?.[2] || tm?.[3] || '').trim().toLowerCase()
    if (
      t &&
      t !== 'text/javascript' &&
      t !== 'application/javascript' &&
      t !== 'module'
    )
      continue
    if (m[2].trim() || /\bsrc\s*=/i.test(attrs)) {
      found = true
      break
    }
  }
  if (!found) return false
  // Built-in material workbooks and host-managed study-sidebar handouts stay static.
  if (
    (/id=["']wrap["']/.test(raw) &&
      /id=["']side["']/.test(raw) &&
      /id=["']chapter["']/.test(raw) &&
      /data-ch=/.test(raw) &&
      /data-mode=["']2["']/.test(raw)) ||
    (/data-study-layout\b/.test(raw) && /data-study-sidebar\b/.test(raw))
  )
    return false
  return true
}
function safeInlineJson(value) {
  return JSON.stringify(value)
    .replaceAll('<', '\\u003c')
    .replaceAll('>', '\\u003e')
    .replaceAll('&', '\\u0026')
    .replaceAll('\u2028', '\\u2028')
    .replaceAll('\u2029', '\\u2029')
}
function buildInteractiveHTML(raw, token, initialStorage, opts = {}) {
  const cleanStore = {}
  if (initialStorage && typeof initialStorage === 'object') {
    for (const [k, v] of Object.entries(initialStorage)) {
      if (typeof k === 'string' && typeof v === 'string') cleanStore[k] = v
    }
  }
  const boot = {
    token,
    storage: cleanStore,
    theme: opts.theme || 'light',
    zoom: Number.isFinite(opts.zoom) && opts.zoom > 0 ? opts.zoom : 1,
    font: Number.isFinite(opts.font) && opts.font > 0 ? opts.font : 100,
    scrollTop: Number.isFinite(opts.scrollTop) ? Math.max(0, opts.scrollTop) : 0,
  }
  const csp =
    '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\' \'unsafe-eval\' blob: data:; style-src \'unsafe-inline\' blob: data:; img-src data: blob:; font-src data: blob:; media-src data: blob:; worker-src blob:; connect-src blob: data:; form-action \'self\' javascript:; base-uri \'none\'">'
  const findStyle =
    '<style data-shelf-sandbox="1">::highlight(shelf-find){background-color:rgba(250,216,89,0.40);color:inherit}::highlight(shelf-find-active){background-color:rgba(245,158,11,0.56);color:#111}</style>'
  const shim =
    '<' +
    'script>(function(){' +
    'const B=' +
    safeInlineJson(boot) +
    ';const T=B.token;' +
    'const send=(m)=>{try{window.parent.postMessage(Object.assign({__shelf:T},m),"*")}catch(_){}};' +
    // Proxy-backed Storage shim so localStorage/sessionStorage work synchronously in opaque sandbox origin.
    'function makeStorage(seed,persist){' +
    'const map=Object.create(null);' +
    'if(seed)for(const k of Object.keys(seed))map[k]=String(seed[k]);' +
    'let timer=0;' +
    'const dump=()=>{const o={};for(const k of Object.keys(map))o[k]=map[k];return o};' +
    'const flush=()=>{timer=0;if(persist)send({type:"storage",data:dump()})};' +
    'const sync=()=>{if(!persist)return;clearTimeout(timer);timer=setTimeout(flush,100)};' +
    'if(persist)window.addEventListener("pagehide",()=>{if(timer){clearTimeout(timer);flush()}});' +
    'const api={' +
    'get length(){return Object.keys(map).length},' +
    'key(i){const ks=Object.keys(map);return i>=0&&i<ks.length?ks[i]:null},' +
    'getItem(k){const s=String(k);return Object.prototype.hasOwnProperty.call(map,s)?map[s]:null},' +
    'setItem(k,v){map[String(k)]=String(v);sync()},' +
    'removeItem(k){delete map[String(k)];sync()},' +
    'clear(){for(const k of Object.keys(map))delete map[k];sync()}' +
    '};' +
    'const reserved=new Set(["length","key","getItem","setItem","removeItem","clear"]);' +
    'return new Proxy(api,{' +
    'get(t,p){if(typeof p==="symbol"||reserved.has(p))return typeof t[p]==="function"?t[p].bind(t):t[p];return Object.prototype.hasOwnProperty.call(map,p)?map[p]:undefined},' +
    'set(t,p,v){if(typeof p==="symbol"||reserved.has(p))return false;t.setItem(p,v);return true},' +
    'deleteProperty(t,p){if(typeof p==="symbol"||reserved.has(p))return false;t.removeItem(p);return true},' +
    'has(t,p){return reserved.has(p)||Object.prototype.hasOwnProperty.call(map,p)},' +
    'ownKeys(){return Object.keys(map)},' +
    'getOwnPropertyDescriptor(t,p){if(Object.prototype.hasOwnProperty.call(map,p))return{enumerable:true,configurable:true,writable:true,value:map[p]};return Object.getOwnPropertyDescriptor(t,p)}' +
    '})}' +
    'const ls=makeStorage(B.storage,true),ss=makeStorage(null,false);' +
    'try{Object.defineProperty(window,"localStorage",{configurable:true,get:()=>ls})}catch(_){}' +
    'try{Object.defineProperty(window,"sessionStorage",{configurable:true,get:()=>ss})}catch(_){}' +
    // Clipboard writeText bridge for opaque sandbox origin.
    'try{const cb={writeText:(text)=>{send({type:"clipboard",text:String(text??"")});return Promise.resolve()}};' +
    'if(navigator.clipboard&&typeof navigator.clipboard==="object"){try{navigator.clipboard.writeText=cb.writeText}catch(_){Object.defineProperty(navigator,"clipboard",{configurable:true,get:()=>cb})}}' +
    'else{Object.defineProperty(navigator,"clipboard",{configurable:true,get:()=>cb})}}catch(_){}' +
    // Download bridge for <a download> with blob: and data: URLs (including detached anchors).
    'function bytesToB64(buf){const u=new Uint8Array(buf);let s="";const step=0x8000;for(let i=0;i<u.length;i+=step)s+=String.fromCharCode.apply(null,u.subarray(i,i+step));return btoa(s)}' +
    'async function exportHref(href,name){' +
    'if(!href||typeof href!=="string")return false;' +
    'const fname=(name&&String(name).trim())||"导出文件.txt";' +
    'if(href.startsWith("data:")){' +
    'const comma=href.indexOf(",");if(comma<0)return false;' +
    'const meta=href.slice(5,comma),body=href.slice(comma+1);' +
    'let b64="";if(/;base64/i.test(meta)){b64=body.replace(/\\s+/g,"")}else{const txt=decodeURIComponent(body);b64=bytesToB64(new TextEncoder().encode(txt))}' +
    'if(b64.length<=34000000){send({type:"download",name:fname,base64:b64});return true}return false}' +
    'if(href.startsWith("blob:")){' +
    'try{const r=await fetch(href);const buf=await r.arrayBuffer();if(buf.byteLength<=25000000){send({type:"download",name:fname,base64:bytesToB64(buf)});return true}}catch(_){}' +
    'return false}return false}' +
    'const origClick=HTMLAnchorElement.prototype.click;' +
    'HTMLAnchorElement.prototype.click=function(){' +
    'const href=this.getAttribute("href")||this.href||"";' +
    'if(this.hasAttribute("download")&&(href.startsWith("blob:")||href.startsWith("data:"))){exportHref(href,this.getAttribute("download"));return}' +
    'return origClick.apply(this,arguments)};' +
    'document.addEventListener("click",(e)=>{' +
    'const a=e.target&&e.target.closest?e.target.closest("a[download]"):null;if(!a)return;' +
    'const href=a.getAttribute("href")||a.href||"";' +
    'if(href.startsWith("blob:")||href.startsWith("data:")){e.preventDefault();exportHref(href,a.getAttribute("download"))}' +
    '},true);' +
    // Theme, zoom, font, find, progress, and shortcut sync with host.
    'function applyTheme(t){const root=document.documentElement;if(!root)return;root.dataset.shelfTheme=t||"light";root.style.colorScheme=t==="dark"?"dark":"light";try{window.dispatchEvent(new CustomEvent("shelf-theme",{detail:t||"light"}))}catch(_){}}' +
    'function applyZoom(z){const root=document.documentElement;if(!root)return;root.style.zoom=Math.abs(z-1)<0.001?"":String(z);queueProgress()}' +
    'function applyFont(f){const root=document.documentElement;if(!root)return;root.style.fontSize=Math.abs(f-100)<0.5?"":f+"%";queueProgress()}' +
    'let pTimer=0;function reportProgress(){pTimer=0;const root=document.documentElement;const vh=Math.max(120,window.innerHeight||(root&&root.clientHeight)||600);const sh=Math.max(vh,(root&&root.scrollHeight)||0,(document.body&&document.body.scrollHeight)||0);send({type:"progress",top:Math.max(0,window.scrollY||0),height:sh,client:vh})}' +
    'function queueProgress(){if(!pTimer)pTimer=setTimeout(reportProgress,60)}' +
    'window.addEventListener("scroll",queueProgress,{passive:true});' +
    'window.addEventListener("resize",queueProgress,{passive:true});' +
    'let fQuery="",fRanges=[],fIdx=-1;' +
    'function paintFind(){const reg=window.CSS&&window.CSS.highlights;if(!reg)return;if(!fRanges.length){reg.delete("shelf-find");reg.delete("shelf-find-active");return}' +
    'const pass=fRanges.filter((_,i)=>i!==fIdx);if(pass.length)reg.set("shelf-find",new Highlight(...pass));else reg.delete("shelf-find");' +
    'if(fRanges[fIdx])reg.set("shelf-find-active",new Highlight(fRanges[fIdx]));else reg.delete("shelf-find-active")}' +
    'function clearFind(){fQuery="";fRanges=[];fIdx=-1;paintFind()}' +
    'function collectFind(q){if(!document.body||!q)return[];const needle=q.toLowerCase();const skip="script,style,template,noscript,svg,[hidden]";const out=[];const w=document.createTreeWalker(document.body,4);let n;while((n=w.nextNode())){if(!n.data)continue;const p=n.parentElement;if(!p||p.closest(skip))continue;const low=n.data.toLowerCase();if(low.length!==n.data.length)continue;for(let pos=0;(pos=low.indexOf(needle,pos))>=0;pos+=needle.length){const r=document.createRange();r.setStart(n,pos);r.setEnd(n,pos+needle.length);out.push(r)}}return out}' +
    'function runFind(q,rev,step){if(!q){clearFind();send({type:"findResult",index:0,total:null});return}' +
    'const stale=fRanges.length>0&&!(fRanges[0].startContainer&&fRanges[0].startContainer.isConnected);' +
    'if(q!==fQuery||stale){fQuery=q;fRanges=collectFind(q);if(!fRanges.length){fIdx=-1;paintFind();send({type:"findResult",index:0,total:0});return}' +
    'fIdx=rev?fRanges.length-1:Math.max(0,fRanges.findIndex((r)=>r.getBoundingClientRect().bottom>=40))}' +
    'else if(fRanges.length&&step){fIdx=(fIdx+(rev?-1:1)+fRanges.length)%fRanges.length}' +
    'paintFind();const cur=fRanges[fIdx];if(cur){for(let p=cur.startContainer.parentElement;p;p=p.parentElement)if(p.tagName==="DETAILS"&&!p.open)p.open=true;const rc=cur.getBoundingClientRect();if(rc.height||rc.width)window.scrollTo(window.scrollX,Math.max(0,window.scrollY+rc.top-Math.max(90,(window.innerHeight-rc.height)*0.44)));else cur.startContainer.parentElement&&cur.startContainer.parentElement.scrollIntoView({block:"center"})}' +
    'send({type:"findResult",index:fIdx,total:fRanges.length})}' +
    'window.addEventListener("message",(e)=>{const m=e.data;if(!m||typeof m!=="object"||m.__shelf!==T)return;' +
    'if(m.type==="theme")applyTheme(m.theme);' +
    'else if(m.type==="zoom")applyZoom(m.scale);' +
    'else if(m.type==="font")applyFont(m.font);' +
    'else if(m.type==="pageStep"){const vh=Math.max(120,window.innerHeight||600);window.scrollBy({top:(m.dir||1)*Math.round(vh*0.88),behavior:"smooth"});queueProgress()}' +
    'else if(m.type==="scrollTo"){window.scrollTo(0,Math.max(0,m.top||0));queueProgress()}' +
    'else if(m.type==="find")runFind(m.query,!!m.reverse,!!m.step);' +
    'else if(m.type==="findClear")clearFind();' +
    '});' +
    'document.addEventListener("keydown",(e)=>{' +
    'if(e.isComposing||e.keyCode===229)return;' +
    'const mod=e.metaKey||e.ctrlKey;' +
    'if(mod&&!e.altKey&&e.key.toLowerCase()==="f"){e.preventDefault();send({type:"shortcut",action:"find"});return}' +
    'if(mod&&!e.altKey&&e.key.toLowerCase()==="g"){e.preventDefault();send({type:"shortcut",action:"findStep",shift:e.shiftKey});return}' +
    'if(mod&&!e.altKey&&(e.key==="+"||e.key==="="||e.key==="-"||e.key==="0")){e.preventDefault();send({type:"shortcut",action:"zoom",key:e.key});return}' +
    'if(e.ctrlKey&&!e.metaKey&&!e.altKey&&e.key==="Tab"){e.preventDefault();send({type:"shortcut",action:"tabStep",prev:e.shiftKey});return}' +
    '},true);' +
    'const readyInit=()=>{applyTheme(B.theme);if(B.zoom!==1)applyZoom(B.zoom);if(B.font!==100)applyFont(B.font);if(B.scrollTop>0)window.scrollTo(0,B.scrollTop);reportProgress()};' +
    'if(document.readyState==="loading")document.addEventListener("DOMContentLoaded",readyInit,{once:true});else readyInit();' +
    'window.addEventListener("load",()=>{if(B.scrollTop>0&&window.scrollY<2)window.scrollTo(0,B.scrollTop);reportProgress()},{once:true});' +
    '})();<' +
    '/script>'
  const cleaned = raw.replace(
    /<meta\b[^>]*http-equiv\s*=\s*["']?Content-Security-Policy["']?[^>]*>/gi,
    '',
  )
  const inject = csp + findStyle + shim
  if (/<head\b[^>]*>/i.test(cleaned)) {
    return cleaned.replace(/<head\b[^>]*>/i, (m) => m + inject)
  }
  if (/<html\b[^>]*>/i.test(cleaned)) {
    return cleaned.replace(/<html\b[^>]*>/i, (m) => m + '<head>' + inject + '</head>')
  }
  if (/<!doctype[^>]*>/i.test(cleaned)) {
    return cleaned.replace(/<!doctype[^>]*>/i, (m) => m + '<head>' + inject + '</head>')
  }
  return '<!doctype html><head>' + inject + '</head>' + cleaned
}
function htmlReader(b) {
  let f = document.createElement('iframe')
  const audio = b.kind === 'audio',
    simple = b.kind === 'html'
  let parked = false,
    outlineAction = null,
    backStack = [],
    hasScript = false,
    interactiveMode = false,
    sandboxToken = '',
    lastRawHtml = '',
    sandboxScroll = { top: 0, height: 0, client: 600 },
    sandboxPrompted = false
  let mat = b.kind === 'material',
    studyRail = false,
    rail = mat,
    studyMainCap = 860,
    course,
    surface,
    w,
    d,
    stopped = false,
    freshSelection = false,
    inkDrawing = null,
    boxDrag = null,
    observer,
    seek,
    redraw,
    playTime
  const q = (s) => d.querySelector(s),
    all = (s) => [...d.querySelectorAll(s)]
  const apiPage = () => course || w.StudyPage
  const label = () =>
    audio
      ? q('#title').textContent
      : anchor()?.querySelector('h3')?.innerText || '阅读位置'
  const page = () => (audio ? apiPage()?.state()?.id : null)
  const blocks = () =>
    all(
      'main article,main h2,#words .line' +
        (simple && !mat ? ',article,h1,h2,h3,p,li,pre,figure' : ''),
    )
  function anchor() {
    let first
    for (const el of blocks()) {
      const r = el.getBoundingClientRect()
      if (!r.height || r.bottom < Math.min(250, w.innerHeight * 0.36)) continue
      first = el
      break
    }
    return first
  }
  function position(el = anchor()) {
    const y = el?.getBoundingClientRect().top
    return {
      top: w.scrollY,
      left: w.scrollX,
      ...(rail
        ? { columnWidth: d.documentElement.clientWidth - columnLeft() }
        : {}),
      key: el?.id || '',
      index: el && !el.id ? blocks().indexOf(el) : -1,
      offset: y ?? 0,
      page: page(),
      label: (audio
        ? label()
        : el?.querySelector('h3')?.textContent ||
          (el === d.body ? '阅读位置' : el?.textContent) ||
          '阅读位置'
      )
        .replace(/\s+/g, ' ')
        .slice(0, 35),
    }
  }
  function restore(p) {
    if (!p) return
    const left =
      rail && p.columnWidth !== d.documentElement.clientWidth - columnLeft()
        ? centerScroll()
        : p.left || 0
    if (!p.top) {
      w.scrollTo(left, 0)
      return
    }
    const el = p.key ? d.getElementById(p.key) : blocks()[p.index]
    const to = el?.offsetHeight
      ? w.scrollY + el.getBoundingClientRect().top - p.offset
      : p.top
    w.scrollTo(left, Math.max(0, to || 0))
  }
  function capture() {
    if (stopped) return
    if (interactiveMode) {
      b.pos = {
        top: sandboxScroll.top || 0,
        left: 0,
        label: b.title || '互动页面',
      }
      return
    }
    if (!d) return
    b.pos = position()
    if (audio) {
      b.quiz = apiPage().state()
      b.pos.words = q('#words').open
      b.pos.seconds = seek ?? q('#audio').currentTime
    } else {
      if (mat) b.pos.filter = apiPage().get()
      b.pos.folds = all('details').map((el) => el.open)
    }
  }
  function point() {
    if (interactiveMode || !d) {
      const p = {
        top: sandboxScroll.top || 0,
        left: 0,
        label: b.title || '互动页面',
      }
      return {
        p,
        quote: p.label,
        label: '位置笔记',
        page: null,
        words: false,
      }
    }
    const p = position()
    return {
      p,
      quote: p.label,
      label: '位置笔记',
      page: page(),
      words: audio && q('#words').open,
    }
  }
  function rootOf(el) {
    return (
      (audio && el.closest('.opt > span')) ||
      el.closest('article') ||
      el.closest('#words .line p') ||
      el.closest('p,h1,h2,h3,li,pre,td,figure,section,main') ||
      d.body
    )
  }
  function key(el) {
    if (audio && el.matches('.opt > span'))
      return {
        question: el.parentElement.dataset.q,
        option: el.parentElement.dataset.k,
      }
    if (mat && el.matches('.eq,.katex'))
      return { formula: all('.eq,.katex').indexOf(el) }
    if (el.id) return { id: el.id }
    let path = []
    while (el && el !== d.body) {
      path.unshift([...el.parentElement.children].indexOf(el))
      el = el.parentElement
    }
    return { path }
  }
  function lookup(k) {
    if (!k) return null
    if (k.steps)
      return k.steps.reduce(
        (parent, i) => parent && blockChildren(parent)[i],
        k.base ? d.getElementById(k.base) : d.body,
      )
    if (k.question)
      return d
        .getElementById('q' + k.question)
        ?.querySelector('.opt[data-k="' + CSS.escape(k.option) + '"] > span')
    if (k.formula !== undefined) return all('.eq,.katex')[k.formula]
    if (k.id) return d.getElementById(k.id)
    return k.path.reduce((el, i) => el?.children[i], d.body)
  }
  function filtered(el) {
    return (
      el.closest(
        'script,style,template,noscript,svg,math,.katex-html,select,.shelf-textbox,.shelf-symbol',
      ) != null
    )
  }
  function texts(root) {
    const list = [],
      tw = d.createTreeWalker(root, 4)
    let el
    while ((el = tw.nextNode())) if (!filtered(el.parentElement)) list.push(el)
    return list
  }
  function rangeInfo(r, root) {
    const nodes = texts(root)
    let start = -1,
      end,
      offset = 0
    for (const n of nodes) {
      if (r.intersectsNode(n)) {
        if (start === -1)
          start = offset + (n === r.startContainer ? r.startOffset : 0)
        end = offset + (n === r.endContainer ? r.endOffset : n.length)
      }
      offset += n.length
    }
    if (start < 0 || end <= start) return null
    const full = nodes.map((n) => n.data).join('')
    const raw = full.slice(start, end)
    if (!raw.trim()) return null
    const prefix = full.slice(Math.max(0, start - 24), start)
    const suffix = full.slice(end, Math.min(full.length, end + 24))
    return {
      root: key(root),
      start,
      end,
      raw,
      ...(prefix ? { prefix } : {}),
      ...(suffix ? { suffix } : {}),
    }
  }
  const unanchored = new Set()
  let reloading = false
  let skipClick = false
  let pointerInFrame = false
  function selection(e) {
    pointerInFrame = false
    if (stopped || e.button !== 0 || tool === 'textbox' || tool === 'erase')
      return
    const s = w.getSelection()
    if (!s.rangeCount || s.isCollapsed) return
    const r = s.getRangeAt(0),
      parent = r.commonAncestorContainer
    const el = parent.nodeType === 1 ? parent : parent.parentElement
    if (el.closest('nav,aside,#bar,script,style')) return
    const root = rootOf(el),
      range = rangeInfo(r, root)
    if (!range) return
    freshSelection = true
    skipClick = true
    setTimeout(() => {
      skipClick = false
    }, 0)
    const quote = s.toString().trim().slice(0, 2500)
    const title =
      el.closest('article')?.querySelector('h3')?.textContent ||
      el.textContent.slice(0, 44) ||
      '选区'
    offer(
      {
        range,
        quote,
        label: title.slice(0, 44),
        page: page(),
        words: !!el.closest('#words'),
        p: position(root),
      },
      r.getBoundingClientRect(),
    )
  }
  let clozeColor =
    typeof clozeColorIndex === 'function' ? clozeColorIndex() : 7
  function decorate(el, n) {
    const ink = n.style || 'highlight'
    const c = Number.isInteger(n.color) ? n.color : 0
    el.dataset.ink = ink
    el.dataset.color = String(c)
    if (ink === 'highlight' && c === clozeColor) el.dataset.clozeMark = '1'
    else delete el.dataset.clozeMark
    el.style.setProperty('--ink', palette[c] || palette[0])
  }
  function syncClozeMarks() {
    if (!d) return
    const target = String(clozeColor)
    for (const el of all('[data-shelf]')) {
      if (el.dataset.ink === 'highlight' && el.dataset.color === target) {
        el.dataset.clozeMark = '1'
      } else {
        delete el.dataset.clozeMark
        el.classList.remove('shelf-revealed')
      }
    }
  }
  // Scale via transform on a viewport-reflowed logical width (available / z),
  // matching browser pageZoom: components scale and wrap with zero horizontal
  // scrollbar while keeping WebKit pointer and annotation coordinates exact.
  let zoomFrame, settleZoom, previewFrame, focus, zoomRequested, baseTransform, zoomPreview
  // WebKit rounds scroll offsets to pixels. Retain the exact focal point
  // until the reader scrolls, hits a boundary or moves the zoom gesture.
  let lastFocus
  function paintZoomPreview() {
    previewFrame = null
    if (!zoomPreview || stopped) return
    const ratio = zoomRequested / zoomPreview.z0
    const dx = zoomPreview.px - zoomPreview.rectLeft
    const dy = zoomPreview.py - zoomPreview.rectTop
    const tx = zoomPreview.baseTx + dx * (1 - ratio)
    const ty = dy * (1 - ratio)
    surface.style.transformOrigin = '0 0'
    surface.style.transform = `translate3d(${tx}px, ${ty}px, 0) scale(${zoomRequested})`
  }
  function commitZoom() {
    if (!focus || stopped) return
    clearTimeout(settleZoom)
    if (zoomFrame) cancelAnimationFrame(zoomFrame)
    if (previewFrame) cancelAnimationFrame(previewFrame)
    zoomFrame = null
    previewFrame = null
    zoomPreview = null
    const { px, py, x, y, widthBefore, anchorEl, anchorRatio, atTop } = focus
    focus = null
    applyScale(zoomRequested)
    const root = d.documentElement
    const noHorizOverflow = root.scrollWidth <= root.clientWidth + 1
    const reflowed =
      widthBefore > 0 && Math.abs(surface.offsetWidth - widthBefore) > 1
    let scrollX = 0
    if (!noHorizOverflow) {
      const rect = surface.getBoundingClientRect()
      scrollX = rail
        ? centerScroll()
        : Math.max(0, w.scrollX + rect.left + x * zoomRequested - px)
    } else if (rail) {
      scrollX = centerScroll()
    }
    let scrollY
    if (atTop) {
      scrollY = 0
    } else if (reflowed && anchorEl?.isConnected && anchorEl.getClientRects().length) {
      const ar = anchorEl.getBoundingClientRect()
      scrollY = w.scrollY + ar.top + anchorRatio * ar.height - py
    } else {
      const rect = surface.getBoundingClientRect()
      scrollY = w.scrollY + rect.top + y * zoomRequested - py
    }
    w.scrollTo(Math.max(0, scrollX), Math.max(0, scrollY))
    lastFocus = reflowed || atTop
      ? null
      : { px, py, x, y, scale: zoomRequested, time: performance.now() }
    schedule()
  }
  function zoom(scale, x, y, ended = false) {
    if (stopped) return
    if (interactiveMode) {
      b.zoom = scale
      postSandbox({ type: 'zoom', scale })
      schedule()
      return
    }
    if (!w || !d) return
    if (ended && zoomPreview) {
      zoomRequested = scale
      commitZoom()
      return
    }
    const isGesture = x != null && y != null && !ended
    const r = f.getBoundingClientRect(),
      px = (x ?? r.left + r.width / 2) - r.left,
      py = (y ?? r.top + r.height / 2) - r.top
    if (px < 0 || px > r.width || py < 0 || py > r.height) return
    zoomRequested = scale
    if (isGesture && zoomPreview) {
      if (!previewFrame) previewFrame = requestAnimationFrame(paintZoomPreview)
      clearTimeout(settleZoom)
      settleZoom = setTimeout(commitZoom, 140)
      return
    }
    if (!isGesture && zoomFrame) return
    const body = surface.getBoundingClientRect(),
      z = b.zoom || 1
    let anchorEl = null,
      anchorRatio = 0
    const hitEl = d.elementFromPoint(px, py)
    if (hitEl && surface.contains(hitEl) && hitEl !== surface) {
      anchorEl =
        hitEl.closest(
          'p,h1,h2,h3,h4,h5,h6,li,tr,pre,blockquote,figure,details,article,.line,.eq',
        ) || hitEl
      if (anchorEl === surface || !surface.contains(anchorEl)) anchorEl = null
    }
    if (!anchorEl) anchorEl = anchor()
    if (anchorEl && anchorEl.getClientRects().length) {
      const ar = anchorEl.getBoundingClientRect()
      anchorRatio = ar.height > 0 ? Math.max(0, Math.min(1, (py - ar.top) / ar.height)) : 0
    }
    focus = {
      px,
      py,
      x: (px - body.left) / z,
      y: (py - body.top) / z,
      widthBefore: surface.offsetWidth,
      anchorEl,
      anchorRatio,
      atTop: w.scrollY <= 2,
    }
    if (lastFocus?.scale === z && performance.now() - lastFocus.time < 800) {
      if (lastFocus.px === px && Math.abs(lastFocus.x - focus.x) * z < 1.01)
        focus.x = lastFocus.x
      if (lastFocus.py === py && Math.abs(lastFocus.y - focus.y) * z < 1.01)
        focus.y = lastFocus.y
    }
    if (isGesture) {
      const m = surface.style.transform.match(/translateX\(([-\d.]+)px\)/)
      zoomPreview = {
        z0: z,
        px,
        py,
        rectLeft: body.left,
        rectTop: body.top,
        baseTx: m ? parseFloat(m[1]) || 0 : 0,
      }
      if (!previewFrame) previewFrame = requestAnimationFrame(paintZoomPreview)
      clearTimeout(settleZoom)
      settleZoom = setTimeout(commitZoom, 140)
      return
    }
    zoomFrame = requestAnimationFrame(commitZoom)
    settleZoom = setTimeout(commitZoom, 64)
  }
  // A fixed table of contents is outside the zoomed reading surface.
  // Use the actual scrollport (excluding the vertical scrollbar) for centering.
  function columnLeft() {
    return rail && !sidebar.inert && !narrow.matches ? sidebar.offsetWidth : 0
  }
  function centerScroll() {
    const root = d.documentElement
    return Math.max(
      0,
      (surface.offsetWidth * (b.zoom || 1) - root.clientWidth + columnLeft()) /
        2,
    )
  }
  function alignColumn(settled = false) {
    if (!rail || stopped || parked) return
    const cw = d.documentElement.clientWidth
    const railW = columnLeft()
    const available = Math.max(1, cw - railW)
    const z = b.zoom || 1
    const pad = z > 1 ? Math.min(36, Math.round(available * 0.03)) : 48
    // Reflow column width to fit viewport at scale z (browser-style zoom);
    // keep a 260px floor so extreme magnification stays readable.
    const maxLogical = Math.max(
      Math.min(260, available),
      Math.floor((available - pad) / z),
    )
    const cap = mat ? 900 : studyMainCap
    const width = Math.max(1, Math.min(cap, maxLogical))
    const visualWidth = width * z
    const gap = Math.max(0, (available - visualWidth) / 2)
    // Set a real scroll extent. WebKit can report the previous transform's
    // overflow until the next frame, clamping the first zoom to the left.
    const wrap = surface.parentElement
    surface.style.width = width + 'px'
    wrap.style.width =
      (visualWidth <= available + 0.5
        ? available + railW
        : Math.ceil(railW + visualWidth)) + 'px'
    surface.style.transformOrigin = '0 0'
    surface.style.transform = `translateX(${gap}px) scale(${z})`
    course?.fit?.()
    if (!settled && d.documentElement.clientWidth !== cw) alignColumn(true)
  }
  // Transforms enlarge scroll overflow but never shrink the unscaled box.
  // Recalculate the trailing margin after images or answers change its height.
  let pageSize
  function trimPage() {
    if (stopped || parked || !baseTransform || b.zoom >= 1) return
    const margin = baseTransform.bottomPx - surface.offsetHeight * (1 - b.zoom)
    surface.style.marginBottom = margin + 'px'
  }
  function alignFlow(settled = false) {
    if (rail || stopped || parked || !surface || !baseTransform) return
    const scale = b.zoom || 1
    const style = surface.style
    if (scale === 1) {
      style.width = baseTransform.width
      style.maxWidth = baseTransform.maxWidth
      style.boxSizing = baseTransform.boxSizing
      style.marginLeft = baseTransform.marginLeft
      style.marginRight = baseTransform.marginRight
      style.transformOrigin = baseTransform.origin
      style.transform = baseTransform.transform
      style.marginBottom = baseTransform.bottom
      return
    }
    const cw = d.documentElement.clientWidth
    const extraBase =
      baseTransform.transform && baseTransform.transform !== 'none'
        ? ' ' + baseTransform.transform
        : ''
    style.boxSizing = 'border-box'
    style.maxWidth = 'none'
    style.transformOrigin = '0 0'
    if (baseTransform.centered) {
      const avail = Math.max(1, cw)
      const minLogical = Math.min(avail, 260)
      const logicalW = Math.min(
        baseTransform.origMaxW,
        Math.max(minLogical, Math.floor(avail / scale)),
      )
      const visW = logicalW * scale
      const gap = Math.max(0, (avail - visW) / 2)
      style.width = logicalW + 'px'
      style.marginLeft = '0px'
      style.marginRight =
        scale < 1 ? -Math.ceil(logicalW * (1 - scale)) + 'px' : '0px'
      style.transform =
        (gap > 0 ? `translateX(${gap}px) ` : '') + `scale(${scale})` + extraBase
    } else {
      const padH = baseTransform.padLeft + baseTransform.padRight
      const avail = Math.max(1, cw - padH)
      const minLogical = Math.min(avail, 260)
      const logicalW = Math.max(minLogical, Math.floor(avail / scale))
      style.width = logicalW + 'px'
      style.marginLeft = baseTransform.marginLeft
      style.marginRight =
        scale < 1
          ? baseTransform.padRight - Math.ceil(logicalW * (1 - scale)) + 'px'
          : baseTransform.marginRight
      style.transform = `scale(${scale})` + extraBase
    }
    if (scale < 1) trimPage()
    else style.marginBottom = baseTransform.bottom
    if (!settled && d.documentElement.clientWidth !== cw) alignFlow(true)
  }
  let posFrame = 0
  function updateHtmlProgressUI(scrollY, scrollH, viewH) {
    const vh = Math.max(120, viewH || 600)
    const sh = Math.max(vh, scrollH || 0)
    const maxScroll = Math.max(0, sh - vh)
    const y = Math.max(0, Math.min(maxScroll, scrollY || 0))
    const total = Math.max(1, Math.ceil(sh / vh))
    const cur =
      maxScroll <= 2
        ? 1
        : y >= maxScroll - 2
          ? total
          : Math.min(total, Math.floor((y + vh * 0.35) / vh) + 1)
    const pct =
      maxScroll <= 2
        ? 100
        : Math.min(100, Math.max(0, Math.round((y / maxScroll) * 100)))
    const pageEl = $('htmlPage'),
      pctEl = $('htmlPct'),
      prevBtn = $('htmlPrev'),
      nextBtn = $('htmlNext')
    if (pageEl) pageEl.textContent = `第 ${cur} / ${total} 页`
    if (pctEl) pctEl.textContent = `${pct}%`
    if (prevBtn) prevBtn.disabled = y <= 2
    if (nextBtn) nextBtn.disabled = maxScroll <= 2 || y >= maxScroll - 2
  }
  function syncHtmlProgress() {
    posFrame = 0
    if (stopped || parked) return
    if (interactiveMode) {
      updateHtmlProgressUI(
        sandboxScroll.top,
        sandboxScroll.height,
        sandboxScroll.client,
      )
      return
    }
    if (!w || !d) return
    const root = d.documentElement
    const viewH = Math.max(120, w.innerHeight || root?.clientHeight || 600)
    const scrollH = Math.max(
      viewH,
      root?.scrollHeight || 0,
      d.body?.scrollHeight || 0,
    )
    updateHtmlProgressUI(w.scrollY || 0, scrollH, viewH)
  }
  function queueHtmlProgress() {
    if (stopped || parked || !w || posFrame) return
    posFrame = w.requestAnimationFrame(syncHtmlProgress)
  }
  function stepHtmlPage(dir) {
    if (stopped || parked) return
    if (interactiveMode) {
      postSandbox({ type: 'pageStep', dir })
      return
    }
    if (!w || !d) return
    const viewH = Math.max(120, w.innerHeight || d.documentElement?.clientHeight || 600)
    const step = Math.max(120, Math.round(viewH * 0.88))
    w.scrollBy({ top: dir * step, behavior: 'smooth' })
    queueHtmlProgress()
    w.focus?.()
  }
  function wireHtmlPager() {
    const prevBtn = $('htmlPrev'),
      nextBtn = $('htmlNext')
    if (prevBtn) prevBtn.onclick = () => stepHtmlPage(-1)
    if (nextBtn) nextBtn.onclick = () => stepHtmlPage(1)
    syncHtmlProgress()
  }
  function applyScale(scale) {
    b.zoom = scale
    const style = surface.style
    if (!baseTransform) {
      const cs = w.getComputedStyle(surface)
      const maxW = parseFloat(cs.maxWidth)
      const ml = parseFloat(cs.marginLeft) || 0
      const mr = parseFloat(cs.marginRight) || 0
      const cw = d.documentElement.clientWidth
      const centered =
        !rail &&
        Number.isFinite(maxW) &&
        maxW > 0 &&
        maxW < cw - 4 &&
        Math.abs(ml - mr) <= 2 &&
        ml > 12
      baseTransform = {
        transform: style.transform,
        origin: style.transformOrigin,
        bottom: style.marginBottom,
        bottomPx: parseFloat(cs.marginBottom) || 0,
        width: style.width,
        maxWidth: style.maxWidth,
        boxSizing: style.boxSizing,
        marginLeft: style.marginLeft,
        marginRight: style.marginRight,
        origMaxW: Number.isFinite(maxW) && maxW > 0 ? maxW : Infinity,
        centered,
        padLeft: centered ? 0 : ml,
        padRight: centered ? 0 : mr,
      }
    }
    if (scale < 1) {
      if (!pageSize) {
        pageSize = new w.ResizeObserver(trimPage)
        pageSize.observe(surface)
        d.addEventListener('toggle', trimPage, true)
      }
    }
    if (rail) {
      if (scale < 1) trimPage()
      else style.marginBottom = baseTransform.bottom
      alignColumn()
      clampTextBoxes()
      alignInk()
      queueHtmlProgress()
      return
    }
    alignFlow()
    clampTextBoxes()
    alignInk()
    queueHtmlProgress()
  }
  function clampTextBox(el) {
    if (!el || el.classList.contains('editing')) return
    if (el.dataset.baseLeft !== undefined) el.style.left = el.dataset.baseLeft
    const z = b.zoom || 1,
      r = el.getBoundingClientRect()
    const sr = surface.getBoundingClientRect()
    const right = Math.max(w.innerWidth, sr.right + w.scrollX)
    const pad = Math.ceil(6 * z)
    const dx = Math.max(
      -r.left - w.scrollX,
      Math.min(0, right - r.right - w.scrollX - pad),
    )
    if (dx) el.style.left = `calc(${el.style.left} + ${dx / z}px)`
  }
  function clampTextBoxes() {
    if (stopped || parked || !d) return
    for (const el of all('.shelf-textbox')) clampTextBox(el)
  }
  let fontTag
  function font(initial = false) {
    if (interactiveMode) {
      postSandbox({ type: 'font', font: b.font || 100 })
      return
    }
    if (!d || !w) return
    const pos = initial ? null : position()
    const factor = (b.font || 100) / 100
    if (!fontTag) {
      fontTag = d.createElement('style')
      d.head.append(fontTag)
    }
    fontTag.textContent = ''
    if (factor !== 1) {
      const rules = audio
        ? ['.stem', '.opt', '.line p', '.feedback']
        : mat
          ? [
              'main article',
              'article h3',
              'article .ask',
              'article p',
              'article .eq',
              'article summary',
            ]
          : [
              'body',
              'main',
              'article',
              'p',
              'li',
              'td',
              'pre',
              'blockquote',
              'h1',
              'h2',
              'h3',
              'h4',
            ]
      fontTag.textContent = rules
        .map((s) => {
          const el = q(s)
          if (!el) return ''
          const value = parseFloat(w.getComputedStyle(el).fontSize)
          return (
            s + '{font-size:' + (value * factor).toFixed(2) + 'px!important}'
          )
        })
        .join('')
    }
    if (mat) w.dispatchEvent(new w.Event('resize'))
    trimPage()
    if (pos) restore(pos)
    alignInk()
  }
  // Ignore mark wrappers and annotation nodes when locating a paragraph after
  // a repaint. Keep old path keys readable for previously saved annotations.
  function blockChildren(parent) {
    return [...parent.children].filter(
      (c) =>
        !c.matches(
          'mark[data-shelf],.shelf-textbox,.shelf-symbol,.shelf-ink-layer',
        ),
    )
  }
  function blockKey(el) {
    const legacy = key(el)
    const steps = []
    while (el !== d.body && !el.id) {
      steps.unshift(blockChildren(el.parentElement).indexOf(el))
      el = el.parentElement
    }
    return { ...legacy, base: el === d.body ? '' : el.id, steps }
  }
  function contentBlock(el, x, y) {
    const selector =
      'p,h1,h2,h3,h4,h5,h6,li,td,th,pre,blockquote,figure,header,.line,div,details,article,section,main'
    if (el?.closest('summary'))
      return el.closest('article,section,main') || d.body
    if (el?.closest('.shelf-textbox,.shelf-symbol'))
      el = d
        .elementsFromPoint(x, y)
        .find((node) => !node.closest('.shelf-textbox,.shelf-symbol'))
    let root = el?.closest(selector)
    if (root?.closest('nav,aside,button,.shelf-textbox,.shelf-symbol'))
      return d.body
    // In a page margin a point may only hit the layout grid. Match by row.
    if (
      !audio &&
      (!root || root.matches('main,section,#wrap,[data-study-layout]'))
    ) {
      const main = q('main') || d.body
      const r = main.getBoundingClientRect()
      const hit = d.elementFromPoint(
        Math.max(r.left + 1, Math.min(r.right - 1, r.left + r.width / 2)),
        y,
      )
      const row = hit?.closest(selector)
      if (
        row &&
        main.contains(row) &&
        !row.closest('nav,aside,.shelf-textbox,.shelf-symbol')
      )
        root = row
    }
    if (!root || root.closest('svg,math,.katex'))
      root = el?.closest('p,article')
    for (
      let parent = root;
      parent && parent !== surface && parent !== d.body;
      parent = parent.parentElement
    ) {
      const css = w.getComputedStyle(parent)
      if (css.position === 'fixed') return d.body
      if (
        css.overflowX !== 'visible' ||
        css.overflowY !== 'visible' ||
        css.display === 'contents'
      )
        root = parent.parentElement
    }
    return root || d.body
  }
  function newFrame(el, x, y) {
    const z = b.zoom || 1
    const block = contentBlock(el, x, y)
    const root = rail && !surface.contains(block) ? surface : block
    const r = root.getBoundingClientRect()
    const local = {
      x: (x - r.left) / z - root.clientLeft,
      y: (y - r.top) / z - root.clientTop,
    }
    return {
      p: position(root.closest('article') || root),
      page: page(),
      words: !!el?.closest('#words'),
      frame: {
        root: blockKey(root),
        local,
        free: root === d.body,
        x: local.x / Math.max(1, root.clientWidth),
        y: root === d.body ? local.y : local.y / Math.max(1, root.clientHeight),
      },
      label:
        root.closest('article')?.querySelector('h3')?.textContent || '文本框',
    }
  }
  let resizingBoxID = null
  function boxSizeOf(el) {
    const z = b.zoom || 1
    const r = el.getBoundingClientRect()
    const w = parseFloat(el.style.width) || r.width / z
    const h = parseFloat(el.style.minHeight) || r.height / z
    return {
      w: Math.round(Math.min(520, Math.max(64, w))),
      h: Math.round(Math.min(480, Math.max(28, h))),
    }
  }
  function editText(id) {
    if (!d) return
    const el = q('.shelf-textbox[data-shelf="' + CSS.escape(id) + '"]')
    if (!el) return
    const body = el.querySelector('.shelf-textbox-body')
    if (!body) return
    if (el.classList.contains('editing')) {
      body.focus()
      return
    }
    const prev = q('.shelf-textbox.editing .shelf-textbox-body')
    if (prev && prev !== body) prev.blur()
    cancelSelection(true)
    el.classList.add('editing')
    body.setAttribute('contenteditable', 'plaintext-only')
    const onKey = (ev) => {
      ev.stopPropagation()
      if (
        ev.key === 'Escape' ||
        (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey))
      ) {
        ev.preventDefault()
        body.blur()
      }
    }
    const onBlur = () => {
      if (resizingBoxID === id) return
      body.removeEventListener('keydown', onKey)
      body.removeEventListener('blur', onBlur)
      body.removeAttribute('contenteditable')
      el.classList.remove('editing')
      const pendingPos = el._pendingPos || null
      el._pendingPos = null
      if (!stopped) commitText(id, body.textContent, boxSizeOf(el), pendingPos)
    }
    body.addEventListener('keydown', onKey)
    body.addEventListener('blur', onBlur)
    body.focus()
    const sel = w.getSelection()
    if (sel) {
      const range = d.createRange()
      range.selectNodeContents(body)
      range.collapse(false)
      sel.removeAllRanges()
      sel.addRange(range)
    }
  }
  function drawText(n) {
    const root = lookup(n.frame.root)
    if (!root) return
    if (w.getComputedStyle(root).position === 'static')
      root.style.position = 'relative'
    const el = d.createElement('div')
    el.className = n.symbol ? 'shelf-symbol' : 'shelf-textbox'
    el.dataset.shelf = n.id
    if (n.symbol) {
      el.textContent = n.symbol
      el.title = '单击修改符号/颜色/大小，拖动调整位置'
      el.style.color = symbolPalette[symbolColorOf(n)] || '#cf342d'
      el.style.fontSize = (n.symbolSize || 16) + 'px'
      if (activeSymbolID === n.id) el.classList.add('selected')
    } else {
      el.title = '点按直接输入，顶部拖动条移位，边角手柄调整大小'
      const moveBar = d.createElement('span')
      moveBar.className = 'shelf-move'
      moveBar.title = '拖动移位'
      moveBar.setAttribute('aria-hidden', 'true')
      const body = d.createElement('div')
      body.className = 'shelf-textbox-body'
      body.textContent = n.text || ''
      const gripE = d.createElement('span')
      gripE.className = 'shelf-resize-e'
      gripE.title = '拖动调整宽度'
      gripE.setAttribute('aria-hidden', 'true')
      const gripS = d.createElement('span')
      gripS.className = 'shelf-resize-s'
      gripS.title = '拖动调整高度'
      gripS.setAttribute('aria-hidden', 'true')
      const gripSE = d.createElement('span')
      gripSE.className = 'shelf-resize shelf-resize-se'
      gripSE.title = '拖动调整大小'
      gripSE.setAttribute('aria-hidden', 'true')
      el.append(moveBar, body, gripE, gripS, gripSE)
      el.style.width = (n.frame.w || 96) + 'px'
      if (n.frame.h) el.style.minHeight = n.frame.h + 'px'
      const bindResize = (grip, axis) => {
        grip.addEventListener('pointerdown', (e) => {
          if (e.button !== 0) return
          e.preventDefault()
          e.stopPropagation()
          commitZoom()
          const wasEditing = el.classList.contains('editing')
          if (wasEditing) resizingBoxID = n.id
          const z = b.zoom || 1
          const start = el.getBoundingClientRect()
          const sw = parseFloat(el.style.width) || start.width / z
          const sh = parseFloat(el.style.minHeight) || start.height / z
          const sx = e.pageX,
            sy = e.pageY
          grip.setPointerCapture(e.pointerId)
          const drag = (ev) => {
            if (axis === 'e' || axis === 'se') {
              const nw = Math.round(
                Math.min(520, Math.max(64, sw + (ev.pageX - sx) / z)),
              )
              el.style.width = nw + 'px'
            }
            if (axis === 's' || axis === 'se') {
              const nh = Math.round(
                Math.min(480, Math.max(28, sh + (ev.pageY - sy) / z)),
              )
              el.style.minHeight = nh + 'px'
            }
          }
          const done = (ev) => {
            grip.removeEventListener('pointermove', drag)
            grip.removeEventListener('pointerup', done)
            grip.removeEventListener('pointercancel', done)
            grip.removeEventListener('lostpointercapture', done)
            if (resizingBoxID === n.id) resizingBoxID = null
            if (wasEditing) {
              body.focus()
              return
            }
            if (ev.type === 'pointerup' && !stopped) {
              skipClick = true
              setTimeout(() => {
                skipClick = false
              }, 0)
              const sz = boxSizeOf(el)
              resizeText(n.id, sz.w, sz.h)
            }
          }
          grip.addEventListener('pointermove', drag)
          grip.addEventListener('pointerup', done)
          grip.addEventListener('pointercancel', done)
          grip.addEventListener('lostpointercapture', done)
        })
      }
      bindResize(gripE, 'e')
      bindResize(gripS, 's')
      bindResize(gripSE, 'se')
      moveBar.addEventListener('pointerdown', (e) => {
        if (e.button !== 0 || tool !== 'select') return
        e.preventDefault()
        e.stopPropagation()
        commitZoom()
        const wasEditing = el.classList.contains('editing')
        if (wasEditing) resizingBoxID = n.id
        const start = el.getBoundingClientRect(),
          ox = e.clientX - start.left,
          oy = e.clientY - start.top
        const sx = e.pageX,
          sy = e.pageY
        let moved = false
        moveBar.setPointerCapture(e.pointerId)
        const drag = (ev) => {
          const dx = ev.pageX - sx,
            dy = ev.pageY - sy
          if (!moved && Math.hypot(dx, dy) < 2) return
          moved = true
          el.classList.add('moving')
          el.style.transform = `translate(${dx / (b.zoom || 1)}px,${dy / (b.zoom || 1)}px)`
        }
        const done = (ev) => {
          moveBar.removeEventListener('pointermove', drag)
          moveBar.removeEventListener('pointerup', done)
          moveBar.removeEventListener('pointercancel', done)
          moveBar.removeEventListener('lostpointercapture', done)
          el.style.transform = ''
          el.classList.remove('moving')
          if (resizingBoxID === n.id) resizingBoxID = null
          if (!moved || ev.type !== 'pointerup' || stopped) {
            if (wasEditing) body.focus()
            return
          }
          const x = Math.max(
            -w.scrollX,
            Math.min(
              ev.clientX - ox,
              Math.max(
                w.innerWidth,
                surface.getBoundingClientRect().right + w.scrollX,
              ) -
                start.width -
                w.scrollX -
                2,
            ),
          )
          const y = Math.max(
            -w.scrollY,
            Math.min(ev.clientY - oy, w.innerHeight - 12),
          )
          if (wasEditing) {
            const z = b.zoom || 1
            const op = el.offsetParent || d.body
            const opr = op.getBoundingClientRect()
            const left = opr.left + op.clientLeft * z,
              top = opr.top + op.clientTop * z
            el.style.pointerEvents = 'none'
            const under = d.elementFromPoint(x + 1, y + 1) || d.body
            el._pendingPos = newFrame(under, x, y)
            el.style.pointerEvents = ''
            el.style.left = (x - left) / z + 'px'
            el.style.top = (y - top) / z + 'px'
            body.focus()
            return
          }
          skipClick = true
          setTimeout(() => {
            skipClick = false
          }, 0)
          el.style.pointerEvents = 'none'
          const under = d.elementFromPoint(x + 1, y + 1) || d.body
          el.style.pointerEvents = ''
          moveText(n.id, newFrame(under, x, y))
        }
        moveBar.addEventListener('pointermove', drag)
        moveBar.addEventListener('pointerup', done)
        moveBar.addEventListener('pointercancel', done)
        moveBar.addEventListener('lostpointercapture', done)
      })
    }
    el.style.left = n.frame.local
      ? n.frame.local.x + 'px'
      : n.frame.x * 100 + '%'
    el.dataset.baseLeft = el.style.left
    el.style.top =
      n.frame.local || n.frame.free
        ? (n.frame.local?.y ?? n.frame.y) + 'px'
        : n.frame.y * 100 + '%'
    root.append(el)
    const z = b.zoom || 1,
      r = el.getBoundingClientRect()
    clampTextBox(el)
    if (r.top + w.scrollY < 0)
      el.style.top = `calc(${el.style.top} + ${-(r.top + w.scrollY) / z}px)`
    el.addEventListener('pointerdown', (e) => {
      if (
        e.button !== 0 ||
        tool !== 'select' ||
        el.classList.contains('editing') ||
        e.target.closest?.(
          '.shelf-resize,.shelf-resize-e,.shelf-resize-s,.shelf-move',
        )
      )
        return
      commitZoom()
      cancelSelection(true)
      const start = el.getBoundingClientRect(),
        ox = e.clientX - start.left,
        oy = e.clientY - start.top
      const sx = e.pageX,
        sy = e.pageY
      let moved = false
      el.setPointerCapture(e.pointerId)
      const drag = (ev) => {
        const dx = ev.pageX - sx,
          dy = ev.pageY - sy
        if (!moved && Math.hypot(dx, dy) < 4) return
        moved = true
        el.classList.add('moving')
        el.style.transform = `${n.symbol ? 'translate(-50%,-50%) ' : ''}translate(${dx / (b.zoom || 1)}px,${dy / (b.zoom || 1)}px)`
      }
      const done = (ev) => {
        el.removeEventListener('pointermove', drag)
        el.removeEventListener('pointerup', done)
        el.removeEventListener('pointercancel', done)
        el.removeEventListener('lostpointercapture', done)
        el.style.transform = ''
        el.classList.remove('moving')
        if (!moved || ev.type !== 'pointerup' || stopped) return
        ev.preventDefault()
        ev.stopPropagation()
        skipClick = true
        const x = Math.max(
          -w.scrollX,
          Math.min(
            ev.clientX - ox,
            Math.max(
              w.innerWidth,
              surface.getBoundingClientRect().right + w.scrollX,
            ) -
              start.width -
              w.scrollX -
              2,
          ),
        )
        const y = Math.max(
          -w.scrollY,
          Math.min(ev.clientY - oy, w.innerHeight - 12),
        )
        el.style.pointerEvents = 'none'
        const under = d.elementFromPoint(x + 1, y + 1) || d.body
        el.style.pointerEvents = ''
        moveText(
          n.id,
          newFrame(
            under,
            x + (n.symbol ? start.width / 2 : 0),
            y + (n.symbol ? start.height / 2 : 0),
          ),
        )
      }
      el.addEventListener('pointermove', drag)
      el.addEventListener('pointerup', done)
      el.addEventListener('pointercancel', done)
      el.addEventListener('lostpointercapture', done)
    })
  }
  function strokePoint(e) {
    const body = surface.getBoundingClientRect()
    const z = b.zoom || 1
    return {
      x: (e.clientX - body.left) / z - surface.clientLeft,
      y: (e.clientY - body.top) / z - surface.clientTop,
    }
  }
  function strokePath(points) {
    if (!points.length) return ''
    const fmt = (v) => v.toFixed(1)
    if (points.length === 1)
      return `M${fmt(points[0].x)} ${fmt(points[0].y)} L${fmt(points[0].x)} ${fmt(points[0].y)}`
    if (points.length === 2)
      return `M${fmt(points[0].x)} ${fmt(points[0].y)} L${fmt(points[1].x)} ${fmt(points[1].y)}`
    let out = `M${fmt(points[0].x)} ${fmt(points[0].y)}`
    for (let i = 1; i < points.length - 1; i++) {
      const mx = (points[i].x + points[i + 1].x) * 0.5
      const my = (points[i].y + points[i + 1].y) * 0.5
      out += ` Q${fmt(points[i].x)} ${fmt(points[i].y)} ${fmt(mx)} ${fmt(my)}`
    }
    const last = points.at(-1)
    return out + ` L${fmt(last.x)} ${fmt(last.y)}`
  }
  // New strokes live inside their layout block. Only legacy ink needs
  // a document-wide transform recalculated after disclosure changes.
  let inkResize, inkLayoutFrame, inkFallback
  const anchoredPaths = new Map()
  function blockOrigin(el) {
    if (!el?.getClientRects().length) return null
    const r = el.getBoundingClientRect()
    return strokePoint({ clientX: r.left, clientY: r.top })
  }
  function inkOffset(n) {
    const a = n.inkAnchor
    if (!a) return { x: 0, y: 0 }
    const el = lookup(a.root || a)
    const origin = blockOrigin(el)
    if (!origin) return null
    // In the previous Mac workbook reader the article origin was divided
    // by CSS zoom twice. The saved viewport gives its undivided Y. Only
    // correct a matching legacy question on a zero-margin workbook.
    let z = 1
    if (
      !a.root &&
      mat &&
      a.id &&
      a.id === n.p?.key &&
      a.y > 0 &&
      !d.body.offsetTop &&
      !d.body.offsetLeft
    ) {
      const ratio = (n.p.top + n.p.offset) / a.y
      if (ratio >= 0.25 && ratio <= 12 && Math.abs(ratio - 1) > 0.0001)
        z = ratio
    }
    return { x: origin.x - a.x * z, y: origin.y - a.y * z }
  }
  function placePath(path, n) {
    const offset = inkOffset(n)
    path.style.display = offset ? '' : 'none'
    if (offset)
      path.setAttribute('transform', `translate(${offset.x} ${offset.y})`)
  }
  function alignInk() {
    if (inkLayoutFrame || !anchoredPaths.size) return
    const update = () => {
      clearTimeout(inkFallback)
      w.cancelAnimationFrame(inkLayoutFrame)
      inkLayoutFrame = null
      if (!stopped && !parked)
        for (const [path, n] of anchoredPaths.values()) placePath(path, n)
    }
    inkLayoutFrame = w.requestAnimationFrame(update)
    inkFallback = setTimeout(update, 80)
  }
  function anchorInk(path, n) {
    if (!n.inkAnchor) return
    if (n.inkAnchor.root) {
      const root = lookup(n.inkAnchor.root)
      if (!root) {
        path.remove()
        return
      }
      const layer = inkLayer(root)
      const { x, y } = n.inkAnchor
      path.setAttribute(
        'transform',
        `translate(${-x - root.clientLeft} ${-y - root.clientTop})`,
      )
      layer.append(path)
      return
    }
    anchoredPaths.set(n.id, [path, n])
    placePath(path, n)
    if (!inkResize) {
      inkResize = new w.ResizeObserver(alignInk)
      inkResize.observe(d.body)
      w.addEventListener('resize', alignInk)
      d.fonts.ready.then(alignInk)
      for (const event of ['input', 'change', 'toggle', 'click'])
        d.addEventListener(event, alignInk, true)
    }
  }
  function inkLayer(root) {
    let layer = root.querySelector(':scope > .shelf-ink-layer')
    if (!layer) {
      if (w.getComputedStyle(root).position === 'static')
        root.style.position = 'relative'
      layer = d.createElementNS('http://www.w3.org/2000/svg', 'svg')
      layer.classList.add('shelf-ink-layer')
      layer.setAttribute('aria-hidden', 'true')
      Object.assign(layer.style, {
        position: 'absolute',
        left: '0',
        top: '0',
        width: '100%',
        height: '100%',
        overflow: 'visible',
        pointerEvents: 'none',
        zIndex: '19',
      })
      root.append(layer)
    }
    return layer
  }
  function drawInk(n, temporary = false) {
    const layer = inkLayer(surface)
    const path = d.createElementNS('http://www.w3.org/2000/svg', 'path')
    path.setAttribute('d', strokePath(n.stroke || []))
    path.setAttribute('fill', 'none')
    path.setAttribute(
      'stroke',
      [
        '#d29700',
        '#21874b',
        '#246bcb',
        '#c34177',
        '#d33232',
        '#d96212',
        '#8642bd',
        '#128485',
      ][n.color || 0],
    )
    path.setAttribute('stroke-width', String(n.width || 2))
    path.setAttribute('stroke-opacity', String(n.alpha ?? 0.9))
    path.setAttribute('stroke-linecap', 'round')
    path.setAttribute('stroke-linejoin', 'round')
    path.dataset.shelf = n.id || ''
    path.classList.add('shelf-ink')
    layer.append(path)
    if (!temporary) anchorInk(path, n)
    return path
  }
  let erasePointer = null
  let eraseClient = null
  function shelfTargetsAlong(x0, y0, x1, y1) {
    const ids = new Set()
    const dist = Math.hypot(x1 - x0, y1 - y0)
    const steps = Math.max(1, Math.ceil(dist / 6))
    for (let i = 0; i <= steps; i++) {
      const x = x0 + ((x1 - x0) * i) / steps
      const y = y0 + ((y1 - y0) * i) / steps
      const hits = d.elementsFromPoint
        ? d.elementsFromPoint(x, y)
        : [d.elementFromPoint(x, y)].filter(Boolean)
      for (const h of hits) {
        const mark = h.closest?.('[data-shelf]')
        if (mark?.dataset.shelf) ids.add(mark.dataset.shelf)
      }
    }
    return [...ids]
  }
  function inkDelta(remove, notes) {
    for (const id of remove) {
      anchoredPaths.delete(id)
      const escId = CSS.escape(id)
      for (const el of d.querySelectorAll(
        `.shelf-ink[data-shelf="${escId}"],.shelf-textbox[data-shelf="${escId}"],.shelf-symbol[data-shelf="${escId}"]`,
      ))
        el.remove()
      for (const el of d.querySelectorAll(
        `mark[data-shelf="${escId}"],.shelf-eq[data-shelf="${escId}"]`,
      ))
        el.dataset.erased = '1'
    }
    for (const n of notes) drawInk(n)
  }
  function beginInk(e) {
    const wantBox = tool === 'box' || (tool === 'select' && e.altKey)
    if (
      stopped ||
      (!['ink', 'erase'].includes(tool) && !wantBox) ||
      e.button !== 0 ||
      e.target.closest(
        'nav,aside,#bar,.player,input,textarea,select,button,summary',
      )
    )
      return
    if (inkDrawing || erasePointer !== null || boxDrag) return
    commitZoom()
    cancelSelection(true)
    e.preventDefault()
    e.stopImmediatePropagation()
    d.body.setPointerCapture?.(e.pointerId)
    skipClick = true
    if (wantBox) {
      const fr = f.getBoundingClientRect()
      const el = document.createElement('div')
      el.className = 'shelf-box-rubber'
      el.style.cssText = `position:fixed;z-index:2147483640;pointer-events:none;border:1.8px dashed #d97706;background:rgba(255,214,68,.18);border-radius:4px;box-shadow:0 0 0 1px rgba(255,255,255,.7);left:${fr.left + e.clientX}px;top:${fr.top + e.clientY}px;width:0;height:0`
      $('paper').append(el)
      boxDrag = {
        pointer: e.pointerId,
        x0: e.clientX,
        y0: e.clientY,
        fr,
        el,
        start: position(rootOf(e.target)),
      }
      return
    }
    if (tool === 'erase') {
      erasePointer = e.pointerId
      eraseClient = { x: e.clientX, y: e.clientY }
      const targets = shelfTargetsAlong(
        e.clientX,
        e.clientY,
        e.clientX,
        e.clientY,
      )
      erasePoint({
        ...strokePoint(e),
        radius: eraserSize / (b.zoom || 1),
        phase: 'start',
        page: page(),
        targets,
        target: targets[0],
      })
      return
    }
    const block = !audio && contentBlock(e.target, e.clientX, e.clientY)
    const inkAnchor =
      block && block !== d.body && surface.contains(block)
        ? { root: blockKey(block), ...blockOrigin(block) }
        : undefined
    const pt = strokePoint(e)
    inkDrawing = {
      inkAnchor,
      id: crypto.randomUUID(),
      pointer: e.pointerId,
      points: [pt, { x: pt.x + 0.05, y: pt.y }],
      color,
      width: penWidth,
      alpha: penAlpha,
      start: position(rootOf(e.target)),
    }
    inkDrawing.path = drawInk(
      { ...inkDrawing, stroke: inkDrawing.points },
      true,
    )
  }
  function moveInk(e) {
    if (boxDrag && boxDrag.pointer === e.pointerId) {
      e.preventDefault()
      e.stopImmediatePropagation()
      const rx = Math.max(0, Math.min(boxDrag.x0, e.clientX)),
        ry = Math.max(0, Math.min(boxDrag.y0, e.clientY)),
        rw = Math.min(w.innerWidth, Math.max(boxDrag.x0, e.clientX)) - rx,
        rh = Math.min(w.innerHeight, Math.max(boxDrag.y0, e.clientY)) - ry
      boxDrag.rect = { rx, ry, rw, rh }
      boxDrag.el.style.left = boxDrag.fr.left + rx + 'px'
      boxDrag.el.style.top = boxDrag.fr.top + ry + 'px'
      boxDrag.el.style.width = rw + 'px'
      boxDrag.el.style.height = rh + 'px'
      return
     }
    if (erasePointer === e.pointerId) {
      e.preventDefault()
      e.stopImmediatePropagation()
      const prev = eraseClient || { x: e.clientX, y: e.clientY }
      const targets = shelfTargetsAlong(prev.x, prev.y, e.clientX, e.clientY)
      eraseClient = { x: e.clientX, y: e.clientY }
      erasePoint({
        ...strokePoint(e),
        radius: eraserSize / (b.zoom || 1),
        phase: 'move',
        page: page(),
        targets,
        target: targets[0],
      })
      return
    }
    if (!inkDrawing || inkDrawing.pointer !== e.pointerId) return
    e.preventDefault()
    e.stopImmediatePropagation()
    const pts = inkDrawing.points,
      pt = strokePoint(e),
      last = pts.at(-1)
    if (Math.hypot(last.x - pt.x, last.y - pt.y) < 0.32 / (b.zoom || 1)) return
    pts.push(pt)
    inkDrawing.path.setAttribute('d', strokePath(pts))
  }
  function endInk(e) {
    if (boxDrag && boxDrag.pointer === e.pointerId) {
      if (e.type === 'pointerup') moveInk(e)
      const done = boxDrag
      boxDrag = null
      done.el.remove()
      if (
        e.type === 'pointerup' &&
        done.rect &&
        done.rect.rw >= 8 &&
        done.rect.rh >= 8
      ) {
        const { rx, ry, rw, rh } = done.rect
        openBoxShotNote({
          p: done.start,
          page: page(),
          words: audio && q('#words')?.open,
          label: done.start?.label || '框选截图',
          quote: '框选截图',
          htmlBox: {
            x: done.fr.left + rx,
            y: done.fr.top + ry,
            w: rw,
            h: rh,
          },
          doc: b.id,
          id: crypto.randomUUID(),
          time: Date.now(),
          text: '',
          style: 'none',
        })
      }
      return
    }
    if (erasePointer === e.pointerId) {
      if (e.type === 'pointerup') moveInk(e)
      erasePointer = null
      eraseClient = null
      finishErase()
      return
    }
    if (!inkDrawing || inkDrawing.pointer !== e.pointerId) return
    if (e.type !== 'pointerup') {
      inkDrawing.path.remove()
      inkDrawing = null
      return
    }
    moveInk(e)
    const n = {
      doc: b.id,
      id: inkDrawing.id,
      time: Date.now(),
      style: 'ink',
      color: inkDrawing.color,
      width: inkDrawing.width,
      alpha: inkDrawing.alpha,
      stroke: inkDrawing.points,
      quote: '手写笔迹',
      label: inkDrawing.start?.label || '手写笔迹',
      p: inkDrawing.start,
      page: page(),
      inkAnchor: inkDrawing.inkAnchor,
    }
    anchorInk(inkDrawing.path, n)
    inkDrawing = null
    checkpoint(b.id, n.id)
    db.notes.unshift(n)
    panel()
    schedule()
  }
  function exportHTML(appendix, css) {
    if (interactiveMode || !d) {
      const safe = DOMPurify.sanitize(lastRawHtml || '', {
        WHOLE_DOCUMENT: true,
        FORBID_TAGS: [
          'meta',
          'base',
          'iframe',
          'frame',
          'object',
          'embed',
          'link',
          'form',
          'script',
        ],
      })
      const doc = new DOMParser().parseFromString(safe, 'text/html')
      doc.body.insertAdjacentHTML('beforeend', appendix || '')
      doc.head.insertAdjacentHTML(
        'afterbegin',
        `<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none';img-src data:;font-src data:;style-src 'unsafe-inline';base-uri 'none';form-action 'none'">`,
      )
      const st = doc.createElement('style')
      st.textContent = (css || '') + 'body{overflow:visible!important;height:auto!important}.shelf-notebook{break-before:page}'
      doc.head.append(st)
      return '<!doctype html>' + doc.documentElement.outerHTML
    }
    commitZoom()
    const copy = d.documentElement.cloneNode(true)
    copy.classList.remove('shelf-clean', 'shelf-cloze', 'shelf-placing', 'shelf-erasing')
    delete copy.dataset.shelfTheme
    copy
      .querySelectorAll('.shelf-revealed')
      .forEach((el) => el.classList.remove('shelf-revealed'))
    copy
      .querySelectorAll('[data-cloze-mark],[data-color]')
      .forEach((el) => {
        el.removeAttribute('data-cloze-mark')
        el.removeAttribute('data-color')
      })
    copy
      .querySelectorAll(
        '.shelf-resize,.shelf-resize-e,.shelf-resize-s,.shelf-move',
      )
      .forEach((el) => el.remove())
    copy
      .querySelectorAll('[contenteditable]')
      .forEach((el) => el.removeAttribute('contenteditable'))
    copy
      .querySelectorAll('.shelf-textbox.editing')
      .forEach((el) => el.classList.remove('editing'))
    copy
      .querySelectorAll('[data-erased]')
      .forEach((el) => el.removeAttribute('data-erased'))
    copy
      .querySelectorAll(
        'script,iframe,object,embed,link,base,meta[http-equiv],dialog, audio,video',
      )
      .forEach((el) => el.remove())
    for (const el of copy.querySelectorAll(
      'p .shelf-textbox-body,p .shelf-textbox,p .shelf-symbol',
    )) {
      const span = d.createElement('span')
      for (const attr of el.attributes) span.setAttribute(attr.name, attr.value)
      span.style.display = 'block'
      span.append(...el.childNodes)
      el.replaceWith(span)
    }
    if (mat || audio)
      copy
        .querySelectorAll(
          'aside,#bar,#top,.player,footer,.tabs,#settings,#mobile,#alert,#empty',
        )
        .forEach((el) => el.remove())
    if (audio) {
      copy
        .querySelectorAll('body>header,#status,.line button:not(.opt)')
        .forEach((el) => el.remove())
      copy.querySelectorAll('button').forEach((el) => (el.disabled = true))
    }
    if (mat)
      copy
        .querySelectorAll('main [hidden]')
        .forEach((el) => el.removeAttribute('hidden'))
    if (course)
      for (const section of copy.querySelectorAll('main > section[data-ch]')) {
        const small = section.querySelector('h2 small')
        if (small)
          small.textContent =
            section.querySelectorAll(':scope > article').length + ' 题'
      }
    copy.querySelectorAll('details').forEach((el) => (el.open = true))
    copy.querySelectorAll('*').forEach((el) => {
      for (const a of [...el.attributes])
        if (
          /^on/i.test(a.name) ||
          a.name === 'srcdoc' ||
          /^javascript:/i.test(a.value.trim())
        )
          el.removeAttribute(a.name)
    })
    const body = copy.querySelector('body')
    if (rail) {
      const wrap = copy.querySelector(mat ? '#wrap' : '[data-study-layout]')
      wrap?.style.removeProperty('width')
      copy.querySelector('style[data-reader-column]')?.remove()
      const main = copy.querySelector(
        mat ? '#wrap > main' : '[data-study-layout] > main',
      )
      main?.style.removeProperty('width')
      main?.style.removeProperty('transform')
      main?.style.removeProperty('transform-origin')
      main?.style.removeProperty('margin-bottom')
    } else if (baseTransform) {
      body.style.width = baseTransform.width
      body.style.maxWidth = baseTransform.maxWidth
      body.style.boxSizing = baseTransform.boxSizing
      body.style.marginLeft = baseTransform.marginLeft
      body.style.marginRight = baseTransform.marginRight
      body.style.transform = baseTransform.transform
      body.style.transformOrigin = baseTransform.origin
      body.style.marginBottom = baseTransform.bottom
    }
    // The notes appendix starts below boxes placed in the bottom margin.
    const freeBottom = notesFor(b)
      .filter((n) => n.frame?.free && (!audio || n.page === page()))
      .reduce((bottom, n) => {
        const box = d.querySelector('.shelf-textbox[data-shelf="' + n.id + '"]')
        return box
          ? Math.max(bottom, n.frame.y + box.scrollHeight + 20)
          : bottom
      }, 0)
    if (freeBottom) {
      const spacer = d.createElement('div')
      spacer.setAttribute('aria-hidden', 'true')
      spacer.style.height = Math.max(0, freeBottom - d.body.clientHeight) + 'px'
      body.append(spacer)
    }
    body.insertAdjacentHTML('beforeend', appendix)
    const head = copy.querySelector('head')
    head.insertAdjacentHTML(
      'afterbegin',
      `<meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none';img-src data:;font-src data:;style-src 'unsafe-inline';base-uri 'none';form-action 'none'">`,
    )
    const style = d.createElement('style')
    style.textContent =
      css +
      `body{overflow:visible!important;height:auto!important} .shelf-textbox{max-height:none!important;overflow:visible!important} .shelf-notebook{break-before:page} ` +
      (mat || audio
        ? `#wrap,.layout{display:block!important;max-width:920px!important;margin:auto!important} main{padding-top:12px!important}.line{display:block!important}.opt{opacity:1!important;cursor:default!important} `
        : '')
    head.append(style)
    return '<!doctype html>' + copy.outerHTML
  }
  function paint(added) {
    if (stopped || !d) return
    const visible = (added ? [added] : notesFor(b)).filter(
      (n) => n.style !== 'none' && (!audio || n.page === page()),
    )
    const ids = new Map(visible.map((n) => [n.id, n]))
    const present = new Set()
    const revealedIds = new Set()
    if (!added)
      for (const m of all('mark[data-shelf].shelf-revealed'))
        if (m.dataset.shelf) revealedIds.add(m.dataset.shelf)
    // Keep unaffected nodes and selections intact, including after a quiz redraw.
    if (!added) {
      anchoredPaths.clear()
      unanchored.clear()
    }
    if (!added)
      for (const frame of all('.shelf-textbox,.shelf-symbol,.shelf-ink-layer'))
        frame.remove()
    for (const m of added ? [] : all('mark[data-shelf],.shelf-eq')) {
      const n = ids.get(m.dataset.shelf)
      if (n && m.tagName !== 'MARK') {
        present.add(n.id)
        decorate(m, n)
        if (m.tagName === 'MARK') m.title = n.text || ''
        continue
      }
      if (m.tagName === 'MARK') {
        const par = m.parentNode
        m.replaceWith(...m.childNodes)
        par.normalize()
      } else {
        m.classList.remove('shelf-eq')
        delete m.dataset.ink
        delete m.dataset.color
        delete m.dataset.clozeMark
        m.style.removeProperty('--ink')
        delete m.dataset.shelf
      }
    }
    for (const n of visible.reverse()) {
      if (present.has(n.id)) continue
      if (n.frame && !n.stroke) {
        drawText(n)
        continue
      }
      if (n.stroke) {
        drawInk(n)
        continue
      }
      if (n.eq) {
        const el = lookup(n.eq)
        if (el) {
          el.classList.add('shelf-eq')
          decorate(el, n)
          el.dataset.shelf = n.id
        }
      }
      const r = n.range
      if (!r?.raw) continue
      let nodes = null,
        hit = null
      const root = lookup(r.root)
      if (root) {
        nodes = texts(root)
        const txt = nodes.map((node) => node.data).join('')
        hit = locateQuote(txt, r)
      }
      if (!hit && d.body) {
        nodes = texts(d.body)
        const docTxt = nodes.map((node) => node.data).join('')
        hit = locateQuote(docTxt, r)
      }
      if (!hit || !nodes) {
        unanchored.add(n.id)
        continue
      }
      unanchored.delete(n.id)
      const { start, end } = hit
      let at = 0
      for (const node of nodes) {
        const left = Math.max(0, start - at),
          right = Math.min(node.length, end - at)
        at += node.length
        if (right > left) {
          const m = d.createElement('mark')
          m.dataset.shelf = n.id
          decorate(m, n)
          if (revealedIds.has(n.id) && m.dataset.clozeMark)
            m.classList.add('shelf-revealed')
          m.title = n.text || ''
          const part = d.createRange()
          part.setStart(node, left)
          part.setEnd(node, right)
          part.surroundContents(m)
        }
        if (at >= end) break
      }
    }
  }
  function clear() {
    if (boxDrag) {
      boxDrag.el.remove()
      boxDrag = null
    }
    if (w) w.getSelection()?.removeAllRanges()
    freshSelection = false
  }
  function syncJumpPill() {
    $('returnPoint').hidden = !backStack.length
    const pill = document.getElementById('jumpBack'),
      txt = document.getElementById('jumpBackText')
    if (pill) {
      pill.hidden = !backStack.length
      if (backStack.length && txt)
        txt.textContent =
          '返回' +
          (backStack.at(-1)?.label ? ' ' + backStack.at(-1).label : '原处')
    }
  }
  function rememberPosition(label = '') {
    if (audio || stopped || parked) return
    const cur = position()
    backStack.push({
      p: cur,
      label: label || cur?.label || '',
      filter: mat ? apiPage()?.get() : null,
      folds: all('details').map((el) => el.open),
    })
    if (backStack.length > 32) backStack.shift()
    syncJumpPill()
  }
  function goBack() {
    const v = backStack.pop()
    if (!v) return
    if (v.filter) apiPage().set(v.filter)
    all('details').forEach((item, i) => {
      if (i < v.folds.length) item.open = v.folds[i]
    })
    restore(v.p)
    syncJumpPill()
    schedule()
  }
  async function jump(n) {
    if (interactiveMode) {
      if (n.range || n.frame || n.eq || n.inkAnchor) {
        await switchHtmlMode(false)
        if (stopped || interactiveMode) return
        notify('已切至标注模式以定位该条标注')
      } else {
        postSandbox({ type: 'scrollTo', top: n.p?.top || 0 })
        return
      }
    }
    rememberPosition()
    if (audio && n.page) {
      const a = apiPage()
      if (page() !== n.page || a.state().mode !== 'all') a.switchTo(n.page)
      if (n.words) q('#words').open = true
    }
    if (mat) {
      const target =
        lookup(n.inkAnchor?.root || n.frame?.root || n.range?.root || n.eq) ||
        d.getElementById(n.p?.key)
      if (
        target?.closest('article')?.hidden ||
        !target?.getClientRects().length
      )
        apiPage().set({ mode: 2, chapter: '0', find: '' })
    }
    if (audio) paint()
    if (n.inkAnchor) {
      for (
        let node = lookup(n.inkAnchor.root || n.inkAnchor);
        node;
        node = node.parentElement
      )
        if (node.tagName === 'DETAILS') node.open = true
      const entry = anchoredPaths.get(n.id)
      if (entry) placePath(...entry)
    }
    const el = q('[data-shelf="' + n.id + '"]') || lookup(n.range?.root || n.eq)
    if (!el) {
      restore(n.p)
      return
    }
    for (let p = el; p; p = p.parentElement)
      if (p.tagName === 'DETAILS') p.open = true
    el.scrollIntoView({ block: 'center' })
    el.animate?.(
      [{ outline: '3px solid #db9617' }, { outline: '3px solid transparent' }],
      { duration: 1450 },
    )
  }
  // Keep the book itself immutable. Only the live iframe gets layout overrides.
  let sidebar,
    narrow,
    dismissSidebar,
    temporaryOpen = false
  function syncSidebar(keepPosition = true) {
    if (!sidebar || stopped || parked) return
    const pos = keepPosition ? position() : null
    const overlay = narrow.matches
    const visible = overlay ? temporaryOpen : b.sidebarOpen !== false
    d.documentElement.classList.toggle('shelf-narrow', overlay)
    d.documentElement.classList.toggle('shelf-closed', !visible)
    sidebar.inert = !visible
    showOutlineButton(visible)
    alignColumn()
    if (rail && (b.zoom || 1) < 1) trimPage()
    alignInk()
    if (pos) {
      if (mat) w.dispatchEvent(new w.Event('resize'))
      restore(pos)
      // Avoid reapplying an old position if the window resumes much later.
      const restored = w.scrollY,
        stamp = performance.now()
      requestAnimationFrame(() => {
        if (
          !stopped &&
          performance.now() - stamp < 120 &&
          Math.abs(w.scrollY - restored) < 2
        )
          restore(pos)
      })
      schedule()
    }
  }
  function setupSidebar() {
    sidebar = q(
      mat
        ? '#side'
        : audio
          ? '#nav'
          : '[data-study-layout] > [data-study-sidebar]',
    )
    if (!sidebar) return
    const layout = mat ? '#wrap' : audio ? '.layout' : '[data-study-layout]'
    const side = mat ? '#side' : audio ? '#nav' : '[data-study-sidebar]'
    const style = d.createElement('style')
    style.textContent = `
      html.shelf-closed ${side} { display:none!important }
      html.shelf-closed ${layout},html.shelf-narrow ${layout} {
        display:block!important; grid-template-columns:minmax(0,1fr)!important;
        max-width:${mat ? 960 : 1020}px!important; margin-inline:auto!important;
      }
      html.shelf-narrow:not(.shelf-closed) ${side} {
        display:block!important;position:fixed!important;inset:0 auto 0 0!important;
        height:100dvh!important;max-height:100dvh!important;width:min(340px,92vw)!important;
        overflow:auto!important;z-index:1000!important;background:white!important;
        padding:18px!important;box-shadow:6px 0 18px #0001;border-right:1px solid #d4d4d8!important;
      }
      html[data-shelf-theme="sepia"].shelf-narrow:not(.shelf-closed) ${side} {
        background:#f1e9d8!important;border-right-color:#dfd5c0!important;
      }
      html[data-shelf-theme="dark"].shelf-narrow:not(.shelf-closed) ${side} {
        background:#1c1c1e!important;border-right-color:#2c2c2e!important;
      }
      ${mat ? '#menu' : audio ? '#mobile' : '.shelf-no-menu'} {display:none!important}`
    d.head.append(style)
    if (rail) {
      const column = d.createElement('style')
      column.dataset.readerColumn = ''
      if (mat) {
        column.textContent = `
          html:root #wrap {display:flow-root!important;max-width:none!important;
            margin:0!important;padding:0!important;overflow-x:clip}
          html:not(.shelf-closed):not(.shelf-narrow) {--rail:285px}
          html:not(.shelf-narrow) #wrap > #side {position:fixed;inset:0 auto 0 0;
            width:285px;box-sizing:border-box;padding-inline:18px;background:#f8f9fb;border-right:1px solid #e5e5ea;z-index:100}
          #side input,#side select{border-radius:9px!important;border-color:#d2d2d7!important}
          #wrap > main {box-sizing:border-box;
            margin:0 0 0 var(--rail,0px)}
          html {scroll-padding-left:var(--rail,0px)}
        `
      } else {
        // 固定静态学习册侧栏，避免缩放时给 body 加 transform 导致 sticky 目录随滚动下坠
        const measuredSide =
          Math.round(sidebar.getBoundingClientRect().width) ||
          parseInt(w.getComputedStyle(sidebar).width, 10) ||
          224
        const railPx = Math.max(180, Math.min(300, measuredSide))
        const mainMax = parseFloat(w.getComputedStyle(surface).maxWidth)
        studyMainCap =
          Number.isFinite(mainMax) && mainMax >= 560
            ? Math.min(960, Math.round(mainMax))
            : 860
        column.textContent = `
          html:root body {margin:0!important}
          html:root body [data-study-layout] {display:flow-root!important;max-width:none!important;
            margin:0!important;padding:0!important;overflow-x:clip}
          html:not(.shelf-closed):not(.shelf-narrow) {--rail:${railPx}px}
          html:not(.shelf-narrow) [data-study-layout] > [data-study-sidebar] {
            position:fixed!important;inset:0 auto 0 0!important;
            width:var(--rail,${railPx}px)!important;height:100dvh!important;max-height:100dvh!important;
            overflow-y:auto!important;box-sizing:border-box!important;z-index:100!important}
          [data-study-layout] > main {box-sizing:border-box!important;max-width:none!important;
            margin:0 0 0 var(--rail,0px)!important}
          html {scroll-padding-left:var(--rail,0px)}
        `
      }
      d.head.append(column)
      let lastWidth = d.documentElement.clientWidth
      w.addEventListener('resize', () => {
        if (parked || stopped || lastWidth === d.documentElement.clientWidth)
          return
        lastWidth = d.documentElement.clientWidth
        alignColumn()
        if ((b.zoom || 1) < 1) trimPage()
        w.scrollTo(centerScroll(), w.scrollY)
      })
    }
    narrow = w.matchMedia(`(max-width:${mat ? 960 : audio ? 760 : 820}px)`)
    narrow.onchange = () => {
      temporaryOpen = false
      syncSidebar(false)
    }
    $('outline').onclick = outlineAction = () => {
      if (stopped) return
      cancelSelection(true)
      if (narrow.matches) temporaryOpen = !temporaryOpen
      else b.sidebarOpen = b.sidebarOpen === false
      syncSidebar()
    }
    const dismiss = () => {
      if (!temporaryOpen || !narrow.matches) return
      temporaryOpen = false
      syncSidebar(false)
    }
    dismissSidebar = dismiss
    d.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') dismiss()
    })
    d.addEventListener(
      'click',
      (e) => {
        if (!temporaryOpen) return
        if (
          !sidebar.contains(e.target) ||
          e.target.closest('a,#x,button.entry')
        )
          dismiss()
      },
      true,
    )
    syncSidebar(false)
  }
  async function openCourseLink(path) {
    const url = URL.parse(path)
    if (
      !url ||
      !['whut.ai-augmented.com', 'www.maruwa-g.com'].includes(url.host) ||
      url.username ||
      url.password
    ) {
      notify('该链接不属于已适配的课程网站')
      return
    }
    if (await dialog('在浏览器中打开课程链接？', esc(url.host), '打开')) {
      try {
        await api('courseLink', { url: url.href })
      } catch {
        notify('未能打开课程链接')
      }
    }
  }
  function postSandbox(msg) {
    if (!interactiveMode || stopped || !f?.contentWindow || !sandboxToken)
      return
    try {
      f.contentWindow.postMessage({ __shelf: sandboxToken, ...msg }, '*')
    } catch {}
  }
  function onSandboxMessage(e) {
    if (stopped || !interactiveMode || !f || e.source !== f.contentWindow)
      return
    const msg = e.data
    if (!msg || typeof msg !== 'object' || msg.__shelf !== sandboxToken) return
    if (msg.type === 'storage' && msg.data && typeof msg.data === 'object') {
      const next = {}
      let bytes = 2
      for (const [k, v] of Object.entries(msg.data)) {
        if (typeof k !== 'string' || typeof v !== 'string') continue
        const add = k.length * 2 + v.length * 2 + 8
        if (bytes + add > 524288) break
        next[k] = v
        bytes += add
      }
      b.sandboxStorage = next
      schedule()
    } else if (
      msg.type === 'download' &&
      typeof msg.base64 === 'string' &&
      msg.base64.length <= 36000000
    ) {
      const name =
        (typeof msg.name === 'string' && msg.name.trim().slice(0, 180)) ||
        '导出文件.txt'
      api('export', { name, base64: msg.base64 })
        .then((ok) => {
          if (ok) notify('已导出 ' + name)
        })
        .catch((err) => notify('导出失败 · ' + (err.message || err)))
    } else if (
      msg.type === 'clipboard' &&
      typeof msg.text === 'string' &&
      msg.text.length <= 262144
    ) {
      api('copyText', { text: msg.text })
        .then(() => notify('已复制到剪贴板'))
        .catch(() => {
          if (typeof copyPlainText === 'function')
            copyPlainText(msg.text)
              .then(() => notify('已复制到剪贴板'))
              .catch(() => {})
        })
    } else if (msg.type === 'progress') {
      sandboxScroll = {
        top: Math.max(0, Number(msg.top) || 0),
        height: Math.max(0, Number(msg.height) || 0),
        client: Math.max(120, Number(msg.client) || 600),
      }
      b.pos = {
        top: sandboxScroll.top,
        left: 0,
        label: b.title || '互动页面',
      }
      updateHtmlProgressUI(
        sandboxScroll.top,
        sandboxScroll.height,
        sandboxScroll.client,
      )
    } else if (msg.type === 'findResult') {
      showHtmlMatch(Number(msg.index) || 0, msg.total)
    } else if (msg.type === 'shortcut') {
      if (msg.action === 'find') find()
      else if (msg.action === 'findStep') findStep(!!msg.shift)
      else if (msg.action === 'tabStep') stepTab?.(!!msg.prev)
      else if (msg.action === 'zoom') {
        if (msg.key === '0') changeZoom(1)
        else if (msg.key === '+' || msg.key === '=')
          changeZoom(Math.min(12, Math.round(((b.zoom || 1) + 0.1) * 100) / 100))
        else if (msg.key === '-')
          changeZoom(Math.max(0.25, Math.round(((b.zoom || 1) - 0.1) * 100) / 100))
      }
    }
  }
  function syncModeUI() {
    if (stopped || parked) return
    $('reader').classList.toggle('interactive', interactiveMode)
    const btn = $('htmlMode')
    if (!btn) return
    if (!simple || !hasScript) {
      btn.hidden = true
      btn.onclick = null
      btn.setAttribute('aria-pressed', 'false')
      return
    }
    btn.hidden = false
    btn.setAttribute('aria-pressed', String(!interactiveMode))
    btn.innerHTML = interactiveMode
      ? `${icon('highlighter')}<span>标注模式</span>`
      : `${icon('sparkles')}<span>返回互动</span>`
    btn.title = interactiveMode
      ? '切至静态标注模式以划词高亮、记批注或遮挡背诵'
      : '返回完整离线互动模式'
    btn.onclick = () => switchHtmlMode(!interactiveMode)
  }
  async function switchHtmlMode(nextInteractive) {
    if (stopped || !simple || !hasScript) return
    if (nextInteractive === interactiveMode) return
    b.htmlMode = nextInteractive ? 'interactive' : 'static'
    closeHtmlFind(false)
    cancelSelection?.(true)
    setTool?.('select')
    schedule()
    await reloadHTML(true)
  }
  async function init(isReload = false) {
    let html = await api('html', { id: b.id })
    if (stopped) return
    lastRawHtml = html
    window.removeEventListener('message', onSandboxMessage)
    hasScript = simple ? hasExecutableScript(html) : false
    interactiveMode = hasScript && b.htmlMode !== 'static'
    // Always replace the iframe on reload/mode switch so WebKit never carries stale sandbox flags.
    if (isReload && f.isConnected) {
      const nf = document.createElement('iframe')
      f.replaceWith(nf)
      f = nf
    }
    if (interactiveMode) {
      sandboxToken =
        typeof crypto?.randomUUID === 'function'
          ? crypto.randomUUID()
          : String(Math.random()).slice(2) + Date.now()
      f.setAttribute('aria-label', b.title)
      f.sandbox = 'allow-scripts allow-forms allow-modals'
      window.addEventListener('message', onSandboxMessage)
      const load = new Promise((r) => (f.onload = r))
      f.srcdoc = buildInteractiveHTML(html, sandboxToken, b.sandboxStorage, {
        theme: typeof currentTheme === 'function' ? currentTheme() : 'light',
        zoom: b.zoom || 1,
        font: b.font || 100,
        scrollTop: b.pos?.top || 0,
      })
      if (!isReload) {
        if (warmTab) $('paper').append(f)
        else $('paper').replaceChildren(f)
      }
      await load
      if (stopped) return
      w = null
      d = null
      $('outline').hidden = true
      $('outline').onclick = null
      $('htmlFind').hidden = true
      $('htmlFindText').value = ''
      showHtmlMatch(0, null)
      wireHtmlFind()
      wireHtmlPager()
      syncModeUI()
      if (!parked) api('watchHTML', { id: b.id }).catch(() => {})
      return
    }
    if (mat) {
      html = html.replace("a.innerText+' '", "a.textContent+' '")
      html = html.replace(
        /function fit\(\)\{[\s\S]*?\n\}\ndocument.fonts.ready/,
        `function fit(){
        const eq=all('.eq');for(const e of eq) e.style.fontSize='';
        const changes=[];
        for(const e of eq)if(e.clientWidth&&e.scrollWidth>e.clientWidth+1)
          changes.push([e,Math.max(12,parseFloat(getComputedStyle(e).fontSize)*(e.clientWidth-3)/e.scrollWidth)]);
        for(const [e,sz] of changes)e.style.fontSize=sz+'px';
      }
      document.fonts.ready`,
      )
    }
    const extra = mat
      ? `window.StudyPage={get:()=>({mode,chapter:chapter.value,find:find.value}),set:x=>{mode=x.mode;chapter.value=x.chapter;find.value=x.find;filter()}}`
      : `window.StudyPage={state:()=>s,switchTo:id=>{s.mode='all';go(id)},parse:validate,replace:v=>{s=v;render()}}`
    // Keep an accessible name without a native tooltip over the page.
    f.setAttribute('aria-label', b.title)
    if (simple) {
      html = DOMPurify.sanitize(html, {
        WHOLE_DOCUMENT: true,
        FORBID_TAGS: [
          'meta',
          'base',
          'iframe',
          'frame',
          'object',
          'embed',
          'link',
          'form',
        ],
      })
      f.sandbox = 'allow-same-origin allow-scripts'
      html =
        "<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; font-src data:; media-src data:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'\">" +
        html
    } else {
      if (audio)
        html = html
          .replace('localStorage.getItem(storageKey)', () =>
            b.quiz
              ? JSON.stringify(JSON.stringify(b.quiz)).replaceAll(
                  '<',
                  '\\u003c',
                )
              : 'null',
          )
          .replace(
            'localStorage.setItem(storageKey,JSON.stringify(s))',
            'window.dispatchEvent(new Event("shelfchange"))',
          )
      html += '<' + 'script>' + extra + '</' + 'script>'
    }
    const load = new Promise((r) => (f.onload = r))
    f.srcdoc = html
    if (!isReload) {
      if (warmTab) $('paper').append(f)
      else $('paper').replaceChildren(f)
    }
    await load
    if (stopped) return
    w = f.contentWindow
    d = f.contentDocument
    d.documentElement.dataset.shelfTheme =
      typeof currentTheme === 'function' ? currentTheme() : 'light'
    const style = d.createElement('style')
    style.textContent = `html{scroll-behavior:auto!important}mark[data-shelf],.shelf-eq{background:transparent;color:inherit!important;cursor:text;user-select:text!important;-webkit-user-select:text!important}
    [data-shelf][data-ink="highlight"]{background:color-mix(in srgb,var(--ink) 54%,transparent)!important;border-radius:3px;box-decoration-break:clone;-webkit-box-decoration-break:clone}
    [data-shelf][data-ink="bold"]{font-weight:800!important;-webkit-text-stroke:.35px}
    [data-shelf][data-ink="underline"],[data-shelf][data-ink="strike"]{text-decoration-line:underline;text-decoration-color:color-mix(in srgb,var(--ink),black 30%);text-decoration-thickness:2px;text-underline-offset:3px}
    [data-shelf][data-ink="strike"]{text-decoration-line:line-through}
    article{scroll-margin-top:86px}
     .eq{cursor:pointer} .opt span,.stem,.line p{user-select:text!important;-webkit-user-select:text!important} `
    // The formula sheet wraps KaTeX displays in individual flex items.
    // A fraction's ink can extend beyond the line box. With overflow:auto
    // WebKit then reserves both scrollbars, clipping otherwise short formulas.
    if (simple && !mat)
      style.textContent += `img{max-width:100%;height:auto}`
    if (simple && q('.math > .eq > .katex-display'))
      style.textContent += `
        .math:has(> .eq > .katex-display) { flex-wrap:wrap }
        .math > .eq:has(> .katex-display) {
          overflow:visible!important; flex-shrink:0; padding-block:.2em;
        }
      `
    d.head.append(style)
    style.textContent += `::highlight(shelf-find){background-color:rgba(250,216,89,0.40);color:inherit}::highlight(shelf-find-active){background-color:rgba(245,158,11,0.56);color:#111}html.shelf-clean [data-shelf][data-ink]{background:transparent!important;text-decoration:none!important;-webkit-text-stroke:0!important;font-weight:inherit!important}html.shelf-clean :is(.shelf-symbol,.shelf-textbox,.shelf-ink-layer){visibility:hidden!important;pointer-events:none!important}`
    style.textContent += `html.shelf-cloze :is([data-cloze-mark],[data-cloze]):not(.shelf-revealed){background:#263547!important;color:transparent!important;border-radius:3.5px;cursor:pointer!important;user-select:none!important;-webkit-user-select:none!important}html.shelf-cloze :is([data-cloze-mark],[data-cloze]):not(.shelf-revealed) *{opacity:0!important}html.shelf-cloze :is([data-cloze-mark],[data-cloze]).shelf-revealed{outline:1px dashed #0071e388;cursor:pointer!important}`
    style.textContent += `html[data-shelf-theme="sepia"],html[data-shelf-theme="sepia"] body{background:#f7f1e3!important;color:#2b241a!important}html[data-shelf-theme="sepia"] :is(#wrap>#side,[data-study-sidebar]){background:#f1e9d8!important;border-right-color:#e2d8c3!important}html[data-shelf-theme="dark"],html[data-shelf-theme="dark"] body{background:#141416!important;color:#f5f5f7!important}html[data-shelf-theme="dark"] :is(#wrap>#side,nav,aside){background:#1c1c1e!important;color:#f5f5f7!important;border-color:#2c2c2e!important}html[data-shelf-theme="dark"] :is(input,select,button:not([data-shelf])){background-color:#252528;color:#f5f5f7;border-color:#3a3a3c}html[data-shelf-theme="dark"] [data-shelf][data-ink="highlight"]{background:color-mix(in srgb,var(--ink) 36%,transparent)!important;color:#f5f5f7!important}html[data-shelf-theme="dark"].shelf-cloze :is([data-cloze-mark],[data-cloze]):not(.shelf-revealed){background:#2d425c!important;color:transparent!important}`
    style.textContent += `.shelf-placing body,.shelf-placing main *{cursor:crosshair!important}[data-erased="1"]{background:transparent!important;text-decoration:none!important;-webkit-text-stroke:0!important;font-weight:inherit!important}.shelf-textbox{position:absolute;z-index:20;width:96px;min-width:56px;max-width:min(520px,95vw);min-height:28px;margin:0;touch-action:none;user-select:none;-webkit-user-select:none;box-sizing:border-box;background:rgba(255,250,224,0.56);backdrop-filter:blur(1.5px);border:1px solid rgba(186,158,72,0.52);border-radius:4px;padding:6px 8px 6px 8px;color:#1f1b10;white-space:pre-wrap;overflow-wrap:anywhere;text-align:left;font:14px/1.45 -apple-system,sans-serif;box-shadow:0 1px 2px rgba(68,48,10,0.06);cursor:grab;overflow:visible}.shelf-textbox-body{min-height:1.35em;outline:none;white-space:pre-wrap;overflow-wrap:anywhere}.shelf-textbox-body:empty::before{content:'输入文字…';color:#8c8162;pointer-events:none}.shelf-textbox.editing{cursor:text;user-select:text;-webkit-user-select:text;background:rgba(255,252,236,0.84);border:1px dashed #0071e3;box-shadow:0 0 0 2px rgba(0,113,227,0.18);z-index:1001;padding-top:10px}.shelf-textbox.editing .shelf-textbox-body{cursor:text;user-select:text;-webkit-user-select:text}.shelf-move{position:absolute;top:-5px;left:10px;right:10px;height:12px;cursor:move;opacity:0;transition:opacity .12s;display:flex;align-items:center;justify-content:center}.shelf-move::after{content:'';width:22px;height:3px;border-radius:2px;background:#0071e399}.shelf-textbox.editing .shelf-move,.shelf-textbox:hover .shelf-move{opacity:1}.shelf-resize-e,.shelf-resize-s,.shelf-resize-se{position:absolute;box-sizing:border-box;background:#fff;border:1.5px solid #0071e3;border-radius:2px;opacity:0;transition:opacity .12s;z-index:3}.shelf-resize-e{right:-4px;top:50%;width:7px;height:14px;transform:translateY(-50%);cursor:ew-resize}.shelf-resize-s{bottom:-4px;left:50%;width:14px;height:7px;transform:translateX(-50%);cursor:ns-resize}.shelf-resize-se{right:-4px;bottom:-4px;width:9px;height:9px;border-radius:50%;cursor:nwse-resize}.shelf-textbox:hover :is(.shelf-resize-e,.shelf-resize-s,.shelf-resize-se),.shelf-textbox.editing :is(.shelf-resize-e,.shelf-resize-s,.shelf-resize-se){opacity:1}.shelf-textbox.moving{cursor:grabbing;z-index:1002;opacity:.92;box-shadow:0 4px 14px #301c0440}.shelf-textbox:hover:not(.editing){outline:1px solid rgba(0,113,227,0.55)}.shelf-symbol{position:absolute;z-index:20;font:700 16px/1 -apple-system,sans-serif;color:var(--ink);text-shadow:0 1px 1px #fff;cursor:grab;user-select:none;-webkit-user-select:none;transform:translate(-50%,-50%)}.shelf-symbol.moving{cursor:grabbing;z-index:1002}.shelf-symbol:hover,.shelf-symbol.selected{outline:1.5px dashed #0071e3;outline-offset:2px;border-radius:3px}`
    const cursor = 'data:image/svg+xml,' + encodeURIComponent(icons.eraser)
    style.textContent += `html.shelf-erasing,html.shelf-erasing body,html.shelf-erasing body * {
      cursor:url("${cursor}") 4 19, crosshair!important;
    } html.shelf-erasing [data-shelf]:hover { outline:1px dashed #aa5353; }`
    if (simple) {
      course = materialCourse(d)
      if (course) mat = true
    }
    studyRail =
      !mat &&
      !audio &&
      !!q('[data-study-layout] > [data-study-sidebar]') &&
      !!q('[data-study-layout] > main')
    rail = mat || studyRail
    surface = mat
      ? q('#wrap > main')
      : studyRail
        ? q('[data-study-layout] > main')
        : d.body
    setupSidebar()
    $('htmlFind').hidden = true
    $('htmlFindText').value = ''
    showHtmlMatch(0, null)
    wireHtmlFind()
    const p = b.pos
    if (mat) {
      q('#side').style.scrollBehavior = 'auto'
      const currentLink =
        p?.key && d.querySelector('nav a[href="#' + p.key + '"]')
      if (currentLink) {
        currentLink.classList.add('here')
        currentLink.scrollIntoView({ block: 'nearest' })
      }
    }
    if (audio) {
      const player = q('#audio')
      if (p?.page === page()) {
        q('#words').open = p.words
        if (p.seconds) {
          seek = p.seconds
          const apply = () => {
            if (p.page === page()) player.currentTime = seek
            seek = null
          }
          if (player.readyState) apply()
          else player.addEventListener('loadedmetadata', apply, { once: true })
        }
      }
      player.addEventListener('timeupdate', () => {
        if (!stopped && Date.now() - (playTime || 0) > 1600) {
          playTime = Date.now()
          schedule()
        }
      })
      player.addEventListener('pause', () => {
        if (!stopped) schedule()
      })
      w.addEventListener('shelfchange', schedule)
      observer = new MutationObserver((records) => {
        if (
          !records.some(
            (r) => r.target === q('#words') || r.target === q('#list'),
          )
        )
          return
        clearTimeout(redraw)
        redraw = setTimeout(paint, 25)
      })
      for (const id of ['#list', '#words'])
        observer.observe(q(id), { childList: true })
      q('#storage').style.display = 'none'
      q('#exp').onclick = () =>
        api('export', {
          name: '高级英语听力练习记录.json',
          text: JSON.stringify(apiPage().state()),
        })
      q('#imp').onclick = async () => {
        const raw = await api('old')
        if (!raw) return
        try {
          const v = apiPage().parse(JSON.parse(raw))
          q('#prefs').close()
          if (
            await dialog(
              '导入听力记录？',
              '已作答 ' +
                Object.keys(v.ans).length +
                ' 题，错题 ' +
                Object.keys(v.wrong).length +
                ' 道。导入会替换当前听力练习进度，笔记不受影响。',
              '替换记录',
            )
          ) {
            player.pause()
            player.currentTime = 0
            apiPage().replace(v)
            await window.flushShelf()
          }
        } catch {
          notify('请选择原听力程序导出的 JSON 记录')
        }
      }
    } else {
      if (mat && p?.filter) apiPage().set(p.filter)
      if (p?.folds)
        all('details').forEach((el, i) => (el.open = p.folds[i] ?? el.open))
      if (mat && q('#print')) q('#print').hidden = true
      course?.update()
    }
    if (rail || (b.zoom && b.zoom !== 1)) applyScale(b.zoom || 1)
    if (!rail) {
      let lastFlowW = d.documentElement.clientWidth
      w.addEventListener('resize', () => {
        if (parked || stopped || lastFlowW === d.documentElement.clientWidth)
          return
        lastFlowW = d.documentElement.clientWidth
        if (b.zoom && b.zoom !== 1) {
          alignFlow()
          clampTextBoxes()
          alignInk()
        }
      })
    }
    if (b.font && b.font !== 100) font(true)
    paint()
    // WebKit can pause animation frames in an occluded or offscreen window.
    await Promise.race([d.fonts.ready, wait(700)])
    await new Promise((resolve) => {
      const timeout = setTimeout(resolve, 80)
      requestAnimationFrame(() => {
        clearTimeout(timeout)
        resolve()
      })
    })
    if (stopped) return
    course?.fit()
    alignColumn()
    restore(p)
    wireHtmlPager()
    w.addEventListener('scroll', () => {
      if (!stopped && !parked) {
        if (selected) {
          const sel = w.getSelection()
          if (!sel || sel.isCollapsed) cancelSelection()
          else $('bubble').hidden = true
        }
        queueHtmlProgress()
        schedule()
      }
    })
    d.addEventListener(
      'toggle',
      () => {
        queueHtmlProgress()
        schedule()
      },
      true,
    )
    d.addEventListener('input', schedule, true)
    d.addEventListener('mousedown', (e) => {
      if (e.target.closest?.('.shelf-textbox.editing')) return
      commitZoom()
      skipClick = false
      freshSelection = false
      if (e.button === 0) pointerInFrame = true
      if (selected || pending || !$('bubble').hidden) cancelSelection()
    })
    d.addEventListener('pointerdown', commitZoom, true)
    d.addEventListener('pointerdown', beginInk, true)
    d.addEventListener('pointermove', moveInk, true)
    d.addEventListener('pointerup', endInk, true)
    d.addEventListener('pointercancel', endInk, true)
    d.addEventListener('keydown', shortcuts, true)
    d.addEventListener('mouseup', selection)
    const onOutsideMouseUp = (e) => {
      if (!pointerInFrame || stopped || parked) return
      selection(e)
    }
    window.addEventListener('mouseup', onOutsideMouseUp)
    f._onOutsideMouseUp = onOutsideMouseUp
    d.addEventListener('keyup', (e) => {
      if (e.key.startsWith('Arrow') && e.shiftKey) selection({ button: 0 })
    })
    d.addEventListener(
      'click',
      (e) => {
        schedule()
        const el = e.target,
          mark = el.closest('[data-shelf]')
        if (
          el.closest(
            '.shelf-textbox.editing,.shelf-resize,.shelf-resize-e,.shelf-resize-s,.shelf-move',
          )
        )
          return
        if (
          tool === 'textbox' &&
          !el.closest(
            'nav,aside,#bar,.player,body>header #settings,.shelf-textbox',
          )
        ) {
          e.preventDefault()
          e.stopImmediatePropagation()
          placeText(newFrame(el, e.clientX, e.clientY))
          return
        }
        if (
          tool.startsWith('symbol-') &&
          !el.closest(
            'nav,aside,#bar,.player,body>header #settings,.shelf-textbox,.shelf-symbol',
          )
        ) {
          e.preventDefault()
          e.stopImmediatePropagation()
          placeSymbol(newFrame(el, e.clientX, e.clientY), activeSymbolText())
          return
        }
        if (
          skipClick ||
          (tool === 'ink' && !el.closest('nav,aside,button,summary,input'))
        ) {
          e.preventDefault()
          e.stopImmediatePropagation()
          return
        }
        if (selected && pending) {
          // The click following a drag can land on an existing <mark>.
          // Keep the new selection action and never open the old note editor.
          e.preventDefault()
          e.stopImmediatePropagation()
          return
        }
        // A drag over an existing mark must create a new selection action.
        // The browser may collapse Selection before click on nested <mark>.
        if (freshSelection || !w.getSelection().isCollapsed) {
          freshSelection = false
          e.preventDefault()
          e.stopImmediatePropagation()
          return
        }
        if ((simple || mat) && el.closest('a')) {
          e.preventDefault()
          const path = el.closest('a').getAttribute('href')
          if (course && e.isTrusted && path?.startsWith('https://')) {
            openCourseLink(path)
            return
          }
          if (path?.startsWith('#')) {
            const destination = d.getElementById(path.slice(1))
            if (destination) {
              rememberPosition()
              destination.scrollIntoView({ block: 'start' })
            }
          }
        }
        if (!w.getSelection().isCollapsed) {
          if (el.closest('.opt,a')) {
            e.preventDefault()
            e.stopImmediatePropagation()
          }
          return
        }
        if (mark && !cleanPage) {
          e.preventDefault()
          e.stopImmediatePropagation()
          if (
            d.documentElement.classList.contains('shelf-cloze') &&
            mark.dataset.clozeMark
          ) {
            const id = mark.dataset.shelf
            if (id) {
              const els = all('[data-shelf="' + CSS.escape(id) + '"]')
              const show = !mark.classList.contains('shelf-revealed')
              els.forEach((m) => m.classList.toggle('shelf-revealed', show))
            }
            return
          }
          const n = db.notes.find((n) => n.id === mark.dataset.shelf)
          if (n) hit(n)
          return
        }
        const clozeEl = el.closest?.('[data-cloze]')
        if (clozeEl && d.documentElement.classList.contains('shelf-cloze')) {
          e.preventDefault()
          e.stopImmediatePropagation()
          clozeEl.classList.toggle('shelf-revealed')
          return
        }
        if (
          !mark &&
          tool === 'select' &&
          !cleanPage &&
          !d.documentElement.classList.contains('shelf-cloze') &&
          !el.closest('nav,aside,button,summary,input,select,a')
        ) {
          const caret = d.caretRangeFromPoint?.(e.clientX, e.clientY)
          const node = caret?.startContainer
          if (node?.nodeType === 3 && node.data) {
            const off = caret.startOffset,
              lo = Math.max(0, off - 14),
              hi = Math.min(node.data.length, off + 15),
              sub = node.data.slice(lo, hi)
            const rel = off - lo
            let citeNum = ''
            for (const m of sub.matchAll(/\[(\d{1,3})(?:\s*[,，–-]\s*\d{1,3})*\]/g)) {
              if (rel >= m.index && rel <= m.index + m[0].length) {
                citeNum = m[1]
                break
              }
            }
            if (citeNum) {
              const byId =
                d.getElementById('ref-' + citeNum) ||
                d.getElementById('ref' + citeNum) ||
                d.getElementById('bib' + citeNum) ||
                d.getElementById('cite-' + citeNum)
              const refRx = new RegExp(`^(?:\\[${citeNum}\\]|${citeNum}\\.)\\s+\\S`)
              const targetRef =
                byId ||
                [...d.querySelectorAll('li,p,div.ref,dd')].findLast((item) =>
                  refRx.test((item.textContent || '').trim()),
                )
              if (targetRef && !targetRef.contains(node)) {
                e.preventDefault()
                rememberPosition()
                targetRef.scrollIntoView({ block: 'center' })
                targetRef.animate?.(
                  [
                    { outline: '2.5px solid #0071e3' },
                    { outline: '2.5px solid transparent' },
                  ],
                  { duration: 1350 },
                )
                return
              }
            }
          }
        }
        const eq = el.closest('.eq,.katex')
        if (eq && mat) {
          const group = eq.closest('.eq') || eq
          const a = group.closest('article')
          offer(
            {
              eq: key(group),
              p: position(),
              label: a?.querySelector('h3')?.innerText || '公式',
              quote:
                [...group.querySelectorAll('annotation')]
                  .map((x) => x.textContent)
                  .join(' ') ||
                [...group.querySelectorAll('math')]
                  .map((m) =>
                    m.lastChild?.nodeType === 3
                      ? m.lastChild.data
                      : m.textContent,
                  )
                  .join(' ') ||
                group.textContent.trim() ||
                '公式',
            },
            group.getBoundingClientRect(),
          )
        }
      },
      true,
    )
    syncModeUI()
    if (!audio && !stopped && !parked)
      api('watchHTML', { id: b.id }).catch(() => {})
  }
  async function reloadHTML(modeSwitch = false) {
    if (reloading || stopped || audio) return
    reloading = true
    try {
      const wasCloze = !!d?.documentElement?.classList.contains('shelf-cloze')
      const wasClean = !!d?.documentElement?.classList.contains('shelf-clean')
      const curTool = tool
      if (d) b.pos = position()
      else if (interactiveMode)
        b.pos = {
          top: sandboxScroll.top || 0,
          left: 0,
          label: b.title || '互动页面',
        }
      clearHtmlHighlights()
      if (posFrame && w) {
        w.cancelAnimationFrame(posFrame)
        posFrame = 0
      }
      clearTimeout(settleZoom)
      if (zoomFrame) cancelAnimationFrame(zoomFrame)
      if (f._onOutsideMouseUp) {
        window.removeEventListener('mouseup', f._onOutsideMouseUp)
        f._onOutsideMouseUp = null
      }
      if (narrow) {
        narrow.onchange = null
        narrow = null
      }
      sidebar = null
      dismissSidebar = null
      temporaryOpen = false
      fontTag = null
      pageSize?.disconnect()
      pageSize = null
      inkResize?.disconnect()
      inkResize = null
      observer?.disconnect()
      observer = null
      clearTimeout(redraw)
      clearTimeout(inkFallback)
      if (inkLayoutFrame && w) {
        w.cancelAnimationFrame(inkLayoutFrame)
        inkLayoutFrame = 0
      }
      anchoredPaths.clear()
      unanchored.clear()
      boxDrag = null
      inkDrawing = null
      pointerInFrame = false
      mat = b.kind === 'material'
      course = null
      studyRail = false
      rail = mat
      await init(true)
      if (stopped) return
      if (!interactiveMode && d) {
        if (wasCloze) d.documentElement.classList.add('shelf-cloze')
        if (wasClean) d.documentElement.classList.add('shelf-clean')
        d.documentElement.classList.toggle('shelf-erasing', curTool === 'erase')
        d.documentElement.classList.toggle(
          'shelf-placing',
          curTool === 'box' ||
            curTool === 'textbox' ||
            curTool.startsWith('symbol-') ||
            curTool === 'ink',
        )
      }
      if (!$('notes').hidden) panel(true)
      if (modeSwitch) {
        notify(
          interactiveMode
            ? '已切换至离线互动模式（进度与导出已自动适配）'
            : '已切换至标注模式（可划词高亮、记笔记与遮挡背诵）',
        )
      } else {
        const lost = unanchored.size
        notify(
          lost
            ? `原文件已更新并自动刷新（${lost} 条标注原文有改动，可在侧栏点「重绑」）`
            : '检测到原文件已更新，已自动刷新',
        )
      }
    } finally {
      reloading = false
    }
  }
  let findQuery = '',
    findRanges = [],
    findIndex = -1
  function showHtmlMatch(index, total) {
    const el = $('htmlFindCount')
    if (!el) return
    if (typeof total !== 'number') {
      el.hidden = true
      el.textContent = ''
      el.classList.remove('miss')
      return
    }
    el.hidden = false
    el.classList.toggle('miss', total === 0)
    el.textContent = total === 0 ? '0/0' : `${index + 1}/${total}`
  }
  function paintFindHighlights() {
    const reg = w?.CSS?.highlights
    if (!reg) return
    if (!findRanges.length) {
      reg.delete('shelf-find')
      reg.delete('shelf-find-active')
      return
    }
    const passive = findRanges.filter((_, i) => i !== findIndex)
    if (passive.length) reg.set('shelf-find', new w.Highlight(...passive))
    else reg.delete('shelf-find')
    const active = findRanges[findIndex]
    if (active) reg.set('shelf-find-active', new w.Highlight(active))
    else reg.delete('shelf-find-active')
  }
  function collectFindRanges(query) {
    if (!d?.body || !query) return []
    const needle = query.toLowerCase()
    const skipSel =
      'script,style,template,noscript,svg,math,.katex-mathml,annotation,nav,aside,#bar,.player,select,.shelf-textbox,.shelf-symbol,[hidden]'
    const blockSel =
      'p,li,td,th,dd,dt,h1,h2,h3,h4,h5,h6,blockquote,pre,figcaption,summary,.stem,.opt,.eq,article,section,div,body'
    const runs = []
    let curBlock = null,
      curNodes = []
    const walker = d.createTreeWalker(d.body, 4)
    for (let node; (node = walker.nextNode()); ) {
      if (!node.data) continue
      const p = node.parentElement
      if (!p || p.closest(skipSel)) continue
      const blk = p.closest(blockSel) || d.body
      if (blk !== curBlock) {
        if (curNodes.length) runs.push(curNodes)
        curBlock = blk
        curNodes = [node]
      } else curNodes.push(node)
    }
    if (curNodes.length) runs.push(curNodes)
    const out = []
    for (const nodes of runs) {
      let full = ''
      const ends = []
      for (const n of nodes) {
        full += n.data
        ends.push(full.length)
      }
      const hay = full.toLowerCase()
      if (hay.length !== full.length) {
        for (const n of nodes) {
          const low = n.data.toLowerCase()
          if (low.length !== n.data.length) continue
          for (
            let pos = 0;
            (pos = low.indexOf(needle, pos)) >= 0;
            pos += needle.length
          ) {
            const r = d.createRange()
            r.setStart(n, pos)
            r.setEnd(n, pos + needle.length)
            out.push(r)
          }
        }
        continue
      }
      let ni = 0
      for (
        let pos = 0;
        (pos = hay.indexOf(needle, pos)) >= 0;
        pos += needle.length
      ) {
        const endPos = pos + needle.length
        while (ni < ends.length - 1 && ends[ni] <= pos) ni++
        let ei = ni
        while (ei < ends.length - 1 && ends[ei] < endPos) ei++
        const startBase = ni ? ends[ni - 1] : 0
        const endBase = ei ? ends[ei - 1] : 0
        const r = d.createRange()
        r.setStart(nodes[ni], pos - startBase)
        r.setEnd(nodes[ei], endPos - endBase)
        out.push(r)
      }
    }
    return out
  }
  function revealFindMatch(range) {
    if (!range || !w) return
    let opened = false
    for (let p = range.startContainer.parentElement; p; p = p.parentElement) {
      if (p.tagName === 'DETAILS' && !p.open) {
        p.open = true
        opened = true
      }
    }
    if (opened) {
      alignInk()
      schedule()
    }
    const rect = range.getBoundingClientRect()
    if (rect.height || rect.width) {
      const pad = Math.max(92, (w.innerHeight - rect.height) * 0.44)
      w.scrollTo({
        left: w.scrollX,
        top: Math.max(0, w.scrollY + rect.top - pad),
        behavior: 'auto',
      })
    } else {
      range.startContainer.parentElement?.scrollIntoView({ block: 'center' })
    }
  }
  function clearHtmlHighlights() {
    findQuery = ''
    findRanges = []
    findIndex = -1
    if (interactiveMode) {
      postSandbox({ type: 'findClear' })
      showHtmlMatch(0, null)
      return
    }
    w?.CSS?.highlights?.delete('shelf-find')
    w?.CSS?.highlights?.delete('shelf-find-active')
    showHtmlMatch(0, null)
  }
  function closeHtmlFind(returnFocus = true) {
    clearHtmlHighlights()
    if ($('htmlFind')) $('htmlFind').hidden = true
    if ($('htmlFindText')) $('htmlFindText').value = ''
    if (returnFocus) (w || f)?.focus?.()
  }
  function runHtmlFind(reverse = false, step = false) {
    if (stopped || parked) return
    const query = $('htmlFindText')?.value.trim() || ''
    if (!query) {
      clearHtmlHighlights()
      return
    }
    if (interactiveMode) {
      findQuery = query
      postSandbox({ type: 'find', query, reverse, step })
      return
    }
    if (!d) return
    const stale =
      findRanges.length > 0 && !findRanges[0].startContainer?.isConnected
    if (query !== findQuery || stale) {
      findQuery = query
      findRanges = collectFindRanges(query)
      if (!findRanges.length) {
        findIndex = -1
        paintFindHighlights()
        showHtmlMatch(0, 0)
        return
      }
      if (reverse) findIndex = findRanges.length - 1
      else {
        const firstInView = findRanges.findIndex(
          (r) => r.getBoundingClientRect().bottom >= 56,
        )
        findIndex = firstInView >= 0 ? firstInView : 0
      }
    } else if (findRanges.length) {
      if (step)
        findIndex =
          (findIndex + (reverse ? -1 : 1) + findRanges.length) %
          findRanges.length
    } else {
      showHtmlMatch(0, 0)
      return
    }
    paintFindHighlights()
    showHtmlMatch(findIndex, findRanges.length)
    revealFindMatch(findRanges[findIndex])
  }
  function find() {
    if (stopped || parked) return
    cancelSelection(true)
    setTool('select')
    $('htmlFind').hidden = false
    const input = $('htmlFindText')
    input.focus()
    input.select()
    if (input.value.trim()) runHtmlFind(false, false)
  }
  function findStep(reverse = false) {
    if (stopped || parked) return
    if (!$('htmlFindText').value.trim()) {
      find()
      return
    }
    if ($('htmlFind').hidden) $('htmlFind').hidden = false
    runHtmlFind(reverse, true)
  }
  function wireHtmlFind() {
    $('find').onclick = find
    const input = $('htmlFindText')
    const onInput = (e) => {
      if (e?.isComposing) return
      runHtmlFind(false, false)
    }
    input.oninput = onInput
    input.onsearch = onInput
    input.oncompositionend = () => runHtmlFind(false, false)
    input.onkeydown = (e) => {
      if (e.isComposing || e.keyCode === 229) return
      if (e.key === 'Enter') {
        e.preventDefault()
        runHtmlFind(e.shiftKey, true)
      } else if (
        (e.key === 'ArrowDown' || e.key === 'ArrowUp') &&
        findQuery &&
        input.value.trim() === findQuery
      ) {
        e.preventDefault()
        runHtmlFind(e.key === 'ArrowUp', true)
      } else if (e.key === 'Escape') {
        e.preventDefault()
        e.stopPropagation()
        closeHtmlFind(true)
      }
    }
    $('htmlFindPrev').onclick = () => runHtmlFind(true, true)
    $('htmlFindNext').onclick = () => runHtmlFind(false, true)
    $('htmlFindClose').onclick = () => closeHtmlFind(true)
  }
  return {
    init,
    reloadHTML,
    plainText() {
      if (d?.body) {
        return texts(d.body)
          .map((n) => n.data)
          .join('')
          .trim()
      }
      if (lastRawHtml) {
        const parsed = new DOMParser().parseFromString(lastRawHtml, 'text/html')
        parsed
          .querySelectorAll('script,style,noscript')
          .forEach((el) => el.remove())
        return (parsed.body?.textContent || '').replace(/\s+/g, ' ').trim()
      }
      return ''
    },
    find,
    findStep,
    clearFind: () => closeHtmlFind(false),
    focus() {
      ;(w || f)?.focus?.()
    },
    exportHTML,
    setTheme(t) {
      if (interactiveMode) {
        postSandbox({ type: 'theme', theme: t || 'light' })
        return
      }
      if (d?.documentElement) d.documentElement.dataset.shelfTheme = t || 'light'
    },
    cloze(on, c) {
      if (!d?.documentElement) return
      if (Number.isInteger(c)) {
        clozeColor = c
        syncClozeMarks()
      }
      d.documentElement.classList.toggle('shelf-cloze', !!on)
      if (!on)
        all('.shelf-revealed').forEach((el) =>
          el.classList.remove('shelf-revealed'),
        )
    },
    setClozeColor(c) {
      if (!Number.isInteger(c) || !d) return
      clozeColor = c
      syncClozeMarks()
    },
    clozeAll(reveal) {
      if (!d?.documentElement?.classList.contains('shelf-cloze')) return
      all('[data-cloze-mark],[data-cloze]').forEach((el) =>
        el.classList.toggle('shelf-revealed', !!reveal),
      )
    },
    hasCloze() {
      return d ? !!q('[data-cloze-mark],[data-cloze]') : false
    },
    flushSelection() {
      if (stopped || parked || !w || !d) return
      const s = w.getSelection?.()
      if (s && s.rangeCount && !s.isCollapsed) selection({ button: 0 })
    },
    conceal(hidden) {
      if (!d?.documentElement) return
      d.documentElement.classList.toggle('shelf-clean', hidden)
      alignInk()
    },
    sync: commitZoom,
    frameAt(n) {
      if (!d || !w) return null
      const root = lookup(n.range?.root || n.eq) || anchor() || d.body
      const r = w.getSelection()?.rangeCount
        ? w.getSelection().getRangeAt(0).getBoundingClientRect()
        : root.getBoundingClientRect()
      const sel = w.getSelection()?.rangeCount
        ? w.getSelection().getRangeAt(0).endContainer
        : null
      return newFrame(
        sel?.nodeType === 3 ? sel.parentElement : sel || root,
        r.left,
        r.bottom + 4,
      )
    },
    dismissDrawer() {
      dismissSidebar?.()
    },
    mode(value) {
      if (value !== 'erase') {
        erasePointer = null
        eraseClient = null
      }
      if (value !== 'ink' && inkDrawing) {
        inkDrawing.path.remove()
        inkDrawing = null
      }
      if (value !== 'box' && boxDrag) {
        boxDrag.el.remove()
        boxDrag = null
      }
      d?.documentElement.classList.toggle('shelf-erasing', value === 'erase')
      d?.documentElement.classList.toggle(
        'shelf-placing',
        value === 'box' ||
          value === 'textbox' ||
          value.startsWith('symbol-') ||
          value === 'ink',
      )
    },
    cropBox(sel) {
      if (!stopped && sel?.htmlBox) return api('cropWebShot', sel.htmlBox)
    },
    zoom,
    font,
    paint,
    editText,
    selectSymbol(id) {
      if (!d) return
      for (const el of all('.shelf-symbol.selected'))
        el.classList.remove('selected')
      if (id)
        q('.shelf-symbol[data-shelf="' + CSS.escape(id) + '"]')?.classList.add(
          'selected',
        )
    },
    inkDelta,
    inkOffset,
    order(n) {
      if (!d || !w) return null
      const el =
        lookup(n.range?.root || n.frame?.root || n.eq) ||
        d.getElementById(n.p?.key)
      if (!el || !el.getClientRects().length) return null
      const r = el.getBoundingClientRect()
      return [
        (r.top + w.scrollY) / (b.zoom || 1) +
          (n.frame?.local?.y ??
            (n.frame?.y || 0) * (n.frame?.free ? 1 : el.clientHeight)),
        n.range?.start || 0,
      ]
    },
    jump,
    goBack,
    park() {
      closeHtmlFind(false)
      if (!audio) api('watchHTML', { id: '' }).catch(() => {})
      if (posFrame && w) {
        w.cancelAnimationFrame(posFrame)
        posFrame = 0
      }
      parked = true
      f.hidden = true
      $('reader').classList.remove('interactive')
      if ($('htmlMode')) {
        $('htmlMode').hidden = true
        $('htmlMode').onclick = null
      }
    },
    resume() {
      parked = false
      f.hidden = false
      if (!audio) api('watchHTML', { id: b.id }).catch(() => {})
      wireHtmlFind()
      syncModeUI()
      if (interactiveMode) {
        wireHtmlPager()
        return
      }
      if (mat) alignColumn()
      else alignFlow()
      trimPage()
      alignInk()
      syncJumpPill()
      if (sidebar) {
        $('outline').onclick = outlineAction
        syncSidebar(false)
      }
      if (b.pos) restore(b.pos)
      wireHtmlPager()
    },
    clear,
    capture,
    point,
    unanchored,
    resize() {
      if (interactiveMode) return
      if (!d) return
      const p = position()
      w.requestAnimationFrame(() => {
        if (!stopped && !parked && Math.abs(w.scrollY - p.top) < 2) restore(p)
        syncHtmlProgress()
      })
    },
    stop() {
      window.removeEventListener('message', onSandboxMessage)
      $('reader').classList.remove('interactive')
      if ($('htmlMode')) {
        $('htmlMode').hidden = true
        $('htmlMode').onclick = null
      }
      if (!audio) api('watchHTML', { id: '' }).catch(() => {})
      if (boxDrag) {
        boxDrag.el.remove()
        boxDrag = null
      }
      closeHtmlFind(false)
      if (posFrame && w) {
        w.cancelAnimationFrame(posFrame)
        posFrame = 0
      }
      if ($('htmlPrev')) $('htmlPrev').onclick = null
      if ($('htmlNext')) $('htmlNext').onclick = null
      clearTimeout(settleZoom)
      if (zoomFrame) cancelAnimationFrame(zoomFrame)
      if (f._onOutsideMouseUp) {
        window.removeEventListener('mouseup', f._onOutsideMouseUp)
        f._onOutsideMouseUp = null
      }
      pointerInFrame = false
      stopped = true
      if (narrow) narrow.onchange = null
      clearTimeout(inkFallback)
      if (inkLayoutFrame) w.cancelAnimationFrame(inkLayoutFrame)
      pageSize?.disconnect()
      inkResize?.disconnect()
      anchoredPaths.clear()
      observer?.disconnect()
      clearTimeout(redraw)
      if (audio && d) q('#audio')?.pause()
      f.remove()
    },
  }
}
