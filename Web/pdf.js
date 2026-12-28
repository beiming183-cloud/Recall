'use strict'
function pdfReader(b) {
  const locations = new Map()
  const call = (op, body = {}) => api('pdf', { id: b.id, op, ...body })
  let stopped = false,
    observer,
    outline = [],
    pos = b.pos || {},
    applied = false,
    lastQuery = ''
  function showMatch(match) {
    const el = $('findCount')
    if (!el) return
    if (!match || typeof match.total !== 'number') {
      el.hidden = true
      el.textContent = ''
      el.classList.remove('miss')
      return
    }
    el.hidden = false
    el.classList.toggle('miss', match.total === 0)
    el.textContent = match.total === 0 ? '0/0' : `${match.index}/${match.total}`
  }
  function clearFind() {
    lastQuery = ''
    showMatch(null)
    if (!stopped && applied) run('find', { value: '' })
  }
  function focus() {
    if (!stopped && applied) call('focus').catch?.(() => {})
  }
  function navKey(keyCode, shift = false) {
    if (!stopped && applied) run('navKey', { keyCode, shift })
  }
  async function search(reverse = false) {
    const value = $('findText').value.trim()
    if (!value) {
      clearFind()
      return
    }
    lastQuery = value
    setTool('select')
    const info = await run('find', { value, reverse })
    if (info?.match) showMatch(info.match)
  }
  function findStep(reverse = false) {
    if (!$('findText').value.trim()) {
      find()
      return
    }
    if ($('toc').hidden) openDrawer(true)
    search(reverse)
  }
  function geometry() {
    const r = $('paper').getBoundingClientRect()
    return { x: r.x, y: r.y, w: r.width, h: r.height }
  }
  function state(info) {
    if (stopped || !info || !info.count) return
    const { outline: skip, locations: ignored, ...current } = info
    pos = current
    if (document.activeElement !== $('number')) $('number').value = info.num
    $('number').max = info.count
    $('total').textContent = '/ ' + info.count
    $('prev').disabled = info.num <= 1
    $('next').disabled = info.num >= info.count
    $('goBack').disabled = !info.back
    $('goForward').disabled = !info.forward
    if ($('jumpBack')) {
      const lbl = info.returnLabel || ''
      $('jumpBack').hidden = !lbl
      if (lbl && $('jumpBackText')) $('jumpBackText').textContent = '返回 ' + lbl
    }
    $('layout').value = info.mode
    $('fitPage').classList.toggle('on', info.fit === 'page')
    $('fitWidth').classList.toggle('on', info.fit === 'width')
    showZoom(info.scale)
    const currentRow = outline.reduce(
      (n, row) => (row.num <= info.num && (!n || row.num >= n.num) ? row : n),
      null,
    )
    $('chapters').querySelector('.here')?.classList.remove('here')
    if (currentRow)
      $('chapters')
        .querySelector('[data-idx="' + currentRow.idx + '"]')
        ?.classList.add('here')
  }
  async function run(op, args = {}) {
    if (stopped) return
    const info = await call(op, args)
    if (info?.count) {
      state(info)
      schedule()
    }
    return info
  }
  function openDrawer(force) {
    const show = force ?? $('toc').hidden
    if (show && innerWidth < 1100) panel(false)
    $('toc').hidden = !show
    showOutlineButton(show)
    b.sidebarOpen = show
    schedule()
    if (show)
      $('chapters').querySelector('.here')?.scrollIntoView({ block: 'nearest' })
  }
  function find() {
    cancelSelection(true)
    setTool('select')
    openDrawer(true)
    $('findText').focus()
    $('findText').select()
  }
  async function init() {
    if (!warmTab) $('paper').innerHTML = ''
    $('toc').hidden = !b.sidebarOpen
    showOutlineButton(!!b.sidebarOpen)
    const data = await call('open', {
      ...geometry(),
      notes: notesFor(b),
      pos,
      theme: typeof currentTheme === 'function' ? currentTheme() : 'light',
      clozeColor: clozeColorIndex(),
    })
    if (stopped) return
    applied = true
    outline = data.outline
    for (const [id, pos] of Object.entries(data.locations || {}))
      locations.set(id, pos)
    $('chapters').innerHTML = outline.length
      ? outline
          .map(
            (row) =>
              `<button title="${esc(row.title)}" data-idx="${row.idx}" style="padding-left:${9 + Math.min(4, row.level) * 12}px"><span>${esc(row.title)}</span><small>${row.num}</small></button>`,
          )
          .join('')
      : '<p class="noOutline">这份 PDF 没有内置目录。可在下方输入页码。</p>'
    $('chapters').onclick = (e) => {
      const el = e.target.closest('button')
      if (el) run('index', { idx: +el.dataset.idx }).then(() => focus())
    }
    $('outline').onclick = () => openDrawer()
    if (b.sidebarOpen) openDrawer(true)
    $('find').onclick = find
    $('findText').value = ''
    lastQuery = ''
    showMatch(null)
    $('findText').onkeydown = (e) => {
      if (e.isComposing || e.keyCode === 229) return
      if (e.key === 'Enter') {
        e.preventDefault()
        search(e.shiftKey)
      } else if (
        (e.key === 'ArrowDown' || e.key === 'ArrowUp') &&
        lastQuery &&
        $('findText').value.trim() === lastQuery
      ) {
        e.preventDefault()
        search(e.key === 'ArrowUp')
      } else if (e.key === 'Escape') {
        e.preventDefault()
        clearFind()
        $('findText').blur()
        focus()
      }
    }
    const syncFindInput = () => {
      const value = $('findText').value.trim()
      if (!value) clearFind()
      else if (value !== lastQuery) showMatch(null)
    }
    $('findText').oninput = syncFindInput
    $('findText').onsearch = syncFindInput
    $('findPrev').onclick = () => search(true)
    $('findNext').onclick = () => search(false)
    $('goBack').onclick = () => run('back').then(() => focus())
    $('goForward').onclick = () => run('forward').then(() => focus())
    $('prev').onclick = () => run('page', { num: pos.num - 1 }).then(() => focus())
    $('next').onclick = () => run('page', { num: pos.num + 1 }).then(() => focus())
    $('number').onchange = (e) => {
      const num = Math.round(Number(e.target.value))
      e.target.blur()
      run('page', { num: num || 1 }).then(() => focus())
    }
    $('number').onkeydown = (e) => {
      if (e.key === 'Enter') e.target.blur()
      else if (e.key === 'Escape') {
        e.preventDefault()
        e.target.value = pos.num || 1
        e.target.blur()
        focus()
      }
    }
    $('fitPage').onclick = () => run('fit', { value: 'page' }).then(() => focus())
    $('fitWidth').onclick = () => run('fit', { value: 'width' }).then(() => focus())
    $('layout').onchange = (e) => {
      e.target.blur?.()
      run('mode', { value: e.target.value }).then(() => focus())
    }
    observer = new ResizeObserver(() => {
      if (!stopped && $('paper').clientWidth) run('geometry', geometry())
    })
    observer.observe($('paper'))
    state(data)
  }
  return {
    init,
    locations,
    state,
    find,
    findStep,
    clearFind,
    focus,
    navKey,
    run,
    openDrawer,
    capture() {
      if (applied) b.pos = pos
    },
    async sync() {
      if (!stopped && applied) state(await call('state'))
    },
    point() {
      return { ...pos, quote: '页面笔记' }
    },
    menu(show) {
      if (applied)
        return call('menu', {
          show,
          color,
          clozeColor: clozeColorIndex(),
          selection: show ? pending : null,
        })
    },
    cropBox(sel) {
      if (!stopped && applied && sel?.box)
        return call('cropBox', { num: sel.num || pos.num || 1, box: sel.box })
    },
    frameAt(n) {
      const r = n.parts?.[0]
      return {
        num: n.num,
        label: n.label,
        frame: r
          ? { x: r.x, y: r.y }
          : n.box || { x: 0.15, y: 0.2, w: 0.3, h: 0.1 },
        pagePoint: !!r,
      }
    },
    inkDelta(remove, notes) {
      return call('inkDelta', { remove, notes })
    },
    editText(id, isNew) {
      return call('editText', { noteID: id, isNew: !!isNew })
    },
    paint(added, opts = {}) {
      if (!applied) return
      const op = added
        ? call('append', {
            note: added,
            clear: !!opts.clear,
            replace: opts.replace || '',
          })
        : call('paint', { notes: notesFor(b) })
      return op.then((result) => {
        if (stopped || !result?.locations) return
        if (!added) locations.clear()
        for (const [id, pos] of Object.entries(result.locations))
          locations.set(id, pos)
        if (!$('notes').hidden) panel(true)
      })
    },
    clear() {
      return call('clear')
    },
    mode(value) {
      return call('style', {
        value,
        color,
        penWidth,
        penAlpha,
        eraserSize,
        symbol: activeSymbolText(),
      })
    },
    zoom(scale) {
      return call('liveZoom', { scale })
    },
    jump(note) {
      return run('jump', { note })
    },
    goBack() {
      return run('back').then(() => focus())
    },
    setTheme(value) {
      if (!stopped && applied) return call('theme', { value })
    },
    cloze(enabled, c) {
      if (!stopped && applied)
        return call('cloze', {
          enabled,
          color: Number.isInteger(c) ? c : clozeColorIndex(),
        })
    },
    setClozeColor(c) {
      if (!stopped && applied && Number.isInteger(c))
        return call('clozeColor', { color: c })
    },
    clozeAll(reveal) {
      if (!stopped && applied) return call('clozeAll', { reveal: !!reveal })
    },
    conceal(hidden) {
      return call('conceal', { hidden })
    },
    hide(hide) {
      return call('hide', { hide })
    },
    stop() {
      stopped = true
      lastQuery = ''
      showMatch(null)
      observer?.disconnect()
      $('toc').hidden = true
      if ($('jumpBack')) $('jumpBack').hidden = true
      $('outline').classList.remove('on')
      return call('close')
    },
  }
}
