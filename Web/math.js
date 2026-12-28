'use strict'
// Lightweight zero-dependency TeX -> MathML Core renderer for study notes & static PDF/HTML exports.
;(() => {
  const escHTML = (s) =>
    String(s ?? '')
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')

  const GREEK = {
    alpha: 'α', beta: 'β', gamma: 'γ', delta: 'δ', epsilon: 'ϵ', varepsilon: 'ε',
    zeta: 'ζ', eta: 'η', theta: 'θ', vartheta: 'ϑ', iota: 'ι', kappa: 'κ',
    lambda: 'λ', mu: 'μ', nu: 'ν', xi: 'ξ', pi: 'π', varpi: 'ϖ', rho: 'ρ',
    varrho: 'ϱ', sigma: 'σ', varsigma: 'ς', tau: 'τ', upsilon: 'υ', phi: 'ϕ',
    varphi: 'φ', chi: 'χ', psi: 'ψ', omega: 'ω',
    Gamma: 'Γ', Delta: 'Δ', Theta: 'Θ', Lambda: 'Λ', Xi: 'Ξ', Pi: 'Π',
    Sigma: 'Σ', Upsilon: 'Υ', Phi: 'Φ', Psi: 'Ψ', Omega: 'Ω',
    hbar: 'ℏ', ell: 'ℓ', partial: '∂', nabla: '∇', infty: '∞',
    emptyset: '∅', varnothing: '∅', forall: '∀', exists: '∃',
    Re: 'ℜ', Im: 'ℑ', aleph: 'ℵ', wp: '℘', AA: 'Å',
  }

  const OPS = {
    pm: '±', mp: '∓', times: '×', cdot: '⋅', div: '÷', ast: '∗', star: '⋆',
    circ: '∘', degree: '°', bullet: '∙', oplus: '⊕', ominus: '⊖', otimes: '⊗',
    odot: '⊙', dagger: '†', ddagger: '‡', amalg: '⨿',
    le: '≤', leq: '≤', ge: '≥', geq: '≥', ne: '≠', neq: '≠',
    approx: '≈', equiv: '≡', sim: '∼', simeq: '≃', cong: '≅', propto: '∝',
    ll: '≪', gg: '≫', prec: '≺', succ: '≻', preceq: '⪯', succeq: '⪰',
    in: '∈', notin: '∉', ni: '∋', subset: '⊂', supset: '⊃',
    subseteq: '⊆', supseteq: '⊇', cup: '∪', cap: '∩', setminus: '∖',
    mid: '∣', parallel: '∥', perp: '⊥', angle: '∠', triangle: '△',
    neg: '¬', lnot: '¬', land: '∧', wedge: '∧', lor: '∨', vee: '∨',
    to: '→', rightarrow: '→', leftarrow: '←', gets: '←', leftrightarrow: '↔',
    Rightarrow: '⇒', implies: '⟹', Leftarrow: '⇐', Leftrightarrow: '⇔', iff: '⟺',
    mapsto: '↦', uparrow: '↑', downarrow: '↓', rightharpoonup: '⇀',
    dots: '…', ldots: '…', cdots: '⋯', vdots: '⋮', ddots: '⋱',
    prime: '′', colon: ':',
  }

  const BIG_OPS = {
    sum: '∑', prod: '∏', coprod: '∐',
    int: '∫', iint: '∬', iiint: '∭', oint: '∮',
    bigcup: '⋃', bigcap: '⋂', bigoplus: '⨁', bigotimes: '⨂',
    bigvee: '⋁', bigwedge: '⋀',
  }

  const LIMIT_FNS = new Set([
    'lim', 'limsup', 'liminf', 'max', 'min', 'sup', 'inf', 'det', 'gcd', 'Pr', 'arg',
  ])

  const NAMED_FNS = new Set([
    'sin', 'cos', 'tan', 'cot', 'sec', 'csc', 'arcsin', 'arccos', 'arctan',
    'sinh', 'cosh', 'tanh', 'coth', 'ln', 'log', 'lg', 'exp', 'deg', 'dim',
    'hom', 'ker', 'bmod', 'mod', 'Tr', 'tr', 'rank', 'diag',
  ])

  const DELIMS = {
    '(': '(', ')': ')', '[': '[', ']': ']', '|': '|',
    '\\{': '{', '{': '{', '\\}': '}', '}': '}',
    '\\|': '‖', langle: '⟨', rangle: '⟩',
    lfloor: '⌊', rfloor: '⌋', lceil: '⌈', rceil: '⌉',
    '/': '/', '\\backslash': '∖', '.': '',
  }

  const ACCENTS = {
    hat: '^', widehat: '^', vec: '→', overrightarrow: '→', overleftarrow: '←',
    bar: '¯', overline: '¯', tilde: '~', widetilde: '~',
    dot: '˙', ddot: '¨', check: 'ˇ', breve: '˘',
  }

  const SPACES = {
    ',': '0.17em', ':': '0.22em', ';': '0.28em', '!': '-0.17em',
    ' ': '0.33em', quad: '1em', qquad: '2em',
  }

  const BB_MAP = {
    C: 'ℂ', H: 'ℍ', N: 'ℕ', P: 'ℙ', Q: 'ℚ', R: 'ℝ', Z: 'ℤ',
  }

  const CAL_MAP = {
    B: 'ℬ', E: 'ℰ', F: 'ℱ', H: 'ℋ', I: 'ℐ', L: 'ℒ', M: 'ℳ', R: 'ℛ', O: '𝒪',
  }

  function mapVariant(str, kind) {
    if (kind === 'bb') {
      return [...str]
        .map((ch) => {
          if (BB_MAP[ch]) return BB_MAP[ch]
          const c = ch.codePointAt(0)
          if (c >= 65 && c <= 90) return String.fromCodePoint(0x1d538 + (c - 65))
          if (c >= 97 && c <= 122) return String.fromCodePoint(0x1d552 + (c - 97))
          return ch
        })
        .join('')
    }
    if (kind === 'cal') {
      return [...str]
        .map((ch) => {
          if (CAL_MAP[ch]) return CAL_MAP[ch]
          const c = ch.codePointAt(0)
          if (c >= 65 && c <= 90) return String.fromCodePoint(0x1d49c + (c - 65))
          return ch
        })
        .join('')
    }
    return str
  }

  function parseTeX(src, display) {
    let i = 0
    const len = src.length
    const skipWS = () => {
      while (i < len && /\s/.test(src[i])) i++
    }
    const readCmd = () => {
      i++ // skip '\'
      if (i >= len) return ''
      if (!/[a-zA-Z]/.test(src[i])) return src[i++]
      const s = i
      while (i < len && /[a-zA-Z]/.test(src[i])) i++
      return src.slice(s, i)
    }
    const readBracedText = () => {
      skipWS()
      if (src[i] !== '{') return i < len ? src[i++] : ''
      i++
      let depth = 1,
        out = ''
      while (i < len && depth > 0) {
        const ch = src[i++]
        if (ch === '\\' && i < len) {
          out += src[i++]
          continue
        }
        if (ch === '{') depth++
        else if (ch === '}') {
          depth--
          if (!depth) break
        }
        out += ch
      }
      return out
    }
    const readBracketRaw = () => {
      skipWS()
      if (src[i] !== '[') return null
      i++
      let depth = 1,
        out = ''
      while (i < len && depth > 0) {
        const ch = src[i++]
        if (ch === '[') depth++
        else if (ch === ']') {
          depth--
          if (!depth) break
        }
        out += ch
      }
      return out
    }
    const readDelim = () => {
      skipWS()
      if (i >= len) return ''
      if (src[i] === '\\') {
        const c = readCmd()
        return DELIMS['\\' + c] ?? DELIMS[c] ?? c
      }
      const ch = src[i++]
      return DELIMS[ch] ?? ch
    }

    function parseAtom(inDisplay) {
      skipWS()
      if (i >= len) return { html: '<mrow></mrow>' }
      const ch = src[i]
      if (ch === '{') {
        i++
        const inner = parseExpr(inDisplay, () => src[i] === '}')
        if (src[i] === '}') i++
        return { html: `<mrow>${inner}</mrow>` }
      }
      if (ch === '}' || ch === '&') return null
      if (ch === '\\') {
        const cmd = readCmd()
        if (!cmd) return { html: '<mrow></mrow>' }
        if (cmd === 'left') {
          const leftD = readDelim()
          const isRight = () =>
            src.startsWith('\\right', i) && !/[a-zA-Z]/.test(src[i + 6] || '')
          const body = parseExpr(inDisplay, isRight)
          let rightD = ''
          if (isRight()) {
            i += 6
            rightD = readDelim()
          }
          return {
            html: `<mrow>${leftD ? `<mo stretchy="true">${escHTML(leftD)}</mo>` : ''}${body}${rightD ? `<mo stretchy="true">${escHTML(rightD)}</mo>` : ''}</mrow>`,
          }
        }
        if (cmd === 'begin') {
          const env = readBracedText().trim()
          const endTag = `\\end{${env}}`
          const rows = []
          let cells = []
          while (i < len && !src.startsWith(endTag, i)) {
            const cell = parseExpr(false, () => {
              if (src.startsWith(endTag, i)) return true
              if (src[i] === '&') return true
              if (src.startsWith('\\\\', i)) return true
              return false
            })
            cells.push(`<mtd>${cell}</mtd>`)
            if (src[i] === '&') {
              i++
            } else if (src.startsWith('\\\\', i)) {
              i += 2
              readBracketRaw() // optional \\[4pt]
              skipWS()
              rows.push(`<mtr>${cells.join('')}</mtr>`)
              cells = []
            } else if (!src.startsWith(endTag, i) && i < len) {
              i++
            }
          }
          if (cells.length) rows.push(`<mtr>${cells.join('')}</mtr>`)
          if (src.startsWith(endTag, i)) i += endTag.length
          const table = `<mtable${env === 'cases' || env.startsWith('align') ? ' columnalign="left"' : ''}>${rows.join('')}</mtable>`
          const fences = {
            pmatrix: ['(', ')'],
            bmatrix: ['[', ']'],
            Bmatrix: ['{', '}'],
            vmatrix: ['|', '|'],
            Vmatrix: ['‖', '‖'],
            cases: ['{', ''],
          }[env]
          return {
            html: fences
              ? `<mrow><mo stretchy="true">${escHTML(fences[0])}</mo>${table}${fences[1] ? `<mo stretchy="true">${escHTML(fences[1])}</mo>` : ''}</mrow>`
              : table,
          }
        }
        if (cmd === 'frac' || cmd === 'dfrac' || cmd === 'tfrac' || cmd === 'cfrac') {
          const num = parseGroup(cmd === 'dfrac' ? true : cmd === 'tfrac' ? false : inDisplay)
          const den = parseGroup(cmd === 'dfrac' ? true : cmd === 'tfrac' ? false : inDisplay)
          const attr = cmd === 'dfrac' ? ' displaystyle="true"' : cmd === 'tfrac' ? ' displaystyle="false"' : ''
          return { html: `<mfrac${attr}>${num}${den}</mfrac>` }
        }
        if (cmd === 'binom') {
          const top = parseGroup(false)
          const bot = parseGroup(false)
          return {
            html: `<mrow><mo stretchy="true">(</mo><mfrac linethickness="0">${top}${bot}</mfrac><mo stretchy="true">)</mo></mrow>`,
          }
        }
        if (cmd === 'sqrt') {
          const deg = readBracketRaw()
          const rad = parseGroup(inDisplay)
          if (deg !== null) {
            return { html: `<mroot>${rad}<mrow>${texToInner(deg, false)}</mrow></mroot>` }
          }
          return { html: `<msqrt>${rad}</msqrt>` }
        }
        if (Object.hasOwn(ACCENTS, cmd)) {
          const base = parseGroup(inDisplay)
          const wide = cmd.startsWith('wide') || cmd.startsWith('over')
          return {
            html: `<mover accent="true">${base}<mo${wide ? ' stretchy="true"' : ''}>${escHTML(ACCENTS[cmd])}</mo></mover>`,
          }
        }
        if (cmd === 'underline') {
          const base = parseGroup(inDisplay)
          return { html: `<munder>${base}<mo stretchy="true">_</mo></munder>` }
        }
        if (cmd === 'overbrace' || cmd === 'underbrace') {
          const base = parseGroup(inDisplay)
          const tag = cmd === 'overbrace' ? 'mover' : 'munder'
          const glyph = cmd === 'overbrace' ? '⏞' : '⏟'
          return {
            html: `<${tag}>${base}<mo stretchy="true">${glyph}</mo></${tag}>`,
            underOver: true,
          }
        }
        if (cmd === 'overset' || cmd === 'underset') {
          const ann = parseGroup(false)
          const base = parseGroup(inDisplay)
          const tag = cmd === 'overset' ? 'mover' : 'munder'
          return { html: `<${tag}>${base}${ann}</${tag}>` }
        }
        if (cmd === 'text' || cmd === 'textrm' || cmd === 'mbox' || cmd === 'textbf') {
          const raw = readBracedText()
          return {
            html: `<mtext${cmd === 'textbf' ? ' style="font-weight:700"' : ''}>${escHTML(raw).replaceAll(' ', '&#160;')}</mtext>`,
          }
        }
        if (cmd === 'mathrm' || cmd === 'operatorname') {
          const raw = readBracedText()
          return { html: `<mi mathvariant="normal">${escHTML(raw)}</mi>` }
        }
        if (cmd === 'mathbf' || cmd === 'bm' || cmd === 'boldsymbol') {
          const raw = readBracedText()
          return { html: `<mi mathvariant="bold">${escHTML(raw)}</mi>` }
        }
        if (cmd === 'mathbb' || cmd === 'mathcal') {
          const raw = readBracedText()
          const mapped = mapVariant(raw, cmd === 'mathbb' ? 'bb' : 'cal')
          return { html: `<mi>${escHTML(mapped)}</mi>` }
        }
        if (cmd === 'ket') {
          const inner = parseGroup(inDisplay)
          return { html: `<mrow><mo stretchy="true">|</mo>${inner}<mo stretchy="true">⟩</mo></mrow>` }
        }
        if (cmd === 'bra') {
          const inner = parseGroup(inDisplay)
          return { html: `<mrow><mo stretchy="true">⟨</mo>${inner}<mo stretchy="true">|</mo></mrow>` }
        }
        if (cmd === 'braket') {
          const raw = readBracedText()
          const parts = raw.split('|').map((s) => texToInner(s, inDisplay))
          return {
            html: `<mrow><mo stretchy="true">⟨</mo>${parts.join('<mo stretchy="true">|</mo>')}<mo stretchy="true">⟩</mo></mrow>`,
          }
        }
        if (Object.hasOwn(SPACES, cmd)) {
          return { html: `<mspace width="${SPACES[cmd]}"/>` }
        }
        if (cmd === '{' || cmd === '}' || cmd === '%' || cmd === '$' || cmd === '#' || cmd === '_') {
          return { html: `<mo>${escHTML(cmd)}</mo>` }
        }
        if (cmd === '|') return { html: '<mo>‖</mo>' }
        if (cmd === 'langle' || cmd === 'rangle' || cmd === 'lfloor' || cmd === 'rfloor' || cmd === 'lceil' || cmd === 'rceil') {
          return { html: `<mo>${escHTML(DELIMS[cmd])}</mo>` }
        }
        if (Object.hasOwn(BIG_OPS, cmd)) {
          const isInt = cmd.includes('int')
          return {
            html: `<mo${inDisplay ? ' largeop="true"' : ''}>${BIG_OPS[cmd]}</mo>`,
            underOver: inDisplay && !isInt,
          }
        }
        if (LIMIT_FNS.has(cmd)) {
          return {
            html: `<mi mathvariant="normal">${escHTML(cmd)}</mi>`,
            underOver: inDisplay,
          }
        }
        if (NAMED_FNS.has(cmd)) {
          return { html: `<mi mathvariant="normal">${escHTML(cmd)}</mi>` }
        }
        if (Object.hasOwn(GREEK, cmd)) {
          const upper = cmd[0] >= 'A' && cmd[0] <= 'Z'
          return {
            html: `<mi${upper ? ' mathvariant="normal"' : ''}>${GREEK[cmd]}</mi>`,
          }
        }
        if (Object.hasOwn(OPS, cmd)) {
          return { html: `<mo>${escHTML(OPS[cmd])}</mo>` }
        }
        return { html: `<mi>${escHTML(cmd)}</mi>` }
      }
      if (/[0-9]/.test(ch)) {
        const s = i
        while (i < len && (/[0-9]/.test(src[i]) || (src[i] === '.' && /[0-9]/.test(src[i + 1] || '')))) i++
        return { html: `<mn>${src.slice(s, i)}</mn>` }
      }
      if (/[a-zA-Z]/.test(ch)) {
        i++
        return { html: `<mi>${ch}</mi>` }
      }
      i++
      if ('+-=*/<>(),[]|!;:?~'.includes(ch)) {
        return { html: `<mo>${escHTML(ch === '-' ? '−' : ch)}</mo>` }
      }
      return { html: `<mtext>${escHTML(ch)}</mtext>` }
    }

    function parseGroup(inDisplay) {
      const atom = parseAtom(inDisplay)
      return atom ? atom.html : '<mrow></mrow>'
    }

    function parseScripted(inDisplay) {
      const base = parseAtom(inDisplay)
      if (!base) return null
      let sub = null,
        sup = null,
        primes = ''
      let underOver = !!base.underOver
      while (i < len) {
        skipWS()
        if (src.startsWith('\\limits', i) && !/[a-zA-Z]/.test(src[i + 7] || '')) {
          i += 7
          underOver = true
          continue
        }
        if (src.startsWith('\\nolimits', i) && !/[a-zA-Z]/.test(src[i + 9] || '')) {
          i += 9
          underOver = false
          continue
        }
        if (src[i] === "'" && sup === null) {
          while (src[i] === "'") {
            primes += '′'
            i++
          }
          continue
        }
        if (src[i] === '_' && sub === null) {
          i++
          sub = parseGroup(false)
          continue
        }
        if (src[i] === '^' && sup === null) {
          i++
          sup = parseGroup(false)
          continue
        }
        break
      }
      if (primes) {
        const pNode = `<mo>${primes}</mo>`
        sup = sup ? `<mrow>${pNode}${sup}</mrow>` : pNode
      }
      if (sub && sup) {
        return underOver
          ? `<munderover>${base.html}${sub}${sup}</munderover>`
          : `<msubsup>${base.html}${sub}${sup}</msubsup>`
      }
      if (sub) return underOver ? `<munder>${base.html}${sub}</munder>` : `<msub>${base.html}${sub}</msub>`
      if (sup) return underOver ? `<mover>${base.html}${sup}</mover>` : `<msup>${base.html}${sup}</msup>`
      return base.html
    }

    function parseExpr(inDisplay, stopFn) {
      const parts = []
      while (i < len) {
        skipWS()
        if (i >= len || (stopFn && stopFn())) break
        if (src[i] === '_' || src[i] === '^') {
          const op = src[i++]
          const arg = parseGroup(false)
          parts.push(op === '_' ? `<msub><mrow></mrow>${arg}</msub>` : `<msup><mrow></mrow>${arg}</msup>`)
          continue
        }
        const item = parseScripted(inDisplay)
        if (item === null) break
        parts.push(item)
      }
      if (!parts.length) return '<mrow></mrow>'
      return parts.length === 1 ? parts[0] : `<mrow>${parts.join('')}</mrow>`
    }

    return parseExpr(display, null)
  }

  function texToInner(tex, display) {
    return parseTeX(String(tex ?? '').trim(), display)
  }

  function texToMathML(tex, display = false) {
    const raw = String(tex ?? '').trim()
    if (!raw) return ''
    try {
      const inner = texToInner(raw, display)
      return `<math xmlns="http://www.w3.org/1998/Math/MathML" display="${display ? 'block' : 'inline'}"${display ? ' class="shelf-math-block"' : ' class="shelf-math"'}>${inner}</math>`
    } catch {
      return `<code>${escHTML(raw)}</code>`
    }
  }

  const BLOCK_RE = /\$\$([\s\S]+?)\$\$|\\\[([\s\S]+?)\\\]/
  const INLINE_RE = /\\\(([^\n]+?)\\\)|(?<!\\)\$(?!\s)([^\n$]*?\S)\$(?!\d)/

  function hasBlockMath(text) {
    return typeof text === 'string' && BLOCK_RE.test(text)
  }

  function hasNoteMath(text) {
    return typeof text === 'string' && (BLOCK_RE.test(text) || INLINE_RE.test(text))
  }

  function renderNoteText(raw) {
    const str = String(raw ?? '')
    if (!str) return ''
    if (!str.includes('$') && !str.includes('\\(') && !str.includes('\\[')) {
      return escHTML(str)
    }
    let out = '',
      pos = 0
    const len = str.length
    while (pos < len) {
      if (str[pos] === '\\' && str[pos + 1] === '$') {
        out += '$'
        pos += 2
        continue
      }
      if (str.startsWith('$$', pos)) {
        const end = str.indexOf('$$', pos + 2)
        if (end > pos + 2) {
          const body = str.slice(pos + 2, end)
          if (body.trim()) {
            out += texToMathML(body, true)
            pos = end + 2
            continue
          }
        }
      }
      if (str.startsWith('\\[', pos)) {
        const end = str.indexOf('\\]', pos + 2)
        if (end > pos + 2) {
          const body = str.slice(pos + 2, end)
          if (body.trim()) {
            out += texToMathML(body, true)
            pos = end + 2
            continue
          }
        }
      }
      if (str.startsWith('\\(', pos)) {
        const end = str.indexOf('\\)', pos + 2)
        if (end > pos + 2 && !str.slice(pos + 2, end).includes('\n')) {
          const body = str.slice(pos + 2, end)
          if (body.trim()) {
            out += texToMathML(body, false)
            pos = end + 2
            continue
          }
        }
      }
      if (str[pos] === '$' && str[pos + 1] !== '$') {
        const lineEnd = str.indexOf('\n', pos + 1)
        const limit = lineEnd < 0 ? len : lineEnd
        let end = -1
        for (let k = pos + 1; k < limit; k++) {
          if (str[k] === '\\' && str[k + 1] === '$') {
            k++
            continue
          }
          if (str[k] === '$') {
            end = k
            break
          }
        }
        if (end > pos + 1) {
          const body = str.slice(pos + 1, end)
          const validOpen = !/\s/.test(body[0])
          const validClose = !/\s/.test(body.at(-1)) && !/[0-9]/.test(str[end + 1] || '')
          if (validOpen && validClose) {
            out += texToMathML(body, false)
            pos = end + 1
            continue
          }
        }
      }
      out += escHTML(str[pos])
      pos++
    }
    return out
  }

  window.texToMathML = texToMathML
  window.hasNoteMath = hasNoteMath
  window.hasBlockMath = hasBlockMath
  window.renderNoteText = renderNoteText
})()
