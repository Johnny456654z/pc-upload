"""Draws the shared app icon: a photo rising out of a tray. Run once: python tools/make_icons.py"""
import json, pathlib
from PIL import Image, ImageDraw

ROOT = pathlib.Path(__file__).resolve().parent.parent
S = 2048


def lerp(a, b, t):
    return tuple(round(x + (y - x) * t) for x, y in zip(a, b))


def draw():
    img = Image.new("RGB", (S, S))
    d = ImageDraw.Draw(img)
    for y in range(S):
        d.line([(0, y), (S, y)], fill=lerp((24, 150, 108), (6, 78, 62), y / S))
    # Photo card
    card = Image.new("RGB", (900, 1000), (255, 250, 238))
    c = ImageDraw.Draw(card)
    c.rectangle([70, 70, 830, 760], fill=(255, 196, 107))
    c.ellipse([560, 170, 710, 320], fill=(255, 250, 238))
    c.polygon([(70, 640), (330, 330), (560, 600), (650, 510), (830, 690), (830, 760), (70, 760)], fill=(214, 92, 71))
    mask = Image.new("L", card.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, 899, 999], 90, fill=255)
    img.paste(card, (574, 330), mask)
    # Tray in front of the card
    d.rounded_rectangle([344, 1130, 1704, 1720], 150, fill=(255, 255, 255))
    d.polygon([(1024, 1235), (1254, 1465), (1106, 1465), (1106, 1620), (942, 1620), (942, 1465), (794, 1465)], fill=(11, 115, 84))
    return img


icon = draw()
ios = ROOT / "ios/App/Assets.xcassets"
(ios / "AppIcon.appiconset").mkdir(parents=True, exist_ok=True)
icon.resize((1024, 1024), Image.LANCZOS).save(ios / "AppIcon.appiconset/icon.png")
info = {"author": "xcode", "version": 1}
(ios / "Contents.json").write_text(json.dumps({"info": info}))
(ios / "AppIcon.appiconset/Contents.json").write_text(json.dumps(
    {"images": [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}], "info": info}))


def color(name, light, dark):
    def entry(rgb):
        return {"color-space": "srgb", "components": dict(zip(("red", "green", "blue", "alpha"), [f"{v / 255:.3f}" for v in rgb] + ["1.000"]))}
    p = ios / f"{name}.colorset"
    p.mkdir(exist_ok=True)
    (p / "Contents.json").write_text(json.dumps({"colors": [
        {"idiom": "universal", "color": entry(light)},
        {"idiom": "universal", "appearances": [{"appearance": "luminosity", "value": "dark"}], "color": entry(dark)}], "info": info}))


color("AccentColor", (11, 115, 84), (70, 200, 155))

rounded = icon.convert("RGBA")
m = Image.new("L", (S, S), 0)
ImageDraw.Draw(m).rounded_rectangle([0, 0, S - 1, S - 1], 440, fill=255)
rounded.putalpha(m)
rounded.resize((256, 256), Image.LANCZOS).save(ROOT / "receiver/Receiver.App/app.ico", sizes=[(n, n) for n in (16, 24, 32, 48, 64, 128, 256)])
rounded.resize((256, 256), Image.LANCZOS).save(ROOT / "receiver/Receiver.App/app.png")
