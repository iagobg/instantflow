"""Typeset the evidence report and assessor guide from their Markdown sources."""
import argparse
import base64
import html
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from bs4 import BeautifulSoup
from markdown_it import MarkdownIt


ROOT = Path(__file__).resolve().parents[2]
EVIDENCE = ROOT / "docs/evidence/role-release"
PRESENTATION = ROOT / "docs/presentation"
BLOB = "https://github.com/iagobg/instantflow/blob/main/"
LOGO = ROOT / "priv/static/images/instantflow-logo-light.svg"
TOKENS = ROOT / "assets/css/tokens.css"
CSS = """
@page {size: A4; margin: 16mm 18mm 15mm}
* {box-sizing: border-box}
body {margin: 0; font-family: var(--if-font-sans); color: var(--if-text); font-size: 10pt; line-height: 1.48}
.sheet {display: flex; flex-direction: column; min-height: 264mm; break-after: page}
.sheet:last-of-type {break-after: auto}
header {display:flex; align-items:center; justify-content:space-between; padding-bottom: 3.5mm;
        border-bottom: 1px solid var(--if-border); margin-bottom: 5mm}
header img {width: 37mm}
header span, footer {color:var(--if-text-muted); font-size: 8.5pt}
h1,h2 {font-family:var(--if-font-display); letter-spacing:-.03em; text-wrap:balance}
h1 {font-weight:700; font-size:29pt; line-height:1.08; margin:2mm 0 4.5mm}
h2 {font-size:16.5pt; margin:5mm 0 2mm; line-height:1.17; break-after:avoid}
.sheet:not(:first-child) main > h2:first-child {margin-top: 2mm; font-size: 24pt}
p {margin: 2.3mm 0}
a {color:var(--if-accent-text); text-decoration-color:var(--if-accent-border); text-underline-offset:2px}
table {width:100%; border-collapse:collapse; font-size: 9pt; line-height:1.35; margin:3.5mm 0; font-variant-numeric:tabular-nums}
th,td {padding:2.2mm 2mm; border-bottom:1px solid var(--if-border); text-align:left; vertical-align:top}
th {background:var(--if-accent-subtle); color:var(--if-violet-900); font-weight:600}
th[style*="right"],td[style*="right"] {text-align:right}
thead {display:table-header-group}
tr {break-inside:avoid}
footer {margin-top:auto; padding-top:3mm; border-top:1px solid var(--if-border); display:flex; justify-content:space-between}
main {padding-bottom:6mm}
ol {margin:2mm 0; padding-left:7mm}
li {padding-left:1.3mm; margin-bottom:2.6mm}
li::marker {color:var(--if-accent-text); font-weight:700}
pre {margin:3mm 0; padding:3.5mm; border-left:3px solid var(--if-accent); background:var(--if-bg-muted);
     white-space:pre-wrap; overflow-wrap:anywhere; font-size:8.4pt; line-height:1.5}
code {font-family:var(--if-font-mono); font-size:.94em}
figure {margin:4mm 0; break-inside:avoid}
figure img {width:100%; height:auto}
.flow {margin:6mm 0 1mm; background:var(--if-accent-subtle); padding:3.5mm; color:var(--if-violet-900);
       font-size:10pt; font-weight:600; text-align:center; border-radius:var(--if-radius-md)}
.guide {font-size:10.4pt; line-height:1.42}
.guide main {padding-bottom:4mm}
.guide table {font-size:9.4pt}
.counts {display:flex; gap:6mm; margin:6mm 0 0; border-top:1px solid var(--if-border); padding-top:3.5mm}
.counts p {flex:1; color:var(--if-text-muted); font-size:9.2pt}
.counts strong {display:block; color:var(--if-accent); font-size:20pt; font-variant-numeric:tabular-nums}
"""


def uri(path, mime):
    return "data:" + mime + ";base64," + base64.b64encode(path.read_bytes()).decode()


def font_styles(font_dir):
    if not font_dir:
        return ""
    styles = []
    for name, filename in [("Inter", "Inter-variable.ttf"), ("JetBrains Mono", "JetBrainsMono-variable.ttf")]:
        font = uri(font_dir / filename, "font/ttf")
        styles.append(f"@font-face {{font-family:'{name}';src:url('{font}');font-weight:100 900}}")
    return "\n".join(styles)


def group_sections(source, breaks):
    markup = MarkdownIt().enable("table").render(source.read_text())
    document = BeautifulSoup(markup, "html.parser")
    for block in document.select(".web-only"):
        block.decompose()
    for link in document.select("a[href]"):
        href = link["href"]
        if not href.startswith(("https:", "http:", "#", "mailto:")):
            link["href"] = BLOB + (source.parent / href).resolve().relative_to(ROOT).as_posix()
    groups = [[]]
    found = []
    for block in document.contents:
        if block.name == "h2" and block.get_text() in breaks:
            found.append(block.get_text())
            groups.append([])
        groups[-1].append(str(block))
    if found != breaks:
        raise ValueError(f"Update page breaks to match sections in {source}")
    return ["".join(items) for items in groups]


def render_html(source, font_dir):
    guide = source.parent == PRESENTATION
    if guide:
        label, lang = "Roteiro de avaliação", "pt-BR"
        pages = group_sections(source, ["Revise o plano da turma", "Decida como familiar"])
        pages[0] += '<div class="flow">A escola aprova a visita da turma. A família decide a participação do estudante.</div>'
    else:
        label, lang = "Performance evidence", "en"
        pages = group_sections(source, [
            "Concurrent commands across ten organizations", "Collaboration on one record",
            "Scope and interpretation", "Reproduction"
        ])
        data = json.loads((EVIDENCE / "summary.json").read_text())
        totals = [
            (sum(r["commands"] for r in data["backend"]), "server commands"),
            (sum(r["n"] for p in data["browser"] for r in p["runs"]), "verified browser saves"),
            (sum(r["conflicts"] for p in data["collaboration"] for r in p["runs"]), "preserved conflicting drafts")
        ]
        pages[0] += '<div class="counts">' + ''.join(
            f'<p><strong>{n:,}</strong>{caption}</p>' for n, caption in totals
        ) + '</div>'
        for index, filename, description in [(1, "desempenho.svg", "Latency ranges and medians across three runs"),
                                              (3, "arquitetura.svg", "Organization roles and workflow authorization")]:
            image = uri(EVIDENCE / filename, "image/svg+xml")
            pages[index] += f'<figure><img src="{image}" alt="{description}"></figure>'
    logo = uri(LOGO, "image/svg+xml")
    sheets = []
    for number, content in enumerate(pages, start=1):
        sheets.append(f'<article class="sheet"><header><img src="{logo}" alt="InstantFlow">'
                      f'<span>{label}</span></header><main>{content}</main>'
                      f'<footer><span>{label}</span><span>{number} / {len(pages)}</span></footer></article>')
    title = html.escape(source.read_text().splitlines()[0].removeprefix("# "))
    styles = TOKENS.read_text() + font_styles(font_dir) + CSS
    return (f'<!doctype html><html lang="{lang}" data-theme="light"><head><meta charset="utf-8">'
            f'<title>{title}</title><style>{styles}</style></head><body class="{"guide" if guide else "report"}">'
            + "".join(sheets) + "</body></html>")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font-dir", type=Path, help="Directory with Inter-variable.ttf and JetBrainsMono-variable.ttf")
    parser.add_argument("--guide-only", action="store_true", help="Render just the school assessor guide")
    args = parser.parse_args()
    sources = [(EVIDENCE / "README.md", EVIDENCE / "report.pdf"),
               (PRESENTATION / "roteiro-visita-pedagogica.md", PRESENTATION / "roteiro-visita-pedagogica.pdf")]
    if args.guide_only:
        sources = [pair for pair in sources if pair[0].parent == PRESENTATION]
    with TemporaryDirectory() as temp:
        jobs = []
        for source, target in sources:
            tmp = Path(temp) / (target.stem + ".html")
            tmp.write_text(render_html(source, args.font_dir))
            jobs.append([tmp.as_uri(), str(target)])
        javascript = """
        const {chromium} = require(process.env.PLAYWRIGHT_PACKAGE || 'playwright-core');
        (async () => {
          const browser = await chromium.launch({executablePath:process.env.CHROMIUM_EXECUTABLE});
          try {
            for (const [url, path] of JSON.parse(process.argv[1])) {
              const page = await browser.newPage();
              await page.goto(url);
              await page.evaluate(() => document.fonts.ready);
              await page.pdf({path, preferCSSPageSize:true, printBackground:true, tagged:true, outline:true});
              await page.close();
            }
          } finally { await browser.close(); }
        })().catch(error => {console.error(error);process.exitCode=1;});
        """
        subprocess.run(["node", "-e", javascript, json.dumps(jobs)], cwd=ROOT, check=True)


if __name__ == "__main__":
    main()
