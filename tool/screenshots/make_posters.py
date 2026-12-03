"""Google Play store posters (phone screenshots + feature graphic).

Builds 8 portrait posters (1080x1920) and the 1024x500 feature graphic from
real phone captures in tool/screenshots/captures/ (status bar already
cleaned). Output goes to store_listing/screenshots/.

    python tool/screenshots/make_posters.py

Design: deep-navy canvas with a soft glow in each tool's accent colour, a
small kicker pill, a two-line headline whose key phrase carries the accent
gradient, a one-line benefit, and the real screen in a slim phone frame that
bleeds off the bottom edge. Floating chips call out the main benefits.
"""
from __future__ import annotations

import os
from dataclasses import dataclass, field

from PIL import Image, ImageChops, ImageDraw, ImageFilter, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CAPS = os.path.join(HERE, "captures")
FONTS = os.path.join(HERE, "fonts")
OUT = os.path.join(ROOT, "store_listing", "screenshots")

W, H = 1080, 1920
SS = 2  # supersampling for smooth edges

BG_TOP = (14, 14, 34)
BG_BOTTOM = (8, 8, 20)
WHITE = (247, 247, 255)
MUTED = (178, 178, 210)


def font(weight: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(os.path.join(FONTS, f"PlusJakartaSans-{weight}.ttf"), size)


# ── primitives ──────────────────────────────────────────────────────────────

def vgradient(size, top, bottom):
    w, h = size
    g = Image.new("RGB", (1, h))
    for y in range(h):
        t = y / max(1, h - 1)
        g.putpixel((0, y), tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3)))
    return g.resize((w, h))


def hgradient(size, left, right):
    w, h = size
    g = Image.new("RGB", (w, 1))
    for x in range(w):
        t = x / max(1, w - 1)
        g.putpixel((x, 0), tuple(int(left[i] + (right[i] - left[i]) * t) for i in range(3)))
    return g.resize((w, h))


def glow(canvas: Image.Image, center, radius, color, strength):
    """Additive soft radial glow."""
    layer = Image.new("L", canvas.size, 0)
    d = ImageDraw.Draw(layer)
    cx, cy = center
    d.ellipse((cx - radius, cy - radius, cx + radius, cy + radius), fill=int(255 * strength))
    layer = layer.filter(ImageFilter.GaussianBlur(radius * 0.55))
    tint = Image.new("RGB", canvas.size, color)
    canvas.paste(ImageChops.add(canvas, ImageChops.multiply(tint, Image.merge("RGB", [layer] * 3))))


def rounded_mask(size, radius):
    w, h = size
    m = Image.new("L", (w * SS, h * SS), 0)
    ImageDraw.Draw(m).rounded_rectangle((0, 0, w * SS - 1, h * SS - 1), radius=radius * SS, fill=255)
    return m.resize((w, h), Image.LANCZOS)


def dot_grid(canvas, color=(255, 255, 255), alpha=10, step=36):
    layer = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for y in range(step // 2, canvas.size[1], step):
        for x in range(step // 2, canvas.size[0], step):
            d.ellipse((x - 1.5, y - 1.5, x + 1.5, y + 1.5), fill=color + (alpha,))
    # fade the grid out towards the bottom
    fade = vgradient(canvas.size, (255, 255, 255), (0, 0, 0)).convert("L")
    layer.putalpha(ImageChops.multiply(layer.getchannel("A"), fade))
    canvas.paste(layer, (0, 0), layer)


# ── phone ───────────────────────────────────────────────────────────────────

def phone(screen_path: str, width: int) -> Image.Image:
    """Screen inside a slim dark frame, as RGBA."""
    scr = Image.open(screen_path).convert("RGB")
    sw = width
    sh = round(scr.height * sw / scr.width)
    scr = scr.resize((sw, sh), Image.LANCZOS)
    bezel = round(width * 0.022)
    r_screen = round(width * 0.11)
    fw, fh = sw + 2 * bezel, sh + 2 * bezel
    frame = Image.new("RGBA", (fw, fh), (0, 0, 0, 0))
    body = Image.new("RGBA", (fw, fh), (12, 12, 20, 255))
    frame.paste(body, (0, 0), rounded_mask((fw, fh), r_screen + bezel))
    # thin metallic rim
    rim = Image.new("RGBA", (fw * SS, fh * SS), (0, 0, 0, 0))
    ImageDraw.Draw(rim).rounded_rectangle(
        (1, 1, fw * SS - 2, fh * SS - 2), radius=(r_screen + bezel) * SS,
        outline=(255, 255, 255, 46), width=3 * SS)
    rim = rim.resize((fw, fh), Image.LANCZOS)
    frame.alpha_composite(rim)
    frame.paste(scr, (bezel, bezel), rounded_mask((sw, sh), r_screen))
    # camera punch-hole
    d = ImageDraw.Draw(frame)
    cx, cy, cr = fw // 2, bezel + round(sw * 0.035), round(sw * 0.014)
    d.ellipse((cx - cr, cy - cr, cx + cr, cy + cr), fill=(5, 5, 10, 255))
    return frame


def place_phone(canvas, ph: Image.Image, xy, accent, shadow=True):
    x, y = xy
    if shadow:
        sh = Image.new("L", canvas.size, 0)
        ImageDraw.Draw(sh).rounded_rectangle((x + 20, y + 50, x + ph.width - 20, y + ph.height + 40),
                                             radius=120, fill=200)
        sh = sh.filter(ImageFilter.GaussianBlur(50))
        canvas.paste(Image.new("RGB", canvas.size, (0, 0, 0)), (0, 0), sh)
        glow(canvas, (x + ph.width // 2, y + ph.height // 3), ph.width * 0.55, accent[1], 0.22)
    canvas.paste(ph, (x, y), ph)


# ── text ────────────────────────────────────────────────────────────────────

def gradient_text(canvas, xy, text, fnt, c1, c2, anchor="la"):
    d = ImageDraw.Draw(canvas)
    box = [round(v) for v in d.textbbox(xy, text, font=fnt, anchor=anchor)]
    w, h = box[2] - box[0], box[3] - box[1]
    mask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(mask).text((xy[0] - box[0], xy[1] - box[1]), text, font=fnt, fill=255, anchor=anchor)
    canvas.paste(hgradient((w, h), c1, c2), (box[0], box[1]), mask)


def headline(canvas, lines, y, accent, size=88, line_h=104):
    """Centre-aligned lines; text inside [brackets] gets the accent gradient."""
    fnt = font("ExtraBold", size)
    d = ImageDraw.Draw(canvas)
    for i, line in enumerate(lines):
        parts, accent_on, buf = [], False, ""
        for ch in line:
            if ch in "[]":
                if buf:
                    parts.append((buf, accent_on))
                buf, accent_on = "", ch == "["
            else:
                buf += ch
        if buf:
            parts.append((buf, accent_on))
        total = sum(d.textlength(p, font=fnt) for p, _ in parts)
        x = (W - total) / 2
        ly = y + i * line_h
        for p, on in parts:
            if on:
                gradient_text(canvas, (x, ly), p, fnt, accent[0], accent[1])
            else:
                d.text((x, ly), p, font=fnt, fill=WHITE)
            x += d.textlength(p, font=fnt)
    return y + len(lines) * line_h


def kicker(canvas, text, y, accent):
    fnt = font("Bold", 30)
    d = ImageDraw.Draw(canvas)
    tw = d.textlength(text, font=fnt)
    pw, ph = int(tw + 76), 62
    x = (W - pw) // 2
    pill = Image.new("RGBA", (pw * SS, ph * SS), (0, 0, 0, 0))
    pd = ImageDraw.Draw(pill)
    pd.rounded_rectangle((0, 0, pw * SS - 1, ph * SS - 1), radius=ph * SS // 2,
                         fill=accent[0] + (40,), outline=accent[0] + (120,), width=2 * SS)
    pill = pill.resize((pw, ph), Image.LANCZOS)
    canvas.paste(pill, (x, y), pill)
    # accent dot + label
    d.ellipse((x + 26, y + ph // 2 - 7, x + 40, y + ph // 2 + 7), fill=accent[1])
    d.text((x + 52, y + ph // 2 + 1), text, font=fnt, fill=tuple(min(255, c + 90) for c in accent[0]),
           anchor="lm")


def subline(canvas, text, y, size=36):
    d = ImageDraw.Draw(canvas)
    d.text((W // 2, y), text, font=font("Medium", size), fill=MUTED, anchor="ma")


CHIP_FONT_SIZE = 30
CHIP_H = 80


def chip_width(canvas, text):
    return int(ImageDraw.Draw(canvas).textlength(text, font=font("Bold", CHIP_FONT_SIZE)) + CHIP_H + 40)


def chip_row(canvas, chips, y, accent):
    """Centred row of chips over a dark fade at the bottom of the canvas."""
    fade_h = H - y + 330
    # smoothstep ramp that is fully opaque from 55% of the way down
    ramp = Image.new("L", (1, fade_h))
    for i in range(fade_h):
        t = min(1.0, i / (fade_h * 0.55))
        ramp.putpixel((0, i), int(255 * t * t * (3 - 2 * t)))
    canvas.paste(Image.new("RGB", (W, fade_h), BG_BOTTOM), (0, H - fade_h), ramp.resize((W, fade_h)))
    gap = 22
    widths = [chip_width(canvas, t) for t, _ in chips]
    x = (W - sum(widths) - gap * (len(chips) - 1)) // 2
    for (text, icon), w in zip(chips, widths):
        chip(canvas, text, (x, y), accent, icon)
        x += w + gap


def chip(canvas, text, xy, accent, icon="check"):
    """Glass pill with an accent icon disc; xy is the pill's left-centre."""
    fnt = font("Bold", CHIP_FONT_SIZE)
    d = ImageDraw.Draw(canvas)
    ph = CHIP_H
    pw = chip_width(canvas, text)
    x, y = xy[0], xy[1] - ph // 2
    sh = Image.new("L", canvas.size, 0)
    ImageDraw.Draw(sh).rounded_rectangle((x + 6, y + 18, x + pw - 6, y + ph + 14), radius=ph // 2, fill=170)
    canvas.paste(Image.new("RGB", canvas.size, (0, 0, 0)), (0, 0), sh.filter(ImageFilter.GaussianBlur(18)))
    pill = Image.new("RGBA", (pw * SS, ph * SS), (0, 0, 0, 0))
    pd = ImageDraw.Draw(pill)
    pd.rounded_rectangle((0, 0, pw * SS - 1, ph * SS - 1), radius=ph * SS // 2,
                         fill=(28, 28, 52, 245), outline=(255, 255, 255, 40), width=2 * SS)
    r = (ph - 24) * SS // 2
    cx, cy = 12 * SS + r, ph * SS // 2
    disc = hgradient((2 * r, 2 * r), accent[0], accent[1])
    dm = Image.new("L", (2 * r, 2 * r), 0)
    ImageDraw.Draw(dm).ellipse((0, 0, 2 * r - 1, 2 * r - 1), fill=255)
    pill.paste(disc, (cx - r, cy - r), dm)
    w2 = 5 * SS
    if icon == "check":
        pd.line([(cx - r * 0.38, cy + r * 0.02), (cx - r * 0.08, cy + r * 0.32), (cx + r * 0.42, cy - r * 0.3)],
                fill=(255, 255, 255, 255), width=w2, joint="curve")
    elif icon == "bolt":
        pd.polygon([(cx + r * 0.1, cy - r * 0.55), (cx - r * 0.35, cy + r * 0.08), (cx - r * 0.02, cy + r * 0.08),
                    (cx - r * 0.12, cy + r * 0.55), (cx + r * 0.35, cy - r * 0.08), (cx + r * 0.02, cy - r * 0.08)],
                   fill=(255, 255, 255, 255))
    elif icon == "lock":
        pd.rounded_rectangle((cx - r * 0.36, cy - r * 0.05, cx + r * 0.36, cy + r * 0.45), radius=r * 0.1,
                             fill=(255, 255, 255, 255))
        pd.arc((cx - r * 0.24, cy - r * 0.5, cx + r * 0.24, cy + r * 0.1), 180, 360,
               fill=(255, 255, 255, 255), width=w2)
    elif icon == "globe":
        pd.ellipse((cx - r * 0.42, cy - r * 0.42, cx + r * 0.42, cy + r * 0.42), outline=(255, 255, 255, 255),
                   width=w2 - SS)
        pd.ellipse((cx - r * 0.18, cy - r * 0.42, cx + r * 0.18, cy + r * 0.42), outline=(255, 255, 255, 255),
                   width=w2 - SS)
        pd.line([(cx - r * 0.42, cy), (cx + r * 0.42, cy)], fill=(255, 255, 255, 255), width=w2 - SS)
    pill = pill.resize((pw, ph), Image.LANCZOS)
    canvas.paste(pill, (x, y), pill)
    d.text((x + ph + 8, y + ph // 2 + 1), text, font=fnt, fill=WHITE, anchor="lm")


# ── poster ──────────────────────────────────────────────────────────────────

@dataclass
class Poster:
    name: str
    screen: str
    kicker: str
    lines: list
    sub: str
    accent: tuple
    chips: list = field(default_factory=list)  # (text, (x, y), icon)
    back_screen: str | None = None


def background(accent):
    c = vgradient((W, H), BG_TOP, BG_BOTTOM)
    glow(c, (W * 0.15, 260), 520, accent[0], 0.30)
    glow(c, (W * 0.92, 900), 560, accent[1], 0.22)
    dot_grid(c)
    return c


def render(p: Poster):
    c = background(p.accent)
    kicker(c, p.kicker, 118, p.accent)
    y = headline(c, p.lines, 214, p.accent)
    subline(c, p.sub, y + 26)
    top = y + 128
    if p.back_screen:
        back = phone(os.path.join(CAPS, p.back_screen), 600)
        back = back.rotate(-6, resample=Image.BICUBIC, expand=True)
        place_phone(c, back, (W - back.width + 70, top + 40), p.accent)
        front = phone(os.path.join(CAPS, p.screen), 600)
        front = front.rotate(5, resample=Image.BICUBIC, expand=True)
        place_phone(c, front, (-60, top + 130), p.accent)
    else:
        ph = phone(os.path.join(CAPS, p.screen), 780)
        place_phone(c, ph, ((W - ph.width) // 2, top), p.accent)
    if p.chips:
        chip_row(c, [(text, icon) for text, _, icon in p.chips], H - 120, p.accent)
    c.save(os.path.join(OUT, p.name + ".png"), optimize=True)
    return c


BRAND = ((124, 107, 255), (58, 168, 255))
POSTERS = [
    Poster("phone_1", "home.png", "53 TOOLS  ·  ONE APP",
           ["Every tool you need,", "in [one small app]"],
           "Scan, PDF, photo, translate and more", BRAND,
           [("Works offline", (40, 1150), "bolt"), ("12 languages", (-40, 1560), "globe")]),
    Poster("phone_2", "reader_library.png", "NEW  ·  PDF READER",
           ["Open any PDF", "in [one tap]"],
           "From WhatsApp, email or Downloads", ((255, 92, 122), (255, 154, 98)),
           [("Remembers your page", (-40, 1180), "check"), ("Search & read aloud", (40, 1600), "check")]),
    Poster("phone_3", "reader_night.png", "DAY  ·  SEPIA  ·  NIGHT",
           ["Easy on your eyes,", "[day or night]"],
           "Three reading modes for any PDF", ((255, 179, 71), (255, 107, 107)),
           [], back_screen="reader_sepia.png"),
    Poster("phone_4", "passport_photo.png", "NEW  ·  PASSPORT PHOTO",
           ["Passport photos,", "[made at home]"],
           "Country sizes, white background, print sheet", ((142, 124, 255), (91, 140, 255)),
           [("35 × 45 mm & 2 × 2 in", (-40, 1230), "check"), ("300 DPI print sheet", (40, 1620), "check")]),
    Poster("phone_5", "compress_to_size.png", "NEW  ·  EXACT FILE SIZE",
           ["The exact KB", "[forms ask for]"],
           "20 KB, 50 KB, 100 KB for SSC, IBPS, PPSC…", ((46, 204, 138), (34, 193, 195)),
           [("Photo, signature or PDF", (40, 1180), "check"), ("Works offline", (-40, 1610), "bolt")]),
    Poster("phone_6", "id_card_scan.png", "NEW  ·  ID CARD SCANNER",
           ["Both sides of your ID", "[on one page]"],
           "CNIC, Aadhaar or licence, at actual size", ((58, 168, 255), (110, 91, 255)),
           [("Ready to print", (-40, 1250), "check"), ("Stays on your phone", (40, 1640), "lock")]),
    Poster("phone_7", "camera_translate.png", "NEW  ·  CAMERA TRANSLATE",
           ["Point, shoot,", "[understand]"],
           "Signs, menus and forms, translated on the photo", ((0, 198, 255), (34, 225, 176)),
           [("On-device AI", (40, 1190), "bolt"), ("No internet needed", (-40, 1620), "check")]),
    Poster("phone_8", "sim_codes.png", "NEW  ·  BALANCE & SIM CODES",
           ["Check your balance", "in [one tap]"],
           "Jazz, Zong, Jio, Airtel, GP, Telkomsel & more", ((46, 204, 138), (124, 255, 178)),
           [("19 networks, 4 countries", (-40, 1260), "check"), ("Opens your dialer", (40, 1650), "check")]),
]


def feature_graphic():
    fw, fh = 1024, 500
    c = vgradient((fw, fh), (18, 16, 44), (8, 8, 22))
    glow(c, (180, 120), 330, BRAND[0], 0.35)
    glow(c, (900, 420), 360, BRAND[1], 0.28)
    dot_grid(c, step=28)
    icon = Image.open(os.path.join(ROOT, "store_listing", "icon_512.png")).convert("RGBA").resize((128, 128),
                                                                                                    Image.LANCZOS)
    icon_mask = rounded_mask((128, 128), 30)
    c.paste(icon, (64, 86), icon_mask)
    d = ImageDraw.Draw(c)
    big = font("ExtraBold", 66)
    d.text((64, 250), "Scan. Read.", font=big, fill=WHITE)
    gradient_text(c, (64, 324), "Convert.", big, BRAND[0], BRAND[1])
    d.text((66, 420), "53 tools  ·  Works offline  ·  Private", font=font("SemiBold", 24), fill=MUTED)
    # two tilted phones on the right
    for scr, x, y, ang in (("reader_day.png", 548, 78, 8), ("passport_photo.png", 712, 46, -6)):
        ph = phone(os.path.join(CAPS, scr), 236).rotate(ang, resample=Image.BICUBIC, expand=True)
        sh = Image.new("L", (fw, fh), 0)
        sh.paste(ph.getchannel("A"), (x + 14, y + 24))
        c.paste(Image.new("RGB", (fw, fh), (0, 0, 0)), (0, 0), sh.filter(ImageFilter.GaussianBlur(22)))
        c.paste(ph, (x, y), ph)
    c.save(os.path.join(OUT, "feature_graphic.png"), optimize=True)


if __name__ == "__main__":
    import sys
    only = set(sys.argv[1:])
    for p in POSTERS:
        if not only or p.name in only:
            render(p)
            print("wrote", p.name)
    if not only or "feature_graphic" in only:
        feature_graphic()
        print("wrote feature_graphic")
