// Turns the snippets of Obsidian's latex-suite plugin into Pluto's format.
// bun scripts/convert-latex-suite.ts <plugin's data.json> <output snippets.json>
import { readFileSync, writeFileSync } from "node:fs"
import vm from "node:vm"

type Snippet = {
  trigger: string | RegExp
  replacement: string | Function
  options: string
  priority?: number
  description?: string
  excludedMacros?: string[]
}
const [input, output] = process.argv.slice(2)
const data = JSON.parse(readFileSync(input, "utf8"))
// Alone, without files, network or anything else of this script.
const list: Snippet[] = vm.runInNewContext(
  data.snippets.replace(/export\s+default/, "globalThis.result =") + "\n;result",
  {},
)
const variables: Record<string, string> =
  typeof data.snippetVariables === "string"
    ? vm.runInNewContext(
        "(" +
          data.snippetVariables
            .replace(/export\s+default/, "")
            .trim()
            .replace(/;$/, "") +
          ")",
        {},
      )
    : data.snippetVariables
const fill = (s: string) =>
  Object.entries(variables).reduce((s, [k, v]) => s.replaceAll(k.startsWith("$") ? k : "${" + k + "}", `(?:${v})`), s)

/// $0 is their first stop and Pluto's last, so numbers move up by one. An empty last stop becomes the end.
function body(s: string): string {
  const stops = [...s.matchAll(/\$(\d+)|\$\{(\d+):/g)].map((m) => +(m[1] ?? m[2])),
    last = Math.max(...stops)
  const isEnd = stops.filter((n) => n === last).length === 1 && s.includes("$" + last)
  const escape = (t: string) => t.replace(/[\\$]/g, "\\$&")
  let out = "",
    i = 0
  for (const m of s.matchAll(/\[\[(\d+)\]\]|\$\{VISUAL\}|\$(\d+)|\$\{(\d+):([^}]*)\}/g)) {
    out += escape(s.slice(i, m.index))
    i = m.index! + m[0].length
    out += m[1]
      ? `\${MATCH_${+m[1] + 1}}`
      : m[2]
        ? isEnd && +m[2] === last
          ? "$0"
          : `\${${+m[2] + 1}}`
        : m[3]
          ? `\${${+m[3] + 1}:${escape(m[4])}}`
          : "$TM_SELECTED_TEXT"
  }
  return out + escape(s.slice(i))
}

const result: Record<string, object> = {},
  left: string[] = []
function add(name: string, s: object) {
  let n = name,
    i = 2
  while (n in result) n = `${name} ${i++}`
  result[n] = s
}
/// The ones written as code, said without it.
const byHand: Record<string, () => void> = {
  "Auto letter subscript for variables and greek letters, add space after other macros": () => {
    add("Subscript", {
      prefix: "(?<![A-Za-z\\\\])([A-Za-z]+)(\\d)",
      body: "${MATCH_1}_{${MATCH_2}}",
      auto: true,
      math: true,
      regex: true,
      priority: -1,
    })
    add("Subscript of a Greek letter", {
      prefix: fill("\\\\(${GREEK})(\\d)"),
      body: "\\\\${MATCH_1}_{${MATCH_2}}",
      auto: true,
      math: true,
      regex: true,
      priority: -1,
    })
    add("Space between command and number", {
      prefix: "\\\\([A-Za-z]+)(\\d)",
      body: "\\\\${MATCH_1} ${MATCH_2}",
      auto: true,
      math: true,
      regex: true,
      priority: -2,
    })
  },
  "N x N identity matrix": () => {
    for (let n = 1; n < 10; n++) {
      const rows = Array.from({ length: n }, (_, j) =>
        Array.from({ length: n }, (_, i) => +(i === j)).join(" & "),
      ).join(" \\\\\\\\\n")
      add(`iden${n}`, {
        prefix: `iden${n}`,
        body: `\\\\begin{pmatrix}\n${rows}\n\\\\end{pmatrix}`,
        auto: true,
        math: true,
        description: `${n} × ${n} identity matrix`,
      })
    }
  },
  "Display math when in a list": () =>
    add("Display math in a list", {
      prefix: "^([ \\t]*>*)(\\d+[.)]|[-*+])([ \\t]+)(.*)dm",
      body: "${MATCH_1}${MATCH_2}${MATCH_3}${MATCH_4}\n${MATCH_2/./ /g}${MATCH_3}\\$\\$\n${MATCH_2/./ /g}${MATCH_3}$0\n${MATCH_2/./ /g}${MATCH_3}\\$\\$",
      auto: true,
      math: false,
      regex: true,
      priority: 2,
    }),
  "Disable snippets while typing macros": () => {}, // Pluto does this itself
  "Insert space after macros if not part of another macro": () => {}, // and this
}

for (const s of list) {
  const o = s.options,
    isRegex = typeof s.trigger !== "string" || o.includes("r"),
    name =
      s.description ??
      (typeof s.trigger === "string" && !isRegex
        ? s.trigger
        : ((s.replacement as string).trim?.().split("\n")[0] ?? "Snippet"))
  if (typeof s.replacement !== "string") {
    const f = byHand[s.description ?? ""]
    f ? f() : left.push(name)
    continue
  }
  if (o.includes("T")) {
    left.push(`${s.trigger} (for places Pluto has no word for)`)
    continue
  }
  let prefix = typeof s.trigger === "string" ? s.trigger : s.trigger.source,
    text = s.replacement,
    math: boolean | string | undefined = o.includes("m")
      ? true
      : o.includes("n")
        ? "inline"
        : o.includes("M")
          ? "display"
          : o.includes("t")
            ? false
            : undefined
  if (isRegex) {
    prefix = fill(prefix)
      .replace(/(?<!\\)\{(?!\d+(,\d*)?\})/g, "\\{")
      .replace(/(?<!\\)(?<!\{\d+(?:,\d*)?)\}/g, "\\}") // JavaScript lets these stand for themselves, macOS does not
    // Pluto looks at one line at a time, so a line's start is ^.
    if (prefix === "(\\n|^)[ \\t]*(?:> ?)*[ \\t]*dm") prefix = "^([ \\t]*(?:> ?)*[ \\t]*)dm"
    if (prefix.startsWith("\\n")) {
      prefix = "^" + prefix.slice(2)
      text = text.replace(/^\n/, "")
      math = "display"
    }
  }
  const out: Record<string, unknown> = { prefix, body: body(text) }
  if (o.includes("A") || o.includes("v")) out.auto = true
  if (math !== undefined) out.math = math
  if (isRegex) out.regex = true
  if (o.includes("w")) out.word = true
  if (s.priority) out.priority = s.priority
  if (s.description) out.description = s.description
  add(name, out)
}
writeFileSync(output, JSON.stringify(result, null, 2) + "\n")
console.log(`${Object.keys(result).length} snippets written`)
for (const l of left) console.log("left out: " + l)
