"""Render the use-case diagram with its UML actors embedded for offline readers."""

import subprocess
from copy import deepcopy
from pathlib import Path
from xml.etree import ElementTree as ET


def main():
    directory = Path(__file__).resolve().parent
    rendered = subprocess.check_output(["dot", "-Tsvg", "casos-de-uso.dot"], cwd=directory)
    root = ET.fromstring(rendered)
    svg = "{http://www.w3.org/2000/svg}"
    href = "{http://www.w3.org/1999/xlink}href"
    icon = ET.parse(directory / "ator-uml.svg").getroot()

    # Graphviz emits file references for image labels. Typst and slide viewers
    # can load a standalone SVG reliably when the actor paths travel with it.
    for group in root.iter(svg + "g"):
        for image in group.findall(svg + "image"):
            if image.get(href) != "ator-uml.svg":
                raise ValueError(f"Unexpected external image: {image.get(href)}")
            actor = deepcopy(icon)
            for attribute in ("x", "y", "width", "height"):
                actor.set(attribute, image.attrib[attribute])
            group.insert(list(group).index(image), actor)
            group.remove(image)

    ET.register_namespace("", "http://www.w3.org/2000/svg")
    ET.ElementTree(root).write(directory / "casos-de-uso.svg", encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    main()
