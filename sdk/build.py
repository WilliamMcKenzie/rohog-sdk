"""Packs the recorder into Rohog.rbxmx, the one file that goes into a game.

build.py                          writes Rohog.rbxmx, without a key
build.py https://address KEY      writes Rohog.private.rbxmx, which sends to that address. It holds the key, so git ignores it.
"""
import sys
from pathlib import Path
from xml.sax.saxutils import escape

here = Path(__file__).parent

def item(kind, name, extra="", inside=""):
    return f'<Item class="{kind}" referent="R{name}"><Properties><string name="Name">{name}</string>{extra}</Properties>{inside}</Item>'

address, key = (sys.argv[1:] + ["", ""])[:2]
if any(c in address + key for c in '"\\\n'):
    sys.exit("bad address or key")

def source(file):
    text = (here / file).read_text()
    if address and file == "Recorder.server.luau":
        for old, new in (('local ADDRESS = "http://localhost:4870"', f'local ADDRESS = "{address}"'), ('local KEY = ""', f'local KEY = "{key}"')):
            if old not in text:
                sys.exit(f"missing {old}")
            text = text.replace(old, new)
    return f'<ProtectedString name="Source">{escape(text)}</ProtectedString>'

parts = "".join([
    item("RemoteEvent", "Send"),
    item("BindableEvent", "GameEvent"),
    item("Script", "Server", source("Recorder.server.luau") + '<token name="RunContext">1</token>'),
    item("Script", "Client", source("Recorder.client.luau") + '<token name="RunContext">2</token>',
        "".join(item("ModuleScript", name, source(f"client/{name}.luau")) for name in ("Start", "Common", "Shapes", "Screen", "Reshaped", "World", "Effects"))),
    item("ModuleScript", "Api", source("Rohog.luau")),
])
out = here.parent / ("Rohog.private.rbxmx" if key else "Rohog.rbxmx")
out.write_text(f'<roblox version="4">{item("Folder", "Rohog", inside=parts)}</roblox>\n')
print("wrote", out.name)
