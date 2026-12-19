"""Draws Tokenmori's own 16x16 provider icons (not vendor logos).

Run: design/.venv/Scripts/python.exe -I design/providers/make_icons.py
Writes <name>.png (16x16) here and preview.png (enlarged, light + dark).
"""
from pathlib import Path
from PIL import Image

HERE = Path(__file__).parent
K = "#4A3728"  # outline, same brown as Mori

ICONS = {
    "claude": ({"K": K, "O": "#E8834A", "o": "#FFC48A"}, """
.......KK.......
......KOOK......
..KK..KOOK..KK..
.KOOK.KOOK.KOOK.
.KOOOKKOOKKOOOK.
..KOOOOooOOOOK..
.KKKOOoooooOKKK.
KOOOOooooooOOOOK
KOOOOooooooOOOOK
.KKKOOoooooOKKK.
..KOOOOooOOOOK..
.KOOOKKOOKKOOOK.
.KOOK.KOOK.KOOK.
..KK..KOOK..KK..
......KOOK......
.......KK.......
"""),
    "codex": ({"N": "#1F1A17"}, """
....NNNNNN......
...NN...NNNNNN..
..NN...NN....NN.
..N..NN...NN..N.
.NN..N..NN..NNNN
NNN..NNNN....NNN
N.N..N...NN....N
N.N..N....NNN..N
N..NNN....N..N.N
N....NN...N..N.N
NNN....NNNN..NNN
NNNN..NN..N..NN.
.N..NN...NN..N..
.NN....NN...NN..
..NNNNNN...NN...
......NNNNNN....
"""),
    "codex_dark": ({"N": "#F5E9DC"}, """
....NNNNNN......
...NN...NNNNNN..
..NN...NN....NN.
..N..NN...NN..N.
.NN..N..NN..NNNN
NNN..NNNN....NNN
N.N..N...NN....N
N.N..N....NNN..N
N..NNN....N..N.N
N....NN...N..N.N
NNN....NNNN..NNN
NNNN..NN..N..NN.
.N..NN...NN..N..
.NN....NN...NN..
..NNNNNN...NN...
......NNNNNN....
"""),
    "antigravity": ({"K": K, "B": "#4C8DF6", "P": "#9A6BE8", "R": "#F2783C", "Y": "#F2C94C"}, """
.......KK.......
......KBBK......
......KBBK......
.....KBBBBK.....
.....KBBBBK.....
....KBBKKBBK....
....KPPKKPPK....
...KPPK..KPPK...
...KPPK..KPPK...
..KPPK....KPPK..
..KRRK....KRRK..
.KRRK......KRRK.
.KRRK......KRRK.
KYYK........KYYK
KYYK........KYYK
.KK..........KK.
"""),
    "deepseek": ({"K": K, "C": "#4D6BFE", "c": "#B9C6FF", "W": "#FFFFFF"}, """
................
..........KK.KK.
.........KCCKCCK
..........KCCCK.
...KKKKK...KCK..
.KKCCCCCKKKKCK..
KCCCCCCCCCCCCK..
KCWKCCCCCCCCCK..
KCCCCCCCCCCCK...
KCCCCCCCCCCCK...
.KccccCCCCCK....
..KKcccccKK.....
....KKKKK.......
................
................
................
"""),
    "opencode": ({"K": K, "L": "#CFC6BC", "S": "#5E6672", "T": "#FFF1D6"}, """
................
.KKKKKKKKKKKKKK.
KLLLLLLLLLLLLLLK
KKKKKKKKKKKKKKKK
KSSSSSSSSSSSSSSK
KSSTTSSSSSSSSSSK
KSSSTTSSSSSSSSSK
KSSSSTTSSSSSSSSK
KSSSTTSSSSSSSSSK
KSSTTSSSTTTTTSSK
KSSSSSSSSSSSSSSK
KSSSSSSSSSSSSSSK
.KKKKKKKKKKKKKK.
................
................
................
"""),
}


def rgba(h):
    return tuple(int(h[i:i + 2], 16) for i in (1, 3, 5)) + (255,)


def draw(palette, grid):
    rows = [r for r in grid.strip("\n").split("\n")]
    assert len(rows) == 16, len(rows)
    img = Image.new("RGBA", (16, 16), (0, 0, 0, 0))
    for y, row in enumerate(rows):
        assert len(row) == 16, (y, row, len(row))
        for x, ch in enumerate(row):
            if ch != ".":
                img.putpixel((x, y), rgba(palette[ch]))
    return img


def main():
    icons = {n: draw(p, g) for n, (p, g) in ICONS.items()}
    for n, img in icons.items():
        img.save(HERE / f"{n}.png")
    s, pad = 10, 24
    w = pad + len(icons) * (16 * s + pad)
    sheet = Image.new("RGBA", (w, 2 * (16 * s + 2 * pad)), "#FFFFFF")
    sheet.paste(Image.new("RGBA", (w, 16 * s + 2 * pad), "#2E2620"), (0, 16 * s + 2 * pad))
    for i, img in enumerate(icons.values()):
        big = img.resize((16 * s, 16 * s), Image.NEAREST)
        x = pad + i * (16 * s + pad)
        sheet.alpha_composite(big, (x, pad))
        sheet.alpha_composite(big, (x, 16 * s + 3 * pad))
        small = img.resize((32, 32), Image.NEAREST)
        sheet.alpha_composite(small, (x, 2))
    sheet.save(HERE / "preview.png")


main()
