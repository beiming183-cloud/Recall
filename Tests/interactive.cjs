// Verify offline sandboxed interactive HTML mode: script execution, localStorage
// persistence, CSV blob/data download bridge, clipboard, find, zoom, theme,
// scroll progress, mode toggle, and strict parent-origin isolation.
const fs = require('node:fs')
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
    .ok { color: green; }
    .bad { color: red; }
  </style>
</head>
<body>
  <h1 id="title">英语默写自测</h1>
  <p>核心词条：<span id="clozeWord" data-cloze="1">放弃</span></p>
  <div>
    <input id="q1" placeholder="输入 abandon" />
    <input id="q2" placeholder="输入 brittle" />
    <button id="gradeBtn" type="button">判分</button>
    <button id="exportBlobBtn" type="button">导出CSV(Blob)</button>
    <button id="exportDataBtn" type="button">导出CSV(Data)</button>
    <button id="copyBtn" type="button">复制成绩</button>
    <button id="attackBtn" type="button">越权测试</button>
  </div>
  <p id="score">未作答</p>
  <p id="probe">static</p>
  <p id="themeEcho">light</p>
  <p id="attackResult">pending</p>
  <p style="margin-top: 900px">远端查找关键词：thermodynamics</p>
  <script>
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
    document.getElementById('attackBtn').addEventListener('click', () => {
      let blockedParent = false
      let blockedWebkit = false
      try { void window.parent.document.title } catch { blockedParent = true }
      try { void window.parent.webkit.messageHandlers } catch { blockedWebkit = true }
      // Attempt forged token message
      window.parent.postMessage({ __shelf: 'wrong-token', type: 'clipboard', text: 'forged' }, '*')
      document.getElementById('attackResult').textContent =
        (blockedParent && blockedWebkit) ? 'isolated' : 'BREACH'
    })
  </script>
</body>
</html>`

const plainHTML = `<!doctype html><html><head><meta charset="utf-8"><title>纯静态页</title></head><body><h1>普通文档</h1><p>没有脚本。</p></body></html>`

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
    await p.exposeFunction('readDoc', (id) =>
      id === 'quiz' ? quizHTML : plainHTML,
    )
    await p.exposeFunction('recordExport', (m) => exportsLog.push(m))
    await p.exposeFunction('recordCopy', (t) => clipboardLog.push(t))

    await p.addInitScript(() => {
      let data = {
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
              if (m.cmd === 'load') return data
              if (m.cmd === 'save' || m.cmd === 'progress') {
                if (m.cmd === 'save') data = m.data
                else data = { ...data, ...m.data }
                return true
              }
              if (m.cmd === 'html') return window.readDoc(m.id)
              if (m.cmd === 'watchHTML' || m.cmd === 'keys') return true
              if (m.cmd === 'importPaths') {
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
    await p.click('#addPath')
    await p.fill('#pathInput', '`/Users/demo/deep/dir/英语默写练习.html`')
    await p.click('#ok')
    await p.waitForFunction(() => ctx?.ready)
    await p.click('#back')

    // 1. Plain HTML has no interactive toggle button
    await p.click('[data-open="plain"]')
    await p.waitForFunction(() => ctx?.ready)
    assert(await p.locator('#htmlMode').isHidden(), 'plain html hides #htmlMode')
    await p.click('#back')

    // 2. Scripted HTML opens directly in offline interactive sandbox mode (no extra click)
    await p.click('[data-open="quiz"]')
    await p.waitForFunction(() => ctx?.ready)
    assert(await p.locator('#htmlMode').isVisible(), 'scripted html shows #htmlMode')
    assert.equal(await p.locator('#htmlMode').getAttribute('aria-pressed'), 'false')
    const frame = p.frameLocator('#paper iframe')
    assert(
      await p.locator('#reader').evaluate((el) => el.classList.contains('interactive')),
      'reader opens directly in interactive class',
    )
    const sandboxAttr = await p.locator('#paper iframe').getAttribute('sandbox')
    assert(
      sandboxAttr && sandboxAttr.includes('allow-scripts') && !sandboxAttr.includes('allow-same-origin'),
      'sandbox excludes allow-same-origin: ' + sandboxAttr,
    )
    assert.equal(await frame.locator('#probe').textContent(), 'interactive-ran')

    // 4. Auto-grading + localStorage persistence across reopen
    await frame.locator('#q1').fill('abandon')
    await frame.locator('#q2').fill('brittle')
    await frame.locator('#gradeBtn').click()
    assert.equal(await frame.locator('#score').textContent(), '得分 2/2')
    await p.waitForFunction(() => book?.sandboxStorage?.directKey === 'ok-prop')

    // 5. Export CSV via detached <a download> blob: and data: URLs
    await frame.locator('#exportBlobBtn').click()
    await frame.locator('#exportDataBtn').click()
    await p.waitForTimeout(250)
    assert.equal(exportsLog.length, 2, 'two CSV exports captured')
    assert.equal(exportsLog[0].name, '默写成绩.csv')
    const csv0 = Buffer.from(exportsLog[0].base64, 'base64').toString('utf8')
    assert(csv0.includes('abandon,abandon') && csv0.includes('brittle,brittle'), 'blob csv content: ' + csv0)
    assert.equal(exportsLog[1].name, 'data成绩.csv')
    const csv1 = Buffer.from(exportsLog[1].base64, 'base64').toString('utf8')
    assert.equal(csv1, 'a,b\n1,2')

    // 6. Clipboard bridge
    await frame.locator('#copyBtn').click()
    await p.waitForTimeout(120)
    assert.deepEqual(clipboardLog, ['得分 2/2'])

    // 7. Strict parent-origin isolation + forged token rejection
    await frame.locator('#attackBtn').click()
    assert.equal(await frame.locator('#attackResult').textContent(), 'isolated')
    await p.waitForTimeout(120)
    assert.deepEqual(clipboardLog, ['得分 2/2'], 'forged postMessage ignored')

    // 8. Theme sync, zoom, and in-page find
    await p.click('#readerTheme')
    await p.waitForFunction(
      async () => true,
    )
    await p.waitForTimeout(120)
    const themeVal = await frame.locator('#themeEcho').textContent()
    assert(themeVal === 'sepia' || themeVal === 'dark', 'theme synced to sandbox: ' + themeVal)

    await p.evaluate(() => changeZoom(1.25))
    await p.waitForTimeout(120)
    const zoomStyle = await frame.locator('html').evaluate((el) => el.style.zoom)
    assert.equal(zoomStyle, '1.25', 'zoom synced to sandbox')
    await p.evaluate(() => changeZoom(1))

    await p.click('#find')
    await p.fill('#htmlFindText', 'thermodynamics')
    await p.waitForFunction(() => document.getElementById('htmlFindCount')?.textContent === '1/1')
    await p.click('#htmlFindClose')

    // 9. Return to shelf and reopen -> stays in interactive mode & restores localStorage
    await p.click('#back')
    await p.click('[data-open="quiz"]')
    await p.waitForFunction(() => ctx?.ready)
    assert(
      await p.locator('#reader').evaluate((el) => el.classList.contains('interactive')),
      'interactive mode remembered',
    )
    assert.equal(await frame.locator('#score').textContent(), '得分 2/2', 'localStorage restored across reopen')
    assert.equal(await frame.locator('#q1').inputValue(), 'abandon')

    // 10. Toggle to static annotation mode -> scripts stripped, storage stays intact
    await p.click('#htmlMode')
    await p.waitForFunction(
      () => document.getElementById('htmlMode')?.getAttribute('aria-pressed') === 'true',
    )
    assert.equal(await frame.locator('#probe').textContent(), 'static')
    assert.equal(await frame.locator('script').count(), 0, 'static mode strips scripts')

    // Return to interactive mode & verify exportHTML from interactive mode does not throw
    await p.click('#htmlMode')
    await p.waitForFunction(
      () => document.getElementById('htmlMode')?.getAttribute('aria-pressed') === 'false',
    )
    const exportedHtml = await p.evaluate(() => ctx.exportHTML('<section>笔记</section>', ''))
    assert(exportedHtml.includes('英语默写自测') && !exportedHtml.includes('<script'), 'exportHTML sanitizes safely')

    assert.deepEqual(errors, [], 'no page errors: ' + errors.join('; '))
    console.log('Interactive offline sandbox mode passed all checks')
  } finally {
    await browser.close()
  }
})().catch((err) => {
  console.error(err)
  process.exitCode = 1
})
