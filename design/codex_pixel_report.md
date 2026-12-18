Built Mori as true **32×32 pixel art** using 11 shared opaque colours, with seven visual review iterations.

![Mori contact sheet](design/mori_pixel/contact_sheet.png)

**Verification passed** — all 20 native sprites, exact 8× upscales, binary transparency, ground alignment, outline and cluster checks, four GIFs, and five icon sets.

### Animation previews

[Calm](design/mori_pixel/walk_preview_calm.gif) · [Puffed](design/mori_pixel/walk_preview_puffed.gif) · [Bursting](design/mori_pixel/walk_preview_bursting.gif) · [Asleep](design/mori_pixel/walk_preview_asleep.gif)

[Build script](design/mori_pixel/build_sprites.py) · [Verification script](design/mori_pixel/verify.py) · [README](design/mori_pixel/README.md)

### Honest assessment

The character retains concept C’s colours, forehead stripe, and expressive cheeks. Bursting and asleep are particularly recognizable. A human pixel artist could still improve the walking leg separation, cheek curvature, and distinction between calm and puffed tray icons.

The supplied venv could not launch its Python interpreter, so I used an existing local Python with Pillow offline. Nothing was installed or modified outside `design/mori_pixel/`.