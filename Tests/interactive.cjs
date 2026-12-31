// Verify unified interactive+annotation HTML experience and AI annotation/box inbox flow:
// script execution, localStorage persistence, CSV blob/data download bridge,
// clipboard, find, zoom, theme, in-place highlighting + cloze + DOM mutation
// preservation, AI text highlights + AI CSS-selector boxes + filter + clear.
const path = require('node:path')
const { pathToFileURL } = require('node:url')
const assert = require('node:assert/strict')
const { chromium } = require('playwright')

const root = path.resolve(
  process.argv[2] || 'build/Test.app/Contents/Resources',
)

const quizHTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <title>英语默写练习</title>
  <style>
    body { font-family: -apple-system, sans-serif; padding: 24px; min-height: 1800px; }
    .card { padding: 12px; border: 1px solid #ddd; border-radius: 8px; margin: 12px 0; }
  </style>
</head>
<body>
  <h1 id="title">英语默写自测</h1>
  <p id="vocabLine">核心词条：brittle 表示脆性的，核心释义为<span id="clozeWord" data-cloze="1">放弃</span>。</p>
  <section id="summaryCard" class="card">
    <h2>高频考点总结</h2>
    <button type="button" id="submitCard"><span>提交本题</span></button>
    <span data-cloze id="cardAnswer">不可逆</span>
    <p>热力学第二定律指出孤立系统的熵永不减少。</p>
  </section>
  <div>
    <input id="q1" placeholder="输入 abandon" />
    <input id="q2" placeholder="输入 brittle" />
    <button id="gradeBtn" type="button">判分</button>
    <button id="exportBlobBtn" type="button">导出CSV(Blob)</button>
    <button id="exportDataBtn" type="button">导出CSV(Data)</button>
    <button id="copyBtn" type="button">复制成绩</button>
  </div>
  <details id="hint"><summary>提示</summary>练习提示</details>
  <p id="score">未作答</p>
  <p id="probe">static</p>
  <p id="themeEcho">light</p>
  <p style="margin-top: 900px">远端查找关键词：thermodynamics</p>
  <script>
    document.getElementById('submitCard').onclick = () => {
      document.getElementById('submitCard').textContent = '已提交'
    }
    const q1 = document.getElementById('q1')
    const q2 = document.getElementById('q2')
    const scoreEl = document.getElementById('score')
    document.getElementById('probe').textContent = 'interactive-ran'
    const saved = JSON.parse(localStorage.getItem('dictation_state') || '{}')
    if (saved.q1) q1.value = saved.q1
    if (saved.q2) q2.value = saved.q2
    if (saved.scoreText) scoreEl.textContent = saved.scoreText
    window.addEventListener('shelf-theme', (e) => {
      document.getElementById('themeEcho').textContent = e.detail
    })
    document.getElementById('themeEcho').textContent =
      document.documentElement.dataset.shelfTheme || 'light'
    document.getElementById('gradeBtn').addEventListener('click', () => {
      let s = 0
      if (q1.value.trim().toLowerCase() === 'abandon') s++
      if (q2.value.trim().toLowerCase() === 'brittle') s++
      const text = '得分 ' + s + '/2'
      scoreEl.textContent = text
      localStorage.setItem('dictation_state', JSON.stringify({ q1: q1.value, q2: q2.value, scoreText: text }))
      localStorage.directKey = 'ok-prop'
    })
    document.getElementById('exportBlobBtn').addEventListener('click', () => {
      const csv = '\\uFEFFword,input\\nabandon,' + q1.value + '\\nbrittle,' + q2.value
      const blob = new Blob([csv], { type: 'text/csv;charset=utf-8' })
      const a = document.createElement('a')
      a.href = URL.createObjectURL(blob)
      a.download = '默写成绩.csv'
      a.click()
    })
    document.getElementById('exportDataBtn').addEventListener('click', () => {
      const a = document.createElement('a')
      a.href = 'data:text/csv;charset=utf-8,' + encodeURIComponent('a,b\\n1,2')
      a.download = 'data成绩.csv'
      a.click()
    })
    document.getElementById('copyBtn').addEventListener('click', async () => {
      await navigator.clipboard.writeText(scoreEl.textContent)
    })
  </script>
</body>
</html>`

const plainHTML = `<!doctype html><html><head><meta charset="utf-8"><title>纯静态页</title></head><body><h1>普通文档</h1><p>普通练习没有脚本。</p></body></html>`

;(async () => {
  const browser = await chromium.launch({
    executablePath: process.env.CHROME,
    headless: true,
  })
  try {
    const p = await browser.newPage({ viewport: { width: 1210, height: 785 } })
    const errors = []
    p.on('pageerror', (e) => errors.push(String(e)))

    const exportsLog = []
    const clipboardLog = []
    let queuedInbox = []
    let currentQuiz = quizHTML
    await p.exposeFunction('readDoc', (id) =>
      id === 'quiz' ? currentQuiz : plainHTML,
    )
    await p.exposeFunction('recordExport', (m) => exportsLog.push(m))
    await p.exposeFunction('recordCopy', (t) => clipboardLog.push(t))
    await p.exposeFunction('drainMockInbox', () => {
      const out = queuedInbox
      queuedInbox = []
      return out
    })

    await p.addInitScript(() => {
      let data = (window === window.top && JSON.parse(sessionStorage.getItem('fixtureShelf'))) || {
        docs: [
          { kind: 'html', id: 'quiz', title: '英语默写练习', course: '英语' },
          { kind: 'html', id: 'plain', title: '纯静态页', course: '英语' },
        ],
        notes: [],
      }
      window.webkit = {
        messageHandlers: {
          shelf: {
            postMessage: async (m) => {
              if (m.cmd === 'load') return structuredClone(data)
              if (m.cmd === 'save' || m.cmd === 'progress') {
                if (m.cmd === 'save') data = m.data
                else data = { ...data, ...m.data }
                return true
              }
              if (m.cmd === 'html') return window.readDoc(m.id)
              if (m.cmd === 'watchHTML') {
                window.watchedDoc = m.id
                return true
              }
              if (m.cmd === 'keys') return true
              if (m.cmd === 'pollInbox') return window.drainMockInbox()
              if (m.cmd === 'importPaths') {
                if (m.text !== '`/Users/demo/deep/dir/纯静态页.html`' &&
                    m.text !== '- [讲义](</Users/demo/练习 1/纯静态页.html>)')
                  throw Error('unexpected import path: ' + m.text)
                return [{ kind: 'html', id: 'plain', title: '纯静态页', course: '英语' }]
              }
              if (m.cmd === 'export') {
                await window.recordExport({ name: m.name, base64: m.base64, text: m.text })
                return true
              }
              if (m.cmd === 'copyText') {
                await window.recordCopy(m.text)
                return true
              }
              if (m.cmd === 'loadShot') return window.readShots?.(m.files) ||
                Object.fromEntries(m.files.map(f => [f, sessionStorage.getItem('fixtureShot-' + f)]))
              if (m.cmd === 'saveShot') {
                return new Promise((resolve, reject) => {
                  window.shotWrites.push({ resolve, reject, dataURL: m.data })
                })
              }
              if (m.cmd === 'publish') {
                window.published = m
                return true
              }
              if (m.cmd === 'cropWebShot') {
                return {
                  file: 'a'.repeat(64) + '.png',
                  dataURL: 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=',
                }
              }
              throw Error('unexpected cmd: ' + m.cmd)
            },
          },
        },
      }
    })

    await p.goto(pathToFileURL(path.join(root, 'index.html')).href)
    p.setDefaultTimeout(8000)

    // 0. Drag overlay toggle & path-based import dialog
    await p.evaluate(() => window.nativeAction('dragOverlay', { active: true }))
    assert(await p.locator('#dropOverlay').isVisible(), 'dropOverlay visible on drag')
    await p.evaluate(() => window.nativeAction('dragOverlay', { active: false }))
    assert(await p.locator('#dropOverlay').isHidden(), 'dropOverlay hidden after drag')
    await p.evaluate(() => window.nativeAction('message', { text: '不支持的文件格式' }))
    assert.equal(await p.locator('#message').textContent(), '不支持的文件格式')
    assert(await p.locator('#message').isVisible())
    await p.evaluate(() => window.nativeAction('htmlFind', { open: true }))
    assert.equal(await p.evaluate(() => document.activeElement.id), 'search')
    await p.click('#addPath')
    await p.evaluate(() => window.nativeAction('htmlFind', { open: true }))
    assert.equal(await p.evaluate(() => document.activeElement.id), 'pathInput')
    await p.fill('#pathInput', '`/Users/demo/deep/dir/纯静态页.html`')
    await p.click('#ok')
    await p.waitForFunction(() => ctx?.ready)
    assert.equal(await p.evaluate(() => book.id), 'plain')
    await p.click('#back')

    assert.equal(await p.evaluate(() => bookProgress(docFor('plain')).pct), 100,
      'one-page document matches reader progress')

    // Markdown wraps paths containing spaces in angle brackets.
    const pastePath = text => p.evaluate(text => {
      const data = new DataTransfer()
      data.setData('text/plain', text)
      const event = new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true })
      document.activeElement.dispatchEvent(event)
      return event.defaultPrevented
    }, text)
    const link = '- [讲义](</Users/demo/练习 1/纯静态页.html>)'
    await p.focus('#search')
    assert.equal(await pastePath(link), false, 'do not intercept pasting into search')
    await p.evaluate(() => document.activeElement.blur())
    assert.equal(await pastePath('[站点](<https://example.com/练习.html>)'), false)
    assert(await pastePath(link), 'recognize a bracketed local path on the shelf')
    assert.equal(await p.inputValue('#pathInput'), link)
    await p.click('#ok')
    await p.waitForFunction(() => ctx?.ready)
    assert.equal(await p.evaluate(() => book.id), 'plain')
    await p.click('#back')

    // A pasted note may put the explanation before the actual local path.
    // The shelf should still offer path import instead of silently ignoring it.
    const prefixedPath = '资料位置：\n/Users/demo/deep/dir/纯静态页.html'
    assert(await pastePath(prefixedPath), 'scan all pasted lines for a local path')
    assert.equal(await p.inputValue('#pathInput'), prefixedPath)
    await p.click('#cancel')

    // Native drops arriving during the path dialog must wait, then open once.
    await p.click('#addPath')
    await p.evaluate(() => window.addImportedBooks([
      { id: 'plain', kind: 'html', title: '纯静态页' },
    ], true))
    assert(await p.locator('#pathInput').isVisible())
    await p.click('#cancel')
    await p.waitForFunction(() => ctx?.ready && book.id === 'plain')
    assert.equal(await p.evaluate(() => db.docs.filter(d => d.id === 'plain').length), 1)
    await p.click('#back')

    // 1. No split #htmlMode button exists anywhere
    assert.equal(await p.locator('#htmlMode').count(), 0, '#htmlMode toggle removed')

    // 2. Scripted HTML opens with full JS interactivity AND full annotation toolbar
    await p.click('[data-open="quiz"]')
    await p.waitForFunction(() => ctx?.ready)
    assert(await p.locator('#tools').isVisible(), 'annotation toolbar visible on scripted HTML')
    assert(await p.locator('#cloze').isVisible(), 'cloze button visible on scripted HTML')
    const frame = p.frameLocator('#paper iframe:not([hidden])')
    assert.equal(await frame.locator('#probe').textContent(), 'interactive-ran')

    // 3. Auto-grading + localStorage persistence + native controls stay interactive
    await frame.locator('#q1').fill('abandon')
    await frame.locator('#q2').fill('brittle')
    await frame.locator('#gradeBtn').click()
    assert.equal(await frame.locator('#score').textContent(), '得分 2/2')
    await p.waitForFunction(() => book?.sandboxStorage?.directKey === 'ok-prop')

    // 4. Direct highlighting + cloze recitation on the LIVE interactive page
    await p.evaluate(() => {
      const f = document.querySelector('#paper iframe')
      const doc = f.contentDocument
      const pEl = doc.getElementById('vocabLine')
      const tn = pEl.firstChild
      const r = doc.createRange()
      r.setStart(tn, 5)
      r.setEnd(tn, 12)
      const s = f.contentWindow.getSelection()
      s.removeAllRanges()
      s.addRange(r)
      doc.dispatchEvent(new MouseEvent('mouseup', { button: 0, bubbles: true }))
    })
    await p.click('#mark')
    assert.equal(await frame.locator('mark[data-shelf]').count(), 1, 'manual highlight painted on interactive HTML')

    // Cloze mode works on interactive HTML too
    await p.click('#cloze')
    assert(
      await frame.locator('html').evaluate((el) => el.classList.contains('shelf-cloze')),
      'cloze mode activates on interactive HTML',
    )
    await frame.locator('#clozeWord').click()
    assert(
      await frame.locator('#clozeWord').evaluate((el) => el.classList.contains('shelf-revealed')),
      'clicking data-cloze reveals answer on interactive HTML',
    )
    await p.click('#cloze')

    // 5. Re-running interactive JS keeps existing manual highlight intact
    await frame.locator('#q2').fill('wrong')
    await frame.locator('#gradeBtn').click()
    assert.equal(await frame.locator('#score').textContent(), '得分 1/2')
    await p.waitForTimeout(150)
    assert.equal(await frame.locator('mark[data-shelf]').count(), 1, 'highlight survives interactive DOM update')
    await frame.locator('#q2').fill('brittle')
    await frame.locator('#gradeBtn').click()
    assert.equal(await frame.locator('#score').textContent(), '得分 2/2')

    // 6. Export CSV via detached <a download> blob: and data: URLs + clipboard
    await frame.locator('#exportBlobBtn').click()
    await frame.locator('#exportDataBtn').click()
    await p.waitForTimeout(250)
    assert.equal(exportsLog.length, 2, 'two CSV exports captured')
    assert.equal(exportsLog[0].name, '默写成绩.csv')
    const csv0 = Buffer.from(exportsLog[0].base64, 'base64').toString('utf8')
    assert(csv0.includes('abandon,abandon') && csv0.includes('brittle,brittle'), 'blob csv content: ' + csv0)
    assert.equal(exportsLog[1].name, 'data成绩.csv')
    assert.equal(Buffer.from(exportsLog[1].base64, 'base64').toString('utf8'), 'a,b\n1,2')
    await frame.locator('#copyBtn').click()
    await p.waitForTimeout(120)
    assert.deepEqual(clipboardLog, ['得分 2/2'])

    // 7. Theme sync, crisp vector zoom, and in-page find
    await p.click('#readerTheme')
    await p.waitForTimeout(120)
    const themeVal = await frame.locator('#themeEcho').textContent()
    assert(themeVal === 'sepia' || themeVal === 'dark', 'theme synced: ' + themeVal)

    await p.evaluate(() => changeZoom(1.5))
    await p.waitForFunction(() => book.zoom === 1.5)
    const zoomCheck = await frame.locator('body').evaluate((el) => ({
      zoom: el.style.zoom,
      transform: el.style.transform,
      overflow: el.ownerDocument.documentElement.scrollWidth - el.ownerDocument.documentElement.clientWidth,
    }))
    assert.equal(zoomCheck.zoom, '1.5', 'interactive HTML uses crisp CSS zoom')
    assert.equal(zoomCheck.transform, '', 'interactive HTML avoids transform scale blur')
    assert(zoomCheck.overflow <= 1, 'interactive HTML zoom zero horizontal overflow')
    await p.evaluate(() => changeZoom(1))
    await p.waitForFunction(() => book.zoom === 1)

    await p.click('#find')
    await p.fill('#htmlFindText', 'thermodynamics')
    await p.waitForFunction(() => document.getElementById('htmlFindCount')?.textContent === '1/1')
    await p.click('#htmlFindClose')

    // 8. AI Inbox: inject HTML text highlight + HTML CSS-selector box
    queuedInbox = [
      {
        docId: 'quiz',
        kind: 'html',
        batch: 'exam-prep-1',
        replaceBatch: false,
        items: [
          {
            type: 'highlight',
            quote: '热力学第二定律指出孤立系统的熵永不减少',
            color: '蓝色',
            mastery: 'hard',
            text: '核心考纲必背结论',
            tags: ['考点'],
          },
          {
            type: 'box',
            selector: '#summaryCard',
            quote: '高频考点总结',
            color: '5',
            text: 'AI 框选了整张考点卡片',
          },
        ],
      },
    ]
    await p.evaluate(() => window.nativeAction('aiInbox', {}))
    await p.waitForFunction(() => db.notes.filter((n) => n.source === 'ai').length === 2)
    assert.equal(await frame.locator('mark[data-shelf]').count(), 2, 'manual + AI text highlights both rendered')
    assert.equal(await frame.locator('#summaryCard.shelf-ai-box[data-shelf]').count(), 1, 'AI box selector outlined')
    assert.equal(await frame.locator('#summaryCard.shelf-ai-box').getAttribute('data-color'), '5', 'string color index is preserved')
    const boxStyle = await frame.locator('#summaryCard').evaluate((el) => {
      const cs = el.ownerDocument.defaultView.getComputedStyle(el)
      return { outlineStyle: cs.outlineStyle, bg: cs.backgroundColor }
    })
    assert.equal(boxStyle.outlineStyle, 'dashed', 'AI box keeps dashed outline')
    const alphaMatch = boxStyle.bg.match(/\/\s*([\d.]+)\)|,\s*([\d.]+)\)$/)
    const boxAlpha = alphaMatch ? parseFloat(alphaMatch[1] || alphaMatch[2]) : 1
    assert(
      boxAlpha <= 0.15,
      'AI box keeps subtle tint rather than opaque 54% highlight fill: ' + boxStyle.bg,
    )

    // A box around the whole question must not consume descendant controls.
    await frame.locator('#submitCard span').click()
    assert.equal(await frame.locator('#submitCard').textContent(), '已提交', 'boxed button works')
    await p.click('#cloze')
    await frame.locator('#cardAnswer').click()
    assert(await frame.locator('#cardAnswer.shelf-revealed').count(), 'boxed cloze reveals')
    await frame.locator('#cardAnswer').click()
    assert.equal(await frame.locator('#cardAnswer.shelf-revealed').count(), 0)
    await p.click('#cloze')

    // Open notes panel -> AI badge, AI filter, and clear AI button work while keeping manual note
    await p.click('#panel')
    assert.equal(await p.locator('#notes .aiTag').count(), 2, 'AI tags rendered in notes panel')
    assert(await p.locator('#notes .clearAiBtn').isVisible(), 'clear AI button visible')
    await p.selectOption('#notes select', 'ai')
    assert.equal(await p.locator('#notes .note').count(), 2, 'AI filter shows only AI notes')
    await p.selectOption('#notes select', 'all')
    assert.equal(await p.locator('#notes .note').count(), 3, 'all filter shows manual + AI notes')

    // A text-only redelivery must dirty the notes even after a full save.
    const aiTexts = () => p.evaluate(() =>
      db.notes.filter(n => n.source === 'ai').map(n => n.text))
    const initialTexts = await aiTexts()
    await p.evaluate(() => window.flushShelf())
    const update = {
      docId: 'quiz', batch: 'exam-prep-1',
      items: [{ type: 'highlight', quote: '热力学第二定律指出孤立系统的熵永不减少', text: '订正后的结论' }],
    }
    queuedInbox = [update]
    await p.evaluate(() => window.pollAiInbox())
    await p.evaluate(() => window.flushShelf(true))
    const saved = await p.evaluate(async () => (await api('load')).notes)
    assert(saved.some(n => n.text === '订正后的结论'), 'updated AI text persisted on progress save')
    await p.click('#undo')
    assert.deepEqual(await aiTexts(), initialTexts, 'undo restores previous text')
    await p.click('#redo')
    const updatedTexts = await aiTexts()
    assert(updatedTexts.includes('订正后的结论'))
    queuedInbox = [{ ...update, replaceBatch: true, items: [null, {}] }]
    await p.evaluate(() => window.pollAiInbox())
    assert.deepEqual(await aiTexts(), updatedTexts, 'invalid replacement keeps the original batch')
    queuedInbox = [{ ...update, replaceBatch: true }]
    await p.evaluate(() => window.pollAiInbox())
    assert.deepEqual(await aiTexts(), ['订正后的结论'])
    await p.click('#undo')
    assert.deepEqual(await aiTexts(), updatedTexts, 'one undo restores a replaced batch in order')

    // A valid empty replacement means the producer found no remaining marks;
    // it must clear that batch instead of leaving stale highlights forever.
    queuedInbox = [{ docId: 'quiz', batch: 'exam-prep-1', replaceBatch: true, items: [] }]
    await p.evaluate(() => window.pollAiInbox())
    assert.deepEqual(await aiTexts(), [], 'empty replacement clears the old AI batch')
    await p.click('#undo')
    assert.deepEqual(await aiTexts(), updatedTexts, 'undo restores an empty replacement')

    await p.click('#notes .clearAiBtn')
    await p.click('#ok')
    await p.waitForFunction(() => db.notes.filter((n) => n.source === 'ai').length === 0)
    assert.equal(await p.locator('#notes .note').count(), 1, 'manual note preserved after clearing AI notes')
    assert(await p.locator('#notes .clearAiBtn').isHidden(), 'clear AI button hides when no AI notes')

    await p.evaluate(() => window.nativeAction('history', { redo: false }))
    assert.deepEqual(await aiTexts(), updatedTexts, 'undo restores both cleared AI notes')
    await p.evaluate(() => window.nativeAction('history', { redo: true }))
    assert.deepEqual(await aiTexts(), [], 'redo removes only AI notes')
    await p.click('#undo')
    await p.click('#undo')
    assert.deepEqual(await aiTexts(), initialTexts)
    await p.click('#undo')
    assert.deepEqual(await aiTexts(), [], 'initial AI import is a single undo step')
    assert.equal(await p.locator('#notes .note').count(), 1)

    // 9. Return to shelf and reopen -> localStorage and manual highlight both persist
    await p.click('#back')
    await p.click('[data-open="quiz"]')
    await p.waitForFunction(() => ctx?.ready)
    assert.equal(await frame.locator('#score').textContent(), '得分 2/2', 'localStorage restored across reopen')
    assert.equal(await frame.locator('#q1').inputValue(), 'abandon')
    assert.equal(await frame.locator('mark[data-shelf]').count(), 1, 'manual highlight restored across reopen')

    // Reload while a fold and an interactive answer have just changed.
    await p.evaluate(async () => {
      const w = document.querySelector('#paper iframe').contentWindow
      w.document.getElementById('hint').open = true
      w.localStorage.directKey = '热重载'
      await ctx.reloadHTML()
    })
    assert(await frame.locator('#hint').evaluate(el => el.open), 'reload preserves expanded details')
    assert.equal(await frame.locator('body').evaluate(el =>
      el.ownerDocument.defaultView.localStorage.directKey), '热重载')
    assert.equal(await frame.locator('mark[data-shelf]').count(), 1)

    // Write and leave within the same JS turn, before the storage debounce.
    await p.evaluate(async () => {
      const w = document.querySelector('#paper iframe').contentWindow
      w.localStorage.setItem('lastEdit', '即刻返回')
      w.sessionStorage.setItem('temporary', '不保存')
      await document.querySelector('#back').onclick()
    })
    const stored = await p.evaluate(async () =>
      (await api('load')).docs.find(d => d.id === 'quiz').sandboxStorage)
    assert.equal(stored.lastEdit, '即刻返回', 'pending edits saved before frame teardown')
    assert.equal(stored.temporary, undefined)
    await p.click('[data-open="quiz"]')
    await p.waitForFunction(() => ctx?.ready)
    assert.equal(await frame.locator('body').evaluate(el =>
      el.ownerDocument.defaultView.localStorage.getItem('lastEdit')), '即刻返回')

    // 10. exportHTML strips scripts safely while preserving marks
    const exportedHtml = await p.evaluate(() => ctx.exportHTML('<section>笔记</section>', ''))
    assert(exportedHtml.includes('英语默写自测') && !exportedHtml.includes('<script'), 'exportHTML sanitizes safely')

    // Progress on the shelf and in the reader should use the same scroll extent.
    for (const ratio of [0, 0.5, 1]) {
      await frame.locator('body').evaluate((el, fraction) => {
        const doc = el.ownerDocument
        doc.defaultView.scrollTo(0, fraction * (doc.documentElement.scrollHeight - doc.defaultView.innerHeight))
      }, ratio)
      await p.waitForFunction(pct => document.getElementById('htmlPct').textContent === pct, ratio * 100 + '%')
      await p.click('#back')
      assert.equal(await p.evaluate(() => bookProgress(docFor('quiz')).pct), ratio * 100)
      await p.click('[data-open="quiz"]')
      await p.waitForFunction(() => ctx?.ready)
      assert.equal(await p.locator('#htmlPct').textContent(), ratio * 100 + '%', 'position restored')
    }

    // Park the quiz, add annotations in the background, and resume the live frame.
    await frame.locator('#q2').fill('未提交的输入')
    await p.evaluate(() => stepTab())
    assert.equal(await p.evaluate(() => book.id), 'plain')
    queuedInbox = [update]
    await p.evaluate(() => window.pollAiInbox())
    await p.evaluate(() => stepTab(true))
    assert.equal(await frame.locator('mark[data-shelf]').count(), 2, 'new background note painted on resume')
    assert.equal(await frame.locator('#q2').inputValue(), '未提交的输入', 'unchanged frame retained')
    await p.evaluate(() => stepTab())
    currentQuiz = quizHTML.replace('英语默写自测', '新版英语默写自测')
    await p.evaluate(() => stepTab(true))
    assert.equal(await frame.locator('#title').textContent(), '新版英语默写自测', 'parked file refreshed')
    assert.equal(await frame.locator('mark[data-shelf]').count(), 2)
    await p.click('#find')
    await p.fill('#htmlFindText', 'thermodynamics')
    await p.waitForFunction(() => $('htmlFindCount').textContent === '1/1')
    await p.click('#tabsBar [data-close="plain"]')
    assert.equal(await p.evaluate(() => window.watchedDoc), 'quiz', 'closing a parked tab keeps active watcher')
    assert(await p.locator('#htmlFind').isVisible(), 'closing a parked tab keeps find open')
    assert.equal(await p.inputValue('#htmlFindText'), 'thermodynamics')
    assert.equal(await p.textContent('#htmlFindCount'), '1/1')
    await p.click('#htmlFindClose')
    await frame.locator('body').evaluate(el => el.ownerDocument.defaultView.scrollTo(0, 0))
    await p.waitForFunction(() => $('htmlPct').textContent === '0%')
    await p.click('#htmlNext')
    await p.waitForFunction(() => !$('htmlPrev').disabled)
    await p.click('#htmlPrev')
    await p.waitForFunction(() => $('htmlPct').textContent === '0%')

    // Simulate a native drag erasing an untagged textbox, an image-only
    // highlight and an entire annotated stroke in the same gesture.
    const erased = await p.evaluate(async () => {
      const image = 'a'.repeat(64) + '.png'
      const base = { doc: book.id, time: Date.now(), label: '临时样本', quote: '样本' }
      db.notes.push(
        { ...base, id: 'text', style: 'textbox', text: '保留这条笔记',
          frame: { root: { path: [] }, x: 0.1, y: 0.2, w: 120, h: 40 } },
        { ...base, id: 'shot', style: 'highlight', image },
        { ...base, id: 'stroke', style: 'ink', image,
          stroke: [{ x: 10, y: 10 }, { x: 12, y: 10 }] },
        { ...base, id: 'empty', style: 'highlight' },
      )
      setTool('erase')
      window.nativeAction('erasePoint', {
        phase: 'start', x: 11, y: 10, radius: 8, targets: ['text', 'shot', 'empty'],
      })
      window.nativeAction('eraseEnd', {})
      setTool('select')
      await window.flushShelf(true)
      return (await api('load')).notes.map(n => [n.id, n.style, n.text || '', !!n.image])
        .filter(row => ['text', 'shot', 'stroke', 'empty'].includes(row[0])).sort()
    })
    assert.deepEqual(erased, [
      ['shot', 'none', '', true],
      ['stroke', 'none', '', true],
      ['text', 'none', '保留这条笔记', false],
    ])
    await p.click('#undo')
    assert(await p.evaluate(() => db.notes.some(n => n.id === 'text' && n.frame && n.text === '保留这条笔记')
      && db.notes.some(n => n.id === 'stroke' && n.stroke && n.image)
      && db.notes.some(n => n.id === 'empty')))
    await p.click('#redo')
    assert.equal(await p.evaluate(() => db.notes.filter(n =>
      ['text', 'shot', 'stroke'].includes(n.id) && n.style === 'none').length), 3)

    const split = await p.evaluate(() => {
      db.notes.push({
        id: 'split', doc: book.id, time: Date.now(), style: 'ink', label: '拆分笔迹',
        stroke: [{ x: 0, y: 60 }, { x: 80, y: 60 }], image: 'b'.repeat(64) + '.png',
      })
      setTool('erase')
      window.nativeAction('erasePoint', { phase: 'start', x: 40, y: 60, radius: 8 })
      window.nativeAction('eraseEnd', {})
      setTool('select')
      const chunks = db.notes.filter(n => n.label === '拆分笔迹')
      return [chunks.length, chunks.filter(n => n.image).length]
    })
    assert.deepEqual(split, [2, 1], 'splitting a stroke must not duplicate its attachment')

    // Keep the thumbnail batch pending while the export loads another image.
    for (const format of ['md', 'html', 'pdf']) {
      const result = await p.evaluate(async format => {
        const marks = ['c', 'd'].map(k => ({
          doc: 'quiz', quote: '框选截图', image: k.repeat(64) + '.png',
        }))
        const { dataURL } = await api('cropWebShot')
        const reads = []
        let release
        const blocked = new Promise(resolve => { release = resolve })
        window.published = null
        window.readShots = async files => {
          reads.push(...files)
          if (files.includes(marks[0].image)) await blocked
          return Object.fromEntries(files.map(f => [f, dataURL]))
        }
        for (const n of marks) shotCache.delete(n.image)
        const thumbnails = ensureShots([marks[0]])
        const saving = exportDialog(marks)
        $('format').value = format
        const closed = new Promise(resolve =>
          $('modal').addEventListener('close', resolve, { once: true }))
        $('form').requestSubmit()
        await closed
        await wait(0)
        const early = !!window.published
        release()
        await Promise.all([thumbnails, saving])
        return [early, reads.length, window.published?.format,
          window.published?.text.split(dataURL).length - 1]
      }, format)
      assert.deepEqual(result, [false, 2, format, 2], format + ' waits for both screenshots without duplicate reads')
    }

    // Missing images require a decision. A failed read must remain retryable.
    const exportShot = async format => {
      await p.evaluate(() => {
        window.published = null
        window.saving = exportDialog([{ doc: 'quiz', image: 'e'.repeat(64) + '.png', text: '摘录' }])
      })
      await p.selectOption('#format', format)
      await p.click('#ok')
    }
    await p.evaluate(() => {
      window.readCount = 0
      window.readShots = () => { window.readCount++; return {} }
    })
    await exportShot('json')
    await p.evaluate(() => window.saving)
    assert.equal(await p.evaluate(() => window.readCount), 0, 'JSON only needs the file name')
    assert.equal(await p.evaluate(() => JSON.parse(window.published.text).notes[0].image), 'e'.repeat(64) + '.png')
    for (const action of ['cancel', 'ok']) {
      await exportShot('md')
      await p.waitForFunction(() => $('modal').open && $('heading').textContent.includes('截图'))
      assert.equal(await p.evaluate(() => window.published), null)
      await p.click('#' + action)
      await p.evaluate(() => window.saving)
      assert.equal(await p.evaluate(() => window.published?.text.includes('摘录') || false), action === 'ok')
    }
    await p.evaluate(() => {
      window.readShots = async files => ({ [files[0]]: (await api('cropWebShot')).dataURL })
    })
    await exportShot('html')
    await p.evaluate(() => window.saving)
    assert(await p.evaluate(() => window.published.text.includes('data:image/png;base64,')))

    // An AI instruction promises an up-to-date notes file. Exercise each
    // failure before allowing a retry, without touching the system clipboard.
    await p.click('#share')
    const copies = await p.evaluate(async () => {
      const bridge = window.webkit.messageHandlers.shelf
      const post = bridge.postMessage
      const copy = copyPlainText
      const results = []
      let failure, copied
      bridge.postMessage = async m => {
        if (failure === 'save' && ['save', 'progress'].includes(m.cmd)) throw Error('写入失败')
        if (m.cmd !== 'docPaths') return post(m)
        if (failure === 'sync' && m.refreshNotes) throw Error('同步失败')
        return { source: '/fixture/doc', notes: '/fixture/notes.json', shotsDir: '/fixture/shots' }
      }
      copyPlainText = async text => {
        if (failure === 'clipboard') return false
        copied = text
        return true
      }
      try {
        for (failure of ['save', 'sync', 'clipboard', '']) {
          copied = ''
          await document.querySelector('[data-ai="prompt"]').onclick()
          results.push([copied.includes('/fixture/notes.json'), $('message').textContent.startsWith('已复制')])
        }
      } finally {
        bridge.postMessage = post
        copyPlainText = copy
      }
      return results
    })
    assert.deepEqual(copies, [[false, false], [false, false], [false, false], [true, true]])
    await p.click('#cancel')

    // Two annotations can quote the same word at different locations. A
    // subsequent delivery should update only its own occurrence.
    await p.click('#back')
    await p.click('[data-open="plain"]')
    await p.waitForFunction(() => ctx?.ready)
    const repeated = [
      { quote: '普通', suffix: '文档', text: '标题' },
      { quote: '普通', suffix: '练习', text: '正文' },
    ]
    const positions = [15, 81].map(x => ({
      quote: '普通', page: 1, text: '位置' + x,
      parts: [{ num: 1, x, y: 110, w: 24, h: 12 }],
    }))
    await p.evaluate(() => db.docs.push({ id: 'fixture', kind: 'pdf', title: '测试页' }))
    for (const items of [repeated, [{ ...repeated[1], text: '订正正文' }]]) {
      queuedInbox = [{ docId: 'plain', items }, { docId: 'fixture', items: positions }]
      await p.evaluate(() => window.pollAiInbox())
    }
    await p.evaluate(() => window.flushShelf(true))
    const byDoc = await p.evaluate(async () => {
      const { notes } = await api('load')
      return ['plain', 'fixture'].map(id => notes.filter(n => n.doc === id).map(n => n.text).sort())
    })
    assert.deepEqual(byDoc, [['标题', '订正正文'], ['位置15', '位置81']])
    assert.equal(await frame.locator('h1 mark').getAttribute('title'), '标题')
    assert.equal(await frame.locator('p mark').getAttribute('title'), '订正正文')
    await p.click('#undo')
    assert.equal(await frame.locator('p mark').getAttribute('title'), '正文')
    await p.click('#redo')
    await p.click('#back')
    await p.click('[data-open="plain"]')
    await p.waitForFunction(() => ctx?.ready)
    assert.equal(await frame.locator('p mark').getAttribute('title'), '订正正文')

    // Hold the native attachment write across Save and Quit, then restore
    // the mock shelf into a fresh page with no in-memory editor or shot cache.
    await p.evaluate(() => { window.shotWrites = [] })
    const pasteImage = async index => {
      await p.evaluate(async () => {
        const { dataURL } = await api('cropWebShot')
        const bytes = Uint8Array.from(atob(dataURL.split(',')[1]), c => c.charCodeAt(0))
        const data = new DataTransfer()
        data.items.add(new File([bytes], '临时.png', { type: 'image/png' }))
        $('text').dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }))
      })
      await p.waitForFunction(i => window.shotWrites.length > i, index)
    }
    const finishImage = (index, key) => p.evaluate(({ index, key }) => {
      const write = window.shotWrites[index]
      const file = key.repeat(64) + '.png'
      sessionStorage.setItem('fixtureShot-' + file, write.dataURL)
      write.resolve({ file, dataURL: write.dataURL })
    }, { index, key })
    await p.click('#quick')
    await p.fill('#text', '刚粘贴就保存')
    await pasteImage(0)
    await p.click('#ok')
    assert(await p.locator('#modal').isVisible(), 'Save waits for the attachment')
    await finishImage(0, '1')
    await p.waitForFunction(() => !$('modal').open && db.notes.some(n => n.text === '刚粘贴就保存'))
    await p.click('#quick')
    await pasteImage(1)
    await p.evaluate(() => { window.quit = window.finishSession() })
    await p.evaluate(() => window.shotWrites[1].reject(Error('测试写入失败')))
    assert.equal(await p.evaluate(() => window.quit), false, 'do not exit after an attachment failure')
    assert(await p.locator('#text').isVisible(), 'failed write leaves the draft open')
    await pasteImage(2)
    await pasteImage(3)
    await p.evaluate(() => { window.quit = window.finishSession() })
    await finishImage(3, '2')
    await finishImage(2, '3')
    assert(await p.evaluate(() => window.quit))
    await p.evaluate(async () => sessionStorage.setItem('fixtureShelf', JSON.stringify(await api('load'))))
    await p.reload()
    await p.waitForFunction(() => ctx?.ready && book.id === 'plain')
    assert.deepEqual(await p.evaluate(() => db.notes.filter(n => n.doc === 'plain' && n.image)
      .map(n => [n.text, n.image[0]])), [['', '2'], ['刚粘贴就保存', '1']])
    assert.equal(await frame.locator('h1 mark').getAttribute('title'), '标题')
    assert.equal(await frame.locator('p mark').getAttribute('title'), '订正正文')
    await p.click('#panel')
    await p.waitForFunction(() =>
      [...document.querySelectorAll('#notes img.noteThumb')].filter(img => img.naturalWidth > 0).length === 2)

    // An inbox update can arrive while the note form is holding its old object.
    const editing = await frame.locator('p mark').getAttribute('data-shelf')
    await p.click(`#notes [data-note="${editing}"]`)
    await p.fill('#text', '手动补充')
    queuedInbox = [{ docId: 'plain', items: [{ ...repeated[1], text: '后台更新' }] }]
    await p.evaluate(() => window.nativeAction('aiInbox', {}))
    await p.waitForFunction(() => db.notes.some(n => n.text === '后台更新'))
    await p.click('#ok')
    await p.waitForFunction(() => !$('modal').open && !finishNoteEdit)
    const savedText = id => p.evaluate(async id => {
      await window.flushShelf(true)
      return (await api('load')).notes.find(n => n.id === id)?.text
    }, id)
    assert.equal(await savedText(editing), '手动补充', 'save must edit the current note object')
    await p.click('#undo')
    assert.equal(await savedText(editing), '后台更新')
    await p.click('#redo')
    assert.equal(await savedText(editing), '手动补充')

    // Editing only tags must not roll the incoming text back. If a whole
    // batch disappears, keep the user's unsaved draft as an independent note.
    await p.click(`#notes [data-note="${editing}"]`)
    await p.fill('#tagInput', '期末')
    queuedInbox = [{ docId: 'plain', items: [{ ...repeated[1], text: '新版正文' }] }]
    await p.evaluate(() => window.pollAiInbox())
    await p.click('#ok')
    await p.waitForFunction(() => !finishNoteEdit)
    assert.equal(await savedText(editing), '新版正文')
    assert.deepEqual(await p.evaluate(id => db.notes.find(n => n.id === id).tags, editing), ['期末'])
    await p.click(`#notes [data-note="${editing}"]`)
    await p.fill('#text', '单独保留')
    queuedInbox = [{ docId: 'plain', replaceBatch: true, items: [repeated[0]] }]
    await p.evaluate(() => window.pollAiInbox())
    await p.click('#ok')
    await p.waitForFunction(() => !finishNoteEdit)
    assert.equal(await savedText(editing), '单独保留')
    assert.equal(await p.evaluate(id => db.notes.find(n => n.id === id).source, editing), undefined)

    assert.deepEqual(errors, [], 'no page errors: ' + errors.join('; '))
    console.log('Unified interactive+annotation & AI inbox passed all checks')
  } finally {
    await browser.close()
  }
})().catch((err) => {
  console.error(err)
  process.exitCode = 1
})
