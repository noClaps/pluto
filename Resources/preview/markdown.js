"use strict"
// Tags and attributes that GitHub also lets through. Everything else in a document's own HTML is dropped.
const TAGS = new Set(
  "a abbr b bdo blockquote br caption cite code col colgroup dd del details dfn div dl dt em figcaption figure h1 h2 h3 h4 h5 h6 hr i img input ins kbd li mark ol p picture pre q rp rt ruby s samp section small source span strike strong sub summary sup table tbody td tfoot th thead time tr tt ul var wbr".split(
    " ",
  ),
)
const GONE = new Set(
  "script style iframe object embed template noscript title textarea select button form svg math link meta base video audio".split(
    " ",
  ),
)
const ATTRIBUTES = new Set(
  "href src srcset media alt title id class align valign width height colspan rowspan start type checked disabled open dir lang name datetime data-sourcepos data-math-style data-footnote-ref data-footnote-backref aria-label scope reversed value".split(
    " ",
  ),
)
const page = document.getElementById("page"),
  post = (m) => webkit.messageHandlers.pluto.postMessage(m)
let state = { base: "", root: "", remote: false, colours: {}, captions: {} },
  marks = null,
  drawn = new Map(),
  count = 0

function clean(root) {
  for (const e of [...root.querySelectorAll("*")]) {
    const t = e.localName
    if (GONE.has(t)) {
      e.remove()
      continue
    }
    if (!TAGS.has(t) || (t === "input" && e.getAttribute("type") !== "checkbox")) {
      e.replaceWith(...e.childNodes)
      continue
    }
    for (const a of [...e.attributes]) if (!ATTRIBUTES.has(a.name)) e.removeAttribute(a.name)
    if (t === "input") e.disabled = true
    // The page's own names must stay its own.
    if (e.id === "page") e.removeAttribute("id")
  }
}
/// Where an address leads: a web page, or a file next to the document.
function image(src) {
  if (/^data:image\//i.test(src)) return src
  if (/^(https?:)?\/\//i.test(src)) return state.remote ? src.replace(/^(http:)?\/\//i, "https://") : null
  if (/^[a-z][a-z0-9+.-]*:/i.test(src)) return null
  let path = src.split(/[?#]/)[0]
  try {
    path = decodeURIComponent(path)
  } catch {}
  path = path.startsWith("/") ? state.root + path : state.base + "/" + path
  return "pluto-preview://file" + path.split("/").map(encodeURIComponent).join("/")
}
function finish(root) {
  for (const s of root.querySelectorAll("source"))
    s.srcset = image((s.getAttribute("srcset") || "").trim().split(/\s/)[0]) || ""
  for (const i of root.querySelectorAll("img")) {
    const src = i.getAttribute("src") || "",
      to = image(src)
    i.removeAttribute("srcset")
    i.loading = "eager"
    if (to) {
      i.src = to
      continue
    }
    const b = document.createElement("span")
    b.className = "blocked"
    b.textContent = (i.alt || "Image") + " — trust this project to load images from the web"
    b.title = src
    i.replaceWith(b)
  }
  for (const m of root.querySelectorAll("[data-math-style]")) {
    const tex = m.textContent,
      block = m.closest("pre") || m,
      to = document.createElement(m.dataset.mathStyle === "display" ? "div" : "span")
    try {
      katex.render(tex, to, {
        displayMode: m.dataset.mathStyle === "display",
        throwOnError: true,
        trust: false,
        strict: "ignore",
      })
    } catch (e) {
      to.className = "wrong"
      to.textContent = tex
      to.title = String(e.message || e)
    }
    if (block.dataset.sourcepos) to.dataset.sourcepos = block.dataset.sourcepos
    block.replaceWith(to)
  }
  for (const c of root.querySelectorAll("pre > code[class^=language-]")) {
    const lang = c.className.slice(9).split(/[ ,{]/)[0],
      text = c.textContent
    if (lang === "mermaid") {
      const d = document.createElement("div")
      d.className = "mermaid"
      d.dataset.sourcepos = c.parentNode.dataset.sourcepos || ""
      d.source = text
      c.parentNode.replaceWith(d)
      draw(d)
      continue
    }
    const html = state.colours[lang + "\n" + text]
    if (html) c.innerHTML = html
  }
  for (const p of root.querySelectorAll("p[data-sourcepos]")) {
    const html = state.captions[p.dataset.sourcepos],
      one = p.querySelector("img, .blocked")
    if (html === undefined || !one) continue
    const s = document.createElement("span")
    s.className = "caption"
    s.innerHTML = html
    clean(s)
    s.querySelectorAll("img").forEach((i) => i.remove())
    mathIn(s)
    p.classList.add("alone")
    p.append(s)
  }
  for (const e of root.querySelectorAll("[data-sourcepos]")) {
    const m = /^(\d+):\d+-(\d+)/.exec(e.dataset.sourcepos)
    e.removeAttribute("data-sourcepos")
    if (m) {
      e.line = +m[1] - 1
      e.end = +m[2]
    }
  }
}
function mathIn(s) {
  for (const m of s.querySelectorAll("[data-math-style]"))
    try {
      katex.render(m.textContent, m, { throwOnError: true, trust: false, strict: "ignore" })
    } catch {}
}

// Mermaid is large, so it is only read for a document that has a diagram.
let loading = null
const dark = matchMedia("(prefers-color-scheme: dark)")
function mermaidReady() {
  return (loading ||= new Promise((ok, no) => {
    const s = document.createElement("script")
    s.src = "../mermaid/mermaid.min.js"
    s.onload = ok
    s.onerror = no
    document.head.append(s)
  }))
}
let line = Promise.resolve()
function draw(d) {
  const key = dark.matches + d.source
  if (drawn.has(key)) {
    d.innerHTML = drawn.get(key)
    return
  }
  // One at a time: Mermaid keeps its settings in one place.
  line = line
    .then(async () => {
      await mermaidReady()
      if (dark.matches + d.source !== key) return
      mermaid.initialize({
        startOnLoad: false,
        securityLevel: "strict",
        theme: dark.matches ? "dark" : "default",
        fontFamily: "-apple-system, system-ui, sans-serif",
      })
      const id = "mermaid-" + ++count
      try {
        const { svg } = await mermaid.render(id, d.source)
        drawn.set(key, svg)
        if (drawn.size > 60) drawn.delete(drawn.keys().next().value)
        d.innerHTML = svg
        d.dataset.good = "1"
      } catch (e) {
        document.getElementById("d" + id)?.remove()
        d.textContent = ""
        const w = document.createElement("div")
        w.className = "wrong"
        w.textContent = String(e.message || e)
        d.append(w)
      }
      marks = null
    })
    .catch(() => {})
}
dark.addEventListener("change", () => document.querySelectorAll(".mermaid").forEach(draw))

let last = []
/// Shows new HTML, leaving every block that did not change alone, so nothing flickers.
function update(html, s) {
  state = s
  const next = new DOMParser().parseFromString(html, "text/html").body
  clean(next)
  for (const n of [...next.childNodes])
    if (n.nodeType !== 1) {
      if (n.nodeType === 3 && n.data.trim()) {
        const p = document.createElement("p")
        n.replaceWith(p)
        p.append(n)
      } else n.remove()
    }
  const key = (e) =>
    e.outerHTML.replace(/ data-sourcepos="[^"]*"/g, "") +
    "\n" +
    s.remote +
    s.base +
    JSON.stringify((e.dataset.sourcepos && s.captions[e.dataset.sourcepos]) || "")
  const blocks = [...next.children].map((e) => ({
    e,
    key: key(e),
    line: +(e.dataset.sourcepos || "0").split(":")[0] - 1,
  }))
  let a = 0
  while (a < last.length && a < blocks.length && last[a].key === blocks[a].key) a++
  let z = 0
  while (
    z < last.length - a &&
    z < blocks.length - a &&
    last[last.length - 1 - z].key === blocks[blocks.length - 1 - z].key
  )
    z++
  const keep = (o, n) => {
    const d = n.line - o.line
    if (d)
      for (const x of [o.e, ...o.e.querySelectorAll("*")])
        if (x.line !== undefined) {
          x.line += d
          x.end += d
        }
    n.e = o.e
  }
  for (let i = 0; i < a; i++) keep(last[i], blocks[i])
  for (let i = 1; i <= z; i++) keep(last[last.length - i], blocks[blocks.length - i])
  for (const o of last.slice(a, last.length - z)) o.e.remove()
  const holder = document.createElement("div")
  holder.append(...blocks.slice(a, blocks.length - z).map((b) => b.e))
  // Math and diagrams replace their block, so the block is looked up again by position.
  const before = z ? blocks[blocks.length - z].e : null
  finish(holder)
  const made = [...holder.children]
  made.forEach((e, i) => (blocks[a + i].e = e))
  for (const e of made) page.insertBefore(e, before)
  last = blocks
  marks = null
}

// Scrolling follows the editor and leads it, by source line.
function positions() {
  if (marks) return marks
  const out = [[0, 0]]
  for (const e of page.querySelectorAll("*"))
    if (e.line !== undefined && !e.closest("td, th, li p, .footnotes")) {
      const y = e.getBoundingClientRect().top + scrollY - 24,
        l = out[out.length - 1]
      if (e.line > l[0] && y >= l[1]) out.push([e.line, y])
    }
  const end = last.length && last[last.length - 1].e
  if (end) {
    const l = out[out.length - 1],
      y = end.getBoundingClientRect().bottom + scrollY - 24,
      n = Math.max(...last.map((b) => b.e.end || 0))
    if (n > l[0] && y >= l[1]) out.push([n, y])
  }
  return (marks = out)
}
function between(p, v, from, to) {
  let i = p.findIndex((m) => m[from] > v)
  if (i < 0) return p[p.length - 1][to]
  if (i === 0) return p[0][to]
  const [a, b] = [p[i - 1], p[i]]
  return a[to] + ((b[to] - a[to]) * (v - a[from])) / (b[from] - a[from] || 1)
}
let mine = 0
function goTo(l) {
  scrollTo(0, between(positions(), l, 0, 1))
}
for (const e of ["wheel", "keydown", "mousedown"]) addEventListener(e, () => (mine = Date.now()), { passive: true })
addEventListener(
  "scroll",
  () => {
    if (Date.now() - mine < 700) {
      mine = Date.now()
      post({ line: between(positions(), scrollY, 1, 0) })
    }
  },
  { passive: true },
)
addEventListener("resize", () => (marks = null))
new ResizeObserver(() => (marks = null)).observe(page)

addEventListener("click", (e) => {
  const a = e.target.closest && e.target.closest("a[href]")
  if (!a) return
  e.preventDefault()
  const h = a.getAttribute("href")
  if (h.startsWith("#")) {
    let n = h.slice(1)
    try {
      n = decodeURIComponent(n)
    } catch {}
    const t = document.getElementById(n) || document.getElementById(n.toLowerCase())
    if (t) {
      mine = Date.now()
      t.scrollIntoView()
    }
    return
  }
  post({ link: h })
})
addEventListener("auxclick", (e) => e.preventDefault())
