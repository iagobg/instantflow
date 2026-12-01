"""Build the supplementary 16:9 diagram deck using the article's standalone SVGs.

Requires the presentation dependencies in build_school_deck.py, Typst, Poppler
(pdftocairo), and the Inter and TeX Gyre Heros fonts. Set SOFFICE when Impress
is outside PATH. Run python3 scripts/build_school_diagrams.py from any directory.
"""

import argparse
import os
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

from lxml import etree
from pptx import Presentation
from pptx.opc.constants import RELATIONSHIP_TYPE as RT
from pptx.opc.package import Part
from pptx.opc.packuri import PackURI
from pptx.util import Pt

import build_school_deck as deck


FIGURES = deck.ROOT / "docs/article/figuras"
SLIDES = [
    (
        "casos-de-uso",
        "Casos de uso da visita pedagógica",
        "A escola aprova a saída da turma. Cada família decide sobre a participação de seu estudante.",
        "Use o limite do sistema para localizar os quatro atores. A administração configura os papéis. A professora prepara o plano, e a coordenação avalia a visita. Para uma visita aprovada, a coordenação abre uma autorização por estudante, informa o número da visita e verifica o vínculo do familiar. O responsável consulta a autorização individual no portal e registra sua decisão.",
        "Administração, docência, coordenação e responsável familiar participam do planejamento da visita e da autorização individual.",
    ),
    (
        "classes",
        "Diagrama de classes da edição",
        "O editor preserva o rascunho e o motor verifica a permissão antes de gravar.",
        "O diagrama UML representa módulos Elixir e estruturas Ecto. RequestLive recebe a interação e usa Collaboration.Editor para preservar o rascunho. WorkflowRuntime verifica permissões e revisões do registro e da seção. A linha contínua entre Ticket e Section representa a associação entre uma solicitação e suas seções.",
        "A tela de edição usa o editor e o motor do fluxo. O motor consulta a política de acesso e atua no registro e nas seções.",
    ),
    (
        "banco",
        "Modelo do banco de dados",
        "Cada solicitação referencia a versão publicada do fluxo e tem seções com revisões próprias.",
        "O recorte reúne cinco tabelas do PostgreSQL. Aponte o vínculo de tickets com o modelo e com a publicação usada na criação. Cada seção pertence a um registro. Os eventos associam operações do histórico a uma revisão do registro.",
        "Relações entre workflows, workflow_versions, tickets, ticket_sections e transition_events.",
    ),
]

# Lines retain their original contrast hierarchy against the light slide background.
COLORS = {
    "#161616": "#1c1b22", "#202020": "#1c1b22", "#222222": "#262333",
    "#303030": "#504961", "#404040": "#746391", "#444444": "#706783",
    "#4a4a4a": "#776d8b", "#515151": "#756b8f", "#666666": "#a591c9",
    "#eeeeee": "#f1eaff", "#f1f1f1": "#f5f1ff",
}
SVG_NS = "http://schemas.microsoft.com/office/drawing/2016/SVG/main"
DRAWING_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"
REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"


def portable_vector(key, temp):
    """Outline the SVG text so PowerPoint, PDF and older viewers agree on labels."""
    svg = etree.parse(str(FIGURES / (key + ".svg")))
    for element in svg.getroot().iter():
        for attr in ("fill", "stroke"):
            value = element.get(attr)
            if value in COLORS:
                element.set(attr, COLORS[value])
    width, height = map(float, svg.getroot().get("viewBox").split()[2:])
    source = temp / (key + "-source.svg")
    svg.write(str(source), encoding="utf-8", xml_declaration=True)
    typ = temp / (key + ".typ")
    typ.write_text(
        f'#set page(width: {width}pt, height: {height}pt, margin: 0pt)\n'
        f'#place(top + left, image("{source.name}", width: {width}pt))\n'
    )
    subprocess.run(["typst", "compile", str(typ), str(typ.with_suffix(".pdf"))], check=True)
    outlined = temp / (key + ".svg")
    subprocess.run(["pdftocairo", "-svg", str(typ.with_suffix(".pdf")), str(outlined)], check=True)
    return outlined, width, height


def picture(slide, name, svg, png, x, y, w, h, alt):
    """Embed a modern Office SVG alongside a bitmap for older slide viewers."""
    shape = deck.image(slide, png, x, y, w, h)
    shape.name = name
    shape._element.nvPicPr.cNvPr.set("descr", alt)
    package = slide.part.package
    blob = Part(PackURI(f"/ppt/media/{name}.svg"), "image/svg+xml", package, svg.read_bytes())
    rid = slide.part.relate_to(blob, RT.IMAGE)
    blip = shape._element.blipFill.blip
    ext_list = etree.SubElement(blip, f"{{{DRAWING_NS}}}extLst")
    ext = etree.SubElement(ext_list, f"{{{DRAWING_NS}}}ext", uri="{96DAC541-7B7A-43D3-8B79-37D633B846F1}")
    vector = etree.SubElement(ext, f"{{{SVG_NS}}}svgBlip", nsmap={"asvg": SVG_NS})
    vector.set(f"{{{REL_NS}}}embed", rid)


def build(output):
    deck_path = output / "InstantFlow-diagramas.pptx"
    slides = Presentation()
    slides.slide_width, slides.slide_height = Pt(deck.WIDTH), Pt(deck.HEIGHT)
    slides.core_properties.title = "InstantFlow — Diagramas do projeto"
    slides.core_properties.author = "Iago Bussoletti Gomes"
    slides.core_properties.subject = "Casos de uso, classes e modelo de dados"
    with TemporaryDirectory() as tmp:
        temp = Path(tmp)
        logo = temp / "logo.png"
        deck.raster(deck.BRAND / "instantflow-logo-light.svg", logo, 1000)
        for key, title, subtitle, notes, alt in SLIDES:
            slide = slides.slides.add_slide(slides.slide_layouts[6])
            slide.background.fill.solid()
            slide.background.fill.fore_color.rgb = deck.rgb(deck.PAPER)
            slide.notes_slide.notes_text_frame.text = notes
            deck.label(slide, title, 49, 21, 29, bold=True, face="Inter Display", width=755)
            deck.label(slide, subtitle, 51, 65, 18, deck.MUTED, width=910)
            deck.image(slide, logo, 823, 26, 133)
            vector, w, h = portable_vector(key, temp)
            raster = temp / (key + ".png")
            deck.raster(vector, raster, 2300)
            scale = min(942 / w, 448 / h)
            w, h = w * scale, h * scale
            picture(slide, key, vector, raster, (deck.WIDTH - w) / 2, 104 + (448 - h) / 2, w, h, alt)
        slides.save(deck_path)
    return deck_path


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=deck.DEST)
    parser.add_argument("--pptx-only", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    path = build(args.output)
    if not args.pptx_only:
        subprocess.run(
            [os.environ.get("SOFFICE", "soffice"), "--headless", "--convert-to", "pdf",
             "--outdir", str(args.output), str(path)],
            check=True,
        )
