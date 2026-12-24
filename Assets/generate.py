"""Build-only SVG derivatives. Keep the editable paths in Splice.svg."""
from copy import deepcopy
from pathlib import Path
import xml.etree.ElementTree as ET

assets = Path(__file__).resolve().parent
out = assets.parent / "target" / "branding"
out.mkdir(parents=True, exist_ok=True)
ns = "http://www.w3.org/2000/svg"
ET.register_namespace("", ns)
root = ET.parse(assets / "Splice.svg").getroot()
background = root.find("./*[@id='Signal-orange']")
symbol = root.find("./*[@id='Splice']")
if root.get("viewBox") != "0 0 100 100" or background is None or symbol is None:
    raise ValueError("Expected the Splice group and Signal-orange background on a 100-unit canvas")
paths = symbol.findall(f"{{{ns}}}path")
if ([p.get("id") for p in paths] != ["Left", "Right"] or
        background.get('fill') != '#FF6845' or
        any(not p.get("d") or p.get("fill") != "#161917" for p in paths)):
    raise ValueError("Check Splice layers and brand colors")

def write(name, elements):
    canvas = ET.Element(root.tag, root.attrib)
    canvas.extend(elements)
    ET.ElementTree(canvas).write(out / (name + ".svg"), encoding="utf-8")

tile = ET.Element(f"{{{ns}}}g", transform="translate(5 5) scale(.9)")
rounded = deepcopy(background)
rounded.set("rx", "22")
tile.extend([rounded, symbol])
write("Bridge", [tile])
for name, color in [("Carbon", "#161917"), ("Signal", "#FF6845"), ("White", "#FFFFFF")]:
    layers = deepcopy(paths)
    for path in layers:
        path.set("fill", color)
    write(name, layers)
