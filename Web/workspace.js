'use strict'
const verbs = {
  highlight: '高亮',
  bold: '加粗',
  underline: '下划线',
  strike: '删除线',
  note: '批注',
  tag: '标签',
  textbox: '文本框',
  'highlight-yellow': '黄色高亮',
  'highlight-green': '绿色高亮',
  'highlight-blue': '蓝色高亮',
  'highlight-pink': '粉色高亮',
  'highlight-red': '红色高亮',
  'highlight-orange': '橙色高亮',
  'highlight-purple': '紫色高亮',
  'highlight-cyan': '青色高亮',
}
const actionGroups = [
  {
    title: '基础标注',
    items: [
      'highlight',
      'bold',
      'underline',
      'strike',
      'note',
      'tag',
      'textbox',
    ],
  },
  {
    title: '指定颜色高亮',
    items: [
      'highlight-yellow',
      'highlight-green',
      'highlight-blue',
      'highlight-pink',
      'highlight-red',
      'highlight-orange',
      'highlight-purple',
      'highlight-cyan',
    ],
  },
]
const highlightColors = {
  'highlight-yellow': 0,
  'highlight-green': 1,
  'highlight-blue': 2,
  'highlight-pink': 3,
  'highlight-red': 4,
  'highlight-orange': 5,
  'highlight-purple': 6,
  'highlight-cyan': 7,
}
const defaultActionKeys = {
  highlight: 'Option',
  bold: 'Control',
  underline: '',
  strike: '',
  note: '',
  tag: '',
  textbox: '',
  'highlight-yellow': 'Option+Shift',
  'highlight-green': 'Control+Shift',
  'highlight-blue': '',
  'highlight-pink': '',
  'highlight-red': 'Control+Option',
  'highlight-orange': '',
  'highlight-purple': '',
  'highlight-cyan': '',
}
const legacyDefaultKeys = {
  Alt: 'highlight',
  Control: 'bold',
  'Option+Control': 'highlight-red',
  'Option+Shift': 'highlight-yellow',
  'Control+Shift': 'highlight-green',
  Shift: '',
  H: '',
  B: '',
  U: '',
  N: '',
  T: '',
  S: '',
}
const modOrder = ['Control', 'Option', 'Shift', 'Command']
const modAliases = {
  ctrl: 'Control',
  control: 'Control',
  alt: 'Option',
  option: 'Option',
  opt: 'Option',
  shift: 'Shift',
  meta: 'Command',
  cmd: 'Command',
  command: 'Command',
}
const modSymbols = {
  Control: '⌃',
  Option: '⌥',
  Shift: '⇧',
  Command: '⌘',
}
const codeMap = {
  Minus: '-',
  Equal: '=',
  BracketLeft: '[',
  BracketRight: ']',
  Backslash: '\\',
  Semicolon: ';',
  Quote: "'",
  Comma: ',',
  Period: '.',
  Slash: '/',
  Backquote: '`',
  Space: 'Space',
  Tab: 'Tab',
}
const reservedKeys = new Set([
  'Command',
  'Escape',
  'Backspace',
  'Delete',
  'Enter',
  'Command+C',
  'Command+X',
  'Command+V',
  'Command+A',
  'Command+Z',
  'Shift+Command+Z',
  'Command+Q',
  'Command+W',
  'Command+H',
  'Command+M',
  'Command+O',
  'Command+F',
  'Command+[',
  'Command+]',
  'Command+=',
  'Command+-',
  'Command+0',
])
function normalizePrimary(raw) {
  if (!raw) return ''
  const s = String(raw).trim()
  if (/^[a-z]$/i.test(s)) return s.toUpperCase()
  if (/^[0-9]$/.test(s)) return s
  if (/^F([1-9]|1[0-2])$/i.test(s)) return s.toUpperCase()
  if (/^Num[0-9]$/i.test(s)) return 'Num' + s.slice(3)
  if (s === ' ' || /^space$/i.test(s)) return 'Space'
  if (/^tab$/i.test(s)) return 'Tab'
  if (['-', '=', '[', ']', '\\', ';', "'", ',', '.', '/', '`'].includes(s))
    return s
  return ''
}
function normalizeKey(spec) {
  if (!spec || typeof spec !== 'string') return ''
  const parts = spec
    .split('+')
    .map((p) => p.trim())
    .filter(Boolean)
  if (!parts.length) return ''
  const mods = new Set()
  let primary = ''
  for (const p of parts) {
    const mod = modAliases[p.toLowerCase()]
    if (mod) {
      mods.add(mod)
      continue
    }
    if (primary) return ''
    primary = normalizePrimary(p)
    if (!primary) return ''
  }
  const ordered = modOrder.filter((m) => mods.has(m))
  if (!primary) {
    if (!ordered.length || mods.has('Command')) return ''
    return ordered.join('+')
  }
  return [...ordered, primary].join('+')
}
function isModifierOnlyKey(spec) {
  const norm = normalizeKey(spec)
  if (!norm) return false
  return norm.split('+').every((p) => modOrder.includes(p))
}
function formatKey(spec) {
  const norm = normalizeKey(spec)
  if (!norm) return ''
  const parts = norm.split('+')
  if (parts.length === 1 && modOrder.includes(parts[0]))
    return `${modSymbols[parts[0]]} ${parts[0]}`
  return parts
    .map((p) => (modSymbols[p] ? modSymbols[p] : p === 'Space' ? '空格' : p))
    .join('')
}
function eventPrimary(e) {
  const code = e.code || ''
  if (/^Key[A-Z]$/.test(code)) return code.slice(3)
  if (/^Digit[0-9]$/.test(code)) return code.slice(5)
  if (/^Numpad[0-9]$/.test(code)) return 'Num' + code.slice(6)
  if (/^F([1-9]|1[0-2])$/.test(code)) return code
  if (codeMap[code]) return codeMap[code]
  return normalizePrimary(e.key)
}
function eventToKey(e) {
  if (['Control', 'Alt', 'Shift', 'Meta'].includes(e.key)) return ''
  const primary = eventPrimary(e)
  if (!primary) return ''
  const mods = []
  if (e.ctrlKey) mods.push('Control')
  if (e.altKey) mods.push('Option')
  if (e.shiftKey) mods.push('Shift')
  if (e.metaKey) mods.push('Command')
  return [...mods, primary].join('+')
}
function actionBindings() {
  const raw = db?.bindings
  if (!raw || typeof raw !== 'object') return { ...defaultActionKeys }
  const entries = Object.entries(raw)
  const isActionMap =
    entries.length === 0 || entries.some(([k]) => Object.hasOwn(verbs, k))
  if (isActionMap) {
    const out = { ...defaultActionKeys }
    for (const action of Object.keys(verbs)) {
      if (Object.hasOwn(raw, action)) out[action] = normalizeKey(raw[action])
    }
    return out
  }
  const merged = { ...legacyDefaultKeys, ...raw }
  const out = Object.fromEntries(Object.keys(verbs).map((a) => [a, '']))
  for (const [legacyKey, action] of Object.entries(merged)) {
    if (!action || !verbs[action]) continue
    const norm = normalizeKey(legacyKey)
    if (norm && !out[action]) out[action] = norm
  }
  return out
}
function bindings() {
  const map = {}
  for (const [action, key] of Object.entries(actionBindings())) {
    if (key) map[key] = action
  }
  return map
}
function actionForKey(key) {
  const norm = normalizeKey(key)
  if (!norm) return ''
  return bindings()[norm] || ''
}
function syncNativeBindings(recording = false) {
  const keys = Object.keys(bindings()).filter((k) => !isModifierOnlyKey(k))
  const tb = actionBindings().textbox
  const toolKeys = tb && !isModifierOnlyKey(tb) ? [tb] : []
  api('keys', { keys, toolKeys, recording }).catch(() => {})
}
let captureNativeKey = null
async function settings() {
  const draft = actionBindings()
  const rowHTML = (action) => {
    const idx = highlightColors[action]
    const dot =
      idx !== undefined
        ? `<span class="keyswatch" style="--ink-swatch:${palette[idx]}"></span>`
        : ''
    const note =
      action === 'bold'
        ? '<small>仅 HTML</small>'
        : idx !== undefined && idx === clozeColorIndex()
          ? '<small>遮挡专用</small>'
          : ''
    return `<div class="keyrow" data-row="${action}"><span class="keyname">${dot}<span>${verbs[action]}</span>${note}</span><span class="keyctl"><button type="button" class="keycap" data-action="${action}" aria-label="${verbs[action]}快捷键"></button><button type="button" class="keyclear" data-clear="${action}" title="清除快捷键" aria-label="清除${verbs[action]}快捷键">×</button></span></div>`
  }
  const task = dialog(
    '选中文字后的快捷键',
    `<p class="helper">点击任意功能右侧的按键槽，直接按下想绑定的单键、组合键，或轻按松开修饰键（如 ⌥ / ⌃⌥）。录制时按 Esc 取消，按 Delete 清除。</p><p class="keynotice" id="keyNotice" aria-live="polite"></p><div class="keysections">${actionGroups
      .map(
        (g) =>
          `<section class="keygroup"><h3>${g.title}</h3><div class="keylist">${g.items.map(rowHTML).join('')}</div></section>`,
      )
      .join(
        '',
      )}</div><div class="keyfoot"><button type="button" id="resetKeys">恢复默认</button><button type="button" id="clearKeys">全部清空</button></div>`,
  )
  let recordingAction = null
  let peakMods = new Set()
  let usedPrimary = false
  const notice = $('keyNotice')
  const showNotice = (msg, warn = false) => {
    notice.textContent = msg || ''
    notice.classList.toggle('warn', warn)
  }
  const render = () => {
    for (const action of Object.keys(verbs)) {
      const btn = $('fields').querySelector(`.keycap[data-action="${action}"]`)
      const clr = $('fields').querySelector(`.keyclear[data-clear="${action}"]`)
      if (!btn || !clr) continue
      const active = recordingAction === action
      const val = draft[action]
      btn.classList.toggle('recording', active)
      btn.classList.toggle('unset', !active && !val)
      if (active) {
        const preview = modOrder
          .filter((m) => peakMods.has(m))
          .map((m) => modSymbols[m])
          .join('')
        btn.textContent = preview ? `${preview}…` : '按下快捷键…'
      } else {
        btn.textContent = val ? formatKey(val) : '未设置'
      }
      const hideClear = !val || active
      clr.disabled = hideClear
      clr.classList.toggle('off', hideClear)
    }
  }
  const stopRecording = () => {
    if (!recordingAction) return
    recordingAction = null
    peakMods.clear()
    usedPrimary = false
    captureNativeKey = null
    syncNativeBindings(false)
    render()
  }
  const assignKey = (rawSpec) => {
    const action = recordingAction
    if (!action) return
    const spec = normalizeKey(rawSpec)
    if (!spec) {
      showNotice(
        '暂不支持此按键，请换用字母、数字、符号、功能键或修饰键组合',
        true,
      )
      peakMods.clear()
      usedPrimary = false
      render()
      return
    }
    if (reservedKeys.has(spec)) {
      showNotice(
        `${formatKey(spec)} 为系统或应用保留快捷键，请换一个按键`,
        true,
      )
      peakMods.clear()
      usedPrimary = false
      render()
      return
    }
    let replaced = ''
    for (const [other, k] of Object.entries(draft)) {
      if (other !== action && k === spec) {
        draft[other] = ''
        replaced = verbs[other]
      }
    }
    draft[action] = spec
    stopRecording()
    if (replaced)
      showNotice(
        `已将 ${formatKey(spec)} 从「${replaced}」改绑到「${verbs[action]}」`,
      )
    else showNotice(`已为「${verbs[action]}」设置 ${formatKey(spec)}`)
  }
  const startRecording = (action) => {
    recordingAction = action
    peakMods.clear()
    usedPrimary = false
    showNotice(`正在为「${verbs[action]}」录制快捷键，按 Esc 取消`)
    captureNativeKey = (nativeSpec) => {
      if (!recordingAction) return false
      if (nativeSpec === 'Escape') {
        stopRecording()
        showNotice('')
        return true
      }
      if (nativeSpec === 'Backspace' || nativeSpec === 'Delete') {
        const target = recordingAction
        draft[target] = ''
        stopRecording()
        showNotice(`已清除「${verbs[target]}」的快捷键`)
        return true
      }
      assignKey(nativeSpec)
      return true
    }
    syncNativeBindings(true)
    render()
  }
  const onKeyDown = (e) => {
    if (!recordingAction) return
    e.preventDefault()
    e.stopImmediatePropagation()
    if (e.repeat) return
    if (e.key === 'Escape') {
      stopRecording()
      showNotice('')
      return
    }
    if (
      (e.key === 'Backspace' || e.key === 'Delete') &&
      !e.ctrlKey &&
      !e.altKey &&
      !e.shiftKey &&
      !e.metaKey
    ) {
      const target = recordingAction
      draft[target] = ''
      stopRecording()
      showNotice(`已清除「${verbs[target]}」的快捷键`)
      return
    }
    const modName = modAliases[e.key?.toLowerCase()]
    if (modName) {
      peakMods.add(modName)
      render()
      return
    }
    usedPrimary = true
    const spec = eventToKey(e)
    assignKey(spec)
  }
  const onKeyUp = (e) => {
    if (!recordingAction) return
    const modName = modAliases[e.key?.toLowerCase()]
    if (!modName) return
    e.preventDefault()
    e.stopImmediatePropagation()
    if (e.ctrlKey || e.altKey || e.shiftKey || e.metaKey) return
    if (usedPrimary) {
      peakMods.clear()
      usedPrimary = false
      return
    }
    if (peakMods.has('Command')) {
      peakMods.clear()
      showNotice('⌘ Command 需配合其他按键使用，不能单独轻按触发', true)
      render()
      return
    }
    const ordered = modOrder.filter((m) => peakMods.has(m))
    if (ordered.length) assignKey(ordered.join('+'))
  }
  const onPointer = (e) => {
    if (!recordingAction) return
    if (!e.target.closest('.keycap')) stopRecording()
  }
  $('fields').onclick = (e) => {
    const cap = e.target.closest('.keycap')
    if (cap) {
      const act = cap.dataset.action
      if (recordingAction === act) {
        stopRecording()
        showNotice('')
      } else startRecording(act)
      return
    }
    const clr = e.target.closest('.keyclear')
    if (clr) {
      const act = clr.dataset.clear
      if (recordingAction) stopRecording()
      draft[act] = ''
      render()
      showNotice(`已清除「${verbs[act]}」的快捷键`)
    }
  }
  $('resetKeys').onclick = () => {
    stopRecording()
    Object.assign(draft, defaultActionKeys)
    render()
    showNotice('已恢复默认快捷键（点击保存后生效）')
  }
  $('clearKeys').onclick = () => {
    stopRecording()
    for (const action of Object.keys(verbs)) draft[action] = ''
    render()
    showNotice('已清空全部快捷键（点击保存后生效）')
  }
  const onCancel = (e) => {
    if (!recordingAction) return
    e.preventDefault()
    stopRecording()
    showNotice('')
  }
  window.addEventListener('keydown', onKeyDown, true)
  window.addEventListener('keyup', onKeyUp, true)
  window.addEventListener('mousedown', onPointer, true)
  $('modal').addEventListener('cancel', onCancel)
  render()
  const confirmed = await task
  stopRecording()
  window.removeEventListener('keydown', onKeyDown, true)
  window.removeEventListener('keyup', onKeyUp, true)
  window.removeEventListener('mousedown', onPointer, true)
  $('modal').removeEventListener('cancel', onCancel)
  $('fields').onclick = null
  if (confirmed) {
    db.bindings = { ...draft }
    syncNativeBindings(false)
    await save()
  }
}
function contextAction(action) {
  if (!pending || !selected || $('modal').open) return
  if (action === 'bold' && book.kind === 'pdf') {
    notify('PDF 原字形固定，可用高亮或下划线')
    return
  }
  if (action === 'note' || action === 'tag') {
    openPendingNote(action === 'tag')
    return
  }
  if (action === 'textbox') {
    const n = pending
    const pos = ctx.frameAt?.(n)
    if (pos) placeText(pos, n.quote)
    return
  }
  if (action.startsWith('highlight-')) {
    const i = {
      yellow: 0,
      green: 1,
      blue: 2,
      pink: 3,
      red: 4,
      orange: 5,
      purple: 6,
      cyan: 7,
    }[action.slice(10)]
    if (i !== undefined) {
      const previous = color
      color = i
      applyMark('highlight')
      color = previous
      updateTools()
    }
    return
  }
  if (['highlight', 'underline', 'bold', 'strike'].includes(action))
    applyMark(action)
}
function keyAction(key) {
  const frameActive = document.querySelector?.('iframe:not([hidden])')
    ?.contentDocument?.activeElement
  if (
    !book ||
    $('modal').open ||
    document.activeElement?.matches?.(
      'input,textarea,select,[contenteditable]',
    ) ||
    frameActive?.matches?.('input,textarea,select,[contenteditable]')
  )
    return
  const action = actionForKey(key)
  if (!action) return
  if ((!selected || !pending) && book.kind !== 'pdf') ctx?.flushSelection?.()
  if (selected && pending) contextAction(action)
  else if (action === 'textbox') choice('textbox')
}
let bubbleKey = ''
function showBubble(rect) {
  if (book.kind === 'pdf') {
    ctx?.menu?.(true)
    return
  }
  if (!rect) return
  const bubble = $('bubble')
  bubble.style.setProperty('--bubble-ink', palette[color])
  const keys = actionBindings()
  const cc = clozeColorIndex()
  const nextKey = JSON.stringify(keys) + ':' + cc
  if (bubbleKey !== nextKey || !bubble.firstElementChild) {
    bubbleKey = nextKey
    const commands = [
      'highlight',
      'bold',
      'underline',
      'strike',
      'note',
      'tag',
      'textbox',
    ]
    const colorActions = [
      'highlight-yellow',
      'highlight-green',
      'highlight-blue',
      'highlight-pink',
      'highlight-red',
      'highlight-orange',
      'highlight-purple',
      'highlight-cyan',
    ]
    bubble.innerHTML = commands
      .map((action, i) => {
        const key = keys[action]
        const caption = verbs[action] + (key ? ' · ' + formatKey(key) : '')
        return `<button data-action="${action}" aria-label="${verbs[action]}" title="${caption}">${icon(['highlighter', 'bold', 'underline', 'strikethrough', 'notebook-pen', 'tags', 'text-cursor-input'][i])}${[0, 1, 4].includes(i) ? verbs[action] : ''}</button>`
      })
      .join('')
    bubble.firstElementChild.insertAdjacentHTML(
      'afterend',
      `<div class="ink-presets" role="group" aria-label="高亮颜色">${palette
        .map((c, i) => {
          const isCloze = i === cc
          const key = keys[colorActions[i]]
          const label = `${inkNames[i]}高亮${isCloze ? '（遮挡专用）' : ''}`
          const caption = `${label}${key ? ' · ' + formatKey(key) : ''}`
          return `<button type="button" class="${isCloze ? 'cloze-ink' : ''}" data-color="${i}" aria-label="${label}" aria-pressed="${i === color}" title="${caption}" style="--ink-swatch:${c}"><span></span></button>`
        })
        .join('')}</div>`,
    )
  } else {
    bubble
      .querySelectorAll('.ink-presets button[data-color]')
      .forEach((btn) =>
        btn.setAttribute('aria-pressed', String(+btn.dataset.color === color)),
      )
  }
  bubble.hidden = false
  const paper = $('paper').getBoundingClientRect(),
    x = paper.left + rect.left + rect.width / 2,
    y = paper.top + rect.top
  const width = bubble.offsetWidth,
    h = bubble.offsetHeight
  const placeAbove = y > paper.top + h + 10
  const top = placeAbove
    ? y - h - 9
    : Math.min(paper.bottom - h - 4, paper.top + rect.bottom + 9)
  const left = Math.max(4, Math.min(innerWidth - width - 4, x - width / 2))
  bubble.dataset.side = placeAbove ? 'above' : 'below'
  bubble.style.setProperty('--caret-x', Math.round(x - left) + 'px')
  bubble.style.left = left + 'px'
  bubble.style.top = Math.max(paper.top + 4, top) + 'px'
}
let draftTextID = null
function clampBoxSize(size) {
  if (!size || typeof size !== 'object') return {}
  const out = {}
  if (Number.isFinite(size.w))
    out.w = Math.round(Math.min(520, Math.max(64, size.w)))
  if (Number.isFinite(size.h))
    out.h = Math.round(Math.min(480, Math.max(28, size.h)))
  return out
}
function placeText(position, quote = '') {
  if (!book || !position) return
  cancelSelection(true)
  setTool('select')
  const id = crypto.randomUUID()
  const n = {
    ...position,
    frame: { ...position.frame, w: position.frame?.w || 96 },
    doc: book.id,
    id,
    time: Date.now(),
    text: '',
    style: 'textbox',
    quote: quote || '文本框',
    label: position.label || '文本框',
  }
  checkpoint(book.id, id)
  db.notes.unshift(n)
  draftTextID = id
  const painted = ctx?.paint?.(n)
  panel()
  schedule()
  if (painted?.then)
    painted.then(() => {
      if (draftTextID === id) ctx?.editText?.(id, true)
    })
  else ctx?.editText?.(id, true)
}
function commitText(id, rawText, size = null, pos = null) {
  const idx = db.notes.findIndex(
    (item) => item.id === id && item.doc === book?.id,
  )
  const wasDraft = draftTextID === id
  if (wasDraft) draftTextID = null
  if (idx < 0) return
  const n = db.notes[idx]
  const text = String(rawText ?? '')
    .trim()
    .slice(0, 360)
  if (!text) {
    if (wasDraft) {
      const h = stack()
      const top = h.undo.at(-1)
      if (top && top.ids.size === 1 && top.ids.has(id)) {
        h.undo.pop()
        noteRevision++
        updateTools()
      }
      db.notes.splice(idx, 1)
    } else {
      checkpoint(book.id, id)
      db.notes.splice(idx, 1)
    }
    refresh()
    return
  }
  const sz = clampBoxSize(size)
  const posChanged =
    !!pos?.frame?.local ||
    (pos &&
      n.frame &&
      Number.isFinite(pos.x) &&
      Number.isFinite(pos.y) &&
      (Math.abs(pos.x - n.frame.x) > 0.5 || Math.abs(pos.y - n.frame.y) > 0.5))
  const textChanged = n.text !== text
  const sizeChanged =
    (sz.w !== undefined && sz.w !== n.frame?.w) ||
    (sz.h !== undefined && sz.h !== n.frame?.h)
  if (!wasDraft && (textChanged || sizeChanged || posChanged))
    checkpoint(book.id, id)
  n.text = text
  if (n.frame && sz.w !== undefined) n.frame.w = sz.w
  if (n.frame && sz.h !== undefined) n.frame.h = sz.h
  if (pos?.frame?.local) {
    Object.assign(n, pos, {
      frame: { ...pos.frame, w: n.frame.w, h: n.frame.h },
    })
  } else if (posChanged) {
    n.frame.x = pos.x
    n.frame.y = pos.y
  }
  if (textChanged || sizeChanged || posChanged || wasDraft) n.time = Date.now()
  refresh()
}
function resizeText(id, w, h) {
  const n = db.notes.find(
    (item) => item.id === id && item.doc === book?.id && item.frame,
  )
  if (!n) return
  const sz = clampBoxSize({ w, h })
  if (sz.w === undefined && sz.h === undefined) return
  if (sz.w === n.frame.w && sz.h === n.frame.h) return
  checkpoint(n.doc, n.id)
  if (sz.w !== undefined) n.frame.w = sz.w
  if (sz.h !== undefined) n.frame.h = sz.h
  n.time = Date.now()
  refresh()
}
function moveText(id, position) {
  const n = db.notes.find(
    (item) => item.id === id && item.doc === book?.id && item.frame,
  )
  if (!n || !position?.frame) return
  checkpoint(n.doc, n.id)
  const prevSize = {}
  if (Number.isFinite(n.frame.w)) prevSize.w = n.frame.w
  if (Number.isFinite(n.frame.h)) prevSize.h = n.frame.h
  Object.assign(n, position, {
    frame: { ...position.frame, ...prevSize },
    time: Date.now(),
  })
  refresh()
}
function setupWorkspace() {
  $('trash').onclick = trash
  $('bindings').onclick = $('readerKeys').onclick = settings
  $('bubble').onmousedown = (e) => e.preventDefault()
  $('bubble').onclick = (e) => {
    const btn = e.target.closest('button')
    if (!btn || !selected) return
    if (btn.dataset.color !== undefined) chooseInk(+btn.dataset.color)
    else contextAction(btn.dataset.action)
  }
  $('share').onclick = () => {
    if (cleanPage) showCleanPage(false)
    if (ctx?.ready) exportDialog(notesFor(book), book)
  }
  window.addEventListener?.('resize', () => {
    if (selected) cancelSelection()
  })
}
const masteryLabels = { hard: '不会', fuzzy: '模糊', ok: '已掌握' }
function noteHTML(marks, title) {
  return `<section class="shelf-notebook"><h1>${esc(title)}</h1>${marks
    .map((n) => {
      const shot = n.image ? shotCache.get(n.image) : ''
      const hideQuote =
        !!shot && (n.quote === '框选区域' || n.quote === '框选截图')
      const mTag = masteryLabels[n.mastery]
        ? `[${masteryLabels[n.mastery]}] `
        : ''
      const quoteStyle =
        n.style === 'highlight'
          ? `background:${palette[n.color || 0]}`
          : n.style === 'bold'
            ? 'font-weight:700'
            : n.style === 'underline'
              ? 'text-decoration:underline'
              : n.style === 'strike'
                ? 'text-decoration:line-through'
                : ''
      return `<article><h3>${esc(mTag)}${esc(docFor(n.doc)?.title)}　${esc(n.label)}</h3><div class="tags">${esc(tagsOf(n))}</div>${hideQuote ? '' : `<p style="${quoteStyle}">${esc(n.quote)}</p>`}${shot ? `<figure class="shelf-note-shot"><img src="${shot}" alt="笔记截图"></figure>` : ''}${n.text ? `<p>${noteTextHTML(n.text)}</p>` : ''}</article>`
    })
    .join('')}</section>`
}
const notebookCSS = `.shelf-notebook{font:16px/1.75 -apple-system,'PingFang SC',sans-serif;color:#182330;max-width:780px;margin:36px auto;padding:0 24px;overflow-wrap:anywhere}.shelf-notebook h1{font:600 27px/1.5 -apple-system,sans-serif}.shelf-notebook h3{font:600 16px/1.5 -apple-system,sans-serif;margin:0 0 6px}.shelf-notebook article{padding:18px 0;border-top:1px solid #bbb;break-inside:avoid}.shelf-notebook p{margin:5px 0;white-space:pre-wrap}.shelf-notebook .tags{font-size:13px;color:#0071e3}.shelf-notebook .shelf-note-shot{margin:8px 0}.shelf-notebook .shelf-note-shot img{max-width:100%;max-height:340px;height:auto;border-radius:6px;border:1px solid #d5d9e0;display:block}.shelf-notebook math.shelf-math-block{display:block;margin:8px 0;overflow-x:auto}*{-webkit-print-color-adjust:exact;print-color-adjust:exact}`
function exportPayload(marks, b, format, mode, extra = {}) {
  const full = mode === 'document' && b
  const title = full ? b.title + ' · 批注版' : (b?.title || '复习') + '笔记'
  const appendix = marks.length
    ? noteHTML(marks, full ? '笔记与标注' : title)
    : ''
  const name = title.replace(/[\\/:]/g, '-') + '.' + format
  if (format === 'json') {
    const countOf = (lv) => marks.filter((n) => (n.mastery || '') === lv).length
    const shotsDir = extra.paths?.shotsDir || ''
    const pack = {
      schema: 'recall-ai-pack/v1',
      exportedAt: new Date().toISOString(),
      ...(extra.paths ? { paths: extra.paths } : {}),
      document: b
        ? {
            id: b.id,
            title: b.title,
            kind: b.kind,
            course: b.course || '',
            tags: b.tags || [],
            fileHash: b.fileHash || b.id,
            updatedAt: b.updatedAt ? new Date(b.updatedAt).toISOString() : null,
          }
        : null,
      summary: {
        total: marks.length,
        hard: countOf('hard'),
        fuzzy: countOf('fuzzy'),
        ok: countOf('ok'),
        unmarked: countOf(''),
      },
      ...(full && extra.documentText ? { documentText: extra.documentText } : {}),
      notes: marks.map((n) => ({
        id: n.id,
        doc: n.doc,
        docTitle: docFor(n.doc)?.title || '',
        label: n.label || '',
        page: n.num || null,
        style: n.style || 'highlight',
        color: inkNames[n.color || 0] || '',
        mastery: n.mastery || '',
        quote: n.quote || '',
        prefix: n.range?.prefix || '',
        suffix: n.range?.suffix || '',
        text: n.text || '',
        tags: n.tags || [],
        image: n.image || '',
        ...(shotsDir && n.image ? { imagePath: shotsDir + '/' + n.image } : {}),
        time: n.time ? new Date(n.time).toISOString() : null,
      })),
    }
    return {
      name: ((b ? b.title : '复习') + ' · AI数据包').replace(/[\\/:]/g, '-') + '.json',
      format: 'json',
      text: JSON.stringify(pack, null, 2),
    }
  }
  if (format === 'md')
    return {
      name,
      format,
      text: marks
        .map((n) => {
          const shot = n.image ? shotCache.get(n.image) : ''
          const hideQuote =
            !!shot && (n.quote === '框选区域' || n.quote === '框选截图')
          const mTag = masteryLabels[n.mastery]
            ? ` [${masteryLabels[n.mastery]}]`
            : ''
          return `## ${docFor(n.doc).title} · ${n.label}${mTag}\n\n${tagsOf(n)}${hideQuote ? '' : `\n\n> ${(n.quote || '').replaceAll('\n', '\n> ')}`}${shot ? `\n\n![笔记截图](${shot})` : ''}\n\n${n.text || ''}`
        })
        .join('\n\n'),
    }
  let html = `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><title>${esc(title)}</title><style>${notebookCSS}</style></head><body>${appendix}</body></html>`
  if (full && b.kind !== 'pdf') html = ctx.exportHTML(appendix, notebookCSS)
  return {
    name,
    format,
    text: html,
    id: full && b.kind === 'pdf' ? b.id : '',
    includeNotes: !!marks.length,
  }
}
async function copyPlainText(text) {
  try {
    if (navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text)
      return true
    }
  } catch {}
  const ta = document.createElement('textarea')
  ta.value = text
  ta.style.cssText = 'position:fixed;left:-9999px;top:0;opacity:0'
  ;($('modal').open ? $('modal') : document.body).append(ta)
  ta.select()
  const ok = document.execCommand?.('copy')
  ta.remove()
  return !!ok
}
async function exportDialog(marks, b) {
  const audio = b?.kind === 'audio'
  const canReplace = b && b.id !== db.builtins?.audio
  const aiBox = b
    ? `<div class="aiQuickBox"><div class="aiQuickHead"><strong>${icon('sparkles')}AI 协作与原文件</strong><span>每份文件已在 Notes 目录自动同步最新 JSON 笔记</span></div><div class="aiQuickBtns"><button type="button" class="replaceBook" data-ai="prompt">${icon('sparkles')}复制 AI 协作指令</button><button type="button" class="replaceBook" data-ai="reveal">${icon('folder')}定位原文件</button>${canReplace ? `<button type="button" class="replaceBook" data-ai="replace">${icon('folder-open')}替换文件（保留笔记）</button>` : ''}</div></div>`
    : ''
  const task = dialog(
    '导出与 AI 协作',
    `${aiBox}<label>内容<select id="scope">${b ? `<option value="document">${audio ? '当前听力练习' : '教材正文'}与批注</option>` : ''}${marks.length ? `<option value="notes">仅笔记与标注（${marks.length} 条）</option>` : ''}</select></label><label>格式<select id="format"><option value="pdf">PDF</option><option value="html">HTML</option><option value="md">Markdown 笔记</option><option value="json">AI 数据包（JSON）</option></select></label><p class="helper" id="explain"></p>`,
    '选择保存位置',
  )
  let handled = false
  if (b) {
    const promptBtn = $('fields').querySelector('[data-ai="prompt"]')
    const revealBtn = $('fields').querySelector('[data-ai="reveal"]')
    const replaceBtn = $('fields').querySelector('[data-ai="replace"]')
    if (promptBtn) {
      promptBtn.onclick = async () => {
        try {
          if (!(await window.flushShelf())) throw Error('书架未能保存，请重试。')
          const paths = await api('docPaths', { id: b.id, refreshNotes: true })
          const hard = marks.filter((n) => n.mastery === 'hard').length
          const fuzzy = marks.filter((n) => n.mastery === 'fuzzy').length
          const guide =
            b.kind === 'pdf'
              ? '梳理难点、讲解题目或生成复习卡片。'
              : '修改或优化这份 HTML（可直接原地编辑该 HTML 文件，阅读器会自动热重载；若包含交互脚本请保持单文件离线自包含，状态用 localStorage、导出用标准 <a download>，导入后自动完整运行；静态讲义与标注请尽量保持已高亮句子的措辞稳定，新增知识点可加 data-cloze="1"）。'
          const prompt = [
            `我用「Recall」在读《${b.title}》：`,
            `- 原文件：${paths.source}`,
            `- 自动同步的笔记数据（JSON）：${paths.notes}`,
            `- 笔记截图目录：${paths.shotsDir}`,
            `- 当前笔记：共 ${marks.length} 条（不会 ${hard} / 模糊 ${fuzzy}）`,
            '',
            `请先读取上述笔记 JSON 与原文件，再帮我${guide}`,
          ].join('\n')
          if (!(await copyPlainText(prompt))) throw Error('未能写入剪贴板，请重试。')
          notify('已复制 AI 协作指令（含真实文件路径与最新笔记 JSON）')
        } catch (e) {
          notify('复制失败 · ' + (e.message || e))
        }
      }
    }
    if (revealBtn) {
      revealBtn.onclick = async () => {
        try {
          await api('revealFile', { id: b.id })
          notify('已在访达中定位原文件')
        } catch (e) {
          notify('未能定位原文件 · ' + (e.message || e))
        }
      }
    }
    if (replaceBtn) {
      replaceBtn.onclick = async () => {
        try {
          const res = await api('replaceFile', { id: b.id, kind: b.kind })
          if (!res) return
          b.fileHash = res.fileHash
          b.updatedAt = res.updatedAt || Date.now()
          if (res.kind) b.kind = res.kind
          handled = true
          $('modal').close()
          await save()
          if (b.kind !== 'pdf' && ctx?.reloadHTML) await ctx.reloadHTML()
          else if (book === b && ctx) {
            await ctx.stop()
            ctx = null
            book = null
            await start(b)
          }
          notify(`已更新《${b.title}》，${marks.length} 条笔记已保留`)
        } catch (e) {
          notify('替换失败 · ' + (e.message || e))
        }
      }
    }
  }
  const render = () => {
    const full = $('scope').value === 'document'
    const mdOpt = $('format').querySelector('option[value="md"]')
    if (mdOpt) mdOpt.disabled = full
    if (full && $('format').value === 'md') $('format').value = 'pdf'
    $('explain').textContent =
      $('format').value === 'json'
        ? '结构化 JSON（含文档路径、摘录上下文、批注、截图路径与掌握度），适合直接交给 AI 分析或改写。'
        : !full
          ? '包含摘录、截图、公式、标签和笔记文字。'
          : b.kind === 'pdf'
            ? $('format').value === 'html'
              ? '单文件内嵌带标注 PDF，另附笔记清单。'
              : '保留 PDF 原页面和标注，笔记清单附在末尾。'
            : audio
              ? '导出本组静态题目与本书笔记，不包含音频和判题脚本。'
              : '导出静态正文和笔记，解答展开，保留高亮与文本框。'
  }
  $('scope').onchange = $('format').onchange = render
  render()
  if (!(await task) || handled) return
  try {
    const fmt = $('format').value,
      scope = $('scope').value
    const extra = {}
    if (fmt === 'json') {
      if (b) extra.paths = await api('docPaths', { id: b.id }).catch(() => null)
      if (scope === 'document' && b && b.kind !== 'pdf')
        extra.documentText = ctx?.plainText?.() || ''
    } else {
      const missing = await ensureShots(marks)
      if (missing) {
        if ($('modal').open) throw Error('有截图未能读取，请稍后重试。')
        const proceed = await dialog(
          '有截图未能读取',
          `有 ${missing} 张截图无法读取。可取消后重试，或继续导出其余内容。`,
          '继续导出',
        )
        if (!proceed) return
      }
    }
    if (scope === 'document' && b !== book)
      throw Error('当前文档已切换，请返回原文档重试。')
    const payload = exportPayload(marks, b, fmt, scope, extra)
    if (await api('publish', payload)) notify('已导出 ' + payload.name)
  } catch (e) {
    notify('导出失败，' + (e.message || e))
  }
}
