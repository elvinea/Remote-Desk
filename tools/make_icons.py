"""Draws the Remote Desk icon (monitor + phone) and writes every size each app needs."""
import os
import sys
from PIL import Image, ImageDraw

ROOT = sys.argv[1]
S = 1024
BG_TOP = (20, 32, 60)
BG_BOTTOM = (10, 18, 38)
ACCENT = (56, 189, 248)     # sky blue
ACCENT2 = (45, 212, 191)    # teal
WHITE = (241, 245, 249)


def draw(size=S, rounded=False):
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    # vertical gradient background
    bg = Image.new("RGB", (S, S))
    px = bg.load()
    for y in range(S):
        t = y / (S - 1)
        c = tuple(int(BG_TOP[i] * (1 - t) + BG_BOTTOM[i] * t) for i in range(3))
        for x in range(S):
            px[x, y] = c
    if rounded:
        mask = Image.new("L", (S, S), 0)
        ImageDraw.Draw(mask).rounded_rectangle([0, 0, S - 1, S - 1], radius=int(S * 0.22), fill=255)
        img.paste(bg, (0, 0), mask)
    else:
        img.paste(bg, (0, 0))

    d = ImageDraw.Draw(img)

    # monitor
    mx0, my0, mx1, my1 = 150, 230, 770, 640
    d.rounded_rectangle([mx0, my0, mx1, my1], radius=48, fill=WHITE)
    d.rounded_rectangle([mx0 + 36, my0 + 36, mx1 - 36, my1 - 36], radius=20, fill=ACCENT)
    # stand
    d.polygon([(410, my1), (510, my1), (535, 740), (385, 740)], fill=WHITE)
    d.rounded_rectangle([320, 730, 600, 772], radius=20, fill=WHITE)

    # phone overlapping bottom-right
    px0, py0, px1, py1 = 620, 420, 880, 870
    d.rounded_rectangle([px0 - 22, py0 - 22, px1 + 22, py1 + 22], radius=70, fill=BG_BOTTOM)  # cut-out ring
    d.rounded_rectangle([px0, py0, px1, py1], radius=52, fill=WHITE)
    d.rounded_rectangle([px0 + 22, py0 + 46, px1 - 22, py1 - 46], radius=22, fill=ACCENT2)

    # signal arcs from monitor to phone
    cx, cy = 250, 560
    d.ellipse([cx - 28, cy - 28, cx + 28, cy + 28], fill=WHITE)
    for r in (110, 190, 270):
        d.arc([cx - r, cy - r, cx + r, cy + r], start=-90, end=0, fill=WHITE, width=34)

    if size != S:
        img = img.resize((size, size), Image.LANCZOS)
    return img


def save(img, path):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    img.save(path)
    print("wrote", path)


# iOS: one 1024 opaque square (the system rounds the corners)
ios = draw().convert("RGB")
save(ios, f"{ROOT}/ios-viewer/RemoteDesk/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png")
with open(f"{ROOT}/ios-viewer/RemoteDesk/Assets.xcassets/AppIcon.appiconset/Contents.json", "w") as f:
    f.write('{\n  "images" : [\n    {\n      "filename" : "AppIcon-1024.png",\n      "idiom" : "universal",\n      "platform" : "ios",\n      "size" : "1024x1024"\n    }\n  ],\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n')
with open(f"{ROOT}/ios-viewer/RemoteDesk/Assets.xcassets/Contents.json", "w") as f:
    f.write('{\n  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n')

# Windows: multi-size .ico with rounded corners (exe icon + tray icon)
win = draw(rounded=True)
os.makedirs(f"{ROOT}/windows-host/Assets", exist_ok=True)
win.save(f"{ROOT}/windows-host/Assets/app.ico", sizes=[(16, 16), (20, 20), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
print("wrote app.ico")

# Android: legacy launcher icons per density + a TV banner
for name, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
    save(draw(px, rounded=True), f"{ROOT}/android-host/app/src/main/res/mipmap-{name}/ic_launcher.png")

banner = Image.new("RGB", (320, 180), BG_BOTTOM)
banner.paste(draw(150, rounded=True), (85, 15), draw(150, rounded=True))
save(banner, f"{ROOT}/android-host/app/src/main/res/drawable-xhdpi/tv_banner.png")

# Preview for checking
