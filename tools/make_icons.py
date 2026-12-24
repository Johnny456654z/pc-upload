"""Makes every icon from tools/icon.png, the liquid metal on black. Run once: python tools/make_icons.py"""
import json, pathlib
from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent
icon = Image.open(ROOT / "tools/icon.png").convert("RGB")
S = icon.width
ios = ROOT / "ios/App/Assets.xcassets"
info = {"author": "xcode", "version": 1}
icon.resize((1024, 1024), Image.LANCZOS).save(ios / "AppIcon.appiconset/icon.png")
(ios / "AccentColor.colorset/Contents.json").write_text(json.dumps({"colors": [{"idiom": "universal", "color": {
    "color-space": "srgb", "components": dict.fromkeys(("red", "green", "blue", "alpha"), "1.000")}}], "info": info}))

rounded = icon.convert("RGBA")
mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle([0, 0, S - 1, S - 1], round(S * 0.215), fill=255)
rounded.putalpha(mask)
rounded.resize((256, 256), Image.LANCZOS).save(ROOT / "receiver/Receiver.App/app.ico", sizes=[(n, n) for n in (16, 24, 32, 48, 64, 128, 256)])
rounded.resize((256, 256), Image.LANCZOS).save(ROOT / "receiver/Receiver.App/app.png")
