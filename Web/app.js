'use strict'
const $ = (id) => document.getElementById(id),
  icon = (k) => icons[k] || '',
  esc = (s) =>
    String(s ?? '')
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
document
  .querySelectorAll('[data-icon]')
  .forEach((el) => (el.innerHTML = icon(el.dataset.icon)))
const api = (cmd, args = {}) =>
  window.webkit.messageHandlers.shelf.postMessage({ cmd, ...args })
const wait = (ms) => new Promise((r) => setTimeout(r, ms))
let db,
  view = 'all',
  course = '',
  book,
  ctx,
  pending,
  delay,
  toastID,
  seq = 0,
  loaded = false
function notify(msg) {
  $('message').textContent = msg
  $('message').hidden = false
  clearTimeout(toastID)
  toastID = setTimeout(() => ($('message').hidden = true), 3100)
}
window.onunhandledrejection = (e) =>
  notify(e.reason?.message || String(e.reason))
const docFor = (id) => db.docs.find((b) => b.id === id),
  notesFor = (b) => db.notes.filter((x) => x.doc === b.id)
const themeOrder = ['light', 'sepia', 'dark'],
  themeMeta = {
    light: ['日间纯白', 'sun'],
    sepia: ['护眼羊皮纸', 'book-open'],
    dark: ['夜间暗色', 'moon'],
  }
function currentTheme() {
  return themeOrder.includes(db?.theme) ? db.theme : 'light'
}
function applyTheme(t = currentTheme()) {
  if (document.documentElement?.dataset)
    document.documentElement.dataset.theme = t
  const [label, ic] = themeMeta[t] || themeMeta.light
  for (const id of ['homeTheme', 'readerTheme']) {
    const btn = $(id)
    if (!btn) continue
    btn.innerHTML = icon(ic)
    btn.title = `当前外观：${label}（点击切换日间 / 护眼 / 暗色）`
    btn.setAttribute('aria-label', btn.title)
  }
  ctx?.setTheme?.(t)
}
const masteryOrder = ['', 'hard', 'fuzzy', 'ok'],
  masteryText = { '': '未标', hard: '不会', fuzzy: '模糊', ok: '已掌握' }
let homeMastery = 'all',
  homeColor = -1
function masteryBtnHTML(n) {
  const lv = n.mastery || ''
  return `<button type="button" class="masteryBtn" data-mastery="${n.id}" data-level="${esc(lv)}" title="点击切换掌握度：未标记 / 不会 / 模糊 / 已掌握">${masteryText[lv] || '未标'}</button>`
}
const noteTextHTML = (text) =>
  typeof renderNoteText === 'function' ? renderNoteText(text) : esc(text)
const shotCache = new Map(),
  shotPending = new Map()
async function ensureShots(notes) {
  const files = [
    ...new Set(
      (notes || [])
        .map((n) => n?.image)
        .filter((f) => f && !shotCache.has(f)),
    ),
  ]
  if (!files.length) return 0
  const missing = files.filter((f) => !shotPending.has(f))
  if (missing.length) {
    const batch = loadShots(missing).finally(() => {
      missing.forEach((f) => shotPending.delete(f))
    })
    missing.forEach((f) => shotPending.set(f, batch))
  }
  // A viewer or exporter must also wait for reads started by the notes panel.
  await Promise.all(new Set(files.map((f) => shotPending.get(f))))
  return files.filter((f) => !shotCache.has(f)).length
}
async function loadShots(files) {
  try {
    const map = await api('loadShot', { files })
    if (map && typeof map === 'object') {
      let loadedAny = false
      for (const [k, v] of Object.entries(map)) {
        if (typeof v === 'string' && v.startsWith('data:image/')) {
          shotCache.set(k, v)
          loadedAny = true
        }
      }
      if (loadedAny) {
        if (book && !$('notes').hidden) renderNotes(true)
        else if (!book && (view === 'notes' || $('search').value.trim())) home()
      }
    }
  } catch {}
}
async function captureSelectionShot(n) {
  if (!n) return false
  const hadHtmlBox = !!n.htmlBox
  try {
    if (n.image) return true
    if (hadHtmlBox)
      await new Promise((r) => requestAnimationFrame(() => setTimeout(r, 16)))
    const res = await ctx?.cropBox?.(n)
    if (res?.file && res?.dataURL) {
      shotCache.set(res.file, res.dataURL)
      n.image = res.file
      return true
    }
  } catch {
  } finally {
    if (hadHtmlBox) delete n.htmlBox
  }
  return false
}
function shotThumbHTML(n) {
  if (!n.image) return ''
  const src = shotCache.get(n.image)
  return `<span class="noteThumbWrap" data-zoom-shot="${esc(n.image)}" title="点击放大查看截图">${src ? `<img class="noteThumb" src="${src}" alt="笔记截图" />` : '<span class="noteThumbLoading">截图加载中…</span>'}</span>`
}
function openShotViewer(file) {
  const src = shotCache.get(file)
  if (!src || !$('shotViewer')) return
  $('shotViewerImg').src = src
  $('shotViewer').hidden = false
}
function closeShotViewer() {
  if (!$('shotViewer') || $('shotViewer').hidden) return false
  $('shotViewer').hidden = true
  $('shotViewerImg').removeAttribute('src')
  return true
}
if ($('shotViewer')) $('shotViewer').onclick = () => closeShotViewer()
document.addEventListener(
  'keydown',
  (e) => {
    if (e.key === 'Escape' && closeShotViewer()) {
      e.preventDefault()
      e.stopImmediatePropagation()
    }
  },
  true,
)
const stamp = (t) =>
  new Date(t).toLocaleDateString('zh-CN', { month: 'short', day: 'numeric' })
function dialog(title, body, ok = '保存', danger = false) {
  tick()
  const m = $('modal')
  $('heading').textContent = title
  $('fields').innerHTML = body
  $('ok').textContent = ok
  $('ok').classList.toggle('danger', danger)
  const current = ctx
  current?.hide?.(true)
  return new Promise((resolve) => {
    m.returnValue = ''
    m.onclose = () => {
      tickAt = Date.now()
      current?.hide?.(false)
      current?.focus?.()
      resolve(m.returnValue === 'yes')
      if (pendingImports.length) setTimeout(drainImports, 0)
    }
    $('form').onsubmit = (e) => {
      e.preventDefault()
      m.close('yes')
    }
    $('form').onkeydown = (e) => {
      if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && !e.isComposing) {
        e.preventDefault()
        if (typeof $('form').requestSubmit === 'function')
          $('form').requestSubmit()
        else m.close('yes')
      }
    }
    $('cancel').onclick = () => m.close()
    m.showModal()
    $('fields').querySelector('textarea,input')?.focus()
  })
}
let savedRevision = -1
async function save(progressOnly = false) {
  clearTimeout(delay)
  if (!db) return true
  tick()
  if (ctx?.ready) ctx.capture()
  db.session = {
    tabs: [...activeTabs],
    current: activeTabs.includes(book?.id) ? book.id : null,
  }
  const n = ++seq
  $('status').textContent = '保存中…'
  try {
    const revision = noteRevision
    if (progressOnly && book && savedRevision === revision && db.storageID) {
      const { notes, ...metadata } = db
      await api('progress', { data: JSON.parse(JSON.stringify(metadata)) })
    } else {
      db.storageID = crypto.randomUUID()
      await api('save', { data: JSON.parse(JSON.stringify(db)) })
      savedRevision = revision
    }
    if (n === seq) $('status').textContent = '已保存'
    return true
  } catch (e) {
    savedRevision = -1
    $('status').textContent = '保存失败'
    notify('保存失败，请检查磁盘后重试。' + e)
    return false
  }
}
function schedule() {
  clearTimeout(delay)
  delay = setTimeout(() => window.flushShelf(true), 340)
}
window.flushShelf = async (progressOnly = false) => {
  if (!progressOnly) finishErase()
  if (ctx?.ready) await ctx.sync?.()
  return await save(progressOnly)
}
const kinds = {
  material: ['例题复习册', '材料工程基础'],
  audio: ['听力练习', '高级英语'],
  pdf: ['听力题册', '高级英语'],
  html: [],
}
function home() {
  const courses = [
    ...new Set(db.docs.filter((x) => !x.removed).map((d) => d.course)),
  ]
  const nav = (k, label) =>
    `<button data-view="${k}" class="${view === k ? 'active' : ''}">${label}</button>`
  $('nav').innerHTML =
    nav('all', '书架') + nav('recent', '最近阅读') + nav('notes', '笔记与高亮')
  $('nav').onclick = (e) => {
    const el = e.target.closest('button')
    if (!el) return
    view = el.dataset.view
    course = ''
    $('search').value = ''
    home()
  }
  const term = $('search').value.toLowerCase().trim(),
    match = (s) => s.toLowerCase().includes(term)
  const list = db.docs.filter(
    (b) =>
      !b.removed &&
      (!course || b.course === course) &&
      (view !== 'recent' || b.time) &&
      match(b.title + ' ' + b.course + ' ' + tagsOf(b)),
  )
  const recent = list.filter((b) => b.time).sort((a, b) => b.time - a.time)
  const marks = db.notes.filter(
    (n) =>
      docFor(n.doc) &&
      !docFor(n.doc).removed &&
      (!course || docFor(n.doc).course === course) &&
      match(
        n.text +
          ' ' +
          n.quote +
          ' ' +
          (n.image ? '截图 ' : '') +
          (masteryText[n.mastery] ? masteryText[n.mastery] + ' ' : '') +
          docFor(n.doc).title +
          ' ' +
          tagsOf(n) +
          ' ' +
          tagsOf(docFor(n.doc)),
      ),
  )
  const filteredMarks =
    view === 'notes'
      ? marks.filter(
          (n) =>
            (homeMastery === 'all' || (n.mastery || '') === homeMastery) &&
            (homeColor < 0 || (n.color || 0) === homeColor),
        )
      : marks
  const filter = `<label class="filter"><span>${esc(course || '全部课程')}</span>${icon('chevron-down')}<select id="filter" aria-label="按课程筛选"><option value="">全部课程</option>${courses.map((c) => '<option ' + (course === c ? 'selected' : '') + '>' + esc(c) + '</option>').join('')}</select></label>`
  const toggle = `<div class="layouts"><button id="grid" aria-label="书封视图" class="${db.list ? '' : 'chosen'}">${icon('layout-grid')}</button><button id="list" aria-label="列表视图" class="${db.list ? 'chosen' : ''}">${icon('list')}</button></div>${db.list ? '' : shelfColConfigUI()}`
  const subTitle =
    !term && view === 'all' && list.length
      ? `<small class="shelfSub">共 ${list.length} 本资料 · ${marks.length} 条重点与笔记</small>`
      : ''
  let html = `<div class="split heading"><h1>${term ? '搜索结果' : { all: '我的书架', recent: '最近阅读', notes: '笔记与高亮' }[view]}${subTitle}</h1><span class="grow"></span>${view === 'all' ? orderUI() : ''}${filter}${view === 'notes' ? (filteredMarks.length ? '<button id="export">' + icon('download') + '导出笔记</button>' : '') : toggle}</div>`
  if (view !== 'notes') {
    if (recent.length && !term && view === 'all') {
      const b = recent[0],
        nCount = notesFor(b).length
      html += `<button class="row resume" data-open="${b.id}"><span class="resumeCover">${cover(b)}</span><span><b>继续阅读</b>　${esc(b.title)}<small>${esc(b.pos?.label || '上次阅读位置')} · ${nCount} 条标注 · ${duration(b)}</small></span><span class="grow"></span><span class="resumeBadge">继续 →</span></button>`
    }
    if (list.length) {
      const sorted = view === 'recent' ? recent : ordered(list, db.order)
      const titleCounts = {}
      for (const b of sorted) titleCounts[b.title] = (titleCounts[b.title] || 0) + 1
      html +=
        '<div class="grid ' +
        (db.list ? 'compact' : '') +
        '"' +
        (db.list ? ` style="--list-cols:${listGridTemplate()}"` : '') +
        '>' +
        (db.list ? listHeaderUI() : '') +
        sorted.map((b) => renderBook(b, titleCounts)).join('') +
        '</div>'
    } else if (!(term && marks.length))
      html += empty(
        term
          ? '没有找到相关资料'
          : view === 'recent'
            ? '打开过的资料会出现在这里'
            : '导入 HTML、PDF、DOCX、PPTX、MD 或 TXT，开始复习',
      )
  }
  if (view === 'notes' || (term && marks.length)) {
    if (view !== 'notes') html += '<h2>笔记与高亮</h2>'
    else if (marks.length) {
      const cnt = (lv) => marks.filter((n) => (n.mastery || '') === lv).length
      html += `<div class="notesSummaryBar"><div class="masteryPills">${[
        ['all', `全部 ${marks.length}`],
        ['hard', `不会 ${cnt('hard')}`],
        ['fuzzy', `模糊 ${cnt('fuzzy')}`],
        ['ok', `已掌握 ${cnt('ok')}`],
      ]
        .map(
          ([k, lbl]) =>
            `<button type="button" class="masteryFilter ${homeMastery === k ? 'chosen' : ''}" data-home-mastery="${k}">${lbl}</button>`,
        )
        .join('')}</div><div class="noteColorStrip"><button type="button" class="noteColorDot allDot ${homeColor < 0 ? 'chosen' : ''}" data-home-color="-1">全部色</button>${palette
        .map(
          (c, i) =>
            `<button type="button" class="noteColorDot ${homeColor === i ? 'chosen' : ''}" data-home-color="${i}" title="${inkNames[i]}标注" aria-label="${inkNames[i]}标注" style="--c:${c}"></button>`,
        )
        .join('')}</div></div>`
    }
    html += filteredMarks.length
      ? filteredMarks.map((n) => item(n, true)).join('')
      : empty(
          term || (view === 'notes' && marks.length)
            ? '没有符合当前筛选的笔记'
            : '阅读时选中文字，就能高亮或写笔记。',
        )
  }
  $('shelf').innerHTML = html
  $('filter').onchange = (e) => {
    course = e.target.value
    home()
  }
  if ($('grid')) {
    $('grid').onclick = () => {
      db.list = false
      home()
      save()
    }
    $('list').onclick = () => {
      db.list = true
      home()
      save()
    }
  }
  wireOrder()
  if ($('export')) $('export').onclick = () => exportDialog(filteredMarks)
  if (
    (view === 'notes' || (term && filteredMarks.length)) &&
    filteredMarks.some((n) => n.image)
  )
    ensureShots(filteredMarks)
}
const empty = (msg) =>
  '<div class="empty">' + icon('book-open') + msg + '</div>'
function aiBadgeHTML(n) {
  return n?.source === 'ai'
    ? `<span class="aiTag" title="AI 自动导入的标注${n.aiBatch ? ' · 批次 ' + esc(n.aiBatch) : ''}">AI</span>`
    : ''
}
function parseAiColor(v) {
  if (Number.isInteger(v) && v >= 0 && v < palette.length) return v
  const s = String(v ?? '').trim().toLowerCase()
  const numeric = Number(s)
  if (Number.isInteger(numeric) && numeric >= 0 && numeric < palette.length)
    return numeric
  const idx = inkNames.findIndex((name) => name === s || name.replace('色', '') === s)
  if (idx >= 0) return idx
  const en = ['yellow', 'green', 'blue', 'pink', 'red', 'orange', 'purple', 'cyan']
  const eIdx = en.indexOf(s)
  return eIdx >= 0 ? eIdx : 0
}
function aiItemSig(n) {
  const b = n.box
    ? `${n.box.x.toFixed(3)},${n.box.y.toFixed(3)},${n.box.w.toFixed(3)},${n.box.h.toFixed(3)}`
    : ''
  // Repeated words need their HTML context or PDF location to stay distinct.
  return JSON.stringify([
    n.doc, n.style || '', n.num || 0, n.quote || '', b,
    n.aiBox?.selector, n.aiBox?.quote,
    n.range?.prefix || '', n.range?.suffix || '',
    Array.isArray(n.parts) ? n.parts.map(p => [p?.num, p?.x, p?.y, p?.w, p?.h]) : null,
  ])
}
function applyAiAnnotationPacks(packs) {
  if (!Array.isArray(packs) || !packs.length) return { added: 0, updated: 0, docs: [] }
  const touchedDocs = new Set()
  let added = 0,
    updated = 0,
    removedCount = 0
  const nowBase = Date.now()
  let seq = 0
  for (const pack of packs) {
    const docId = String(pack?.docId || '')
    const doc = db.docs.find((d) => d.id === docId && !d.removed)
    if (!doc || !Array.isArray(pack.items) || (!pack.items.length && !pack.replaceBatch)) continue
    const batch = String(pack.batch || 'ai').slice(0, 80)
    // Parse before replacing anything. An incomplete replacement must not
    // discard the previous batch or leave an empty undo entry.
    const incoming = []
    for (const raw of pack.items) {
      if (!raw || typeof raw !== 'object') continue
      const type = String(raw.type || raw.style || 'highlight').toLowerCase()
      const quote = String(raw.quote || '').trim().slice(0, 2500)
      const text = String(raw.text || '').trim().slice(0, 10000)
      const colorIdx = parseAiColor(raw.color)
      const mastery = ['hard', 'fuzzy', 'ok'].includes(raw.mastery) ? raw.mastery : ''
      const tags = Array.isArray(raw.tags)
        ? [...new Set(raw.tags.map((t) => String(t).trim()).filter(Boolean))].slice(0, 12)
        : []
      const base = {
        id:
          typeof crypto?.randomUUID === 'function'
            ? crypto.randomUUID()
            : 'ai-' + nowBase + '-' + ++seq,
        doc: docId,
        time: nowBase + ++seq,
        color: colorIdx,
        text,
        source: 'ai',
        aiBatch: batch,
        ...(mastery ? { mastery } : {}),
        ...(tags.length ? { tags } : {}),
      }
      let note = null
      if (doc.kind === 'pdf') {
        const pno = Math.max(1, Number(raw.page) || 1)
        if (type === 'box' && raw.box && typeof raw.box === 'object') {
          note = {
            ...base,
            num: pno,
            label: `第 ${pno} 页`,
            quote: quote || 'AI 框选',
            box: {
              x: Number(raw.box.x) || 0,
              y: Number(raw.box.y) || 0,
              w: Number(raw.box.w) || 0,
              h: Number(raw.box.h) || 0,
            },
            style: raw.tint === false ? 'none' : 'highlight',
            ...(typeof raw.image === 'string' && raw.image ? { image: raw.image } : {}),
          }
        } else if (quote || text) {
          const validStyle = ['highlight', 'underline', 'strike', 'none'].includes(type)
            ? type
            : type === 'note'
              ? 'none'
              : 'highlight'
          const parts = Array.isArray(raw.parts) && raw.parts.length ? raw.parts : null
          note = {
            ...base,
            num: pno,
            label: `第 ${pno} 页`,
            quote: quote || text.slice(0, 80) || 'AI 笔记',
            style: parts ? validStyle : 'none',
            ...(parts ? { parts, geom: Number(raw.geom) || 2 } : {}),
          }
        }
      } else {
        if (type === 'box' && (raw.selector || quote)) {
          const sel = typeof raw.selector === 'string' ? raw.selector.trim().slice(0, 260) : ''
          note = {
            ...base,
            label: String(raw.label || quote || 'AI 框选').slice(0, 44),
            quote: quote || sel || 'AI 框选',
            style: raw.tint === false ? 'box' : 'highlight',
            aiBox: { ...(sel ? { selector: sel } : {}), ...(quote ? { quote } : {}) },
          }
        } else if (quote || text) {
          const validStyle = ['highlight', 'underline', 'strike', 'bold', 'none'].includes(type)
            ? type
            : type === 'note'
              ? 'none'
              : 'highlight'
          const prefix = typeof raw.prefix === 'string' ? raw.prefix.slice(-24) : ''
          const suffix = typeof raw.suffix === 'string' ? raw.suffix.slice(0, 24) : ''
          note = {
            ...base,
            label: String(raw.label || quote || 'AI 标注').slice(0, 44),
            quote: quote || text.slice(0, 80) || 'AI 笔记',
            style: quote ? validStyle : 'none',
            ...(quote
              ? {
                  range: {
                    root: { path: [] },
                    start: 0,
                    end: quote.length,
                    raw: quote,
                    ...(prefix ? { prefix } : {}),
                    ...(suffix ? { suffix } : {}),
                  },
                }
              : {}),
          }
        }
      }
      if (note) incoming.push(note)
    }
    if (pack.replaceBatch && incoming.length !== pack.items.length) {
      notify('AI 标注批次不完整，已保留原标注')
      continue
    }
    const removed = new Set()
    const existingBySig = new Map()
    for (const n of db.notes) {
      if (n.doc !== docId || n.source !== 'ai') continue
      if (pack.replaceBatch && n.aiBatch === batch) removed.add(n.id)
      else existingBySig.set(aiItemSig(n), { ...n })
    }
    const edits = new Map()
    const additions = new Map()
    for (const note of incoming) {
      const sig = aiItemSig(note)
      const prev = existingBySig.get(sig)
      if (!prev) {
        additions.set(note.id, note)
        existingBySig.set(sig, note)
        continue
      }
      const textChanged = note.text && prev.text !== note.text
      const imageAdded = note.image && !prev.image
      if (!textChanged && !imageAdded) continue
      if (textChanged) prev.text = note.text
      if (imageAdded) prev.image = note.image
      prev.time = note.time
      if (!additions.has(prev.id)) edits.set(prev.id, prev)
    }
    if (!removed.size && !edits.size && !additions.size) continue
    checkpoint(docId, [...removed, ...edits.keys(), ...additions.keys()])
    db.notes = [...additions.values()].reverse().concat(
      db.notes.filter(n => !removed.has(n.id)).map(n => edits.get(n.id) || n),
    )
    added += additions.size
    updated += edits.size
    removedCount += removed.size
    touchedDocs.add(docId)
  }
  const docs = [...touchedDocs]
  if (docs.length) {
    if (book && touchedDocs.has(book.id)) {
      refresh()
    } else if (!book) {
      home()
      schedule()
    } else {
      schedule()
    }
    const parts = []
    if (added) parts.push(`新增 ${added} 条`)
    if (updated) parts.push(`更新 ${updated} 条`)
    if (removedCount) parts.push(`移除 ${removedCount} 条`)
    if (parts.length) notify(`已导入 AI 标注（${parts.join('，')}）`)
  }
  return { added, updated, docs }
}
let pollingInbox = false
async function pollAiInbox() {
  if (pollingInbox || !db?.docs) return
  pollingInbox = true
  try {
    const briefDocs = db.docs
      .filter((d) => !d.removed)
      .map((d) => ({ id: d.id, title: d.title, kind: d.kind }))
    const packs = await api('pollInbox', { docs: briefDocs }).catch(() => [])
    if (Array.isArray(packs) && packs.length) applyAiAnnotationPacks(packs)
  } finally {
    pollingInbox = false
  }
}
if (typeof window !== 'undefined') window.pollAiInbox = pollAiInbox
function item(n, global = false) {
  const hideQuote =
    !!n.image && (n.quote === '框选区域' || n.quote === '框选截图')
  return `<div class="note"><div class="split"><span>${global ? esc(docFor(n.doc).title) + ' · ' : ''}${esc(n.label)} · ${stamp(n.time)}</span>${aiBadgeHTML(n)}${masteryBtnHTML(n)}<button title="编辑笔记" data-note="${n.id}">${icon('pencil')}</button></div><button class="jump" title="回到原文" data-jump="${n.id}">${hideQuote ? '' : `<q style="background:${n.style === 'none' ? 'transparent' : palette[n.color || 0]}">${esc(n.quote)}</q>`}${shotThumbHTML(n)}${n.text ? '<p class="noteBody">' + noteTextHTML(n.text) + '</p>' : ''}<small class="tagline">${esc(tagsOf(n))}</small></button></div>`
}
let notePanel = null
function notePosition(n) {
  if (book.kind === 'pdf') {
    const loc = ctx?.locations?.get(n.id)
    if (loc) return loc
    const point = n.parts?.[0] || n.stroke?.[0] || n.frame || n
    return [
      n.num || point.num || 1,
      n.box?.y ?? -(point.y || 0),
      n.box?.x ?? point.x ?? 0,
    ]
  }
  if (book.kind === 'audio')
    return [n.page || '', n.p?.top || 0, n.range?.start || 0]
  if (n.stroke)
    return [0, n.stroke[0].y + (ctx?.inkOffset?.(n)?.y || 0), n.stroke[0].x]
  const pos = ctx?.order?.(n)
  return [0, ...(pos || [n.p?.top || 0, n.range?.start || 0])]
}
function noteCompare(a, b) {
  for (let i = 0; i < 3; i++) {
    const x = a.pos[i],
      y = b.pos[i]
    if (x !== y)
      return typeof x === 'string'
        ? x.localeCompare(String(y), 'zh-CN', { numeric: true })
        : x - y
  }
  return a.n.time - b.n.time
}
const miniatureCache = new WeakMap()
function inkSample(group) {
  const cached = miniatureCache.get(group[0].n)
  if (
    cached &&
    cached.members.length === group.length &&
    group.every((r, i) => cached.members[i] === r.n)
  )
    return cached.html
  const paths = group.map((row) => row.n.stroke),
    sign = book.kind === 'pdf' ? -1 : 1
  let x = Infinity,
    y = Infinity,
    X = -Infinity,
    Y = -Infinity
  for (const path of paths)
    for (const p of path) {
      x = Math.min(x, p.x)
      X = Math.max(X, p.x)
      y = Math.min(y, sign * p.y)
      Y = Math.max(Y, sign * p.y)
    }
  const html = `<svg class="inkSample" viewBox="${x - 4} ${y - 4} ${X - x + 8} ${Y - y + 8}" preserveAspectRatio="xMinYMid meet" aria-label="手写预览">${paths.map((path, i) => `<polyline fill="none" stroke="${palette[group[i].n.color || 0]}" stroke-width="2" vector-effect="non-scaling-stroke" points="${path.map((p) => Number(p.x) + ',' + sign * p.y).join(' ')}"/>`).join('')}</svg>`
  miniatureCache.set(group[0].n, { members: group.map((r) => r.n), html })
  return html
}
function groupRowHeight(group) {
  const n = group[0].n
  const text = n.text && n.text !== n.symbol ? n.text : ''
  if (n.image) return text ? 214 : 164
  if (text && typeof hasBlockMath === 'function' && hasBlockMath(text))
    return 156
  if (text && typeof hasNoteMath === 'function' && hasNoteMath(text))
    return 146
  return 112
}
function renderNotes(force = false) {
  const state = notePanel,
    pane = $('notes')
  if (!state || pane.hidden) return
  const tops = state.tops,
    total = state.groups.length
  let lo = 0,
    hi = total
  const target = pane.scrollTop
  while (lo < hi) {
    const mid = (lo + hi) >>> 1
    if (tops[mid + 1] <= target) lo = mid + 1
    else hi = mid
  }
  const from = Math.max(0, lo - 5)
  if (!force && from === state.from) return
  state.from = from
  const host = pane.querySelector('.noteList')
  if (!host) return
  host.style.height = tops[total] + 'px'
  const maxBottom = target + (pane.clientHeight || 700) + 640
  let to = from
  while (to < total && tops[to] < maxBottom) to++
  to = Math.max(to, Math.min(total, from + 24))
  host.innerHTML = state.groups
    .slice(from, to)
    .map((group, i) => {
      const k = from + i,
        h = state.heights[k],
        tall = h > 112,
        n = group[0].n,
        ink = n.style === 'ink'
      const title = n.symbol
        ? n.symbol + ' ' + (n.symbol === '★' ? '重点' : '存疑')
        : ink
          ? `手写 · ${group.length} 笔`
          : n.label
      const text = n.text && n.text !== n.symbol ? n.text : ''
      const hideQuote =
        !!n.image && (n.quote === '框选区域' || n.quote === '框选截图')
      const bodyHTML = ink
        ? inkSample(group)
        : `${hideQuote ? '' : `<q style="background:${n.style === 'highlight' ? palette[n.color || 0] : 'transparent'}">${esc(n.symbol ? n.p?.label || n.label || '原文位置' : n.quote)}</q>`}${shotThumbHTML(n)}`
      const unanchoredBadge = ctx?.unanchored?.has(n.id)
        ? `<span class="unanchoredTag" title="原文已被修改或删除，笔记内容仍完整保留">原文已变更</span>${book?.kind !== 'pdf' && n.range ? `<button type="button" class="rebindBtn" data-rebind="${n.id}" title="在正文重新划选文字以恢复高亮定位">重绑</button>` : ''}`
        : ''
      return `<div class="note ${tall ? 'tallNote ' : ''}${group.some((row) => row.n.id === state.active) ? 'currentNote' : ''}" style="top:${tops[k]}px;height:${h}px"><div class="split"><span>${esc(title)}${n.num && title !== '第 ' + n.num + ' 页' ? ' · 第 ' + Number(n.num) + ' 页' : ''}</span>${aiBadgeHTML(n)}${unanchoredBadge}${ink ? '' : masteryBtnHTML(n)}<button data-note="${n.id}" title="编辑笔记">${icon('pencil')}</button></div><button class="jump" data-jump="${n.id}" title="${esc(text || n.quote)}">${bodyHTML}${text ? `<p class="noteBody">${noteTextHTML(text)}</p>` : ''}</button></div>`
    })
    .join('')
}
function locateNote(id) {
  if (!notePanel) return
  const i = notePanel.groups.findIndex((g) => g.some((row) => row.n.id === id))
  if (i < 0) return
  notePanel.active = id
  $('notes').scrollTop = Math.max(0, (notePanel.tops?.[i] ?? i * 112) - 60)
  renderNotes(true)
}
function panel(show = !$('notes').hidden) {
  const pane = $('notes'),
    ns = notesFor(book)
  $('noteCount').textContent = '笔记' + (ns.length ? ' ' + ns.length : '')
  pane.hidden = !show
  $('panel').classList.toggle('active', show)
  if (!show) {
    notePanel = null
    return
  }
  if (!notePanel || notePanel.doc !== book.id) {
    notePanel = {
      doc: book.id,
      filter: 'all',
      color: -1,
      groups: [],
      heights: [],
      tops: [0],
    }
    pane.innerHTML = `<div class="noteHead"><div class="noteHeadTop"><h2>笔记</h2><button type="button" class="clearAiBtn" data-clear-ai="1" hidden title="清空当前文档全部 AI 标注">清空 AI</button><select aria-label="筛选笔记"><option value="all">全部</option><option value="ai">AI 标注</option><option value="hard">不会（待攻克）</option><option value="fuzzy">模糊</option><option value="ok">已掌握</option><option value="★">★ 重点</option><option value="？">？ 存疑</option><option value="ink">手写</option><option value="highlight">高亮</option><option value="text">有附注</option><option value="shot">有截图</option></select></div><div class="noteColorStrip"><button type="button" class="noteColorDot allDot chosen" data-note-color="-1">全部色</button>${palette.map((c, i) => `<button type="button" class="noteColorDot" data-note-color="${i}" title="只看${inkNames[i]}" aria-label="只看${inkNames[i]}" style="--c:${c}"></button>`).join('')}</div></div><div class="noteList"></div><p class="noteEmpty">暂无标注</p>`
    pane.querySelector('select').onchange = (e) => {
      notePanel.filter = e.target.value
      pane.scrollTop = 0
      panel(true)
    }
    pane.querySelector('.noteColorStrip').onclick = (e) => {
      const btn = e.target.closest('[data-note-color]')
      if (!btn) return
      const next = +btn.dataset.noteColor
      notePanel.color = notePanel.color === next ? -1 : next
      pane
        .querySelectorAll('[data-note-color]')
        .forEach((b) =>
          b.classList.toggle('chosen', +b.dataset.noteColor === notePanel.color),
        )
      pane.scrollTop = 0
      panel(true)
    }
    pane.onscroll = () => renderNotes()
    pane.scrollTop = 0
  }
  const clearAiBtn = pane.querySelector('.clearAiBtn')
  if (clearAiBtn) clearAiBtn.hidden = !ns.some((n) => n.source === 'ai')
  const filter = notePanel.filter,
    colorFilter = notePanel.color,
    groups = []
  const rows = ns
    .filter(
      (n) =>
        (colorFilter < 0 || (n.color || 0) === colorFilter) &&
        (filter === 'all' ||
          (filter === 'ai' && n.source === 'ai') ||
          n.style === filter ||
          n.symbol === filter ||
          (['hard', 'fuzzy', 'ok'].includes(filter) &&
            (n.mastery || '') === filter) ||
          (filter === 'text' && n.text && n.text !== n.symbol) ||
          (filter === 'shot' && !!n.image)),
    )
    .map((n) => ({ n, pos: notePosition(n) }))
    .sort(noteCompare)
  for (const row of rows) {
    const group = groups.at(-1),
      prev = group?.at(-1)
    if (
      row.n.style === 'ink' &&
      prev?.n.style === 'ink' &&
      !row.n.text &&
      !prev.n.text &&
      !row.n.image &&
      !prev.n.image &&
      row.pos[0] === prev.pos[0] &&
      Math.abs(row.pos[1] - prev.pos[1]) < 60 &&
      Math.abs(row.n.time - prev.n.time) < 25000 &&
      group.length < 32
    )
      group.push(row)
    else groups.push([row])
  }
  const heights = new Array(groups.length),
    tops = new Array(groups.length + 1)
  tops[0] = 0
  for (let i = 0; i < groups.length; i++) {
    heights[i] = groupRowHeight(groups[i])
    tops[i + 1] = tops[i] + heights[i]
  }
  notePanel.groups = groups
  notePanel.heights = heights
  notePanel.tops = tops
  pane.querySelector('.noteEmpty').hidden = groups.length > 0
  renderNotes(true)
  if (ns.some((n) => n.image)) ensureShots(ns)
}
function refresh(added, opts) {
  if (book) {
    ctx?.paint(added, opts)
    if (added && book.kind === 'pdf' && !$('notes').hidden) {
      const count = notesFor(book).length
      $('noteCount').textContent = '笔记' + (count ? ' ' + count : '')
    } else panel()
  } else home()
  schedule()
}
let finishNoteEdit
async function savePastedShot(blob) {
  const data = await new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result)
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(blob)
  })
  const saved = await api('saveShot', { data })
  if (!saved?.file || !saved?.dataURL) throw Error('无法保存图片')
  return saved
}
async function edit(n, isNew = false, focusTag = false) {
  editingID = n.id
  if (n.box && !n.image && isNew && book?.kind === 'pdf')
    await captureSelectionShot(n)
  else if (n.aiBox && !n.image && book?.kind !== 'pdf')
    await captureSelectionShot(n)
  if (n.image && !shotCache.has(n.image)) await ensureShots([n])
  const isTextbox = !!(n.frame && !n.symbol)
  let pendingShot = null
  let draftImage = isTextbox ? '' : n.image || ''
  let draftMastery = isTextbox ? '' : n.mastery || ''
  const hideQuote =
    !!draftImage && (n.quote === '框选区域' || n.quote === '框选截图')
  const shotUI = isTextbox
    ? ''
    : `<div class="noteShotBox" ${draftImage ? '' : 'hidden'}><img class="noteShotImg" src="${draftImage ? shotCache.get(draftImage) || '' : ''}" alt="笔记截图" /><div class="noteShotBar">${n.box ? `<label class="boxTintLabel"><input type="checkbox" class="keepBoxTint" ${n.style !== 'none' ? 'checked' : ''} />在原页保留框选色块</label>` : '<span>已附截图</span>'}<button type="button" class="removeShot">移除截图</button></div></div>`
  const mathUI = isTextbox
    ? ''
    : '<div class="noteComposeHint">支持 <code>$公式$</code> 与 <code>$$块级公式$$</code>，可直接 <code>⌘V</code> 粘贴截图</div><div class="mathPreview" aria-live="polite" hidden></div>'
  const masteryUI = isTextbox
    ? ''
    : `<label>掌握程度</label><div class="masterySeg" role="group" aria-label="掌握程度">${[
        ['', '未标记'],
        ['hard', '不会'],
        ['fuzzy', '模糊'],
        ['ok', '已掌握'],
      ]
        .map(
          ([k, lbl]) =>
            `<button type="button" data-set-mastery="${k}" class="${draftMastery === k ? 'chosen' : ''}">${lbl}</button>`,
        )
        .join('')}</div>`
  const task = dialog(
    isTextbox ? '文本框' : isNew ? '添加笔记' : '编辑笔记',
    `<blockquote ${hideQuote ? 'hidden' : ''}>${esc(n.quote)}</blockquote>${shotUI}<textarea id="text" aria-label="笔记" placeholder="${isTextbox ? '写下你的理解…' : '写下你的理解…（支持 $LaTeX$ 公式，可直接 ⌘V 粘贴图片）'}" maxlength="${n.frame ? 360 : 10000}" ${isTextbox ? 'required' : ''}>${esc(n.symbol && n.text === n.symbol ? '' : n.text)}</textarea>${mathUI}${masteryUI}${tagField(n)}${isNew ? '' : '<button type="button" id="deleteNote" class="danger">删除这条标注</button>'}`,
  )
  const fields = $('fields'),
    ta = $('text'),
    preview = fields.querySelector?.('.mathPreview'),
    shotBox = fields.querySelector?.('.noteShotBox'),
    shotImg = fields.querySelector?.('.noteShotImg'),
    quoteEl = fields.querySelector?.('blockquote')
  const syncMath = () => {
    if (!preview) return
    const val = ta?.value || ''
    if (typeof hasNoteMath === 'function' && hasNoteMath(val)) {
      preview.hidden = false
      preview.innerHTML =
        '<small class="mathPreviewLabel">公式预览</small><div class="mathPreviewBody">' +
        noteTextHTML(val) +
        '</div>'
    } else {
      preview.hidden = true
      preview.innerHTML = ''
    }
  }
  const syncShot = () => {
    if (!shotBox || !shotImg) return
    shotBox.hidden = !draftImage
    if (draftImage) shotImg.src = shotCache.get(draftImage) || ''
    else shotImg.removeAttribute('src')
    if (quoteEl && (n.quote === '框选区域' || n.quote === '框选截图'))
      quoteEl.hidden = !!draftImage
  }
  if (ta) {
    ta.oninput = syncMath
    syncMath()
  }
  fields
    .querySelector?.('.removeShot')
    ?.addEventListener('click', () => {
      pendingShot = null
      draftImage = ''
      syncShot()
    })
  fields.querySelectorAll?.('[data-set-mastery]')?.forEach((btn) => {
    btn.onclick = () => {
      draftMastery = btn.dataset.setMastery || ''
      fields
        .querySelectorAll?.('[data-set-mastery]')
        .forEach((b) =>
          b.classList.toggle('chosen', (b.dataset.setMastery || '') === draftMastery),
        )
    }
  })
  if (shotBox) {
    fields.onpaste = (e) => {
      const item = [...(e.clipboardData?.items || [])].find(it => it.type?.startsWith('image/'))
      const blob = item?.getAsFile?.()
      if (!blob) return
      e.preventDefault()
      // A newer paste, removal or cancellation supersedes an older write.
      const write = savePastedShot(blob).then(saved => {
        if (pendingShot !== write) return true
        shotCache.set(saved.file, saved.dataURL)
        draftImage = saved.file
        syncShot()
        return true
      }).catch(err => {
        if (pendingShot !== write) return true
        notify('粘贴图片失败：' + (err?.message || err))
        return false
      }).finally(() => {
        if (pendingShot === write) pendingShot = null
      })
      pendingShot = write
    }
  }
  const submit = async () => {
    while (pendingShot) {
      if (!(await pendingShot)) return false
    }
    if (finishNoteEdit !== finish) return false
    if ($('modal').open) {
      if (isTextbox && !ta.value.trim()) {
        notify('文本框需要文字')
        return false
      }
      $('modal').close('yes')
    }
    return task
  }
  const finish = () => {
    if (isNew && !ta.value.trim() && !$('tagInput').value.trim() &&
        !draftImage && !draftMastery && !pendingShot) return true
    return submit()
  }
  finishNoteEdit = finish
  $('form').onsubmit = e => {
    e.preventDefault()
    return submit()
  }
  if (focusTag) $('tagInput')?.focus()
  const ok = await task
  pendingShot = null
  finishNoteEdit = null
  fields.onpaste = null
  if (!ok) return
  let text = ta.value.trim()
  const tagInput = $('tagInput')
  let tags = parseTags(tagInput.value)
  const keepTint = fields.querySelector?.('.keepBoxTint')
  if (!isNew && n.source === 'ai' && !db.notes.includes(n)) {
    // The inbox can replace this object while the editor is open. Apply only
    // the user's changes, leaving the latest version available to Undo.
    const signature = aiItemSig(n)
    const current = db.notes.find(x => x.id === n.id) || db.notes.find(x =>
      x.doc === n.doc && x.source === 'ai' && x.aiBatch === n.aiBatch && aiItemSig(x) === signature)
    const sameText = ta.value === ta.defaultValue
    const sameTags = tagInput.value === tagInput.defaultValue
    const sameImage = draftImage === (n.image || '')
    const sameMastery = draftMastery === (n.mastery || '')
    if (sameText && sameTags && sameImage && sameMastery &&
        (!keepTint || keepTint.checked === keepTint.defaultChecked)) return
    if (current) {
      n = current
      if (sameText) text = n.text || ''
      if (sameTags) tags = n.tags || []
      if (sameImage) draftImage = n.image || ''
      if (sameMastery) draftMastery = n.mastery || ''
    } else {
      // The entire batch was replaced and no longer includes this quote.
      n = { ...n }
      delete n.source
      delete n.aiBatch
      isNew = true
      notify('原标注已被替换，修改已保留为手动笔记')
    }
  }
  checkpoint(n.doc, n.id)
  n.text = text
  n.tags = tags
  if (!isTextbox) {
    if (draftImage) n.image = draftImage
    else delete n.image
    if (draftMastery) n.mastery = draftMastery
    else delete n.mastery
    if (n.box && keepTint) {
      n.style = keepTint.checked
        ? n.style === 'none'
          ? 'highlight'
          : n.style || 'highlight'
        : 'none'
    }
  }
  if (isNew) db.notes.unshift(n)
  n.time = Date.now()
  if (book && !n.frame) {
    if (innerWidth < 1100) ctx?.openDrawer?.(false)
    panel(true)
  }
  refresh(isNew ? n : undefined)
  if (
    book &&
    isNew &&
    (n.range || n.eq || n.parts || n.box) &&
    !n.page &&
    innerWidth < 1100
  )
    ctx.jump(n)
}
document.addEventListener('click', async (e) => {
  const zoomEl = e.target.closest?.('[data-zoom-shot]')
  if (zoomEl) {
    e.preventDefault()
    e.stopPropagation()
    const file = zoomEl.dataset.zoomShot
    if (shotCache.has(file)) openShotViewer(file)
    else ensureShots([{ image: file }]).then(() => openShotViewer(file))
    return
  }
  const el = e.target.closest('button')
  if (book && !e.target.closest('#tools,#quick,#modal,#bubble,#shotViewer'))
    cancelSelection()
  if (!el) return
  if (el.dataset.homeMastery !== undefined) {
    homeMastery = el.dataset.homeMastery
    home()
    return
  }
  if (el.dataset.homeColor !== undefined) {
    const next = +el.dataset.homeColor
    homeColor = homeColor === next ? -1 : next
    home()
    return
  }
  if (el.dataset.rebind) {
    e.stopPropagation()
    const n = db.notes.find((x) => x.id === el.dataset.rebind)
    if (!n) return
    rebindTargetID = n.id
    cancelSelection(true)
    setTool('select')
    notify('请在正文中划选新位置以重新绑定该笔记（按 Esc 取消）')
    return
  }
  if (el.dataset.clearAi) {
    if (!book) return
    const aiNotes = db.notes.filter((x) => x.doc === book.id && x.source === 'ai')
    if (!aiNotes.length) return
    if (
      await dialog(
        '清空当前文档的 AI 标注？',
        `将移除本资料中的 ${aiNotes.length} 条 AI 自动标注与框选（你的手标笔记完全保留，移除后也可按 ⌘Z 撤回）。`,
        '清空 AI 标注',
        true,
      )
    ) {
      const ids = new Set(aiNotes.map(n => n.id))
      checkpoint(book.id, [...ids])
      db.notes = db.notes.filter(n => !ids.has(n.id))
      refresh()
      notify(`已清空 ${aiNotes.length} 条 AI 标注`)
    }
    return
  }
  if (el.dataset.mastery) {
    e.stopPropagation()
    const n = db.notes.find((x) => x.id === el.dataset.mastery)
    if (!n) return
    checkpoint(n.doc, n.id)
    const idx = masteryOrder.indexOf(n.mastery || '')
    const next = masteryOrder[(idx + 1) % masteryOrder.length]
    if (next) n.mastery = next
    else delete n.mastery
    n.time = Date.now()
    if (book) panel(true)
    else home()
    schedule()
    return
  }
  const { open, edit: id, note, jump } = el.dataset
  if (open) return start(docFor(open))
  if (id) return bookInfo(docFor(id))
  if (note || jump) {
    const n = db.notes.find((n) => n.id === (note || jump))
    if (note) return edit(n)
    if (!book) return start(docFor(n.doc), n)
    if (notePanel) {
      notePanel.active = jump
      renderNotes(true)
    }
    await ctx?.jump(n)
    ctx?.focus?.()
    return
  }
  if (el.id === 'deleteNote') {
    $('modal').close()
    await wait(30)
    const n = db.notes.find((x) => x.id === editingID)
    if (
      n &&
      (await dialog(
        '删除标注？',
        '这条高亮和附带的笔记将一并删除。',
        '删除',
        true,
      ))
    ) {
      checkpoint(n.doc, n.id)
      db.notes.splice(db.notes.indexOf(n), 1)
      refresh()
    }
  }
})
let editingID
window.finishSession = async () => {
  if (finishNoteEdit && !(await finishNoteEdit())) return false
  return window.flushShelf()
}
const pendingImports = []
let importing = false
async function drainImports() {
  if (importing || !loaded || $('modal').open) return
  importing = true
  try {
    while (pendingImports.length && !$('modal').open)
      await acceptImport(...pendingImports.shift())
  } finally {
    importing = false
  }
}
window.addImportedBooks = async (items, external = false) => {
  if (!items?.length) return
  pendingImports.push([items, external])
  await drainImports()
}
async function acceptImport(items, external) {
  if (book && external && items.length === 1 && book.id === items[0].id) return
  if (book) {
    await $('back').onclick()
    if (book) return
  }
  const fresh = []
  let minRank = db.docs.reduce(
    (m, d) => (Number.isFinite(d.rank) ? Math.min(m, d.rank) : m),
    0,
  )
  for (const b of items) {
    const exists = docFor(b.id)
    if (exists?.removed) {
      delete exists.removed
      exists.added = Date.now()
      minRank -= 1
      exists.rank = minRank
      fresh.push(exists)
    } else if (!exists) {
      b.added = Date.now()
      minRank -= 1
      b.rank = minRank
      b.jacket = randomJacket()
      db.docs.push(b)
      fresh.push(b)
    }
  }
  view = 'all'
  course = ''
  $('search').value = ''
  home()
  if (external && items.length === 1) {
    if (fresh.length && !(await save())) return
    return start(docFor(items[0].id))
  }
  if (!fresh.length) return notify('资料已在书架中')
  await save()
  if (fresh.length === 1) bookInfo(fresh[0])
}
$('add').onclick = async () => window.addImportedBooks(await api('import'))
function looksLikeFilePath(raw) {
  return String(raw || '')
    .split(/\r?\n/)
    .some((line) => {
      let cleaned = line
        .trim()
        .replace(/^[-*•]\s+/, '')
        .replace(/^\[[^\]]*\]\((.*)\)$/, '$1')
        .trim()
      if (!cleaned) return false
      while (/^(?:<.*>|(['"`]).*\1)$/.test(cleaned))
        cleaned = cleaned.slice(1, -1).trim()
      return (
        /^(?:\/|~\/|file:\/\/)/i.test(cleaned) &&
        /\.(?:html?|pdf|docx|pptx?|md|markdown|txt)$/i.test(cleaned)
      )
    })
}
async function openPathImport(prefill = '') {
  if ($('modal').open) return
  const ok = await dialog(
    '从路径导入资料',
    `<label>文件路径（可一次粘贴多行）<textarea id="pathInput" placeholder="/Users/.../英语默写练习.html&#10;或 ~/Downloads/讲义.pdf&#10;或 file:///...（自动去掉引号、反引号与 Markdown 链接）">${esc(prefill)}</textarea></label><p class="helper">直接粘贴 AI 给出的深层路径即可，按 ⌘Enter 确认导入。</p>`,
    '导入',
  )
  if (!ok) return
  const text = ($('pathInput')?.value || '').trim()
  if (!text) return
  try {
    const items = await api('importPaths', { text })
    if (items?.length) await window.addImportedBooks(items, items.length === 1)
  } catch (e) {
    notify(e.message || String(e))
  }
}
window.openPathImport = openPathImport
if ($('addPath')) $('addPath').onclick = () => openPathImport()
window.addEventListener?.('paste', (e) => {
  if (book || $('modal').open) return
  const active = document.activeElement
  if (active?.matches?.('input,textarea,select,[contenteditable]')) return
  const text = e.clipboardData?.getData('text/plain') || ''
  if (!looksLikeFilePath(text)) return
  e.preventDefault()
  openPathImport(text.trim())
})
$('folder').onclick = () => api('folder')
function shelfButtons() {
  return Array.from($('shelf').querySelectorAll('.book .open[data-open]'))
}
$('shelf').onkeydown = (e) => {
  if (e.isComposing || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey ||
      !e.target.matches('.book .open') || !e.key.startsWith('Arrow')) return
  const buttons = shelfButtons()
  const i = buttons.indexOf(e.target)
  if (i < 0) return
  e.preventDefault()
  const row = buttons[0].parentElement.offsetTop
  const next = buttons.findIndex(b => b.parentElement.offsetTop !== row)
  const columns = next < 0 ? buttons.length : next
  const step = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -columns, ArrowDown: columns }[e.key]
  if (e.key === 'ArrowUp' && i < columns) $('search').focus()
  else if (e.key === 'ArrowDown' && i + columns >= buttons.length &&
           Math.floor(i / columns) < Math.floor((buttons.length - 1) / columns))
    buttons.at(-1).focus()
  else buttons[i + step]?.focus()
}
$('search').oninput = home
$('search').onkeydown = (e) => {
  if (e.isComposing || e.keyCode === 229) return
  if (e.key === 'ArrowDown' && !e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey) {
    const first = shelfButtons()[0]
    if (first) {
      e.preventDefault()
      first.focus()
    }
  } else if (e.key === 'Escape') {
    if ($('search').value) {
      e.preventDefault()
      $('search').value = ''
      home()
    } else $('search').blur?.()
  } else if (e.key === 'Enter' && view !== 'notes') {
    const cards = $('shelf').querySelectorAll('.book[data-book]')
    if (cards.length === 1) {
      e.preventDefault()
      start(docFor(cards[0].dataset.book))
    }
  }
}
document.addEventListener('keydown', (e) => {
  if (book || $('modal').open || !db) return
  const key = e.key.toLowerCase()
  if ((e.metaKey || e.ctrlKey) && !e.shiftKey && !e.altKey && key === 'f') {
    e.preventDefault()
    $('search').focus?.()
    $('search').select?.()
  } else if (
    !e.metaKey &&
    !e.ctrlKey &&
    !e.altKey &&
    e.key === '/' &&
    !e.target.closest?.('input,textarea,select,[contenteditable]')
  ) {
    e.preventDefault()
    $('search').focus?.()
    $('search').select?.()
  }
})
let cleanPage = false,
  clozePage = false,
  reopenNotes = false
function showClozePage(value, opts = {}) {
  if (!ctx?.ready || clozePage === value) return
  if (value && cleanPage) showCleanPage(false)
  clozePage = value
  if (!opts.keepSelection) cancelSelection(true)
  if (value) setTool('select')
  const btn = $('cloze')
  if (btn) {
    btn.classList.toggle('on', value)
    btn.setAttribute('aria-pressed', String(value))
    btn.title = value ? '退出遮挡背诵' : '遮挡重点背诵（点击遮挡处揭晓）'
    btn.setAttribute('aria-label', btn.title)
    const label = btn.querySelector('span')
    if (label) label.textContent = value ? '退出背诵' : '遮挡背诵'
  }
  const actions = $('clozeActions')
  if (actions) actions.hidden = !value
  const cc = clozeColorIndex()
  renderColorSwatches()
  ctx.cloze?.(value, cc)
  if (value) {
    const hasCloze =
      ctx.hasCloze?.() ||
      db?.notes?.some(
        (n) =>
          n.doc === book?.id &&
          (!n.style || n.style === 'highlight') &&
          (n.color || 0) === cc &&
          !n.box &&
          !n.frame &&
          !n.strokes &&
          !n.symbol,
      )
    const cname = inkNames[cc]
    notify(
      hasCloze
        ? `遮挡背诵已开启（仅遮挡${cname}高亮与内置遮挡项，其他颜色保持高亮）`
        : `当前文档暂无「${cname}」遮挡标记，请用${cname}（虚线圈）划出要背的内容，或点顶栏色点切换遮挡色`,
    )
  }
}
function showCleanPage(value, opts = {}) {
  if (!ctx?.ready || cleanPage === value) return
  if (value && clozePage) showClozePage(false)
  cleanPage = value
  if (!opts.keepSelection) cancelSelection(true)
  if (value) {
    reopenNotes = !$('notes').hidden
    setTool('select')
    panel(false)
  } else if (reopenNotes) panel(true)
  const button = $('conceal')
  button.innerHTML = icon(value ? 'eye-off' : 'eye')
  button.title = value ? '重新显示标注' : '暂时隐藏标注'
  button.setAttribute('aria-label', button.title)
  button.setAttribute('aria-pressed', String(value))
  button.classList.toggle('on', value)
  ctx.conceal?.(value)
}
$('returnPoint').onclick = () => ctx?.goBack?.()
if ($('jumpBack')) $('jumpBack').onclick = () => ctx?.goBack?.()
$('conceal').onclick = () => showCleanPage(!cleanPage)
if ($('cloze')) $('cloze').onclick = () => showClozePage(!clozePage)
if ($('clozeRevealAll'))
  $('clozeRevealAll').onclick = () => {
    if (!clozePage || !ctx?.ready) return
    ctx.clozeAll?.(true)
    notify('已全部打开，背熟后点「全部盖上」即可逐条自测')
  }
if ($('clozeHideAll'))
  $('clozeHideAll').onclick = () => {
    if (!clozePage || !ctx?.ready) return
    ctx.clozeAll?.(false)
    notify('已全部盖上，点击任意遮挡块即可单独揭晓')
  }
if ($('clozeColorBtn'))
  $('clozeColorBtn').onclick = () => {
    setClozeColor((clozeColorIndex() + 1) % palette.length)
  }
const cycleTheme = () => {
  if (!db) return
  const next =
    themeOrder[(themeOrder.indexOf(currentTheme()) + 1) % themeOrder.length]
  db.theme = next
  applyTheme(next)
  notify('外观已切换为：' + themeMeta[next][0])
  schedule()
}
if ($('homeTheme')) $('homeTheme').onclick = cycleTheme
if ($('readerTheme')) $('readerTheme').onclick = cycleTheme
$('panel').onclick = () => {
  if (cleanPage) {
    showCleanPage(false)
    if (!$('notes').hidden) return
  }
  if (innerWidth < 1100 && $('notes').hidden) ctx?.openDrawer?.(false)
  ctx?.resize?.()
  panel($('notes').hidden)
}
// Keep just the last inactive non-audio HTML tab mounted. Removing an iframe
// destroys its browsing context even when the element itself is retained.
let warmTab = null
function releaseWarmTab() {
  warmTab?.reader.stop()
  warmTab = null
}
async function switchTab(target) {
  if (!ctx?.ready || !target || book === target) return
  rebindTargetID = null
  if (cleanPage) showCleanPage(false)
  if (clozePage) showClozePage(false)
  cancelSelection(true)
  setTool('select')
  if (!(await window.flushShelf(true))) return
  const returning = warmTab?.book === target ? warmTab.reader : null
  if (returning) warmTab = null
  if (ctx.park && book.kind !== 'audio' && activeTabs.includes(book.id)) {
    releaseWarmTab()
    ctx.park()
    warmTab = { book, reader: ctx }
  } else await ctx.stop()
  ctx = null
  book = null
  tickAt = 0
  await start(target, null, returning)
}
$('back').onclick = async () => {
  rebindTargetID = null
  if (cleanPage) showCleanPage(false)
  if (clozePage) showClozePage(false)
  if (!(await window.flushShelf())) return
  releaseWarmTab()
  await ctx?.stop()
  ctx = null
  tickAt = 0
  const previousId = book?.id
  book = null
  $('paper').replaceChildren()
  $('htmlFind').hidden = true
  if ($('jumpBack')) $('jumpBack').hidden = true
  $('reader').hidden = true
  $('home').hidden = false
  $('reader').classList.remove('pdf')
  home()
  if (previousId && view !== 'notes')
    shelfButtons().find(b => b.dataset.open === previousId)?.focus()
  schedule()
}
let rebindTargetID = null
function cancelRebind(silent = false) {
  if (!rebindTargetID) return false
  rebindTargetID = null
  if (!silent) notify('已取消重新绑定')
  return true
}
function offer(data, rect) {
  if (rebindTargetID && data.range) {
    const target = db.notes.find(
      (x) => x.id === rebindTargetID && x.doc === book?.id,
    )
    rebindTargetID = null
    if (target) {
      checkpoint(book.id, target.id)
      target.range = data.range
      target.quote = data.quote
      if (data.label) target.label = data.label
      if (data.p) target.p = data.p
      target.time = Date.now()
      cancelSelection(true)
      refresh()
      notify('已重新绑定高亮位置，原笔记内容已保留')
      return
    }
  }
  if (cleanPage) showCleanPage(false, { keepSelection: true })
  pending = {
    ...data,
    doc: book.id,
    id: crypto.randomUUID(),
    time: Date.now(),
    text: '',
    color,
    style: 'highlight',
  }
  offered(rect)
}
async function openBoxShotNote(draft) {
  if (!draft || $('modal').open) return
  await captureSelectionShot(draft)
  edit(draft, true)
}
async function openPendingNote(focusTag = false) {
  const n = pending
  if (!n) return
  cancelSelection(true)
  if (n.box || n.htmlBox) await captureSelectionShot(n)
  edit(n, true, focusTag)
}
$('write').onclick = () => openPendingNote(false)
$('quick').onclick = () => {
  if (selected) {
    $('write').click()
    return
  }
  if (ctx?.ready)
    edit(
      {
        ...ctx.point(),
        doc: book.id,
        id: crypto.randomUUID(),
        time: Date.now(),
        text: '',
      },
      true,
    )
}
async function start(b, n, returning = null) {
  if (book) return
  book = b
  $('message').hidden = true
  $('home').hidden = true
  $('reader').hidden = false
  $('docTitle').textContent = b.title
  if (!warmTab && !returning) $('paper').innerHTML = empty('正在打开…')
  $('status').textContent = ''
  setupTools(b)
  $('returnPoint').hidden = true
  if ($('jumpBack')) $('jumpBack').hidden = true
  panel(false)
  try {
    const c = returning || (b.kind === 'pdf' ? pdfReader(b) : htmlReader(b))
    ctx = c
    if (returning) await c.resume()
    else await c.init()
    if (c !== ctx) return
    c.ready = true
    b.time = tickAt = Date.now()
    if (n) await c.jump(n)
    schedule()
  } catch (e) {
    if (book === b) {
      await ctx?.stop()
      releaseWarmTab()
      $('paper').innerHTML = empty('打开失败，请返回书架后重试。')
      notify('打开失败 · ' + (e.message || e))
    }
    console.error(e)
  }
}
async function boot() {
  try {
    const data = await api('load')
    if (!Array.isArray(data.docs) || !Array.isArray(data.notes))
      throw Error('记录格式错误')
    db = data
    applyTheme()
    db.builtins ??= Object.fromEntries(db.docs.map((d) => [d.kind, d.id]))
    const migrated = prepareLibrary()
    syncNativeBindings(false)
    const saved = db.session
    const available = new Set(db.docs.filter(d => !d.removed).map(d => d.id))
    if (Array.isArray(saved?.tabs))
      activeTabs = [...new Set(saved.tabs.filter(id => available.has(id)))]
    home()
    // Finder open requests take precedence. Other documents load on first use.
    if (!pendingImports.length && saved?.current && activeTabs.length) {
      const id = activeTabs.includes(saved.current) ? saved.current : activeTabs[0]
      await start(docFor(id))
      if (!ctx?.ready) {
        const reason = $('message').textContent
        activeTabs = activeTabs.filter(tab => tab !== id)
        await $('back').onclick()
        notify(reason || '上次阅读的资料无法打开')
      }
    }
    loaded = true
    await pollAiInbox()
    if (pendingImports.length) await drainImports()
    if (migrated || !db.docs.some((d) => d.time)) await save()
  } catch (e) {
    $('shelf').textContent = '资料库打开失败，请保留原文件。' + e
  }
}
setupWorkspace()
