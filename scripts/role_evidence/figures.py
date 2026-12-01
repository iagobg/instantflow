"""Render slide-size figures and aggregate only complete verified campaigns."""
import argparse
import json
import re
import shutil
import subprocess
from math import ceil
from pathlib import Path
from statistics import median
from tempfile import TemporaryDirectory
from xml.sax.saxutils import escape

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont
from matplotlib import font_manager
from matplotlib.patches import FancyArrowPatch, FancyBboxPatch


ROOT = Path(__file__).resolve().parents[2]
TOKENS = (ROOT / "assets/css/tokens.css").read_text()
LOGO = ROOT / "priv/static/images/instantflow-logo-light.svg"


def token(name):
    match = re.search(r"--if-" + re.escape(name) + r":\s*(#[0-9a-fA-F]{6})\b", TOKENS)
    if not match:
        raise ValueError(f"Missing InstantFlow color token: {name}")
    return match.group(1)


PAPER, INK, MUTED = (token(key) for key in ["gray-0", "text", "gray-600"])
SURFACE, BORDER, STRONG = (token(key) for key in ["gray-25", "gray-200", "gray-700"])
VIOLET, TINT, LAVENDER = (token(key) for key in ["violet-700", "violet-50", "violet-200"])
WARNING, WARNING_BG = token("warning"), token("warning-subtle")

plt.rcParams.update({
    "font.family": "sans-serif",
    "font.sans-serif": ["Inter", "Segoe UI", "Roboto", "DejaVu Sans"],
    "svg.fonttype": "path",
    "svg.hashsalt": "instantflow-evidence",
    "axes.unicode_minus": False,
})


def register_inter(variable, directory):
    """Use static instances even on Matplotlib versions without variable-font support."""
    if not variable:
        return
    with TTFont(variable) as source:
        for weight in [400, 700]:
            instance = instantiateVariableFont(source, {"wght": weight, "opsz": 14}, updateFontNames=True)
            path = directory / f"Inter-{weight}.ttf"
            instance.save(path)
            font_manager.fontManager.addfont(path)


def slide(title, subtitle):
    fig = plt.figure(figsize=(14, 7.875), facecolor=PAPER)
    ax = fig.add_axes([0, 0, 1, 1], xlim=(0, 14), ylim=(0, 7.875))
    ax.axis("off")
    ax.text(.67, 7.06, title, size=30, weight="bold", color=INK, va="baseline")
    ax.text(.70, 6.51, subtitle, size=14.8, color=MUTED)
    ax.plot([.70, 13.30], [6.21, 6.21], color=BORDER, lw=1)
    return fig, ax


def footer(ax, note):
    ax.plot([.70, 13.30], [.91, .91], color=BORDER, lw=1)
    ax.text(.70, .51, note, size=12.7, color=MUTED)


def write(fig, path, title, description):
    fig.savefig(path, format="svg", metadata={"Date": None})
    svg = path.read_text(encoding="utf-8")
    # Keep the exact product wordmark, including its mask, inside the portable SVG.
    logo = LOGO.read_text(encoding="utf-8").strip()
    logo = logo.replace('width="263" height="64"', 'x="824" y="30" width="135" height="32.85"')
    svg = svg.replace('version="1.1">', 'version="1.1" role="img" aria-labelledby="figure-title figure-description">', 1)
    metadata = f'<title id="figure-title">{escape(title)}</title><desc id="figure-description">{escape(description)}</desc>'
    svg = svg.replace("<metadata>", metadata + "\n <metadata>", 1)
    svg = svg.replace("</svg>", logo + "\n</svg>")
    path.write_text("\n".join(line.rstrip() for line in svg.splitlines()) + "\n", encoding="utf-8")
    plt.close(fig)
    png = path.with_suffix(".png")
    if shutil.which("rsvg-convert"):
        subprocess.run(["rsvg-convert", "-w", "2240", "-h", "1260", "-o", png, path], check=True)
    else:
        renderer = shutil.which("gdk-pixbuf-thumbnailer")
        if not renderer:
            raise SystemExit("Install rsvg-convert or gdk-pixbuf-thumbnailer with SVG support to export PNG.")
        subprocess.run([renderer, "-s", "2240", path, png], check=True)


def box(ax, x, y, heading, body, active=False):
    face, edge = (TINT, LAVENDER) if active else (SURFACE, BORDER)
    width, height = 3.86, 1.48
    ax.add_patch(FancyBboxPatch(
        (x, y), width, height, boxstyle="round,pad=0,rounding_size=0.11",
        facecolor=face, edgecolor=edge, linewidth=1.15))
    ax.text(x+.21, y+1.08, heading, color=VIOLET if active else INK, size=16.6, weight="bold")
    ax.text(x+.21, y+.72, body, color=INK, size=13.1, linespacing=1.26, va="top")


def arrow(ax, start, end, color=VIOLET):
    ax.add_patch(FancyArrowPatch(start, end, arrowstyle="-|>", mutation_scale=14,
                                 linewidth=1.7, color=color, shrinkA=0, shrinkB=0))


def architecture(path):
    title = "Do papel local à ação no registro"
    fig, ax = slide(title, "Cada escola define seus papéis. Cada registro guarda a versão do fluxo que lhe deu origem.")
    columns = [.70, 5.07, 9.44]
    ax.text(.70, 5.66, "Configuração da escola", size=18, weight="bold", color=INK)
    box(ax, columns[0], 3.94, "Administração", "Cria o papel Docência e o concede\na Ana na Equipe pedagógica.")
    box(ax, columns[1], 3.94, "Versão publicada", "Vincula Docência à função de\nsolicitante no fluxo escolar.", active=True)
    box(ax, columns[2], 3.94, "Registro escolar", "Usa a versão que define suas\nseções, etapas e transições.")
    ax.text(.70, 3.20, "Quando Ana salva o plano de visita", size=18, weight="bold", color=INK)
    box(ax, columns[0], 1.43, "Phoenix LiveView", "Envia valores, chave do comando\ne revisões lidas na tela.")
    box(ax, columns[1], 1.43, "Motor de fluxos", "Confere papéis, acesso à seção\ne revisões esperadas.", active=True)
    box(ax, columns[2], 1.43, "PostgreSQL", "Grava alteração, histórico, recibo\ne evento na mesma transação.")
    for y in [4.68, 2.17]:
        for left, right in zip(columns, columns[1:]):
            arrow(ax, (left+3.92, y), (right-.06, y))
    footer(ax, "A fila de eventos aciona o PubSub após a gravação. Cada tela conectada relê os dados permitidos ao seu usuário.")
    write(fig, path, title, "O papel Docência é concedido por departamento e vinculado à função de solicitante na versão publicada. Ao salvar, o motor valida o acesso e as revisões. O banco grava alteração, histórico, recibo e evento.")


def collaboration(path):
    title = "Quando duas pessoas editam a mesma seção"
    fig, ax = slide(title, "Lia e Caio abrem a revisão 7 de um registro para o qual ambos têm permissão de edição.")
    actors = [(2.08, "Lia", STRONG), (7.0, "InstantFlow", VIOLET), (11.90, "Caio", STRONG)]
    for x, name, color in actors:
        ax.text(x, 5.80, name, ha="center", color=color, size=18, weight="bold")
        ax.plot([x, x], [1.10, 5.57], linestyle=(0, (2, 3)), color=token("gray-400"), lw=1)

    def message(start, end, y, label, color=STRONG):
        arrow(ax, (start, y), (end, y), color)
        ax.text((start+end)/2, y+.10, label, ha="center", va="bottom", size=13.2, color=INK)

    left, engine, right = [a[0] for a in actors]
    message(left, engine, 5.12, "Salva a partir da revisão 7")
    message(engine, left, 4.50, "Confirma a revisão 8")
    message(right, engine, 3.94, "Tenta salvar a partir da revisão 7", VIOLET)
    message(engine, right, 3.33, "Preserva o rascunho e sinaliza o conflito", WARNING)
    ax.text(right, 2.74, "Compara os valores e reaplica\no conteúdo escolhido.", ha="center", va="center",
            color=INK, size=12.8, linespacing=1.2,
            bbox=dict(boxstyle="round,pad=.37", facecolor=WARNING_BG, edgecolor=token("warning-border"), linewidth=1))
    message(right, engine, 2.06, "Salva a partir da revisão 8", VIOLET)
    message(engine, right, 1.42, "Confirma a revisão 9", VIOLET)
    footer(ax, "Em seções diferentes, os dois salvamentos podem ser aceitos se a etapa permanecer a mesma.")
    write(fig, path, title, "Lia salva a revisão 8. A tentativa de Caio parte da revisão 7. A aplicação preserva o rascunho de Caio, que compara as alterações e salva a revisão 9.")


def p95(values):
    return sorted(values)[ceil(len(values)*.95)-1]


def summarize(root):
    loads = [json.loads(p.read_text()) for p in sorted((root / "backend").glob("load-*.json"))]
    cycles = [json.loads(p.read_text()) for p in sorted((root / "backend").glob("cycle-*.json"))]
    browser = json.loads((root / "browser/browser.json").read_text())
    backend_env = json.loads((root / "backend/environment.json").read_text())
    browser_env = json.loads((root / "browser/environment.json").read_text())
    assert backend_env["source_sha256"] == browser_env["source_sha256"]
    for asset, sha256 in browser["served_asset_sha256"].items():
        assert browser_env["harness_sha256"]["priv/static/assets/" + asset] == sha256
    assert len(loads) == len(cycles) == 3
    assert all(r["verified_row_counts"] == {"tickets":10000,"organizations":10,"staff":50} and r["samples"] == 4000 for r in loads)
    assert all(r["disposable_database_removed"] for r in cycles)
    stats = {"backend": [{"commands":r["samples"], "p95_command_ms":r["totals"]["command_p95_ms"],
                          "p95_visibility_ms":r["totals"]["visibility_p95_ms"],
                          "command_budget_met":r["accepted_command_target"], "visibility_budget_met":r["visibility_target"]}
                         for r in loads], "browser": [], "collaboration":[]}
    for users in [1,2]:
        runs = [r for r in browser["runs"] if r["clients"] == users]
        assert len(runs) == 3
        measurements = []
        for run in runs:
            samples = run["samples"]
            assert len(samples) == 12*users
            measurements.append({"n":len(samples),"p95_save_ms":p95([s["save_ack_ms"] for s in samples]),
                                 "p95_reload_ms":p95([s["verified_reload_ms"] for s in samples])})
        stats["browser"].append({"clients":users,"runs":measurements})
    for n, kind in [(2,"same"),(5,"same"),(2,"different")]:
        cases = []
        for r in cycles:
            matrix = r["collaboration_matrix"]
            case = next(c for c in matrix["same_section"] if c["editors"] == n) if kind == "same" else matrix["different_sections"]
            assert case["accepted"] == (1 if kind == "same" else n)
            assert case["conflicts"] == n - case["accepted"]
            cases.append({"accepted":case["accepted"],"conflicts":case["conflicts"]})
        stats["collaboration"].append({"section":kind,"editors":n,"runs":cases})
    stats["observer_cost"] = []
    for size in [1, 5, 10]:
        saves = []
        for run in cycles:
            audience = next(group for group in run["collaboration_matrix"]["audience"] if group["connected_users"] == size)
            saves.extend(audience["saves"])
        assert len(saves) == 9
        stats["observer_cost"].append({
            "connected_users": size, "saves": len(saves),
            "median_sql_statements": median([row["sql"]["statements"] for row in saves]),
            "median_connection_leases": median([row["connections"]["leases"] for row in saves]),
        })
    (root / "summary.json").write_text(json.dumps(stats, indent=2) + "\n")
    return stats


def decimal(value):
    return f"{value:.1f}".replace(".", ",")


def performance(path, stats):
    title = "Tempo de resposta nos ensaios locais"
    fig, ax = slide(title, "A barra mostra a mediana do percentil 95 (p95) de três repetições. O traço marca do menor ao maior p95.")
    engine = [[r[key] for r in stats["backend"]] for key in ("p95_command_ms", "p95_visibility_ms")]
    two_sessions = next(row for row in stats["browser"] if row["clients"] == 2)
    browser = [[r[key] for r in two_sessions["runs"]] for key in ("p95_save_ms", "p95_reload_ms")]
    maximum = ceil(max(max(group) for group in engine + browser) / 100) * 100
    left, right = 4.45, 9.85

    def coordinate(value):
        return left + (right-left) * value / maximum

    def section(y, label, note):
        ax.text(.70, y, label, size=16.2, weight="bold", color=INK)
        ax.text(3.35, y, note, size=12.5, color=MUTED)

    def bars(values, labels, ys, color):
        for runs, label, y in zip(values, labels, ys):
            low, high, mid = min(runs), max(runs), median(runs)
            ax.text(.7, y, label, size=13.9, va="center", color=INK)
            ax.barh(y, coordinate(mid)-left, left=left, height=.155, color=color, align="center")
            ax.plot([coordinate(low), coordinate(high)], [y, y], color=INK, lw=1.65, solid_capstyle="butt")
            ax.vlines([coordinate(low), coordinate(high)], y-.115, y+.115, color=INK, lw=1.45)
            ax.text(10.93, y, decimal(mid), size=16.4, weight="bold", color=color, va="center", ha="right")
            ax.text(13.28, y, f"{decimal(low)} – {decimal(high)}", size=13.5, color=MUTED, va="center", ha="right")

    for tick in range(0, maximum + 1, 100):
        x = coordinate(tick)
        for bottom, top in [(3.94, 5.09), (1.87, 3.04)]:
            ax.plot([x, x], [bottom, top], color=BORDER, lw=.85, zorder=0)
        ax.text(x, 1.49, str(tick), size=11.8, ha="center", color=MUTED)
    ax.text(10.93, 5.72, "Mediana", size=12.6, weight="bold", color=INK, ha="right")
    ax.text(13.28, 5.72, "Mín. – máx.", size=12.6, weight="bold", color=INK, ha="right")
    section(5.72, "Motor de fluxos", "50 atores  ·  10 organizações  ·  10.000 registros")
    bars(engine, ["Executar o comando", "Ver a alteração após o comando"], [4.87, 4.16], STRONG)
    ax.plot([.7, 13.3], [3.72, 3.72], color=BORDER, lw=1)
    section(3.34, "Navegador", "2 sessões  ·  2 organizações  ·  registros distintos")
    bars(browser, ["Confirmar o salvamento", "Recarregar e conferir os valores"], [2.81, 2.09], VIOLET)
    ax.text((left+right)/2, 1.13, "Milissegundos", size=12.8, ha="center", color=MUTED)
    footer(ax, "Ensaios locais. No teste de navegador, o Chromium, o servidor e o banco de dados rodaram na mesma máquina.")
    descriptions = [
        f"{name}, {decimal(median(group))} ms" for name, group in zip(
            ["executar o comando", "ver a alteração", "confirmar o salvamento", "recarregar e conferir"],
            engine + browser)
    ]
    write(fig, path, title, "Medianas dos p95 em três repetições. " + ". ".join(descriptions) + ".")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--diagrams-only", action="store_true")
    parser.add_argument("--inter-font", type=Path, help="Path to the official Inter variable TTF.")
    args = parser.parse_args()
    with TemporaryDirectory() as temp:
        register_inter(args.inter_font, Path(temp))
        architecture(args.evidence / "arquitetura.svg")
        collaboration(args.evidence / "concorrencia.svg")
        if not args.diagrams_only:
            performance(args.evidence / "desempenho.svg", summarize(args.evidence))
