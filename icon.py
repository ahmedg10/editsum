import sys
from pathlib import Path

from PIL import Image, ImageDraw

dest = Path(sys.argv[1])
dest.mkdir()
img = Image.new("RGBA", (1024, 1024))
draw = ImageDraw.Draw(img)
draw.rounded_rectangle((92, 92, 932, 932), radius=192, fill="#28282c")
for x, w in [(220, 218), (469, 335)]:
    draw.rounded_rectangle((x, 308, x+w, 490), radius=30, fill="#f9f5ef")
for i, h in enumerate((34, 66, 100, 58, 30, 46, 83, 118, 77, 32, 61, 89, 44, 24)):
    x = 232 + i*43
    draw.rounded_rectangle((x, 641-h, x+19, 641+h), radius=9, fill="#f9f5ef")
draw.rounded_rectangle((527, 234, 613, 302), radius=12, fill="#ff6386")
draw.rounded_rectangle((558, 276, 582, 789), radius=12, fill="#ff6386")
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        suffix = "@2x" if scale == 2 else ""
        img.resize((size*scale, size*scale), Image.Resampling.LANCZOS).save(dest/f"icon_{size}x{size}{suffix}.png")
