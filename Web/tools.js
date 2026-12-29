'use strict'
const inkNames = [
  '黄色',
  '绿色',
  '蓝色',
  '粉色',
  '红色',
  '橙色',
  '紫色',
  '青色',
]
const palette = [
  '#ffe475',
  '#93e6ad',
  '#9ed1ff',
  '#ffb3cb',
  '#ff8e8e',
  '#ffc275',
  '#c5a5ff',
  '#8be4df',
]
const symbolPalette = [
  '#d48806',
  '#1f9d55',
  '#2563eb',
  '#db2777',
  '#dc2626',
  '#ea580c',
  '#7c3aed',
  '#0891b2',
]
const presetSymbols = ['★', '？', '！', '✓', '✗', '△', '○', '→', '※']
const DEFAULT_CLOZE_COLOR = 7
function clozeColorIndex() {
  return Number.isInteger(db?.clozeColor) && palette[db.clozeColor]
    ? db.clozeColor
    : DEFAULT_CLOZE_COLOR
}
function renderColorSwatches() {
  const cc = clozeColorIndex()
  $('colors')
    ?.querySelectorAll('button')
    .forEach((el, i) => {
      const isCloze = i === cc
      el.classList.toggle('cloze-ink', isCloze)
      el.title = isCloze ? `${inkNames[i]}（遮挡背诵专用）` : inkNames[i]
      el.setAttribute('aria-label', el.title)
    })
  const btn = $('clozeColorBtn')
  if (btn) {
    btn.style.setProperty('--cloze-c', palette[cc])
    btn.title = `遮挡专用色：${inkNames[cc]}（点击切换，仅遮挡该色高亮）`
    btn.setAttribute('aria-label', btn.title)
  }
}
function setClozeColor(next) {
  if (!Number.isInteger(next) || !palette[next]) return
  db.clozeColor = next
  if (typeof bubbleKey !== 'undefined') bubbleKey = ''
  renderColorSwatches()
  ctx?.setClozeColor?.(next)
  schedule()
  if (typeof clozePage !== 'undefined' && clozePage)
    notify(`遮挡专用色：${inkNames[next]}（仅遮挡${inkNames[next]}高亮，其他颜色保持高亮）`)
}
let tool = 'select',
  color = 0,
  scaleNow = 1,
  selected = false,
  swapping = false,
  activeTabs = [],
  penWidth = 2,
  penAlpha = 0.9,
  eraserMode = 'pixel',
  eraserSize = 12,
  customSymbol = '！',
  symbolSize = 16,
  symbolPickedColor = false,
  activeSymbolID = null
function activeSymbolText() {
  if (tool === 'symbol-star') return '★'
  if (tool === 'symbol-question') return '？'
  return customSymbol || '！'
}
function symbolColorOf(n) {
  if (Number.isInteger(n?.symbolColor)) return n.symbolColor
  return n?.symbol === '★' ? 0 : 4
}
function rememberCustomSymbol(sym) {
  if (!sym || presetSymbols.includes(sym)) return
  const list = Array.isArray(db?.customSymbols) ? db.customSymbols : []
  db.customSymbols = [sym, ...list.filter((s) => s !== sym)].slice(0, 10)
}
function updateSymbol(id, patch) {
  const n = db.notes.find(
    (item) => item.id === id && item.doc === book?.id && item.style === 'symbol',
  )
  if (!n) return
  checkpoint(n.doc, n.id)
  Object.assign(n, patch, { time: Date.now() })
  if (patch.symbol) {
    n.quote =
      patch.symbol === '★'
        ? '重点标记'
        : patch.symbol === '？'
          ? '存疑标记'
          : patch.symbol + ' 标记'
    n.label =
      patch.symbol === '★'
        ? '重点'
        : patch.symbol === '？'
          ? '存疑'
          : patch.symbol
  }
  refresh()
  renderToolSub()
}
function deleteSymbol(id) {
  const idx = db.notes.findIndex(
    (item) => item.id === id && item.doc === book?.id && item.style === 'symbol',
  )
  if (idx < 0) return
  checkpoint(book.id, id)
  db.notes.splice(idx, 1)
  if (activeSymbolID === id) activeSymbolID = null
  refresh()
  renderToolSub()
}
function renderToolSub() {
  const bar = $('toolBarSub')
  if (!bar) return
  const editingSym = activeSymbolID
    ? db?.notes?.find(
        (n) =>
          n.id === activeSymbolID &&
          n.doc === book?.id &&
          n.style === 'symbol',
      )
    : null
  if (activeSymbolID && !editingSym) activeSymbolID = null
  const customGlyph = $('customSymGlyph')
  if (customGlyph) customGlyph.textContent = customSymbol || '！'
  if (!book || $('tools').hidden) {
    bar.hidden = true
    return
  }
  if (editingSym) {
    const syms = [
      ...new Set([...presetSymbols, ...(db?.customSymbols || [])]),
    ].slice(0, 14)
    const curColor = symbolColorOf(editingSym)
    const curSize = Math.round(editingSym.symbolSize || 16)
    bar.innerHTML = `<span class="sub-label">符号</span><div class="sub-syms">${syms.map((s) => `<button type="button" class="sub-sym ${editingSym.symbol === s ? 'on' : ''}" data-esym="${esc(s)}">${esc(s)}</button>`).join('')}</div><input type="text" class="sub-input" id="subSymInput" maxlength="4" value="${esc(editingSym.symbol)}" aria-label="符号文字" placeholder="输入" /><button type="button" class="sub-btn" id="subSymApply">改字</button><span class="sub-sep"></span><div class="sub-colors">${symbolPalette.map((c, i) => `<button type="button" class="sub-color ${curColor === i ? 'on' : ''}" data-ecolor="${i}" style="--c:${c}" title="${inkNames[i]}" aria-label="${inkNames[i]}"></button>`).join('')}</div><span class="sub-sep"></span><button type="button" class="sub-btn" id="subSizeDown">A−</button><span class="sub-val">${curSize}px</span><button type="button" class="sub-btn" id="subSizeUp">A+</button><span class="sub-sep"></span><button type="button" class="sub-btn sub-danger" id="subSymDel">删除</button><button type="button" class="sub-btn sub-close" id="subSymDone">完成</button>`
    bar.hidden = false
    bar.querySelectorAll('[data-esym]').forEach((btn) => {
      btn.onclick = () => updateSymbol(editingSym.id, { symbol: btn.dataset.esym })
    })
    bar.querySelectorAll('[data-ecolor]').forEach((btn) => {
      btn.onclick = () =>
        updateSymbol(editingSym.id, { symbolColor: +btn.dataset.ecolor })
    })
    const applySym = () => {
      const val = $('subSymInput').value.trim().slice(0, 4)
      if (!val) return
      rememberCustomSymbol(val)
      updateSymbol(editingSym.id, { symbol: val })
    }
    $('subSymApply').onclick = applySym
    $('subSymInput').onkeydown = (e) => {
      e.stopPropagation()
      if (e.key === 'Enter') applySym()
    }
    $('subSizeDown').onclick = () =>
      updateSymbol(editingSym.id, { symbolSize: Math.max(10, curSize - 4) })
    $('subSizeUp').onclick = () =>
      updateSymbol(editingSym.id, { symbolSize: Math.min(48, curSize + 4) })
    $('subSymDel').onclick = () => deleteSymbol(editingSym.id)
    $('subSymDone').onclick = () => {
      activeSymbolID = null
      ctx?.selectSymbol?.(null)
      renderToolSub()
    }
    return
  }
  if (tool === 'ink') {
    const widths = [
      [1.5, '细'],
      [3, '中'],
      [6, '粗'],
      [12, '荧光'],
    ]
    const alphas = [
      [0.4, '40%'],
      [0.9, '90%'],
      [1, '100%'],
    ]
    bar.innerHTML = `<span class="sub-label">粗细</span><div class="sub-seg">${widths.map(([w, lbl]) => `<button type="button" data-pw="${w}" class="${Math.abs(penWidth - w) < 0.25 ? 'on' : ''}">${lbl}</button>`).join('')}</div><input type="range" class="sub-range" id="subPenW" min="1" max="20" step="0.5" value="${penWidth}" aria-label="画笔粗细" /><span class="sub-val" id="subPenWVal">${penWidth}px</span><span class="sub-sep"></span><span class="sub-label">透明度</span><div class="sub-seg">${alphas.map(([a, lbl]) => `<button type="button" data-pa="${a}" class="${Math.abs(penAlpha - a) < 0.03 ? 'on' : ''}">${lbl}</button>`).join('')}</div><input type="range" class="sub-range" id="subPenA" min="15" max="100" step="5" value="${Math.round(penAlpha * 100)}" aria-label="画笔透明度" /><span class="sub-val" id="subPenAVal">${Math.round(penAlpha * 100)}%</span>`
    bar.hidden = false
    const syncInk = () => {
      db.penWidth = penWidth
      db.penAlpha = penAlpha
      ctx?.mode?.('ink')
      schedule()
    }
    bar.querySelectorAll('[data-pw]').forEach((btn) => {
      btn.onclick = () => {
        penWidth = +btn.dataset.pw
        syncInk()
        renderToolSub()
      }
    })
    bar.querySelectorAll('[data-pa]').forEach((btn) => {
      btn.onclick = () => {
        penAlpha = +btn.dataset.pa
        syncInk()
        renderToolSub()
      }
    })
    $('subPenW').oninput = (e) => {
      penWidth = +e.target.value
      $('subPenWVal').textContent = penWidth + 'px'
      bar
        .querySelectorAll('[data-pw]')
        .forEach((b) =>
          b.classList.toggle('on', Math.abs(penWidth - +b.dataset.pw) < 0.25),
        )
      syncInk()
    }
    $('subPenA').oninput = (e) => {
      penAlpha = +e.target.value / 100
      $('subPenAVal').textContent = Math.round(penAlpha * 100) + '%'
      bar
        .querySelectorAll('[data-pa]')
        .forEach((b) =>
          b.classList.toggle('on', Math.abs(penAlpha - +b.dataset.pa) < 0.03),
        )
      syncInk()
    }
    return
  }
  if (tool === 'erase') {
    const sizes = [
      [8, '小', 6],
      [16, '中', 10],
      [28, '大', 15],
    ]
    bar.innerHTML = `<span class="sub-label">模式</span><div class="sub-seg"><button type="button" data-emode="pixel" class="${eraserMode === 'pixel' ? 'on' : ''}">局部擦除</button><button type="button" data-emode="stroke" class="${eraserMode === 'stroke' ? 'on' : ''}">整笔擦除</button></div><span class="sub-sep"></span><span class="sub-label">大小</span><div class="sub-dots">${sizes.map(([s, lbl, d]) => `<button type="button" class="sub-dot ${Math.abs(eraserSize - s) < 2 ? 'on' : ''}" data-esize="${s}" title="${lbl} (${s}px)" aria-label="${lbl}橡皮擦"><span style="width:${d}px;height:${d}px"></span></button>`).join('')}</div><input type="range" class="sub-range" id="subEraseS" min="6" max="40" step="1" value="${eraserSize}" aria-label="橡皮擦大小" /><span class="sub-val" id="subEraseSVal">${eraserSize}px</span>`
    bar.hidden = false
    const syncErase = () => {
      db.eraserMode = eraserMode
      db.eraserSize = eraserSize
      ctx?.mode?.('erase')
      schedule()
    }
    bar.querySelectorAll('[data-emode]').forEach((btn) => {
      btn.onclick = () => {
        eraserMode = btn.dataset.emode
        syncErase()
        renderToolSub()
      }
    })
    bar.querySelectorAll('[data-esize]').forEach((btn) => {
      btn.onclick = () => {
        eraserSize = +btn.dataset.esize
        syncErase()
        renderToolSub()
      }
    })
    $('subEraseS').oninput = (e) => {
      eraserSize = +e.target.value
      $('subEraseSVal').textContent = eraserSize + 'px'
      bar
        .querySelectorAll('[data-esize]')
        .forEach((b) =>
          b.classList.toggle('on', Math.abs(eraserSize - +b.dataset.esize) < 2),
        )
      syncErase()
    }
    return
  }
  if (tool.startsWith('symbol-')) {
    const syms = [
      ...new Set([...presetSymbols, ...(db?.customSymbols || [])]),
    ].slice(0, 14)
    const cur = activeSymbolText()
    bar.innerHTML = `<span class="sub-label">符号</span><div class="sub-syms">${syms.map((s) => `<button type="button" class="sub-sym ${cur === s ? 'on' : ''}" data-psym="${esc(s)}">${esc(s)}</button>`).join('')}</div><input type="text" class="sub-input" id="subCustomInput" maxlength="4" value="${esc(customSymbol)}" aria-label="自定义符号" placeholder="自定义" /><button type="button" class="sub-btn" id="subCustomUse">使用</button><span class="sub-sep"></span><button type="button" class="sub-btn" id="subDefDown">A−</button><span class="sub-val">${symbolSize}px</span><button type="button" class="sub-btn" id="subDefUp">A+</button><span class="sub-label">连续放置，Esc 退出</span>`
    bar.hidden = false
    bar.querySelectorAll('[data-psym]').forEach((btn) => {
      btn.onclick = () => {
        const s = btn.dataset.psym
        if (s === '★') setTool('symbol-star')
        else if (s === '？') setTool('symbol-question')
        else {
          customSymbol = db.lastCustomSymbol = s
          setTool('symbol-custom')
        }
        symbolPickedColor = false
        ctx?.mode?.(tool)
        renderToolSub()
        schedule()
      }
    })
    const applyCustom = () => {
      const val = $('subCustomInput').value.trim().slice(0, 4)
      if (!val) return
      customSymbol = db.lastCustomSymbol = val
      rememberCustomSymbol(val)
      symbolPickedColor = false
      setTool('symbol-custom')
      schedule()
    }
    $('subCustomUse').onclick = applyCustom
    $('subCustomInput').onkeydown = (e) => {
      e.stopPropagation()
      if (e.key === 'Enter') applyCustom()
    }
    $('subDefDown').onclick = () => {
      symbolSize = db.symbolSize = Math.max(10, symbolSize - 4)
      ctx?.mode?.(tool)
      renderToolSub()
      schedule()
    }
    $('subDefUp').onclick = () => {
      symbolSize = db.symbolSize = Math.min(48, symbolSize + 4)
      ctx?.mode?.(tool)
      renderToolSub()
      schedule()
    }
    return
  }
  bar.hidden = true
}
const historyByBook = new Map()
function stack() {
  const id = book?.id || editingID
  if (!historyByBook.has(id)) historyByBook.set(id, { undo: [], redo: [] })
  return historyByBook.get(id)
}
// Record only the affected annotations. Preserve their order for overlapping colors.
let noteRevision = 0
function checkpoint(id, ids) {
  const h = historyByBook.get(id) || { undo: [], redo: [] }
  historyByBook.set(id, h)
  const wanted = new Set(Array.isArray(ids) ? ids : [ids])
  const entry = { ids: wanted, rows: captureRows(wanted) }
  h.undo.push(entry)
  if (h.undo.length > 50) h.undo.shift()
  h.redo.length = 0
  noteRevision++
  updateTools()
  return entry
}
function captureRows(ids) {
  const rows = []
  db.notes.forEach((n, index) => {
    if (ids.has(n.id)) rows.push([index, JSON.parse(JSON.stringify(n))])
  })
  return rows
}
function travel(redo = false) {
  if (!book || $('modal').open) return
  finishErase()
  const { undo, redo: forward } = stack()
  const from = redo ? forward : undo,
    to = redo ? undo : forward
  if (!from.length) return
  const { ids, rows } = from.pop()
  to.push({ ids, rows: captureRows(ids) })
  db.notes = db.notes.filter((n) => !ids.has(n.id))
  for (const [i, n] of rows) db.notes.splice(Math.min(i, db.notes.length), 0, n)
  noteRevision++
  cancelSelection(true)
  refresh()
}
// Intersect each polyline segment with an eraser disc, retaining exact boundary points.
function cutStroke(points, center, radius) {
  const chunks = []
  let current = [],
    changed = false
  const push = (p) => {
    const prev = current.at(-1)
    if (!prev || p.x !== prev.x || p.y !== prev.y) current.push(p)
  }
  const close = () => {
    if (current.length > 1) chunks.push(current)
    current = []
  }
  for (let i = 1; i < points.length; i++) {
    const a = points[i - 1],
      b = points[i],
      x = a.x - center.x,
      y = a.y - center.y,
      dx = b.x - a.x,
      dy = b.y - a.y
    const len = dx * dx + dy * dy,
      dot = x * dx + y * dy,
      c = x * x + y * y - radius * radius,
      disc = dot * dot - len * c
    if (!len) {
      if (c < 0) changed = true
      continue
    }
    const left = disc > 0 ? (-dot - Math.sqrt(disc)) / len : 1,
      right = disc > 0 ? (-dot + Math.sqrt(disc)) / len : 0
    if (left >= 1 || right <= 0) {
      push(a)
      push(b)
      continue
    }
    changed = true
    if (left > 0) {
      push(a)
      push({ x: a.x + left * dx, y: a.y + left * dy })
    }
    close()
    if (right < 1) {
      push({ x: a.x + right * dx, y: a.y + right * dy })
      push(b)
    }
  }
  close()
  return changed ? chunks : null
}
let erasing = null
function startErase(p) {
  finishErase()
  const strokes = new Map()
  function add(n) {
    const offset = ctx.inkOffset ? ctx.inkOffset(n) : { x: 0, y: 0 }
    if (!offset) return
    const xs = n.stroke.map((v) => v.x + offset.x),
      ys = n.stroke.map((v) => v.y + offset.y)
    const min = (arr) => arr.reduce((a, b) => Math.min(a, b), Infinity),
      max = (arr) => arr.reduce((a, b) => Math.max(a, b), -Infinity)
    strokes.set(n.id, {
      n,
      offset,
      left: min(xs),
      right: max(xs),
      top: min(ys),
      bottom: max(ys),
    })
  }
  for (const n of notesFor(book))
    if (
      n.style === 'ink' &&
      n.stroke?.length &&
      (p.num
        ? (n.num || n.parts?.[0]?.num) === p.num
        : (n.page || null) === (p.page || null))
    )
      add(n)
  erasing = {
    strokes,
    add,
    last: p,
    target: p.target,
    origin: p,
    drag: false,
    changes: new Map(),
    born: new Set(),
    pending: new Set(),
    erasedMarks: new Set(),
    markPending: new Set(),
  }
}
function erasePoint(p) {
  if (!book || tool !== 'erase') return
  if (p.phase === 'start') startErase(p)
  const g = erasing
  if (!g || g.origin.num !== p.num) return
  const r = p.radius,
    dx = p.x - g.last.x,
    dy = p.y - g.last.y
  if (Math.hypot(p.x - g.origin.x, p.y - g.origin.y) > r / 2) g.drag = true
  const hits = Array.isArray(p.targets)
    ? p.targets
    : p.target
      ? [p.target]
      : []
  for (const hid of hits) {
    if (!hid || g.erasedMarks.has(hid)) continue
    const target = db.notes.find(
      (n) =>
        n.id === hid &&
        n.doc === book.id &&
        n.style !== 'ink' &&
        n.style !== 'none',
    )
    if (target) {
      g.erasedMarks.add(target.id)
      g.markPending.add(target.id)
    }
  }
  const count = Math.max(1, Math.ceil((Math.hypot(dx, dy) / r) * 1.5))
  for (let step = 1; step <= count; step++) {
    const at = {
      x: g.last.x + (dx * step) / count,
      y: g.last.y + (dy * step) / count,
    }
    for (const { n, offset, left, right, top, bottom } of [
      ...g.strokes.values(),
    ]) {
      if (
        left > at.x + r ||
        right < at.x - r ||
        top > at.y + r ||
        bottom < at.y - r
      )
        continue
      const chunks = cutStroke(
        n.stroke,
        { x: at.x - offset.x, y: at.y - offset.y },
        r,
      )
      if (!chunks) continue
      const nextChunks = eraserMode === 'stroke' ? [] : chunks
      if (!g.changes.has(n.id) && !g.born.has(n.id)) g.changes.set(n.id, n)
      g.strokes.delete(n.id)
      g.pending.add(n.id)
      nextChunks.forEach((stroke, i) => {
        const id = i === 0 ? n.id : crypto.randomUUID()
        if (i) g.born.add(id)
        g.pending.add(id)
        g.add({ ...n, id, stroke, ...(i ? { text: '', tags: [], image: undefined } : {}) })
      })
    }
  }
  g.last = p
  if ((g.pending.size || g.markPending.size) && !g.frame)
    g.frame = requestAnimationFrame(() => {
      g.frame = null
      flushInk(g)
    })
}
function flushInk(g) {
  if (!g.pending.size && !g.markPending.size) return
  const remove = [...g.pending, ...g.markPending],
    notes = [...g.pending].map((id) => g.strokes.get(id)?.n).filter(Boolean)
  ctx?.inkDelta?.(remove, notes)
  g.pending.clear()
  g.markPending.clear()
}
// A stroke, highlight or textbox can carry an independent note or screenshot.
function hasNoteContent(n) {
  return (n.text && n.text !== n.symbol) || n.tags?.length || n.image
}
function finishErase() {
  const g = erasing
  if (!g) return
  erasing = null
  if (g.frame) cancelAnimationFrame(g.frame)
  flushInk(g)
  if (!g.changes.size && !g.erasedMarks.size) return
  const ids = [...new Set([...g.changes.keys(), ...g.born, ...g.erasedMarks])]
  checkpoint(book.id, ids)
  let keptNote = false
  if (g.erasedMarks.size) {
    for (const id of g.erasedMarks) {
      const idx = db.notes.findIndex((n) => n.id === id && n.doc === book.id)
      if (idx < 0) continue
      const n = db.notes[idx]
      if (hasNoteContent(n)) {
        if (n.frame) delete n.frame
        if (n.symbol) delete n.symbol
        n.style = 'none'
        keptNote = true
      } else {
        db.notes.splice(idx, 1)
      }
    }
    if (keptNote) notify('已取消标注，笔记已保留')
  }
  if (g.changes.size) {
    db.notes = db.notes.filter((n) => !g.changes.has(n.id))
    for (const id of [...g.changes.keys(), ...g.born]) {
      const n = g.strokes.get(id)?.n,
        old = g.changes.get(id)
      if (n) db.notes.unshift(n)
      else if (old && hasNoteContent(old)) {
        const { stroke, ...rest } = old
        db.notes.unshift({ ...rest, style: 'none' })
      }
    }
  }
  if (g.erasedMarks.size) refresh()
  else {
    panel()
    schedule()
  }
}
function updateTools() {
  if (!book) return
  const h = stack()
  $('undo').disabled = !h.undo.length
  $('redo').disabled = !h.redo.length
  document.querySelectorAll('[data-tool]').forEach((el) => {
    const active = el.dataset.tool === tool
    el.classList.toggle('on', active)
    el.setAttribute('aria-pressed', String(active))
  })
  $('colors')
    .querySelectorAll('button')
    .forEach((el, i) => el.classList.toggle('chosen', i === color))
  renderColorSwatches()
  $('mark').style.setProperty('--mark-color', palette[color])
  $('tip').textContent = selected
    ? '已选择'
    : {
        erase:
          eraserMode === 'stroke'
            ? '点按或拖动整笔擦除'
            : '按住拖动或点按擦除标注与笔迹',
        box: '拖动框选公式或区域',
        textbox: '点页面放置文本框（Esc 退出）',
        'symbol-star': '连续放置 ★，Esc 退出',
        'symbol-question': '连续放置 ？，Esc 退出',
        'symbol-custom': `连续放置 ${activeSymbolText()}，Esc 退出`,
        ink: `手写 ${penWidth}px · ${Math.round(penAlpha * 100)}%`,
        select: '',
        highlight: '连续高亮',
        bold: '连续加粗',
        underline: '连续下划线',
        strike: '连续删除线',
      }[tool]
  $('write').hidden = !selected
}
function collapse(hidden) {
  $('tools').hidden = hidden
  renderToolSub()
  $('collapse').innerHTML =
    icon(hidden ? 'chevron-up' : 'chevron-down') + '标注'
  $('collapse').setAttribute('aria-expanded', String(!hidden))
  const t = hidden ? '展开标注工具栏' : '收起标注工具栏'
  $('collapse').title = t
  $('collapse').setAttribute('aria-label', t)
}
function cancelSelection(native = false) {
  if (!native && !selected && !pending && $('bubble').hidden) return
  if (!native && selected && book?.kind === 'pdf') ctx?.menu?.(false)
  $('bubble').hidden = true
  selected = false
  pending = null
  if (native && ctx?.ready) ctx.clear()
  updateTools()
}
function setTool(next) {
  if (next !== 'select' && cleanPage) showCleanPage(false)
  if (tool === 'erase' && next !== 'erase') finishErase()
  if (next !== 'select') activeSymbolID = null
  if (next.startsWith('symbol-') && next !== tool) symbolPickedColor = false
  tool = next
  ctx?.mode?.(next)
  updateTools()
  renderToolSub()
}
function erase(n) {
  if (!n) return
  checkpoint(n.doc, n.id)
  if (hasNoteContent(n)) {
    if (n.frame) delete n.frame
    if (n.symbol) delete n.symbol
    n.style = 'none'
    notify('已取消标注，笔记已保留')
  } else db.notes.splice(db.notes.indexOf(n), 1)
  cancelSelection(true)
  refresh()
}
function hit(n) {
  if (tool === 'erase') erase(n)
  else if (n?.style === 'textbox') ctx?.editText?.(n.id, false)
  else if (n?.style === 'symbol') {
    activeSymbolID = n.id
    ctx?.selectSymbol?.(n.id)
    renderToolSub()
    if (!$('notes').hidden) locateNote(n.id)
  } else if (n && !$('notes').hidden) locateNote(n.id)
}
function equalAnchor(a, b) {
  if (a === b) return true
  if (a == null || b == null || typeof a !== 'object' || typeof b !== 'object')
    return false
  const keys = Object.keys(a)
  return (
    keys.length === Object.keys(b).length &&
    keys.every((k) => equalAnchor(a[k], b[k]))
  )
}
// Float-proof anchor comparison: native selections are rounded to 0.01pt.
function roundAnchor(v) {
  if (typeof v === 'number' && Number.isFinite(v)) return Math.round(v * 100) / 100
  if (Array.isArray(v)) return v.map(roundAnchor)
  if (v && typeof v === 'object')
    return Object.fromEntries(
      Object.keys(v)
        .sort()
        .map((k) => [k, roundAnchor(v[k])]),
    )
  return v
}
function partsBounds(parts) {
  if (!Array.isArray(parts) || !parts.length) return null
  let x0 = Infinity,
    y0 = Infinity,
    x1 = -Infinity,
    y1 = -Infinity
  for (const p of parts) {
    if (!p || typeof p !== 'object') return null
    const x = Number(p.x),
      y = Number(p.y),
      w = Number(p.w),
      h = Number(p.h)
    if (![x, y, w, h].every(Number.isFinite) || w <= 0 || h <= 0) return null
    x0 = Math.min(x0, x)
    y0 = Math.min(y0, y)
    x1 = Math.max(x1, x + w)
    y1 = Math.max(y1, y + h)
  }
  return { x0, y0, x1, y1 }
}
// New selections store tight non-overlapping line bands; legacy notes keep
// PDFKit's tall line boxes. Treat them as the same range when the horizontal
// extent matches, line counts agree, and the vertical spans overlap heavily.
function sameLooseParts(a, b) {
  if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length) return false
  const A = partsBounds(a),
    B = partsBounds(b)
  if (!A || !B) return false
  const xTol = Math.max(4, (A.x1 - A.x0) * 0.06)
  if (Math.abs(A.x0 - B.x0) > xTol || Math.abs(A.x1 - B.x1) > xTol) return false
  const overlap = Math.min(A.y1, B.y1) - Math.max(A.y0, B.y0)
  if (overlap <= 0) return false
  return overlap >= Math.min(A.y1 - A.y0, B.y1 - B.y0) * 0.55
}
function sameAnchor(key, a, b) {
  if (equalAnchor(roundAnchor(a), roundAnchor(b))) return true
  return key === 'parts' && sameLooseParts(a, b)
}
function applyMark(type = 'highlight') {
  if (!pending || pending.doc !== book?.id) return
  const n = pending
  // Repeating the same action over exactly the same text should not create two entries.
  const key = ['range', 'parts', 'eq', 'box'].find((k) => n[k])
  const same =
    key &&
    notesFor(book).find(
      (m) =>
        m.style === type &&
        m.page === n.page &&
        m.num === n.num &&
        m[key] &&
        sameAnchor(key, m[key], n[key]),
    )
  if (same) {
    if (same.color !== color) {
      checkpoint(book.id, same.id)
      same.color = color
      if (book.kind === 'pdf') {
        $('bubble').hidden = true
        selected = false
        pending = null
        updateTools()
        refresh(same, { replace: same.id, clear: true })
      } else {
        cancelSelection(true)
        refresh()
      }
      return
    }
    cancelSelection(true)
    return
  }
  checkpoint(book.id, n.id)
  n.style = type
  n.color = color
  db.notes.unshift(n)
  if (n.box && !n.image) {
    captureSelectionShot(n).then((ok) => {
      if (ok) {
        if (!$('notes').hidden) renderNotes(true)
        schedule()
      }
    })
  }
  if (book.kind === 'pdf') {
    $('bubble').hidden = true
    selected = false
    pending = null
    updateTools()
    refresh(n, { clear: true })
  } else {
    cancelSelection(true)
    refresh(n)
  }
}
function offered(rect) {
  selected = true

  if (['bold', 'underline', 'strike', 'highlight'].includes(tool))
    applyMark(tool)
  else {
    updateTools()
    showBubble(rect)
  }
}
function choice(next) {
  if (!ctx?.ready) return
  if (
    selected &&
    pending &&
    ['bold', 'underline', 'strike', 'highlight'].includes(next)
  ) {
    applyMark(next)
    return
  }
  cancelSelection(true)
  setTool(next === tool ? 'select' : next)
}
function shortcuts(e) {
  if (!book || $('modal').open) return
  const key = e.key.toLowerCase()
  if (e.ctrlKey && !e.metaKey && !e.altKey && e.key === 'Tab') {
    e.preventDefault()
    e.stopImmediatePropagation()
    stepTab(e.shiftKey)
    return
  }
  if ((e.metaKey || e.ctrlKey) && !e.altKey && (key === 'f' || key === 'g')) {
    if (key === 'f' && !e.shiftKey) {
      e.preventDefault()
      e.stopImmediatePropagation()
      ctx?.find?.()
      return
    }
    if (key === 'g') {
      e.preventDefault()
      e.stopImmediatePropagation()
      ctx?.findStep?.(e.shiftKey)
      return
    }
  }
  if (e.target.closest?.('input,textarea,select,[contenteditable]')) return
  if (e.key === 'Escape') {
    if (typeof cancelRebind === 'function' && cancelRebind()) {
      e.preventDefault()
      return
    }
    if (!$('htmlFind').hidden) {
      e.preventDefault()
      ctx?.clearFind?.()
      ctx?.focus?.()
      return
    }
    if (cleanPage) showCleanPage(false)
    activeSymbolID = null
    ctx?.selectSymbol?.(null)
    ctx?.dismissDrawer?.()
    cancelSelection(true)
    setTool('select')
    return
  }
  if (
    e.metaKey &&
    e.shiftKey &&
    !e.ctrlKey &&
    !e.altKey &&
    (e.key === '[' ||
      e.key === ']' ||
      e.code === 'BracketLeft' ||
      e.code === 'BracketRight')
  ) {
    e.preventDefault()
    e.stopImmediatePropagation()
    stepTab(e.key === '[' || e.code === 'BracketLeft')
    return
  }
  if (!e.repeat) {
    const spec = eventToKey(e)
    const act = spec ? actionForKey(spec) : ''
    if (act && (selected || act === 'textbox')) {
      e.preventDefault()
      e.stopImmediatePropagation()
      keyAction(spec)
      return
    }
  }
  if (book.kind === 'pdf' && !e.metaKey && !e.ctrlKey && !e.altKey && !selected) {
    const navCode = {
      ' ': 49,
      PageUp: 116,
      PageDown: 121,
      Home: 115,
      End: 119,
      ArrowUp: 126,
      ArrowDown: 125,
      ArrowLeft: 123,
      ArrowRight: 124,
    }[e.key]
    if (navCode) {
      e.preventDefault()
      e.stopImmediatePropagation()
      ctx?.navKey?.(navCode, e.shiftKey)
      ctx?.focus?.()
      return
    }
  }
  if (!(e.metaKey || e.ctrlKey)) return
  if (['+', '=', '-', '0'].includes(key)) zoomKey(key)
  else if (key === 'z') travel(e.shiftKey)
  else if (key === 'b' && book.kind !== 'pdf') choice('bold')
  else if (key === 'u') choice('underline')
  else return
  e.preventDefault()
  e.stopImmediatePropagation()
}
document.addEventListener('keydown', shortcuts, true)
function showZoom(factor) {
  scaleNow = factor
  if (document.activeElement !== $('percent'))
    $('percent').value = Math.round(factor * 100) + '%'
  const [lo, hi] = book?.kind === 'pdf' ? [0.2, 32] : [0.25, 12]
  $('zoom').value = Math.round(
    (1000 * Math.log(factor / lo)) / Math.log(hi / lo),
  )
  $('zoom').setAttribute('aria-valuetext', Math.round(factor * 100) + '%')
}
function changeZoom(factor, x, y, ended = false) {
  if (!ctx?.ready) return
  const pdf = book.kind === 'pdf'
  const next = Math.min(pdf ? 32 : 12, Math.max(pdf ? 0.2 : 0.25, factor))
  if (selected) cancelSelection(true)
  ctx.zoom(next, x, y, ended)
  showZoom(next)
}
function zoomKey(k) {
  changeZoom(k === '0' ? 1 : scaleNow * (k === '-' ? 1 / 1.12 : 1.12))
}
function fontStep(n) {
  if (!ctx?.ready || book.kind === 'pdf') return
  book.font =
    n === 0 ? 100 : Math.max(70, Math.min(220, (book.font || 100) + n))
  ctx.font()
  $('fontSize').textContent = '字号 ' + book.font + '%'
  schedule()
}
$('zoom').oninput = (e) => {
  const [lo, hi] = book.kind === 'pdf' ? [0.2, 32] : [0.25, 12]
  const z = lo * (hi / lo) ** (+e.target.value / 1000)
  changeZoom(Math.abs(z - 1) < 0.025 ? 1 : z)
}
$('percent').onfocus = (e) => e.target.select()
$('percent').ondblclick = (e) => {
  e.target.value = '100%'
  e.target.blur()
  changeZoom(1)
}
$('percent').onblur = (e) =>
  changeZoom(parseFloat(e.target.value) / 100 || scaleNow)
$('percent').onkeydown = (e) => {
  if (e.key === 'Enter') {
    e.target.blur()
    ctx?.focus?.()
  } else if (e.key === 'Escape') {
    e.preventDefault()
    e.target.value = Math.round(scaleNow * 100) + '%'
    e.target.blur()
    ctx?.focus?.()
  } else if (e.key === 'ArrowUp' || e.key === 'ArrowDown') {
    e.preventDefault()
    const step = e.shiftKey ? 0.25 : 0.1
    changeZoom(
      Math.round((scaleNow + (e.key === 'ArrowUp' ? step : -step)) * 100) / 100,
    )
  }
}
$('more').onclick = () => {
  zoomKey('+')
  ctx?.focus?.()
}
$('less').onclick = () => {
  zoomKey('-')
  ctx?.focus?.()
}
$('fontDown').onclick = () => fontStep(-10)
$('fontUp').onclick = () => fontStep(10)
$('fontSize').onclick = () => fontStep(0)
$('tools').onmousedown = (e) => e.preventDefault()
$('bottom').onmousedown = (e) => {
  if (e.target.closest('button')) e.preventDefault()
}
$('toolBarSub').onmousedown = (e) => {
  if (e.target.closest('button')) e.preventDefault()
}
$('reader').addEventListener('mousedown', (e) => {
  if (e.target.closest('header button')) e.preventDefault()
})
$('colors').innerHTML = palette
  .map(
    (c, i) =>
      `<button title="${inkNames[i]}" data-color="${i}" style="--c:${c}"></button>`,
  )
  .join('')
$('tools').onclick = (e) => {
  const t = e.target.closest('button')
  if (!t) return
  if (t.dataset.tool) choice(t.dataset.tool)
  if (t.dataset.color !== undefined) chooseInk(+t.dataset.color)
}
function chooseInk(index) {
  if (!Number.isInteger(index) || !palette[index]) return
  if (activeSymbolID) {
    updateSymbol(activeSymbolID, { symbolColor: index })
    return
  }
  color = db.ink = index
  if (tool.startsWith('symbol-')) symbolPickedColor = true
  if (tool === 'ink' || tool.startsWith('symbol-')) ctx?.mode?.(tool)
  if (selected) applyMark('highlight')
  updateTools()
  schedule()
}
function placeSymbol(position, symbol) {
  if (!book || !position || !symbol) return
  const id = position.id || crypto.randomUUID()
  const symColor = symbolPickedColor
    ? color
    : symbol === '★'
      ? 0
      : symbol === '？'
        ? 4
        : color
  checkpoint(book.id, id)
  db.notes.unshift({
    ...position,
    doc: book.id,
    id,
    time: Date.now(),
    text: '',
    quote:
      symbol === '★'
        ? '重点标记'
        : symbol === '？'
          ? '存疑标记'
          : symbol + ' 标记',
    label: symbol === '★' ? '重点' : symbol === '？' ? '存疑' : symbol,
    style: 'symbol',
    symbol,
    symbolColor: symColor,
    symbolSize,
    color: symColor,
  })
  cancelSelection(true)
  refresh(db.notes[0])
}
function placeInk(position, stroke) {
  if (!book || !position || !stroke?.length) return
  const id = position.id || crypto.randomUUID()
  checkpoint(book.id, id)
  db.notes.unshift({
    ...position,
    doc: book.id,
    id,
    time: Date.now(),
    style: 'ink',
    color,
    width: penWidth,
    alpha: penAlpha,
    stroke,
    quote: '手写笔迹',
    label: position.label || '手写笔迹',
  })
  cancelSelection(true)
  refresh(db.notes[0])
}
$('undo').onclick = () => travel()
$('redo').onclick = () => travel(true)
function syncCompactTools(compact = !!db?.compactTools) {
  $('tools').classList.toggle('compactTools', compact)
  if ($('moreTools')) {
    $('moreTools').classList.toggle('on', !compact)
    $('moreTools').setAttribute('aria-expanded', String(!compact))
    $('moreTools').title = compact ? '展开扩展标注工具' : '收起扩展标注工具'
  }
}
if ($('moreTools'))
  $('moreTools').onclick = () => {
    const next = !$('tools').classList.contains('compactTools')
    db.compactTools = next
    if (next && !['select', 'box', 'highlight'].includes(tool))
      setTool('select')
    syncCompactTools(next)
    schedule()
  }
$('collapse').onclick = () => {
  cancelSelection(true)
  db.collapsed = !$('tools').hidden
  collapse(db.collapsed)
  schedule()
}
function showOutlineButton(show) {
  const button = $('outline')
  button.hidden = false
  button.classList.toggle('on', show)
  button.setAttribute('aria-expanded', String(show))
  button.title = show ? '收起左侧目录' : '展开左侧目录'
  button.setAttribute('aria-label', button.title)
}
function drawTabs() {
  $('tabsBar').hidden = activeTabs.length < 2
  $('tabsBar').innerHTML = activeTabs
    .map(
      (id) =>
        `<div class="tab ${id === book.id ? 'current' : ''}" data-tab="${id}"><button data-to="${id}" title="${esc(docFor(id).title)}（中键关闭，⌃Tab 切换）">${esc(docFor(id).title)}</button><button title="关闭标签" data-close="${id}">${icon('x')}</button></div>`,
    )
    .join('')
  $('tabsBar')
    .querySelector('.current')
    ?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
}
async function stepTab(prev = false) {
  if (activeTabs.length < 2 || swapping || !book || !ctx?.ready) return
  const idx = activeTabs.indexOf(book.id)
  if (idx < 0) return
  const nextId =
    activeTabs[(idx + (prev ? -1 : 1) + activeTabs.length) % activeTabs.length]
  const target = docFor(nextId)
  if (!target || target === book) return
  swapping = true
  try {
    await switchTab(target)
  } finally {
    swapping = false
  }
}
async function closeTabById(close) {
  if (!close || swapping) return
  const i = activeTabs.indexOf(close)
  if (i < 0) return
  activeTabs = activeTabs.filter((x) => x !== close)
  if (close !== book.id) {
    if (warmTab?.book.id === close) releaseWarmTab()
    drawTabs()
    schedule()
    return
  }
  const to = activeTabs[Math.min(i, activeTabs.length - 1)]
  if (!to || to === book.id) return
  swapping = true
  try {
    await switchTab(docFor(to))
  } finally {
    swapping = false
  }
}
$('tabsBar').onmousedown = (e) => {
  if (e.button === 1 || e.target.closest('button')) e.preventDefault()
}
$('tabsBar').addEventListener('auxclick', (e) => {
  if (e.button !== 1) return
  const tab = e.target.closest('[data-tab]')
  if (tab && activeTabs.length > 1) {
    e.preventDefault()
    closeTabById(tab.dataset.tab)
  }
})
for (const bar of [$('tabsBar'), $('toolBarSub')])
  bar.addEventListener(
    'wheel',
    (e) => {
      if (
        Math.abs(e.deltaY) > Math.abs(e.deltaX) &&
        bar.scrollWidth > bar.clientWidth
      ) {
        e.preventDefault()
        bar.scrollLeft += e.deltaY
      }
    },
    { passive: false },
  )
$('tabsBar').onclick = async (e) => {
  const btn = e.target.closest('button')
  if (!btn || swapping) return
  const { to, close } = btn.dataset
  if (close) return closeTabById(close)
  if (!to || to === book.id) return
  swapping = true
  try {
    await switchTab(docFor(to))
  } finally {
    swapping = false
  }
}
function setupTools(b) {
  if (!activeTabs.includes(b.id)) activeTabs.push(b.id)
  drawTabs()
  $('reader').classList.toggle('pdf', b.kind === 'pdf')
  $('toc').hidden = true
  $('htmlFind').hidden = true
  $('outline').hidden = true
  $('outline').onclick = null
  tool = 'select'
  activeSymbolID = null
  symbolPickedColor = false
  color = db.ink || 0
  penWidth = Number.isFinite(db.penWidth) ? Math.min(20, Math.max(1, db.penWidth)) : 2
  penAlpha = Number.isFinite(db.penAlpha) ? Math.min(1, Math.max(0.15, db.penAlpha)) : 0.9
  eraserMode = db.eraserMode === 'stroke' ? 'stroke' : 'pixel'
  eraserSize = Number.isFinite(db.eraserSize) ? Math.min(40, Math.max(6, db.eraserSize)) : 12
  customSymbol = typeof db.lastCustomSymbol === 'string' && db.lastCustomSymbol ? db.lastCustomSymbol : '！'
  symbolSize = Number.isFinite(db.symbolSize) ? Math.min(48, Math.max(10, db.symbolSize)) : 16
  cancelSelection()
  syncCompactTools(!!db.compactTools)
  collapse(!!db.collapsed)
  renderToolSub()
  $('fontSize').textContent = '字号 ' + (b.font || 100) + '%'
  $('zoom').min = 0
  $('zoom').max = 1000
  $('zoom').title = b.kind === 'pdf' ? '缩放 20% – 3200%' : '缩放 25% – 1200%'
  showZoom(b.zoom || 1)
}
let trackCache = new Map()
window.studyAudio = (id) => {
  const doc = typeof book !== 'undefined' && book?.id ? book.id : ''
  const key = doc ? doc + ':' + id : id
  if (!trackCache.has(key)) {
    if (trackCache.size >= 3) trackCache.delete(trackCache.keys().next().value)
    trackCache.set(
      key,
      api('track', doc ? { id, doc } : { id }).catch((e) => {
        trackCache.delete(key)
        throw e
      }),
    )
  }
  return trackCache.get(key)
}
window.nativeAction = (kind, data) => {
  if (kind === 'readingActive') {
    clockActive(data.active)
    return
  }
  if (kind === 'message') {
    if (typeof data?.text === 'string' && data.text) notify(data.text)
    return
  }
  if (kind === 'htmlFind' && data.open && !book && db && !$('modal').open) {
    $('search').focus()
    $('search').select()
    return
  }
  if (kind === 'dragOverlay') {
    const el = $('dropOverlay')
    if (el) el.hidden = !data.active
    return
  }
  if (kind === 'importPath') {
    window.openPathImport?.()
    return
  }
  if (kind === 'aiInbox') {
    window.pollAiInbox?.()
    return
  }
  if (
    (kind === 'modifier' || kind === 'recordKey') &&
    captureNativeKey?.(data.key)
  )
    return
  if (kind === 'htmlChanged') {
    if (book && ctx && (!data.doc || book.id === data.doc) && book.kind !== 'pdf')
      ctx.reloadHTML?.()
    return
  }
  if (!book || !ctx || (data.doc && book.id !== data.doc) || $('modal').open)
    return
  if (kind === 'htmlBack') ctx.goBack?.()
  if (kind === 'tabStep') {
    stepTab(!!data.prev)
    return
  }
  if (kind === 'htmlFind') {
    if (data.open) ctx.find?.()
    else if (data.step) ctx.findStep?.(!!data.shift)
    return
  }
  if (kind === 'blurInput') {
    const active = document.activeElement
    if (active?.matches?.('input,textarea,select,[contenteditable]'))
      active.blur()
    return
  }
  if (kind === 'modifier') keyAction(data.key)
  if (kind === 'pick' && selected) {
    if (data.color !== undefined) chooseInk(data.color)
    else contextAction(data.action)
  }
  if (kind === 'erasePoint') erasePoint(data)
  if (kind === 'eraseEnd') finishErase()
  if (kind === 'moveText') moveText(data.id, data.position)
  if (kind === 'commitText') commitText(data.id, data.text, data.size, data.pos)
  if (kind === 'resizeText') resizeText(data.id, data.w, data.h)
  if (kind === 'placeText') placeText(data)
  if (kind === 'placeSymbol') placeSymbol(data.position || data, data.symbol)
  if (kind === 'placeInk') placeInk(data.position || data, data.stroke)
  if (kind === 'history') travel(data.redo)
  if (kind === 'zoomKey') zoomKey(data.key)
  if (kind === 'gesture' && book.kind !== 'pdf') {
    const r = $('paper').getBoundingClientRect()
    if (
      data.x >= r.left &&
      data.x <= r.right &&
      data.y >= r.top &&
      data.y <= r.bottom
    )
      changeZoom(scaleNow * data.factor, data.x, data.y, data.ended)
  }
  if (kind === 'escape') {
    if (typeof cancelRebind === 'function') cancelRebind()
    if (cleanPage) showCleanPage(false)
    activeSymbolID = null
    ctx?.selectSymbol?.(null)
    cancelSelection(true)
    setTool('select')
  }
  if (book.kind !== 'pdf') return
  if (kind === 'liveScale') showZoom(data.scale)
  if (kind === 'state') {
    ctx.state(data)
    schedule()
  }
  if (kind === 'selection') {
    if (!data.box && tool === 'box') return
    offer(data)
  }
  if (kind === 'cancel' && !pending?.box) cancelSelection()
  if (kind === 'hit') hit(db.notes.find((n) => n.id === data.id))
  if (kind === 'miss') notify('文档中没有找到这段文字')
  if (kind === 'pdfKey') {
    if (data.key === 'f') ctx.find()
    else if (data.key === 'g') ctx.findStep?.(!!data.shift)
    else ctx.run(data.key === '[' ? 'back' : 'forward')
  }
}

// Restore only once the toolbar, tab list and keyboard handlers exist.
boot()
