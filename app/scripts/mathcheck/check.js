// Renders every problem and solution in a bank through the app's own page (index.html:
// markdown-it + KaTeX) and lists what doesn't come out as math: KaTeX errors and LaTeX
// left as raw text. Usage: node check.js <problems.sqlite or .jsonl files...>
const fs = require("fs");
const path = require("path");
const { JSDOM } = require("jsdom");

const viewDir = path.join(__dirname, "../../Resources/MathView");
let html = fs.readFileSync(path.join(viewDir, "index.html"), "utf8");
html = html.replace(/<link[^>]*katex\.min\.css[^>]*>/, "");
html = html.replace(/<script src="([^"]+)"><\/script>/g, (m, src) =>
  "<script>" + fs.readFileSync(path.join(viewDir, src), "utf8").replace(/<\/script>/g, "<\\/script>") + "</script>");
html = html.replace("<script>", "<script>window.ResizeObserver = class { observe() {} };</script><script>");
const dom = new JSDOM(html, { runScripts: "dangerously" });
const w = dom.window;

function load(file) {
  if (file.endsWith(".jsonl")) {
    return fs.readFileSync(file, "utf8").split("\n").filter(Boolean).map((l) => JSON.parse(l)).map((it) => ({
      id: it.id, statement: it.statement, choices: it.choices || {}, solutions: (it.solutions || []).map((s) => s.body),
    }));
  }
  const { execFileSync } = require("child_process");
  const rows = JSON.parse(execFileSync("sqlite3", ["-json", file,
    "SELECT p.id, p.statement, p.choices, (SELECT json_group_array(body) FROM solution s WHERE s.problem_id = p.id) AS sols FROM problem p"],
    { maxBuffer: 1 << 30 }).toString() || "[]");
  return rows.map((r) => ({ id: r.id, statement: r.statement, choices: JSON.parse(r.choices || "{}"), solutions: JSON.parse(r.sols || "[]") }));
}

const RAW = /\\(frac|dfrac|sqrt|cdot|times|le|ge|leq|geq|neq|angle|triangle|pi|theta|alpha|beta|sum|prod|int|left|right|begin|end|text|mathrm|mathbf|overline|binom|lfloor|rfloor|equiv|pmod|circ|infty|ldots|cdots|qquad|quad|textbf|boxed|in|cap|cup|subseteq|log|sin|cos|tan)\b/;
const problems = [];
const tally = {};
const failures = [];  // for JSON_OUT: every (problem, part) that didn't render
function note(kind, id, where, sample) {
  const [head, ...more] = sample.split("\n      source: ");
  (tally[kind] = tally[kind] || []).push(`${id} [${where}] ${head.replace(/\s+/g, " ").slice(0, 160)}`
    + (more.length ? "\n      source: " + more.join("") : ""));
  failures.push({ id, where, kind });
}

for (const file of process.argv.slice(2)) problems.push(...load(file));
// SOURCE=1: show the raw source around each raw-LaTeX spot, to see why it wasn't read as math.
function context(src, t) {
  if (!process.env.SOURCE) return "";
  const probe = t.trim().slice(0, 20);
  let i = src.indexOf(probe);
  if (i < 0) i = src.search(RAW);
  return "\n      source: " + JSON.stringify(src.slice(Math.max(0, i - 160), i + 200));
}

for (const p of problems) {
  const hasChoices = Object.keys(p.choices).length > 0;
  const parts = [["statement", hasChoices ? w.stripChoiceLine(p.statement) : p.statement],
                 ...Object.entries(p.choices).map(([k, v]) => [`choice ${k}`, w.choiceMarkdown(v)]),
                 ...p.solutions.map((s, i) => [`solution ${i + 1}`, s])];
  for (const [where, src] of parts) {
    const div = w.document.createElement("div");
    div.innerHTML = w.renderMarkdown(src);
    w.typeset(div);
    div.querySelectorAll(".katex-error").forEach((e) => note("KaTeX error", p.id, where, (e.getAttribute("title") || "") + " :: " + e.textContent));
    // Text outside rendered math that still looks like LaTeX.
    const walker = w.document.createTreeWalker(div, w.NodeFilter.SHOW_TEXT);
    let n;
    while ((n = walker.nextNode())) {
      if (n.parentElement.closest(".katex, .katex-error, code, pre")) continue;
      const t = n.textContent;
      if (t.includes("@@MATH")) note("placeholder leaked", p.id, where, t);
      else if (RAW.test(t)) note("raw LaTeX outside math", p.id, where, t + context(src, t));
      else if (/\$/.test(t) && /\$[^$]*[\\^_{}]/.test(t)) note("unmatched $", p.id, where, t);
    }
  }
}
if (process.env.JSON_OUT) fs.writeFileSync(process.env.JSON_OUT, JSON.stringify(failures));
console.log(`${problems.length} problems checked`);
for (const [k, v] of Object.entries(tally)) {
  console.log(`\n== ${k}: ${v.length}`);
  v.slice(0, Number(process.env.SHOW || 25)).forEach((x) => console.log("  " + x));
}
