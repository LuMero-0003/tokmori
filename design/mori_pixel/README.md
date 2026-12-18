# Tokenmori · Mori

The source of truth is the hand-drawn row data in `build_sprites.py`. Each character occupies one cell. A dot clears a cell and a dash preserves the layer below. Row offsets skip empty margins. The rim adds one brown pixel at exposed cardinal edges before the sweat and sleep marks are drawn.

Each contact sheet row is a stage/clip, with playback indices and milliseconds. Use `native/manifest.json` or its identical copy in `x8/`. Clip frames are ordered by the manifest. Walk suffixes are 0,4,1,2,5,3 to preserve the four old filenames. `aliases` lists the four static idles and four asleep walk slots. All native sprites measure 32×32 with ground at y=30. The PNGs in `x8` are 256×256 nearest-neighbour copies. The asleep compatibility slots sample sleep frames 0, 2, 3 and 5. `preview/` holds clip GIFs, showreels and walk onions. The build leaves all icon files untouched. Tray faces have their own 16×16 drawings. The app tile starts at 32×32.

## Rebuild offline

Run these commands from the repository root with Python and Pillow 10.1 or newer.

```powershell
& .\design\.venv\Scripts\python.exe .\design\mori_pixel\build_sprites.py
& .\design\.venv\Scripts\python.exe .\design\mori_pixel\verify.py
```

If the venv's Store interpreter is unavailable, substitute a working local Python with Pillow for the executable in both commands. This build used Python 3.12.14 and Pillow 13.0.0. No network or concept image is needed.

## Shared palette

| Key | Role | Hex |
|---|---|---|
| k | Outline | #502539 |
| o | Orange | #FFAB45 |
| r | Orange shadow | #DA682F |
| c | Cream | #FFF0C5 |
| s | Cream shadow | #F4BE80 |
| p | Ear and paw pink | #FFAC94 |
| b | Blush and nose | #EA7466 |
| w | Stripe and glint | #FFFEF5 |
| e | Eye | #301827 |
| a | Sweat | #89DEFF |
| d | Sweat edge | #3976AA |

The #FFF8EC sheet and GIF backdrop is separate from the transparent character art.

## Checks and limitations

The verifier decodes each export and checks grid agreement, palette, alpha, ground line, nearest-neighbour copies, connected components, rim coverage, solid 2×2 outline blocks, holes, bob heights, GIF frames and timing, sheet cells and ICO layers. Curve rhythm, expression and apparent weight still need visual judgement.

The silhouette sheet shows calm, puffed, bursting and asleep from left to right at 8x. Contact frames spread the feet and passing frames lift one foot. The bursting cheek hides part of the forepaw. Tray cheek widths including the rim are 12, 14 and 16 pixels. The 24 px tray and 48 px app layers use fractional nearest-neighbour scaling, so some cells repeat more often than others. GIF timing follows the manifest. The three walks take 660, 750 and 900 ms. The old root GIFs show just the compatibility slots. `compose()` returns both a grid and named part masks for inspection.
