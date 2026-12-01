"""Render slide-size figures and aggregate only complete verified campaigns."""
import argparse
import json
from pathlib import Path
from statistics import median
from math import ceil

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch, FancyArrowPatch

plt.rcParams.update({"font.family": "DejaVu Sans", "svg.fonttype": "none", "svg.hashsalt": "instantflow-evidence", "axes.unicode_minus": False})
INK, MUTED, LINE, BLUE, TEAL = "#142f40", "#49616d", "#b6c7cd", "#254e87", "#006a62"
PAPER, PALE, TINT = "#ffffff", "#eef4fa", "#e9f6f2"


def slide(title, subtitle):
    fig = plt.figure(figsize=(14, 7.875), facecolor=PAPER)
    ax = fig.add_axes([0, 0, 1, 1], xlim=(0, 14), ylim=(0, 7.875))
    ax.axis("off")
    ax.text(.75, 7.08, title, size=29, weight="bold", color=INK)
    ax.text(.77, 6.60, subtitle, size=14, color=MUTED)
    return fig, ax


def write(fig, path):
    fig.savefig(path, format="svg", metadata={"Date": None})
    lines = path.read_text(encoding="utf-8").splitlines()
    path.write_text("\n".join(line.rstrip() for line in lines) + "\n", encoding="utf-8")
    fig.savefig(path.with_suffix(".png"), format="png", dpi=160)
    plt.close(fig)


def box(ax, x, y, w, h, heading, body, accent=BLUE):
    fill = TINT if accent == TEAL else PALE
    ax.add_patch(FancyBboxPatch((x, y), w, h, boxstyle="round,pad=0.035,rounding_size=0.12",
                                facecolor=fill, edgecolor="none"))
    ax.text(x + .22, y+h-.29, heading, color=accent, size=15, weight="bold", va="top")
    ax.text(x + .22, y+h-.72, body, color=INK, size=12, linespacing=1.4, va="top")


def arrow(ax, start, end, color=MUTED):
    ax.add_patch(FancyArrowPatch(start, end, arrowstyle="-|>", mutation_scale=15,
                                 linewidth=1.65, color=color, shrinkA=0, shrinkB=0))


def architecture(path):
    fig, ax = slide("Do papel local à ação no registro",
                    "Cada organização define seus papéis. O registro conserva a versão do fluxo em que foi criado.")
    box(ax, .8, 4.18, 3.65, 1.63, "Administração", "Cria o papel Docência e o concede\na Ana na Equipe pedagógica.")
    box(ax, 5.15, 4.18, 3.65, 1.63, "Versão publicada", "Vincula Docência à função\nsolicitante no fluxo escolar.")
    box(ax, 9.5, 4.18, 3.65, 1.63, "Registro escolar", "Mantém a versão que define\nseções, etapas e transições.")
    arrow(ax, (4.53, 4.99), (5.05, 4.99)); arrow(ax, (8.88, 4.99), (9.4, 4.99))
    ax.text(.8, 3.43, "Quando Ana salva uma seção", size=18, weight="bold", color=INK)
    box(ax, .8, 1.45, 3.65, 1.52, "Phoenix LiveView", "Envia os valores, a chave do\ncomando e as revisões lidas.", TEAL)
    box(ax, 5.15, 1.45, 3.65, 1.52, "Motor de fluxos", "Confere os papéis atuais, a regra\nda seção e as revisões esperadas.", TEAL)
    box(ax, 9.5, 1.45, 3.65, 1.52, "PostgreSQL", "Grava a alteração, o histórico,\no recibo e o evento na transação.", TEAL)
    arrow(ax, (4.53, 2.21), (5.05, 2.21), TEAL); arrow(ax, (8.88, 2.21), (9.4, 2.21), TEAL)
    ax.text(.8, .70, "Após a gravação, a fila de eventos aciona o PubSub. As telas conectadas consultam os dados permitidos a cada pessoa.",
            size=13, color=MUTED)
    write(fig, path)


def collaboration(path):
    fig, ax = slide("Duas pessoas editam a mesma seção",
                    "Exemplo com dois usuários autorizados. Cada edição parte da revisão que a pessoa leu.")
    x = [2.12, 7.0, 11.90]
    for xx, name in zip(x, ["Lia · editora", "Instantflow", "Caio · editor"]):
        ax.text(xx, 5.88, name, ha="center", color=BLUE, size=17, weight="bold")
        ax.plot([xx,xx],[1.10,5.62], linestyle=(0,(2,3)), color=LINE, lw=1.1)
    def event(start, end, y, label, color=TEAL):
        arrow(ax, (start,y),(end,y),color)
        ax.text((start+end)/2, y+.11,label,ha="center",va="bottom",size=12.3,color=INK)
    event(x[0], x[1], 5.12, "Salva a partir da revisão 7")
    event(x[1], x[0], 4.46, "Grava e confirma a revisão 8")
    event(x[2], x[1], 3.81, "Tenta salvar a partir da revisão 7", BLUE)
    event(x[1], x[2], 3.14, "Sinaliza conflito e preserva o rascunho", BLUE)
    ax.text(x[2], 2.58, "Compara os valores e reaplica\no conteúdo escolhido.", ha="center",
            va="center", color=BLUE, size=12, weight="bold", bbox=dict(facecolor=PAPER, edgecolor="none", pad=4))
    event(x[2], x[1], 1.94, "Salva a partir da revisão 8")
    event(x[1], x[2], 1.28, "Grava e confirma a revisão 9")
    ax.text(.8, .55, "Em seções diferentes, os dois salvamentos podem ser aceitos se a etapa permanecer a mesma.",
            size=13, color=MUTED)
    write(fig, path)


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


def performance(path, stats):
    fig, ax = slide("Tempo de resposta nos ensaios locais",
                    "Percentil 95 (p95) em três repetições. A barra indica a mediana e o traço vai do menor ao maior p95.")
    engine = [[r[k] for r in stats["backend"]] for k in ["p95_command_ms", "p95_visibility_ms"]]
    browser = [[r[k] for r in stats["browser"][1]["runs"]] for k in ["p95_save_ms", "p95_reload_ms"]]
    maximum = max(max(v) for v in engine + browser)
    xmax = ceil(maximum * 1.15 / 100) * 100
    def panel(x, heading, note, labels, values, colors):
        ax.text(x, 5.80, heading, size=19, weight="bold", color=INK)
        ax.text(x, 5.35, note, size=12, color=MUTED)
        plot = fig.add_axes([x/14, 2.20/7.875, 5.52/14, 2.6/7.875])
        positions=list(range(len(labels)))[::-1]
        for y,runs,c,label in zip(positions,values,colors,labels):
            med=median(runs)
            plot.barh(y, med, height=.43, color=c, alpha=.92)
            plot.errorbar(med, y, xerr=[[med-min(runs)], [max(runs)-med]], fmt="none", ecolor=INK, capsize=5, lw=1.5)
            plot.text(max(runs)+xmax*.023,y,f"{med:.0f} ms",va="center",fontsize=12,color=INK)
            plot.text(0,y+.30,label,size=11,va="bottom",color=INK)
        plot.spines[["top","right","left"]].set_visible(False)
        plot.spines["bottom"].set_color(LINE)
        plot.tick_params(axis="x",colors=MUTED,labelsize=10)
        plot.set(xlim=(0,xmax),ylim=(-.5,max(positions)+.60),yticks=[])
        plot.grid(axis="x",color=LINE,alpha=.34); plot.set_axisbelow(True)
        plot.set_xlabel("Milissegundos",fontsize=11,color=MUTED)
    panel(.82,"No motor de fluxos","50 atores · 10 organizações · 10.000 registros",
          ["Execução do comando","Visibilidade após o último comando"],
          engine,[BLUE,TEAL])
    panel(7.67,"No navegador","2 sessões · 2 organizações · registros distintos",
          ["Clique até a confirmação","Recarga até verificar os valores"],
          browser,[BLUE,TEAL])
    ax.text(.82, .80, "No ensaio de navegador, o Chromium, o servidor e o banco rodam na mesma máquina.",
            size=12.5, color=MUTED)
    write(fig,path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("evidence", type=Path)
    parser.add_argument("--diagrams-only", action="store_true")
    args = parser.parse_args()
    architecture(args.evidence / "arquitetura.svg")
    collaboration(args.evidence / "concorrencia.svg")
    if not args.diagrams_only:
        performance(args.evidence / "desempenho.svg", summarize(args.evidence))
