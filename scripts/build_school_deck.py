"""Build the 16:9 review deck from its published figures and the two school app captures.

Requires python-pptx, pypdf, lxml, Pillow, Inter, Inter Display, an SVG renderer
(rsvg-convert or gdk-pixbuf-thumbnailer) and LibreOffice Impress. Run from any
directory. Set SOFFICE to the LibreOffice executable when it is outside PATH.
"""

import argparse
import os
import re
import shutil
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

from lxml import etree
from PIL import Image
from pptx import Presentation
from pptx.dml.color import RGBColor
from pptx.enum.shapes import MSO_SHAPE
from pptx.enum.text import MSO_AUTO_SIZE
from pptx.util import Pt

ROOT = Path(__file__).resolve().parents[1]
DEST = ROOT / "docs/presentation"
EVIDENCE = ROOT / "docs/evidence/role-release"
BRAND = ROOT / "design/visual-identity/logo"
TOKENS = (ROOT / "assets/css/tokens.css").read_text()
GUIDE = "https://github.com/iagobg/instantflow/blob/main/docs/presentation/roteiro-visita-pedagogica.md"
REPORT = "https://github.com/iagobg/instantflow/tree/main/docs/evidence/role-release"
SITE = "https://instantflow.iagobussoletti.com.br/entrar"
FAMILY_PORTAL = "https://instantflow.iagobussoletti.com.br/o/escola-gravacao/processos/4/participacao/familia/registros/9"
WIDTH, HEIGHT = 1008, 567


def color(name):
    return re.search(r"--if-" + name + r":\s*#([\dA-Fa-f]{6})\b", TOKENS)[1]


INK, MUTED, VIOLET, LIGHT, PAPER, GRAPHITE, SOFT = [
    color(name) for name in ("text", "gray-600", "violet-700", "violet-50", "gray-0", "gray-900", "violet-200")
]


def rgb(value):
    return RGBColor.from_string(value.upper())


def box(slide, x, y, w, h, fill):
    shape = slide.shapes.add_shape(MSO_SHAPE.RECTANGLE, *map(Pt, [x, y, w, h]))
    shape.fill.solid()
    shape.fill.fore_color.rgb = rgb(fill)
    shape.line.fill.background()
    shape.shadow.inherit = False


def label(slide, text, x, y, size, fill=INK, *, bold=False, face="Inter", link=None, width=None):
    """One editable line with absolute positioning in slide points."""
    shape = slide.shapes.add_textbox(Pt(x), Pt(y), Pt(width or WIDTH - x - 10), Pt(1.35 * size))
    shape.name = text
    frame = shape.text_frame
    frame.word_wrap = False
    frame.auto_size = MSO_AUTO_SIZE.NONE
    frame.margin_left = frame.margin_right = frame.margin_top = frame.margin_bottom = Pt(0)
    p = frame.paragraphs[0]
    p.space_after = p.space_before = Pt(0)
    run = p.add_run()
    run.text = text
    run.font.name, run.font.size, run.font.bold = face, Pt(size), bold
    if link:
        shape.click_action.hyperlink.address = link
        run.font.underline = True
    run.font.color.rgb = rgb(fill)
    return shape


def image(slide, path, x, y, w, h=None):
    if h is None:
        with Image.open(path) as im:
            h = w * im.height / im.width
    return slide.shapes.add_picture(str(path), *map(Pt, [x, y, w, h]))


def raster(svg, output, width=2240):
    if shutil.which("rsvg-convert"):
        cmd = ["rsvg-convert", "-w", str(width), "-o", str(output), str(svg)]
    else:
        cmd = ["gdk-pixbuf-thumbnailer", "-s", str(width), str(svg), str(output)]
    subprocess.run(cmd, check=True)


def figure(slide, key, temp):
    """Keep the published chart geometry. Convert each Matplotlib label to editable type."""
    svg = etree.parse(EVIDENCE / (key + ".svg"))
    lines = []
    for group in svg.xpath('//*[starts-with(@id, "text_")]'):
        for caption in group.xpath("./comment()"):
            glyphs = caption.getnext()
            pos = re.fullmatch(r"translate\(([-.\d]+) ([-.\d]+)\) scale\(([-.\d]+) ([-.\d]+)\)", glyphs.get("transform"))
            if pos is None:
                raise ValueError(f"Unsupported text position in {key}: {caption.text}")
            x, baseline, scale, _ = map(float, pos.groups())
            font = glyphs.xpath('.//*[local-name()="use"]')[0].get("{http://www.w3.org/1999/xlink}href")
            fill = re.search(r"fill:\s*#(\w{6})", glyphs.get("style", ""))
            size = scale * 100
            lines.append((caption.text.strip(), x, baseline - size, size,
                          fill[1] if fill else INK, "Bold" in font))
        group.getparent().remove(group)
    if len(lines) < 10:
        raise ValueError(f"Expected editable text in {key}")
    base = temp / (key + ".svg")
    svg.write(str(base), encoding="utf-8", xml_declaration=True)
    raster(base, base.with_suffix(".png"))
    image(slide, base.with_suffix(".png"), 0, 0, WIDTH, HEIGHT)
    for text, x, y, size, fill, bold in lines:
        label(slide, text, x, y, size, fill, bold=bold)


def build(temp, dest):
    ppt = Presentation()
    ppt.slide_width, ppt.slide_height = Pt(WIDTH), Pt(HEIGHT)
    ppt.core_properties.title = "InstantFlow — Uma visita pedagógica em revisão"
    ppt.core_properties.author = "Iago Bussoletti Gomes"
    ppt.core_properties.subject = "Processos configuráveis, colaboração e avaliação de desempenho"
    logos = {}
    for theme in ["light", "dark"]:
        logos[theme] = temp / f"logo-{theme}.png"
        raster(BRAND / f"instantflow-logo-{theme}.svg", logos[theme], 1400)

    def page(notes, *, dark=False, logo=True):
        slide = ppt.slides.add_slide(ppt.slide_layouts[6])
        slide.background.fill.solid()
        slide.background.fill.fore_color.rgb = rgb(GRAPHITE if dark else PAPER)
        if logo:
            image(slide, logos["dark" if dark else "light"], 823, 26, 133)
        slide.notes_slide.notes_text_frame.text = notes
        return slide

    def title(slide, text):
        label(slide, text, 49, 22, 29, bold=True, face="Inter Display")

    s = page("Abra com a visita ao museu. Ana propõe a saída e Beatriz avalia o plano. Quando uma visita já foi aprovada, a família recebe uma pergunta diferente: seu estudante vai participar?", logo=False)
    image(s, logos["light"], 43, 37, 257)
    label(s, "Uma visita pedagógica", 48, 163, 59, bold=True, face="Inter Display")
    label(s, "em revisão", 48, 231, 59, VIOLET, bold=True, face="Inter Display")
    label(s, "Como a escola aprova uma saída e cada família", 52, 345, 24)
    label(s, "decide sobre a participação do estudante?", 52, 378, 24)
    box(s, 52, 486, 38, 3, VIOLET)
    label(s, "Iago Bussoletti Gomes    ·    Análise e Desenvolvimento de Sistemas    ·    UniSenac Pelotas",
          52, 508, 15, MUTED)

    s = page("A visita do 7º B é um exemplo fictício. Mostre que a professora e a coordenação têm perguntas diferentes sobre a mesma proposta. Isso torna a passagem de responsabilidade observável.")
    title(s, "O que a turma vai aprender no museu?")
    label(s, "O 7º B quer investigar como a ferrovia transformou a cidade.", 51, 83, 23)
    box(s, 50, 160, 905, 125, LIGHT)
    label(s, "Ana Luísa Martins  ·  Docência", 72, 180, 17, VIOLET, bold=True)
    label(s, "“Comparar mapas da cidade antes e depois da ferrovia.”", 72, 217, 25)
    label(s, "Beatriz Ferreira  ·  Coordenação pedagógica", 72, 321, 17, MUTED, bold=True)
    label(s, "Que material a turma vai produzir para mostrar o que aprendeu?", 72, 356, 23)
    box(s, 52, 455, 39, 3, VIOLET)
    label(s, "A coordenação decide se o plano pedagógico da turma está pronto.", 51, 476, 21, bold=True)

    shortcut = label(s, "Ir à demonstração", 51, 526, 15, VIOLET, bold=True, width=190)

    s = page("A organização define os nomes dos papéis e os concede por departamento. O modelo vincula esses papéis às funções do fluxo. Cada solicitação conserva a publicação em que foi criada. No servidor, o acesso e as revisões são conferidos antes da gravação. " + REPORT, logo=False)
    figure(s, "arquitetura", temp)

    s = page("Mostre o registro nas duas sessões. Beatriz solicita correção com motivo. A janela de Ana recebe a mudança e ela revisa o objetivo, salva e reenvia. Beatriz lê o texto atual e confirma a aprovação. O recorte é uma captura do ensaio público do registro 8, escola fictícia de gravação. " + GUIDE)
    shortcut.text_frame.paragraphs[0].runs[0].font.underline = True
    shortcut.click_action.target_slide = s
    title(s, "Da devolução à aprovação")
    label(s, "Como a equipe resolve a pendência no mesmo registro?", 51, 81, 21)
    for y, who, lines in [
        (149, "Beatriz pede uma correção", ["Registra o motivo e devolve", "o plano à professora."]),
        (257, "Ana revisa e reenvia", ["Acrescenta o que a turma vai", "produzir, salva e reenvia o plano."]),
        (365, "Beatriz decide", ["Confere o objetivo revisado", "e aprova a visita."]),
    ]:
        label(s, who, 51, y, 21, VIOLET, bold=True)
        for i, line in enumerate(lines):
            label(s, line, 51, y + 34 + i * 25, 18)
    with Image.open(DEST / "visita-historico.png") as history:
        history.crop((0, 0, 550, 437)).save(temp / "history-excerpt.png")
    image(s, temp / "history-excerpt.png", 461, 130, 495)
    label(s, "Recorte do histórico  ·  escola fictícia, registro 8", 461, 531, 13, MUTED)
    label(s, "Abrir roteiro de demonstração", 51, 505, 17, VIOLET, bold=True, link=GUIDE, width=337)

    s = page("A visita do 8º A ao Jardim Botânico já foi aprovada. No cenário inicial, Beatriz encontra Rafael Martins aguardando uma resposta e Helena Duarte com participação não autorizada. Em uma sessão separada, entre como Luciana Martins com o login da família no cartão do grupo. O link deste slide é o de Rafael na escola da gravação. Os cartões da banca apontam para as escolas dos orientadores. Mostre os detalhes da visita de Rafael e escolha uma das duas ações. Volte à coordenação e confira a resposta registrada. Para repetir, a coordenação pode abrir outra autorização, informar o número da visita aprovada e verificar o vínculo com o familiar. " + GUIDE)
    title(s, "Quem autoriza a participação de Rafael?")
    label(s, "O 8º A já tem uma visita aprovada ao Jardim Botânico. Beatriz abre uma autorização", 51, 73, 20)
    label(s, "para Rafael e verifica o vínculo de Luciana Martins como responsável.", 51, 101, 20)
    portal = image(s, DEST / "visita-portal-familiar.png", 81, 150, 846)
    portal._element.nvPicPr.cNvPr.set(
        "descr", "Registro 9 de Rafael Martins no portal de Luciana. A visita ao Jardim Botânico aguarda a resposta da família. O portal oferece as ações Autorizar participação e Não autorizar participação."
    )
    label(s, "Abrir o portal da família na escola da gravação", 51, 521, 16, VIOLET, bold=True, link=FAMILY_PORTAL, width=403)
    label(s, "Portal de Luciana Martins  ·  captura do registro 9", 550, 523, 15, MUTED)

    s = page("Duas abas começam na mesma revisão de uma seção. Quando a primeira grava, a segunda preserva o próprio rascunho. Mostre como comparar e reaplicar. Nos ensaios repetidos de disputa pela mesma seção, os 15 rascunhos em conflito foram preservados. " + REPORT, logo=False)
    figure(s, "concorrencia", temp)

    s = page("Medições de 30 de novembro de 2026, aplicação 283deb3. No teste de comandos, houve três repetições em dados sintéticos com dez organizações e dez mil registros por repetição, cinquenta atores e doze mil comandos no total. No Chromium, 108 salvamentos passaram pela releitura da revisão e do valor. Os participantes com duas sessões trabalharam em registros diferentes. Os tempos descrevem a estação local. Capacidade máxima e latência de usuários pela internet exigem outras medições. " + REPORT, logo=False)
    figure(s, "desempenho", temp)

    s = page("A escola é fictícia. No piloto de preparação de roteiros, quatro integrantes da Sello responderam ao questionário e autorizaram a síntese anônima. As contagens representam os próprios relatos sobre a tarefa editorial e a clareza do próximo responsável. " + GUIDE + "\n" + REPORT, dark=True)
    label(s, "O que foi verificado", 49, 32, 37, PAPER, bold=True, face="Inter Display")
    label(s, "Ensaios locais de 30/11/2026", 52, 87, 16, SOFT)
    label(s, "12.000", 49, 122, 49, SOFT, bold=True)
    label(s, "108", 389, 122, 49, SOFT, bold=True)
    label(s, "15 de 15", 660, 122, 49, SOFT, bold=True)
    for x, a, b in [(50, "comandos concluídos", "em três repetições"), (390, "salvamentos conferidos", "após recarregar a página"), (662, "rascunhos preservados", "nas disputas pela seção")]:
        label(s, a, x, 201, 17, PAPER, bold=True)
        label(s, b, x, 227, 16, PAPER)
    box(s, 52, 302, 902, 1, color("gray-700"))
    label(s, "Piloto com a equipe editorial da Sello", 50, 337, 25, PAPER, bold=True)
    label(s, "Dos quatro participantes, três relataram concluir a tarefa sem ajuda e um com ajuda.", 51, 391, 19, PAPER)
    label(s, "Os quatro disseram que ficou claro quem faria o próximo passo.", 51, 424, 19, PAPER)
    label(s, "Experimentar a escola", 51, 504, 17, SOFT, bold=True, link=SITE, width=248)
    label(s, "Roteiro para a banca", 350, 504, 17, SOFT, bold=True, link=GUIDE, width=249)
    label(s, "Consultar dados e método", 641, 504, 17, SOFT, bold=True, link=REPORT, width=300)
    ppt.save(dest / "InstantFlow-banca.pptx")



def export_pdf(output):
    from pypdf import PdfReader, PdfWriter
    from pypdf.annotations import Link
    from pypdf.generic import ArrayObject, NameObject

    with TemporaryDirectory() as tmp:
        subprocess.run([os.environ.get("SOFFICE", "soffice"), "--headless", "--convert-to",
                        "pdf", "--outdir", tmp, str(output / "InstantFlow-banca.pptx")], check=True)
        result = Path(tmp) / "InstantFlow-banca.pdf"
        reader = PdfReader(result)
        writer = PdfWriter(clone_from=reader)
        # Some versions of Impress drop the internal slide jump during export.
        if not reader.pages[1].get("/Annots"):
            annotation = Link(rect=(51, 20, 241, 42), target_page_index=3)
            added = writer.add_annotation(page_number=1, annotation=annotation)
            added[NameObject("/Dest")] = ArrayObject([writer.pages[3].indirect_reference, NameObject("/Fit")])
        writer.write(output / result.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEST)
    parser.add_argument("--pptx-only", action="store_true")
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory() as tmp:
        build(Path(tmp), args.output)
    if not args.pptx_only:
        export_pdf(args.output)
