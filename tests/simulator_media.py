"""Test pictures for the simulator, and a check that they reached the "PC" byte for byte.

simulator_media.py make <folder>            draws the pictures
simulator_media.py check <folder> <saved>   compares them with what the receiver saved
"""
import hashlib, math, os, pathlib, struct, sys, zlib

SCENES = [((246, 179, 107), (217, 97, 76), (91, 47, 69)), ((159, 211, 234), (75, 148, 168), (36, 86, 79)),
          ((243, 223, 180), (201, 154, 85), (107, 90, 52)), ((44, 62, 102), (106, 91, 147), (22, 31, 56)),
          ((191, 224, 196), (93, 155, 107), (43, 90, 63)), ((244, 196, 192), (185, 121, 138), (90, 58, 82))]


def png(path, w, h, rows, level=6):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    raw = b"".join(b"\0" + r for r in rows)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(raw, level)) + chunk(b"IEND", b""))


def make(folder):
    folder.mkdir(parents=True, exist_ok=True)
    w = h = 360
    for n in range(23):
        sky, hill, front = SCENES[n % len(SCENES)]
        rows = []
        for y in range(h):
            row = bytearray()
            for x in range(w):
                back = h * (0.5 + 0.13 * math.sin(x / 55 + n * 1.7))
                near = h * (0.76 + 0.07 * math.sin(x / 80 + n * 2.9))
                sun = (x - 80 - n * 37 % 200) ** 2 + (y - 80) ** 2 < 900
                row += bytes(front if y > near else hill if y > back else (255, 248, 230) if sun else sky)
            rows.append(bytes(row))
        png(folder / f"scene{n:02}.png", w, h, rows)
    # Incompressible, about 40 MB, so it has to travel in several chunks.
    png(folder / "large.png", 4000, 3400, [os.urandom(4000 * 3) for _ in range(3400)], 0)


def digests(folder):
    return {hashlib.sha256(p.read_bytes()).hexdigest(): p.name for p in folder.rglob("*") if p.is_file() and ".pcupload" not in p.parts}


def check(source, saved):
    want, got = digests(source), digests(saved)
    missing = [name for h, name in want.items() if h not in got]
    print(f"{len(want) - len(missing)} of {len(want)} pictures arrived byte for byte; {len(got)} files on the PC")
    leftovers = list((saved / ".pcupload").glob("*")) if (saved / ".pcupload").exists() else []
    print("unfinished pieces left behind:", len(leftovers))
    sys.exit(1 if missing or leftovers else 0)


if sys.argv[1] == "make":
    make(pathlib.Path(sys.argv[2]))
else:
    check(pathlib.Path(sys.argv[2]), pathlib.Path(sys.argv[3]))
