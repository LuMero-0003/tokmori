"""Draws the petting hand: 5 frames, 32x32 art pixels, saved 8x like
Mori's sprites. Our own pixel drawing; the pose (a cupped hand seen from
the side, wrist to the left) follows the "pet the X" meme.
Run: design/.venv/Scripts/python.exe -I design/pet/make_hand.py"""
from pathlib import Path
from PIL import Image

N, SCALE = 32, 8
COL = {
    "o": (0x50, 0x25, 0x39, 255),  # Mori's outline
    "s": (0xF6, 0xCF, 0xAE, 255),  # skin
    "d": (0xDF, 0xA0, 0x80, 255),  # shade
    "h": (0xFD, 0xE6, 0xD0, 255),  # light
}

# Raised: fingers together.
FLAT = [
    "....oooooooo.....",
    ".oohhhhhhhhhoo...",
    "ohhssssssssssso..",
    "osssssssoooossso.",
    "ossssssssssssso..",
    ".odddddddddddo...",
    "..ooooooooooo....",
]
# Coming down: fingers arch over the head, thumb behind it.
CUP = [
    "....ooooooooooo.....",
    "..oohhhhhhhhhhhoo...",
    ".ohhsssssssssssssoo.",
    "osssssssssssssssssso",
    "ossssssoooooooossdo.",
    "osssssso......osdo..",
    "osssssso.......oo...",
    "ossssssooo..........",
    "odsssssssso.........",
    ".oddddddddo.........",
    "..oooooooo..........",
]
# Pressed: the hand opens wide.
OPEN = [
    "....oooooooooooo.....",
    "..oohhhhhhhhhhhhoo...",
    ".ohhssssssssssssssoo.",
    "ossssssssssssssssssso",
    "osssssooooooooooossdo",
    "ossssso.........osdo.",
    "ossssso..........oo..",
    "ossssso..............",
    "osssssooo............",
    "odssssssso...........",
    ".odddddddo...........",
    "..ooooooo............",
]
# (shape, top row): down, pressed, back up.
FRAMES = [(FLAT, 0), (CUP, 3), (OPEN, 5), (CUP, 4), (FLAT, 1)]
X0 = 5


def frame(rows, top):
    im = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    for y, row in enumerate(rows):
        for x, c in enumerate(row):
            if c != ".":
                im.putpixel((X0 + x, top + y), COL[c])
    return im


def main():
    root = Path(__file__).resolve().parents[2]
    out = root / "app" / "assets" / "pet"
    out.mkdir(parents=True, exist_ok=True)
    frames = [frame(*f) for f in FRAMES]
    for i, im in enumerate(frames):
        im.resize((N * SCALE, N * SCALE), Image.NEAREST).save(out / f"hand_{i}.png")
    # Preview over a Mori sprite, squished like the app does.
    mori = Image.open(root / "app" / "assets" / "mori" / "calm_idle_0.png").convert("RGBA")
    squish = [1.0, 0.92, 0.85, 0.90, 0.97]
    sheet = Image.new("RGBA", (5 * 256 + 6 * 16, 256 + 32), (0xFF, 0xF8, 0xEC, 255))
    for i, im in enumerate(frames):
        h = round(256 * squish[i] / 8) * 8
        w = round(256 * (1 + (1 - squish[i]) * 0.5) / 8) * 8
        m = mori.resize((w, h), Image.NEAREST)
        x = 16 + i * (256 + 16)
        sheet.alpha_composite(m, (x + (256 - w) // 2, 16 + 256 - h))
        sheet.alpha_composite(im.resize((256, 256), Image.NEAREST), (x, 16))
    sheet.save(Path(__file__).parent / "preview.png")


main()
