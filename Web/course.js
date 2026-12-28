'use strict'
// Bind only host-owned controls to the sanitized workbook. Never run workbook JS.
function materialCourse(d) {
  const q = (s) => d.querySelector(s), all = (s) => [...d.querySelectorAll(s)]
  const find = q('#wrap > #side input#find'), chapter = q('main #bar select#chapter')
  const toggle = q('#bar button#toggle'), empty = q('main #empty')
  const reset = empty?.querySelector('button') // DOMPurify strips the clobbering id "clear".
  const sections = all('main > section[data-ch]'), groups = all('#side nav details.group')
  const items = all('main > section[data-ch] > article'), links = all('#side nav a[href^="#"]')
  const modes = all('#bar button[data-mode]')
  if (!find || !chapter || !toggle || !empty || !reset || !items.length ||
      groups.length !== sections.length || links.length !== items.length ||
      !modes.some(b=>b.dataset.mode==='2') || !modes.some(b=>b.dataset.mode==='3')) return null
  const byId=new Map(links.map(a=>[a.getAttribute('href').slice(1),a]))
  if(byId.size!==items.length || items.some(a=>!byId.has(a.id) || !/^[012]$/.test(a.dataset.kind) || !/^[01]$/.test(a.dataset.hw)))return null
  const norm = s=>s.toLowerCase().replace(/\s/g,'').replaceAll('粘','黏')
  const rows=items.map(a=>({a,link:byId.get(a.id),solution:a.querySelector('details.sol'),
    text:norm([a.textContent,a.dataset.g,byId.get(a.id).textContent,'第'+Number(a.dataset.no)+'题'].join(' '))}))
  const topics=all('#side .topic'), count=q('#side #count')
  let mode=2, frame
  const w=d.defaultView
  function fit(){
    frame=null
    const equations=all('main article:not([hidden]) .sol[open] .eq')
    for(const eq of equations)eq.style.fontSize=''
    const sizes=[]
    for(const eq of equations){
      const width=eq.clientWidth
      if(!width)continue
      const natural=Math.max(eq.scrollWidth,...[...eq.children].map(c=>c.firstElementChild?.scrollWidth||0))
      if(natural>width+1)sizes.push([eq,Math.max(12,parseFloat(w.getComputedStyle(eq).fontSize)*(width-5)/natural)])
    }
    for(const [eq,size] of sizes)eq.style.fontSize=size+'px'
  }
  function resize(){frame??=w.requestAnimationFrame(fit)}
  function update(){
    const label=rows.some(r=>!r.a.hidden && r.solution?.open)?'收起解答':'展开解答'
    if(toggle.textContent!==label)toggle.textContent=label
    resize()
  }
  function filter(){
    const word=norm(find.value)
    let total=0
    for(const {a,link,text} of rows){
      const visible=(mode===2 || (mode===3 ? a.dataset.hw==='1' : +a.dataset.kind===mode)) &&
        (chapter.value==='0'||a.parentElement.dataset.ch===chapter.value) && text.includes(word)
      link.hidden=a.hidden=!visible
      if(visible)total++
    }
    sections.forEach((section,i)=>{
      const n=section.querySelectorAll(':scope > article:not([hidden])').length
      groups[i].hidden=section.hidden=!n
      const small=section.querySelector('h2 small')
      if(small)small.textContent=n+' 题'
      if(word||chapter.value!=='0')groups[i].open=true
    })
    for(const head of topics){
      let next=head.nextElementSibling
      while(next?.matches('a[hidden]'))next=next.nextElementSibling
      head.hidden=!next?.matches('a')
    }
    for(const b of modes){const active=+b.dataset.mode===mode;b.classList.toggle('active',active);b.setAttribute('aria-pressed',String(active))}
    if(count)count.textContent=total+' 题'
    empty.hidden=!!total
    update()
    w.scrollTo(0,0)
  }
  function set(state){
    mode=modes.some(b=>+b.dataset.mode===state.mode)?state.mode:2
    chapter.value=state.chapter
    if(!chapter.value)chapter.value='0'
    find.value=state.find||''
    filter()
  }
  for(const b of modes)b.onclick=()=>set({mode:+b.dataset.mode,chapter:chapter.value})
  chapter.onchange=()=>set({mode,chapter:chapter.value})
  find.oninput=filter
  reset.onclick=()=>set({mode:2,chapter:'0'})
  toggle.onclick=()=>{
    const open=toggle.textContent==='展开解答'
    for(const {a,solution} of rows)if(!a.hidden && solution)solution.open=open
    update()
  }
  for(const link of links)link.onclick=()=>{for(const a of links)a.classList.toggle('here',link===a)}
  d.addEventListener('toggle',e=>{if(e.target.matches('.sol'))update()},true)
  w.addEventListener('resize',resize)
  d.fonts.ready.then(resize)
  filter()
  return {get:()=>({mode,chapter:chapter.value,find:find.value}),set,update,fit}
}
