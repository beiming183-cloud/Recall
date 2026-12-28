'use strict'
const jackets = ['弦线', '远山', '轨道', '银杏', '阶梯', '海浪']
const orders = {
  custom: '自定义顺序',
  recent: '上次打开',
  duration: '阅读时长',
  title: '书名',
  added: '最近添加',
}
const tagsOf = (o) => (o?.tags || []).map((t) => '#' + t).join(' ')
const parseTags = (raw) => [
  ...new Set(raw.split(/[\s,，、#]+/).filter(Boolean)),
]
function tagField(o) {
  return `<label>标签<input id="tagInput" maxlength="220" placeholder="用空格或逗号分隔，如 期末 易错" value="${esc((o.tags || []).join(' '))}"></label>`
}
function randomJacket(old) {
  const used = new Set(db.docs.filter((b) => !b.removed).map((b) => b.jacket))
  let choices = jackets
    .map((_, i) => i)
    .filter((i) => i !== old && !used.has(i))
  if (!choices.length)
    choices = jackets.map((_, i) => i).filter((i) => i !== old)
  return choices[Math.floor(Math.random() * choices.length)]
}
function prepareLibrary() {
  let changed = false
  db.docs.forEach((b, i) => {
    if (!Number.isFinite(b.rank)) {
      b.rank = i
      changed = true
    }
    if (!Number.isFinite(b.added)) {
      b.added = i
      changed = true
    }
    if (b.jacket === undefined) {
      b.jacket =
        db.builtins[b.kind] === b.id && b.kind !== 'html' ? -1 : randomJacket()
      changed = true
    }
  })
  db.order = Object.hasOwn(orders, db.order) ? db.order : 'custom'
  return changed
}
function bookProgress(b) {
  if (b.kind === 'pdf' && b.pos?.num && b.pos?.count) {
    const pct = Math.max(2, Math.min(100, Math.round((b.pos.num / b.pos.count) * 100)))
    return { pct, label: `第 ${b.pos.num}/${b.pos.count} 页` }
  }
  if (b.time) {
    const pct = Number.isFinite(b.pos?.ratio)
      ? Math.max(3, Math.min(100, Math.round(b.pos.ratio * 100)))
      : b.readMs
        ? Math.min(92, Math.max(6, Math.round(b.readMs / 45000)))
        : 5
    return { pct, label: b.pos?.label || '阅读中' }
  }
  return null
}
function cover(b) {
  const [sub, head] = kinds[b.kind] || [],
    orig = b.jacket === -1 && b.title === head + sub
  const bg = jackets[b.jacket] ? `jacket${b.jacket}.svg` : `${b.kind}.jpg`
  const prog = bookProgress(b)
  const badge =
    !orig && b.course
      ? `<span class="coverCourse">${esc(b.course)}</span>`
      : ''
  const bar = prog
    ? `<span class="coverProg" aria-hidden="true"><i style="width:${prog.pct}%"></i></span>`
    : ''
  return `<div class="cover ${jackets[b.jacket] ? 'illustrated' : ''}" style="background-image:url('${bg}')">${badge}<b>${orig ? esc(head) + '<br>' + esc(sub) : esc(b.title)}</b>${bar}</div>`
}
let tickAt = 0,
  readingActive = true
function tick() {
  const now = Date.now()
  if (
    book &&
    ctx?.ready &&
    tickAt &&
    readingActive &&
    !document.hidden &&
    !$('modal').open
  ) {
    const delta = now - tickAt
    if (delta > 0 && delta <= 65000) book.readMs = (book.readMs || 0) + delta
  }
  tickAt = now
}
function clockActive(active) {
  tick()
  readingActive = active
}
if (typeof window.addEventListener === 'function') {
  window.addEventListener('pagehide', tick)
  document.addEventListener('visibilitychange', () => {
    tickAt = Date.now()
  })
  setInterval(() => {
    if (book && ctx?.ready && readingActive) {
      tick()
      schedule()
    }
  }, 15000)
}
function duration(b) {
  const s = Math.floor((b.readMs || 0) / 1000),
    m = Math.floor(s / 60)
  return m >= 60
    ? `${Math.floor(m / 60)} 小时 ${m % 60} 分`
    : m
      ? `${m} 分 ${s % 60} 秒`
      : `${s} 秒`
}
function ordered(list, order) {
  return list.sort(
    (a, b) =>
      ({
        custom: () => a.rank - b.rank,
        recent: () => (b.time || 0) - (a.time || 0),
        duration: () => (b.readMs || 0) - (a.readMs || 0),
        added: () => b.added - a.added,
        title: () => a.title.localeCompare(b.title, 'zh-CN', { numeric: true }),
      })[order]() || a.rank - b.rank,
  )
}
function orderUI() {
  return `<label class="filter">${icon('arrow-up-down')}<span>${orders[db.order]}</span><select id="ordering" aria-label="排序方式">${Object.entries(
    orders,
  )
    .map(
      ([k, v]) =>
        `<option value="${k}" ${db.order === k ? 'selected' : ''}>${v}</option>`,
    )
    .join('')}</select></label>`
}
function renderBook(b) {
  const custom = view === 'all' && db.order === 'custom',
    prog = bookProgress(b),
    info = [
      b.kind === 'pdf' ? 'PDF' : 'HTML',
      prog?.label || (b.time ? stamp(b.time) : '未打开'),
      duration(b),
    ].join(' · ')
  return `<div class="book" data-book="${b.id}" ${custom ? 'draggable="true"' : ''}><button title="${esc(b.title)} · ${esc(b.course)} · ${esc(b.pos?.label || '未打开')}" class="open" data-open="${b.id}">${cover(b)}<span class="description"><strong>${esc(b.title)}</strong><small>${info}</small>${b.tags?.length ? `<small class="tagline">${esc(tagsOf(b))}</small>` : ''}</span></button><button class="more" title="编辑、换封面或删除教材" data-edit="${b.id}">${icon('ellipsis')}</button></div>`
}
function wireOrder() {
  if (!$('ordering')) return
  $('ordering').onchange = (e) => {
    db.order = e.target.value
    home()
    save()
  }
  let moving = ''
  const grid = $('shelf')
  grid.ondragstart = (e) => {
    const cell = e.target.closest('[draggable=true]')
    if (!cell) return
    moving = cell.dataset.book
    cell.classList.add('dragging')
    e.dataTransfer.effectAllowed = 'move'
    e.dataTransfer.setData('text/plain', moving)
  }
  grid.ondragover = (e) => {
    const target = e.target.closest('[data-book]')
    if (moving && target) {
      e.preventDefault()
      grid.querySelector('.drop')?.classList.remove('drop')
      if (target.dataset.book !== moving) target.classList.add('drop')
    }
  }
  grid.ondragend = () => {
    moving = ''
    grid.querySelector('.dragging')?.classList.remove('dragging')
    grid.querySelector('.drop')?.classList.remove('drop')
  }
  grid.ondrop = (e) => {
    e.preventDefault()
    const target = e.target.closest('[data-book]')
    grid.querySelector('.dragging')?.classList.remove('dragging')
    grid.querySelector('.drop')?.classList.remove('drop')
    if (!moving || !target || moving === target.dataset.book) {
      moving = ''
      return
    }
    const books = ordered(db.docs.slice(), 'custom')
    moveTo(
      docFor(moving),
      books.findIndex((x) => x.id === target.dataset.book),
    )
    moving = ''
    home()
    save()
  }
}
function moveTo(b, index) {
  const l = ordered(db.docs.slice(), 'custom')
  l.splice(l.indexOf(b), 1)
  l.splice(index, 0, b)
  l.forEach((o, i) => (o.rank = i))
}
async function bookInfo(b) {
  let jacket = b.jacket
  const books = ordered(
    db.docs.filter((x) => !x.removed),
    'custom',
  )
  let preview = () => {
    $('jacketPreview').innerHTML = cover({
      ...b,
      jacket,
      title: $('title').value || b.title,
    })
    $('jacketName').textContent = jackets[jacket] || '原封面'
  }
  const task = dialog(
    '教材信息',
    `<div class="bookedit"><div><div id="jacketPreview"></div><small id="jacketName"></small><button type="button" id="shuffle">${icon('shuffle')}换封面</button></div><div><label>名称<input id="title" required maxlength="120" value="${esc(b.title)}"></label><label>课程<input id="course" required maxlength="50" list="courses" value="${esc(b.course)}"></label><datalist id="courses">${[...new Set(books.map((x) => x.course))].map((x) => '<option>' + esc(x) + '</option>').join('')}</datalist>${tagField(b)}</div></div><div class="jacketstrip">${[-1, 0, 1, 2, 3, 4, 5].map((i) => `<button type="button" aria-label="${jackets[i] || '原封面'}" data-jacket="${i}" style="background-image:url('${i < 0 ? b.kind + '.jpg' : 'jacket' + i + '.svg'}')"></button>`).join('')}</div><label>自定义顺序中的位置<input type="number" min="1" max="${books.length}" id="rank" required value="${books.indexOf(b) + 1}"></label><small>累计阅读 ${duration(b)}　${b.time ? '上次打开 ' + new Date(b.time).toLocaleString('zh-CN') : '尚未打开'}</small><button type="button" class="danger removeBook" id="removeBook">${icon('trash-2')}删除教材</button>`,
  )
  preview()
  $('title').oninput = preview
  $('shuffle').onclick = () => {
    jacket = randomJacket(jacket)
    preview()
  }
  $('fields')
    .querySelectorAll('[data-jacket]')
    .forEach(
      (el) =>
        (el.onclick = () => {
          jacket = +el.dataset.jacket
          preview()
        }),
    )
  let remove = false
  $('removeBook').onclick = () => {
    remove = true
    $('modal').close()
  }
  const ok = await task
  if (remove) {
    if (
      !(await dialog(
        '移到回收站？',
        `《${esc(b.title)}》将从书架移除。原文件、阅读进度和 ${notesFor(b).length} 条标注都会保留，可在回收站恢复。`,
        '移到回收站',
        true,
      ))
    )
      return
    b.removed = Date.now()
    activeTabs = activeTabs.filter((id) => id !== b.id)
  } else if (ok) {
    b.title = $('title').value.trim() || b.title
    b.course = $('course').value.trim() || b.course
    b.tags = parseTags($('tagInput').value)
    b.jacket = jacket
    const at = +$('rank').value - 1
    if (at !== books.indexOf(b)) {
      moveTo(b, ordered(db.docs.slice(), 'custom').indexOf(books[at]))
      db.order = 'custom'
    }
    course = ''
    view = 'all'
  } else return
  home()
  await save()
}
async function trash() {
  const renderRows = () => {
    const gone = db.docs.filter((b) => b.removed)
    if (!$('fields')) return gone.length
    $('fields').innerHTML = gone.length
      ? gone
          .map(
            (b) =>
              `<div class="trashRow"><span>${esc(b.title)}<small>${notesFor(b).length} 条标注 · ${duration(b)}</small></span><button type="button" data-restore="${b.id}">${icon('archive-restore')}恢复</button></div>`,
          )
          .join('')
      : '回收站是空的。删除教材后，可在这里恢复。'
    $('fields')
      .querySelectorAll('[data-restore]')
      .forEach(
        (el) =>
          (el.onclick = async () => {
            const b = docFor(el.dataset.restore)
            if (!b) return
            delete b.removed
            view = 'all'
            course = ''
            $('search').value = ''
            home()
            const left = renderRows()
            if (!left) $('modal').close()
            await save()
            notify('已恢复《' + b.title + '》')
          }),
      )
    return gone.length
  }
  const task = dialog('回收站', '', '完成')
  renderRows()
  await task
}
