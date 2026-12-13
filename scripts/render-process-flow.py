#!/usr/bin/env python3
"""Renders the README's process animation and the step-through page from one list of steps.

  python3 scripts/render-process-flow.py

writes docs/images/process-flow.svg (auto-plays on GitHub, CSS only, no script)
and docs/process/index.html (Prev / Next / Play, arrow keys; served by GitHub Pages).
Edit STEPS, run it again, and commit both files.
"""
import html
import pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent

# (title, subtitle, caption, where in the repo)
STEPS = [
    ("ESP32 board", "DHT11 + servo",
     "The board reads 41 C. Its own motor starts turning within about 5 s, decided on the board, so it works offline too.",
     "firmware/patient-monitor/"),
    ("AWS IoT Core", "mutual TLS",
     "The reading goes to AWS IoT Core over mutual TLS, with a certificate that lives only on the board.",
     "firmware/libraries/CloudAgenticDevice/"),
    ("patient-vitals", "Lambda",
     "The patient-vitals Lambda stores every reading in DynamoDB and S3, and flags the one that crossed 40 C.",
     "lambda/patient-vitals/"),
    ("Salesforce Case", "Care_Team_Queue",
     "Salesforce saves the flagged reading and opens one Case for the device in the care team's queue.",
     "force-app/main/default/classes/RoomTemperatureCaseService.cls"),
    ("Ward board", "queue indicator",
     "The queue depth goes back to AWS over a SigV4-signed call, and the ward board starts spinning.",
     "lambda/queue-relay/"),
    ("Patient Care Agent", "Agentforce",
     "A nurse asks the Patient Care Agent what the device reports. It reads the device through its actions.",
     "force-app/main/default/aiAuthoringBundles/"),
    ("SOP search", "Bedrock Titan V2",
     "Asked what to do, the agent finds the ward procedure with Bedrock embeddings and cites its SOP ID.",
     "lambda/procedure-search/"),
    ("Escalate + measure", "Case, dashboard",
     "After the nurse confirms, the agent escalates. The Business Value dashboard measures response time and cost.",
     "force-app/main/default/dashboards/"),
]

STEP_SECONDS = 3
W, H = 960, 420
BOX_W, BOX_H = 190, 86
# A snake: left to right on top, right to left below.
XS = [40, 270, 500, 730]
POS = [(x, 50) for x in XS] + [(x, 210) for x in reversed(XS)]


def arrow(i):
    """Path from node i to node i + 1."""
    (x1, y1), (x2, y2) = POS[i], POS[i + 1]
    if y1 == y2:
        if x2 > x1:
            return f"M{x1 + BOX_W} {y1 + BOX_H / 2} H{x2 - 8}"
        return f"M{x1} {y1 + BOX_H / 2} H{x2 + BOX_W + 8}"
    return f"M{x1 + BOX_W / 2} {y1 + BOX_H} V{y2 - 8}"


def nodes_svg(extra_class=""):
    out = []
    for i, (title, sub, _, _) in enumerate(STEPS):
        x, y = POS[i]
        out.append(
            f'<g class="node n{i}{extra_class}">'
            f'<rect x="{x}" y="{y}" width="{BOX_W}" height="{BOX_H}" rx="12"/>'
            f'<rect class="hi" x="{x}" y="{y}" width="{BOX_W}" height="{BOX_H}" rx="12"/>'
            f'<text class="num" x="{x + 16}" y="{y + 26}">{i + 1}</text>'
            f'<text class="t" x="{x + BOX_W / 2}" y="{y + 42}">{html.escape(title)}</text>'
            f'<text class="s" x="{x + BOX_W / 2}" y="{y + 64}">{html.escape(sub)}</text></g>')
    for i in range(len(STEPS) - 1):
        out.append(f'<path class="edge" d="{arrow(i)}" marker-end="url(#arrow)"/>'
                   f'<path class="eh e{i}" d="{arrow(i)}" marker-end="url(#arrowon)"/>')
    return "\n".join(out)


BASE_CSS = """
.bg{fill:#ffffff;stroke:#d0d7de}
.node rect{fill:#f6f8fa;stroke:#8c959f;stroke-width:1.5}
.node text{font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;fill:#1f2328}
.node .t{font-size:16px;font-weight:600;text-anchor:middle}
.node .s{font-size:13px;fill:#59636e;text-anchor:middle}
.node .num{font-size:13px;font-weight:700;fill:#59636e}
.edge{fill:none;stroke:#8c959f;stroke-width:2}
#arrow path{fill:#8c959f}
.node .hi{fill:#0969da;fill-opacity:.12;stroke:#0969da;stroke-width:3;opacity:0}
.eh{fill:none;stroke:#0969da;stroke-width:3;opacity:0}
#arrowon path{fill:#0969da}
.on .hi,.eh.on{opacity:1}
.cap{font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;font-size:16px;fill:#1f2328}
.cap .k{font-weight:700;fill:#0969da}
.title{font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif;font-size:13px;fill:#59636e;letter-spacing:.08em}
"""

# The docs site is light only (Vitaly, Dec 13): no dark-mode CSS, even when the OS is dark.


DEFS = ('<defs><marker id="arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" '
        'orient="auto-start-reverse"><path d="M0 0L10 5L0 10z"/></marker>'
        '<marker id="arrowon" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" '
        'orient="auto-start-reverse"><path d="M0 0L10 5L0 10z"/></marker></defs>')


def wrap(text, width=96):
    lines, line = [], ""
    for word in text.split():
        if len(line) + len(word) + 1 > width:
            lines.append(line)
            line = word
        else:
            line = f"{line} {word}".strip()
    return lines + [line]


def render_svg():
    n = len(STEPS)
    total = n * STEP_SECONDS
    share = 100 / n
    css = BASE_CSS + f"""
@keyframes cap{{0%,{share - 0.01:.2f}%{{opacity:1}}{share:.2f}%,100%{{opacity:0}}}}
.c,.hi,.eh{{animation:cap {total}s linear infinite}}
"""
    for i in range(n):
        css += f".n{i} .hi,.c{i}{{animation-delay:{i * STEP_SECONDS - total}s}}\n"
        if i < n - 1:
            # The arrow lights up with the step it leads into. Negative delays
            # start every element mid-cycle, so nothing shows before its turn.
            css += f".e{i}{{animation-delay:{(i + 1) * STEP_SECONDS - total}s}}\n"
    caps = []
    for i, (_, _, caption, where) in enumerate(STEPS):
        lines = wrap(caption)
        tspans = "".join(
            f'<tspan x="40" dy="{0 if j == 0 else 22}">{html.escape(l)}</tspan>' for j, l in enumerate(lines))
        caps.append(
            f'<g class="c c{i}"><text class="cap" x="40" y="342"><tspan class="k">Step {i + 1} of {n}</tspan>'
            f'<tspan dx="10">{html.escape(where)}</tspan></text>'
            f'<text class="cap" x="40" y="370">{tspans}</text></g>')
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="{W}" height="{H}" '
           f'role="img" aria-label="How a high temperature reading becomes a Case, a spinning ward board and an agent answer">'
           f'<title>Cloud-Agentic-IoT: from a warm sensor to an agent answer</title>'
           f'<style>{css}</style>{DEFS}'
           f'<rect class="bg" x="0.5" y="0.5" width="{W - 1}" height="{H - 1}" rx="14"/>'
           f'<text class="title" x="40" y="32">FROM A WARM SENSOR TO AN AGENT ANSWER</text>'
           f'{nodes_svg()}<line x1="40" x2="{W - 40}" y1="315" y2="315" stroke="#d0d7de"/>'
           f'{"".join(caps)}</svg>\n')
    out = ROOT / "docs/images/process-flow.svg"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(svg)
    return out


def render_html():
    import json
    steps = json.dumps([{"title": t, "caption": c, "where": w} for t, _, c, w in STEPS])
    svg = (f'<svg viewBox="0 0 {W} 310" role="img" aria-label="Process diagram">{DEFS}'
           f'<rect class="bg" x="0.5" y="0.5" width="{W - 1}" height="309" rx="14"/>'
           f'<text class="title" x="40" y="32">FROM A WARM SENSOR TO AN AGENT ANSWER</text>{nodes_svg()}</svg>')
    page = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Cloud-Agentic-IoT process</title>
<style>
:root{{color-scheme:light;--bg:#ffffff;--fg:#1f2328;--muted:#59636e;--accent:#0969da;--line:#d0d7de;--btn:#f6f8fa}}
body{{margin:0;background:var(--bg);color:var(--fg);font-family:-apple-system,Segoe UI,Helvetica,Arial,sans-serif}}
main{{max-width:1000px;margin:0 auto;padding:24px 16px}}
h1{{font-size:22px;margin:0 0 4px}} p.lead{{color:var(--muted);margin:0 0 16px}}
svg{{width:100%;height:auto;display:block}}
{BASE_CSS}
.hi,.eh{{transition:opacity .3s}}
.node{{cursor:pointer}}
.panel{{border:1px solid var(--line);border-radius:12px;padding:16px;margin-top:12px;min-height:96px}}
.k{{color:var(--accent);font-weight:700}} code a{{color:var(--accent)}}
.bar{{display:flex;gap:8px;align-items:center;margin-top:12px;flex-wrap:wrap}}
button{{background:var(--btn);color:var(--fg);border:1px solid var(--line);border-radius:8px;padding:8px 14px;font-size:15px;cursor:pointer}}
button:focus-visible{{outline:2px solid var(--accent)}}
.dots{{display:flex;gap:6px;margin-left:auto}} .dot{{width:10px;height:10px;border-radius:50%;background:var(--line)}} .dot.on{{background:var(--accent)}}
a{{color:var(--accent)}}
/* The docs top menu, the same as head-custom.html draws on every Markdown page
   (this page is plain HTML, so the theme's head does not run here). */
.site-nav{{display:flex;align-items:center;gap:16px;flex-wrap:wrap;font-size:14px;margin:0 0 16px;padding-bottom:12px;border-bottom:1px solid var(--line)}}
.site-nav a{{color:var(--accent);text-decoration:none}}.site-nav a:hover{{text-decoration:underline}}
.site-nav .gh{{display:inline-flex;gap:6px;align-items:center}}
.site-nav .gh svg{{width:16px;height:16px;fill:currentColor;display:inline}}
.site-nav .hire{{margin-left:auto;background:#0f766e;color:#fff;border-radius:999px;padding:6px 14px;font-weight:600}}
.site-nav .hire:hover{{background:#115e59;text-decoration:none}}
.site-footer{{margin-top:40px;padding-top:12px;border-top:1px solid var(--line);text-align:right;color:var(--muted);font-size:14px}}
.site-footer a{{color:var(--accent)}}
</style>
</head>
<body>
<main>
<nav class="site-nav"><a href="/Cloud-Agentic-IoT/">Start here</a><a href="/Cloud-Agentic-IoT/process/">Walkthrough</a><a href="/Cloud-Agentic-IoT/INSTALL">Quick Install Guide</a><a href="/Cloud-Agentic-IoT/TRY-IT">Test Every Feature</a><a class="gh" href="https://github.com/CloudArchitect101/Cloud-Agentic-IoT" title="The code on GitHub" target="_blank" rel="noopener noreferrer"><svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 0c4.42 0 8 3.58 8 8a8.013 8.013 0 0 1-5.45 7.59c-.4.08-.55-.17-.55-.38 0-.27.01-1.13.01-2.2 0-.75-.25-1.23-.54-1.48 1.78-.2 3.65-.88 3.65-3.95 0-.88-.31-1.59-.82-2.15.08-.2.36-1.02-.08-2.12 0 0-.67-.22-2.2.82-.64-.18-1.32-.27-2-.27-.68 0-1.36.09-2 .27-1.53-1.03-2.2-.82-2.2-.82-.44 1.1-.16 1.92-.08 2.12-.51.56-.82 1.28-.82 2.15 0 3.06 1.86 3.75 3.64 3.95-.23.2-.44.55-.51 1.07-.46.21-1.61.55-2.33-.66-.15-.24-.6-.83-1.23-.82-.67.01-.27.38.01.53.34.19.73.9.82 1.13.16.45.68 1.31 2.69.94 0 .67.01 1.3.01 1.49 0 .21-.15.45-.55.38A7.995 7.995 0 0 1 0 8c0-4.42 3.58-8 8-8Z"></path></svg>GitHub</a><a class="hire" href="https://cloudarchitect101.com/about" target="_blank" rel="noopener">Hire Me Now</a></nav>

<h1>From a warm sensor to an agent answer</h1>
<p class="lead">Step through the process with the buttons, the arrow keys, or click a box.</p>
{svg}
<div class="panel" aria-live="polite"><div><span class="k" id="num"></span></div><p id="cap"></p><div>In the repo: <code><a id="where" target="_blank" rel="noopener"></a></code></div></div>
<div class="bar"><button id="prev">&larr; Prev</button><button id="next">Next &rarr;</button><button id="play">&#9654; Play</button><div class="dots" id="dots"></div></div>
<!-- The same footer the Primer theme puts on every Markdown page. -->
<div class="site-footer">This site is open source. <a href="https://github.com/CloudArchitect101/Cloud-Agentic-IoT/edit/Dev/docs/process/index.html" target="_blank" rel="noopener noreferrer">Improve this page</a>.</div>
</main>
<script>
const STEPS = {steps};
const REPO = "https://github.com/CloudArchitect101/Cloud-Agentic-IoT/tree/Dev/";
let i = 0, timer = null;
const dots = document.getElementById("dots");
STEPS.forEach(() => dots.appendChild(Object.assign(document.createElement("span"), {{className: "dot"}})));
function show(n) {{
  i = (n + STEPS.length) % STEPS.length;
  document.querySelectorAll(".node").forEach((g, k) => g.classList.toggle("on", k === i));
  document.querySelectorAll(".eh").forEach((e, k) => e.classList.toggle("on", k === i - 1));
  [...dots.children].forEach((d, k) => d.classList.toggle("on", k === i));
  document.getElementById("num").textContent = `Step ${{i + 1}} of ${{STEPS.length}}: ${{STEPS[i].title}}`;
  document.getElementById("cap").textContent = STEPS[i].caption;
  const w = document.getElementById("where");
  w.textContent = STEPS[i].where; w.href = REPO + STEPS[i].where;
}}
function stop() {{ clearInterval(timer); timer = null; document.getElementById("play").innerHTML = "&#9654; Play"; }}
document.getElementById("prev").onclick = () => {{ stop(); show(i - 1); }};
document.getElementById("next").onclick = () => {{ stop(); show(i + 1); }};
document.getElementById("play").onclick = () => {{
  if (timer) return stop();
  document.getElementById("play").innerHTML = "&#10074;&#10074; Pause";
  timer = setInterval(() => show(i + 1), {STEP_SECONDS * 1000});
}};
document.querySelectorAll(".node").forEach((g, k) => g.addEventListener("click", () => {{ stop(); show(k); }}));
document.addEventListener("keydown", e => {{
  if (e.key === "ArrowRight") {{ stop(); show(i + 1); }}
  if (e.key === "ArrowLeft") {{ stop(); show(i - 1); }}
}});
show(0);
</script>
</body>
</html>
"""
    out = ROOT / "docs/process/index.html"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(page)
    return out


if __name__ == "__main__":
    for path in (render_svg(), render_html()):
        print(path.relative_to(ROOT))
