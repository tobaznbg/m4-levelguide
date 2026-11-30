"""Step icons for m4-levelguide: SVG -> PNG (Edge headless, transparent) -> TGA 64x64 (top-left origin, 8 bit alpha).
Usage: python make.py <out dir>"""
import os, subprocess, zlib, struct, sys

OUT = sys.argv[1]
HERE = os.path.dirname(os.path.abspath(__file__))
EDGE = r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"
DEFS = """<defs>
<linearGradient id="g" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff6b0"/><stop offset="0.35" stop-color="#ffd100"/><stop offset="0.8" stop-color="#e08a00"/><stop offset="1" stop-color="#a85a00"/></linearGradient>
<linearGradient id="s" x1="0" y1="0" x2="1" y2="0"><stop offset="0" stop-color="#ffffff"/><stop offset="0.45" stop-color="#cdd6df"/><stop offset="0.55" stop-color="#8e9aa6"/><stop offset="1" stop-color="#5d6771"/></linearGradient>
<linearGradient id="l" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#b8824a"/><stop offset="1" stop-color="#5a3412"/></linearGradient>
<linearGradient id="st" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#b9bcc2"/><stop offset="1" stop-color="#4f5257"/></linearGradient>
<linearGradient id="b" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#9fe8ff"/><stop offset="1" stop-color="#1066c8"/></linearGradient>
<linearGradient id="r" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ff7a5c"/><stop offset="1" stop-color="#a00f0f"/></linearGradient>
<linearGradient id="gr" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#8dff7a"/><stop offset="1" stop-color="#1c8a1c"/></linearGradient>
<linearGradient id="c" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#d7e4f2"/><stop offset="0.5" stop-color="#8fa9c4"/><stop offset="1" stop-color="#4a6683"/></linearGradient>
</defs>"""

SWORD = """<path d="M28.5 8 L32 2 L35.5 8 L35.5 36 L28.5 36 Z" fill="url(#s)" stroke-width="3"/>
<path d="M19 35 Q32 32 45 35 L45 40 Q32 38 19 40 Z" fill="url(#g)" stroke-width="3"/>
<rect x="29.5" y="40" width="5" height="10" fill="url(#l)" stroke-width="2.5"/>"""

ICONS = {
    "kill": """<g transform="rotate(45 32 32)">
<path d="M27.5 7 L32 0 L36.5 7 L36.5 38 L27.5 38 Z" fill="url(#s)" stroke-width="3.5"/>
<path d="M32 3 L32 37" stroke="#ffffff" stroke-width="1" opacity="0.7"/>
<path d="M15 37 Q32 33 49 37 L49 43 Q32 40 15 43 Z" fill="url(#g)" stroke-width="3.5"/>
<rect x="28.5" y="43" width="7" height="12" fill="url(#l)" stroke-width="3"/>
<circle cx="32" cy="59" r="5" fill="url(#g)" stroke-width="3"/></g>""",
    "loot": """<path d="M19 25 Q8 58 32 60 Q56 58 45 25 Z" fill="url(#l)" stroke-width="3.5"/>
<path d="M23 31 Q17 45 21 54" stroke="#d9a46a" stroke-width="2.2" fill="none" opacity="0.8"/>
<path d="M22 26 L18 13 Q32 20 46 13 L42 26 Z" fill="url(#l)" stroke-width="3.5"/>
<path d="M19 22 Q32 28 45 22 L45 28 Q32 33 19 28 Z" fill="url(#g)" stroke-width="3"/>
<circle cx="41" cy="47" r="8" fill="url(#g)" stroke-width="3"/>
<path d="M38 44 L38 50 M41 43 L41 51 M44 44 L44 50" stroke="#a85a00" stroke-width="1.5"/>""",
    "use": """<rect x="26.5" y="4" width="11" height="8" rx="2" fill="url(#l)" stroke-width="3"/>
<rect x="27.5" y="11" width="9" height="11" fill="#c9d6e2" stroke-width="3"/>
<circle cx="32" cy="40" r="19" fill="#d8e4ee" stroke-width="3.5"/>
<path d="M14 41 Q32 33 50 41 Q49 58 32 59 Q15 58 14 41 Z" fill="url(#b)" stroke="none"/>
<circle cx="32" cy="40" r="19" fill="none" stroke-width="3.5"/>
<path d="M21 31 Q24 25 30 24" stroke="#ffffff" stroke-width="3" fill="none"/>
<circle cx="40" cy="48" r="2" fill="#e8f9ff" stroke="none"/><circle cx="27" cy="52" r="1.5" fill="#e8f9ff" stroke="none"/>""",
    "object": '<g fill="url(#g)" stroke-width="3">'
    + "".join(f'<rect x="27.5" y="4" width="9" height="13" rx="1.5" transform="rotate({a} 32 32)"/>' for a in range(0, 360, 45))
    + """</g><circle cx="32" cy="32" r="18" fill="url(#g)" stroke-width="3.5"/>
<circle cx="32" cy="32" r="7" fill="#2a1a06" stroke-width="3.5"/>
<path d="M20 27 Q23 18 31 16" stroke="#fffbe0" stroke-width="2.4" fill="none"/>""",
    "fly": """<path d="M32 38 C22 17 7 15 2 24 C9 26 10 30 8 34 C15 32 17 37 14 41 C21 38 26 42 25 47 Q30 43 32 38 Z" fill="url(#g)" stroke-width="3"/>
<path d="M32 38 C42 17 57 15 62 24 C55 26 54 30 56 34 C49 32 47 37 50 41 C43 38 38 42 39 47 Q34 43 32 38 Z" fill="url(#g)" stroke-width="3"/>
<path d="M28 32 C21 22 11 19 7 23 M36 32 C43 22 53 19 57 23" stroke="#fffbe0" stroke-width="2" fill="none"/>
<path d="M13 31 L20 33 M15 37 L22 38 M51 31 L44 33 M49 37 L42 38" stroke="#a85a00" stroke-width="1.5"/>
<circle cx="32" cy="42" r="5.5" fill="url(#g)" stroke-width="3"/>""",
    "hearth": """<path d="M13 36 Q11 12 32 10 Q53 12 51 36 Q49 58 32 58 Q15 58 13 36 Z" fill="url(#st)" stroke-width="3.5"/>
<path d="M19 26 Q22 16 32 14" stroke="#e4e6ea" stroke-width="2.4" fill="none"/>
<circle cx="32" cy="36" r="11" fill="#0d2f5a" stroke-width="3"/>
<path d="M32 27 L32 45 M24 36 L40 36 M26.5 30.5 L37.5 41.5 M37.5 30.5 L26.5 41.5" stroke="url(#b)" stroke-width="2.6"/>""",
    "learn": """<path d="M33 39 C24 21 10 19 5 27 C12 29 13 33 11 37 C18 35 20 40 17 44 C24 41 28 45 28 49 Q31 45 33 39 Z" fill="url(#g)" stroke-width="3"/>
<path d="M29 33 C22 25 13 23 9 26" stroke="#fffbe0" stroke-width="2" fill="none"/>
<circle cx="45" cy="45" r="13" fill="url(#gr)" stroke-width="3"/>
<path d="M45 37.5 L45 52.5 M37.5 45 L52.5 45" stroke="#000" stroke-width="7"/>
<path d="M45 37.5 L45 52.5 M37.5 45 L52.5 45" stroke="#ffffff" stroke-width="3.5"/>""",
    # footprints, as in the first draft (29.11.2026: "the first walking symbol was better")
    "walk": """<g transform="rotate(-14 22 40)"><ellipse cx="22" cy="34" rx="7.5" ry="11.5" fill="url(#g)" stroke-width="3"/><ellipse cx="22" cy="52" rx="6" ry="5.5" fill="url(#g)" stroke-width="3"/>
<path d="M18 28 Q19 24 22 24" stroke="#fffbe0" stroke-width="2" fill="none"/></g>
<g transform="rotate(14 42 26)"><ellipse cx="42" cy="17" rx="7.5" ry="11.5" fill="url(#g)" stroke-width="3"/><ellipse cx="42" cy="35" rx="6" ry="5.5" fill="url(#g)" stroke-width="3"/>
<path d="M38 11 Q39 7 42 7" stroke="#fffbe0" stroke-width="2" fill="none"/></g>""",
    "abandon": """<circle cx="32" cy="32" r="22" fill="url(#r)" stroke-width="3.5"/>
<path d="M22 22 L42 42 M42 22 L22 42" stroke-width="11"/>
<path d="M22 22 L42 42 M42 22 L22 42" stroke="#fff1e8" stroke-width="5"/>
<path d="M16 24 Q20 14 30 11" stroke="#ffb3a0" stroke-width="2.4" fill="none"/>""",
    "grind": f'<g transform="rotate(40 32 32)">{SWORD}</g><g transform="rotate(-40 32 32)">{SWORD}</g>',
    # a finished quest the plan turns in later (map badge on the game's "?", 30.11.2026: "eine Uhr ist perfekt"):
    # grey-blue, not green (green is the next NPC) nor yellow (the game's "turn in now")
    "clock": """<circle cx="32" cy="32" r="27" fill="url(#c)" stroke-width="3.5"/>
<circle cx="32" cy="32" r="20" fill="#f2f6fa" stroke-width="3"/><path d="M32 15 L32 19" stroke="#33465a" stroke-width="2.6" transform="rotate(0 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(30 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(60 32 32)"/><path d="M32 15 L32 19" stroke="#33465a" stroke-width="2.6" transform="rotate(90 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(120 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(150 32 32)"/><path d="M32 15 L32 19" stroke="#33465a" stroke-width="2.6" transform="rotate(180 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(210 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(240 32 32)"/><path d="M32 15 L32 19" stroke="#33465a" stroke-width="2.6" transform="rotate(270 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(300 32 32)"/><path d="M32 16.5 L32 19" stroke="#33465a" stroke-width="1.6" transform="rotate(330 32 32)"/>
<path d="M32 32 L32 20.5" stroke="#1d2a38" stroke-width="3.2"/>
<path d="M32 32 L41 37" stroke="#1d2a38" stroke-width="3.2"/>
<circle cx="32" cy="32" r="2.6" fill="#1d2a38" stroke="none"/>
<path d="M12 25 Q16 13 28 9" stroke="#f4f8fc" stroke-width="2.4" fill="none" opacity="0.8"/>""",
    # leave the cave: a stone arch with a dark opening, a gold arrow coming out of it
    "cave": """<path d="M4 60 L4 34 Q4 6 32 6 Q60 6 60 34 L60 60 Z" fill="url(#st)" stroke-width="3.5"/>
<path d="M10 30 Q14 14 30 11" stroke="#e4e6ea" stroke-width="2.4" fill="none" opacity="0.8"/>
<path d="M15 60 L15 37 Q15 19 32 19 Q49 19 49 37 L49 60 Z" fill="#1b1612" stroke-width="3"/>
<path d="M20 42 L38 42 L38 32 L56 47 L38 62 L38 52 L20 52 Z" fill="url(#g)" stroke-width="3"/>""",
}


def png_rgba(path):
    d = open(path, "rb").read()
    w, h = struct.unpack(">II", d[16:24])
    assert d[24] == 8 and d[25] == 6, "not RGBA8"
    i, idat = 8, b""
    while i < len(d):
        n = struct.unpack(">I", d[i:i + 4])[0]
        if d[i + 4:i + 8] == b"IDAT": idat += d[i + 8:i + 8 + n]
        i += 12 + n
    raw = zlib.decompress(idat)
    bpp, stride = 4, w * 4
    out, prev, p = bytearray(), bytearray(stride), 0
    for _ in range(h):
        f = raw[p]; line = bytearray(raw[p + 1:p + 1 + stride]); p += 1 + stride
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b = prev[x]
            c = prev[x - bpp] if x >= bpp else 0
            if f == 1: line[x] = (line[x] + a) & 255
            elif f == 2: line[x] = (line[x] + b) & 255
            elif f == 3: line[x] = (line[x] + (a + b) // 2) & 255
            elif f == 4:
                pa, pb, pc = abs(b - c), abs(a - c), abs(a + b - 2 * c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        out += line; prev = line
    return w, h, out


def write_tga(path, w, h, rgba):
    hdr = struct.pack("<BBBHHBHHHHBB", 0, 0, 2, 0, 0, 0, 0, 0, w, h, 32, 0x28)
    px = bytearray()
    for i in range(0, len(rgba), 4):
        r, g, b, a = rgba[i:i + 4]
        px += bytes((b, g, r, a))
    open(path, "wb").write(hdr + px)


os.makedirs(OUT, exist_ok=True)
for name, body in ICONS.items():
    html = os.path.join(HERE, name + ".html")
    png = os.path.join(HERE, name + ".png")
    open(html, "w", encoding="utf-8").write(
        '<html><body style="margin:0;background:transparent"><svg width="64" height="64" viewBox="0 0 64 64" '
        f'xmlns="http://www.w3.org/2000/svg">{DEFS}<g stroke="#000" stroke-linejoin="round" stroke-linecap="round">{body}</g></svg></body></html>')
    if os.path.exists(png): os.remove(png)
    subprocess.run([EDGE, "--headless", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                    "--default-background-color=00000000", "--window-size=64,64", "--screenshot=" + png,
                    "file:///" + html.replace("\\", "/")], capture_output=True, timeout=60)
    w, h, px = png_rgba(png)
    opaque = sum(1 for i in range(3, len(px), 4) if px[i] > 0)
    write_tga(os.path.join(OUT, name + ".tga"), w, h, px)
    print(name, w, h, "opaque px", opaque)
