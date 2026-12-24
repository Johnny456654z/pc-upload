"""Runs the real receiver and talks to it the way the iPhone app does."""
import base64, hashlib, hmac, http.client, json, os, pathlib, shutil, socket, subprocess, tempfile, time, unittest

from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

ROOT = pathlib.Path(__file__).resolve().parent.parent
PORT = 47811


class Phone:
    """One iPhone: its own private key, and the shared key once the PC has answered."""
    def __init__(self, name="Test iPhone"):
        self.private = ec.generate_private_key(ec.SECP256R1())
        self.public = self.private.public_key().public_bytes(Encoding.X962, PublicFormat.UncompressedPoint)
        self.name, self.id, self.shared = name, hashlib.sha256(self.public).hexdigest()[:32], b"none"

    def pair(self, ask=True):
        c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=10)
        c.request("POST", "/v1/pair", json.dumps({"name": self.name, "key": base64.b64encode(self.public).decode(), "ask": ask}))
        r = json.loads(c.getresponse().read())
        c.close()
        theirs = base64.b64decode(r["key"])
        assert r["id"] == hashlib.sha256(theirs).hexdigest()[:32]
        z = self.private.exchange(ec.ECDH(), ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(), theirs))
        self.shared = hashlib.sha256(z + b"pcupload-v1").digest()
        self.code = f"{int.from_bytes(hashlib.sha256(self.public + theirs).digest()[:3], 'big') % 10000:04}"
        return r["state"]


ME = Phone()


def sha(b):
    return hashlib.sha256(b).hexdigest()


def sign(text, phone=ME):
    return hmac.new(phone.shared, text.encode(), hashlib.sha256).hexdigest()


def call(method, target, body=b"", phone=ME, at=None, body_hash=None):
    t = str(int(at or time.time()))
    h = body_hash or sha(body)
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=60)
    c.request(method, target, body, {
        "X-PU-Time": t, "X-PU-Body": h, "X-PU-Sign": sign(f"{method}\n{target}\n{t}\n{h}", phone),
        "X-PU-Device": phone.id,
        "Content-Length": str(len(body))})
    r = c.getresponse()
    data = r.read()
    c.close()
    return r.status, json.loads(data) if data else {}


def post(target, value, **kw):
    return call("POST", target, json.dumps(value).encode(), **kw)


class ReceiverTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = pathlib.Path(tempfile.mkdtemp(prefix="pcupload-"))
        subprocess.run(["dotnet", "build", str(ROOT / "receiver/Receiver.Cli"), "-c", "Release", "-v", "q", "--nologo"], check=True)
        cls.dll = next((ROOT / "receiver/Receiver.Cli/bin/Release").rglob("Receiver.Cli.dll"))
        cls.book = cls.dir.with_suffix(".json")
        cls.start()
        assert ME.pair() == "waiting"
        cls.say("allow")
        assert ME.pair() == "allowed"

    @classmethod
    def say(cls, text):
        cls.proc.stdin.write(text + "\n")
        cls.proc.stdin.flush()
        while (line := cls.proc.stdout.readline().strip()).startswith("saved "):
            pass
        return line

    @classmethod
    def start(cls):
        cls.proc = subprocess.Popen(["dotnet", str(cls.dll), str(cls.dir), str(cls.book), str(PORT)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        assert cls.proc.stdout.readline().strip() == "ready"

    @classmethod
    def stop(cls):
        cls.proc.kill()
        cls.proc.wait()
        cls.proc.stdin.close()
        cls.proc.stdout.close()

    @classmethod
    def tearDownClass(cls):
        cls.stop()
        shutil.rmtree(cls.dir)
        cls.book.unlink()

    def begin(self, name, data, folder="Vacation"):
        return post("/v1/uploads/begin", {"folder": folder, "name": name, "size": len(data), "sha256": sha(data), "modifiedMs": 1700000000000})

    def upload(self, name, data, folder="Vacation"):
        s, b = self.begin(name, data, folder)
        self.assertEqual(s, 200, b)
        if b["status"] == "have":
            return b
        if data:
            s, c = call("PUT", f"/v1/uploads/{b['id']}/chunk?offset={b['offset']}", data[b["offset"]:])
            self.assertEqual(s, 200, c)
        s, f = call("POST", f"/v1/uploads/{b['id']}/finish")
        self.assertEqual(s, 200, f)
        return {**b, "name": f["name"]}

    def test_hello_proves_it_is_the_same_pc(self):
        s, b = call("GET", "/v1/hello?n=abc123")
        self.assertEqual(s, 200)
        self.assertEqual(b["proof"], sign("hello\nabc123"))
        self.assertGreater(b["freeBytes"], 0)

    def test_new_iphone_must_be_allowed_and_is_then_remembered(self):
        phone = Phone("Second iPhone")
        self.assertEqual(phone.pair(ask=False), "new")
        self.assertEqual(self.say("pending"), "none")
        self.assertEqual(call("GET", "/v1/hello?n=a", phone=phone)[0], 401)
        self.assertEqual(phone.pair(), "waiting")
        self.assertEqual(self.say("pending"), f"Second iPhone|{phone.code}")
        self.assertEqual(call("GET", "/v1/hello?n=a", phone=phone)[0], 401)
        # A third phone can't replace the question that's on screen.
        self.assertEqual(Phone("Sneaky").pair(), "waiting")
        self.assertEqual(self.say("pending"), f"Second iPhone|{phone.code}")
        self.say("allow")
        self.assertEqual(phone.pair(ask=False), "allowed")
        self.stop()
        self.start()
        self.assertEqual(phone.pair(ask=False), "allowed")
        self.assertEqual(call("GET", "/v1/hello?n=a", phone=phone)[0], 200)

    def test_refused_iphone_stays_out(self):
        phone = Phone("Stranger")
        phone.pair()
        self.say("refuse")
        self.assertEqual(phone.pair(), "refused")
        self.assertEqual(call("GET", "/v1/hello?n=a", phone=phone)[0], 401)

    def test_question_goes_away_when_the_iphone_gives_up(self):
        Phone("Gone").pair()
        time.sleep(6.5)
        self.assertEqual(self.say("allow"), "none")

    def test_impostor_old_time_and_unsigned_are_refused(self):
        impostor = Phone()
        impostor.pair(ask=False)
        impostor.id = ME.id
        self.assertEqual(call("GET", "/v1/hello?n=a", phone=impostor)[0], 401)
        self.assertEqual(call("GET", "/v1/hello?n=a", at=time.time() - 5000)[0], 403)
        c = http.client.HTTPConnection("127.0.0.1", PORT)
        c.request("GET", "/v1/hello")
        self.assertEqual(c.getresponse().status, 401)
        c.close()

    def test_changed_body_is_refused(self):
        self.assertEqual(call("POST", "/v1/folders/create", b'{"parent":"","name":"Evil"}', body_hash=sha(b"other"))[0], 401)
        self.assertFalse((self.dir / "Evil").exists())

    def test_saves_file_with_its_date(self):
        data = os.urandom(3_000_000)
        self.upload("IMG_1.HEIC", data, "Dates")
        p = self.dir / "Dates/IMG_1.HEIC"
        self.assertEqual(p.read_bytes(), data)
        self.assertEqual(int(p.stat().st_mtime), 1700000000)

    def test_duplicate_is_skipped_and_name_clash_keeps_both(self):
        self.upload("A.JPG", b"one", "Clash")
        self.assertEqual(self.begin("A.JPG", b"one", "Clash")[1]["status"], "have")
        self.assertEqual(self.upload("A.JPG", b"two", "Clash")["name"], "A (2).JPG")
        self.assertEqual(self.begin("A.JPG", b"two", "Clash")[1]["status"], "have")
        self.assertEqual((self.dir / "Clash/A.JPG").read_bytes(), b"one")
        self.assertEqual(len(list((self.dir / "Clash").iterdir())), 2)

    def test_resumes_after_receiver_restart_and_dropped_connection(self):
        data = os.urandom(20_000_000)
        cut = 8_000_000
        _, b = self.begin("big.MOV", data)
        self.assertEqual(call("PUT", f"/v1/uploads/{b['id']}/chunk?offset=0", data[:cut])[0], 200)
        # Drop the connection halfway through the next chunk.
        rest = data[cut:]
        target, t, h = f"/v1/uploads/{b['id']}/chunk?offset={cut}", str(int(time.time())), sha(rest)
        s = socket.create_connection(("127.0.0.1", PORT))
        s.sendall((f"PUT {target} HTTP/1.1\r\nHost: x\r\nContent-Length: {len(rest)}\r\nX-PU-Time: {t}\r\nX-PU-Device: {ME.id}\r\n"
                   f"X-PU-Body: {h}\r\nX-PU-Sign: {sign(f'PUT{chr(10)}{target}{chr(10)}{t}{chr(10)}{h}')}\r\n\r\n").encode() + rest[:3_000_000])
        s.close()
        time.sleep(1)
        self.stop()
        self.start()
        _, again = self.begin("big.MOV", data)
        self.assertEqual((again["id"], again["offset"]), (b["id"], cut))
        self.upload("big.MOV", data)
        self.assertEqual(sha((self.dir / "Vacation/big.MOV").read_bytes()), sha(data))

    def test_wrong_offset_damage_and_early_finish(self):
        data = b"x" * 1000
        _, b = self.begin("off.jpg", data)
        u = f"/v1/uploads/{b['id']}"
        s, r = call("PUT", f"{u}/chunk?offset=500", data[500:])
        self.assertEqual((s, r["offset"]), (409, 0))
        self.assertEqual(call("PUT", f"{u}/chunk?offset=0", data, body_hash=sha(b"no"))[0], 422)
        self.assertEqual(call("POST", f"{u}/finish")[0], 409)
        self.assertEqual(self.begin("off.jpg", data)[1]["offset"], 0)
        self.assertEqual(call("PUT", f"{u}/chunk?offset=0", data + b"extra")[0], 400)
        self.assertFalse((self.dir / "Vacation/off.jpg").exists())

    def test_whole_file_mismatch_is_not_saved(self):
        s, b = post("/v1/uploads/begin", {"folder": "Bad", "name": "bad.jpg", "size": 4, "sha256": sha(b"good"), "modifiedMs": 0})
        call("PUT", f"/v1/uploads/{b['id']}/chunk?offset=0", b"evil")
        self.assertEqual(call("POST", f"/v1/uploads/{b['id']}/finish")[0], 422)
        self.assertFalse((self.dir / "Bad").exists())

    def test_details_from_photos_are_saved_beside_the_photo(self):
        import xml.etree.ElementTree as ET
        ns = {"dc": "http://purl.org/dc/elements/1.1/", "rdf": "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
              "xmp": "http://ns.adobe.com/xap/1.0/", "exif": "http://ns.adobe.com/exif/1.0/"}
        folder, data = self.dir / "Captions", os.urandom(5000)
        post("/v1/folders/create", {"parent": "", "name": "Captions"})

        def send(name, data, details):
            s, r = post("/v1/uploads/begin", {"folder": "Captions", "name": name, "size": len(data), "sha256": sha(data), "modifiedMs": 1700000000000, "details": details})
            self.assertEqual(s, 200, r)
            if r["status"] == "upload":
                self.assertEqual(call("PUT", f"/v1/uploads/{r['id']}/chunk?offset=0", data)[0], 200)
                self.assertEqual(call("POST", f"/v1/uploads/{r['id']}/finish")[0], 200)
            return r["status"]

        text = "\u05d9\u05d5\u05dd \u05d4\u05d5\u05dc\u05d3\u05ea \U0001F382 <b>&\nsecond line\u0001"
        self.assertEqual(send("a.heic", data, {"caption": text, "keywords": ["sea", "a & b"], "rating": 4, "favorite": True, "albums": ["Trip"],
                                               "latitude": -33.8568, "longitude": 151.2153, "altitude": 12.5}), "upload")
        named = "a (\u05d9\u05d5\u05dd \u05d4\u05d5\u05dc\u05d3\u05ea \U0001F382 b & second line).heic"
        self.assertEqual((folder / named).read_bytes(), data) # The original is untouched.
        side = folder / (named + ".xmp")
        x = ET.parse(side)
        self.assertEqual(x.find(".//dc:description//rdf:li", ns).text, text.replace("\u0001", ""))
        self.assertEqual([e.text for e in x.findall(".//dc:subject//rdf:li", ns)], ["sea", "a & b"])
        self.assertEqual(x.find(".//xmp:Rating", ns).text, "4")
        self.assertEqual(x.find(".//exif:GPSLatitude", ns).text, "33,51.408000S")
        self.assertEqual(x.find(".//exif:GPSLongitude", ns).text, "151,12.918000E")
        # Sent again with a new caption: no second copy, but the caption is updated.
        self.assertEqual(send("a.heic", data, {"caption": "new"}), "have")
        side = folder / "a (new).heic.xmp"
        self.assertEqual(ET.parse(side).find(".//dc:description//rdf:li", ns).text, "new")
        # The text can't be written: the phone hears about it, and trying again only sends the text.
        blocked = folder / "c (keep me).heic.xmp"
        blocked.mkdir()
        other = os.urandom(700)
        s, r = self.begin("c.heic", other, "Captions")
        self.assertEqual(call("PUT", f"/v1/uploads/{r['id']}/chunk?offset=0", other)[0], 200)
        self.assertEqual(call("POST", f"/v1/uploads/{r['id']}/finish")[0], 200)
        again = {"folder": "Captions", "name": "c.heic", "size": 700, "sha256": sha(other), "modifiedMs": 1, "details": {"caption": "keep me"}}
        self.assertEqual(post("/v1/uploads/begin", again)[0], 500)
        blocked.rmdir()
        self.assertEqual(post("/v1/uploads/begin", again)[1]["status"], "have")
        self.assertIn("keep me", blocked.read_text("utf-8"))
        (folder / "c (keep me).heic").unlink()
        blocked.unlink()
        # Changed by another program: left alone.
        side.write_text(side.read_text("utf-8").replace("PC Upload", "Lightroom"), "utf-8")
        before = side.read_bytes()
        send("a.heic", data, {"caption": "new", "keywords": ["x"]})
        self.assertEqual(side.read_bytes(), before)
        # Nothing to add, no extra file. And details files don't count as photos.
        send("b.heic", os.urandom(900), {"latitude": 1.5, "longitude": 2.5, "takenMs": 1700000000000})
        self.assertEqual(sorted(f.name for f in folder.iterdir()), ["a (new).heic", "a (new).heic.xmp", "b.heic"])
        found = [f for f in post("/v1/folders/list", {"path": ""})[1]["folders"] if f["name"] == "Captions"][0]
        self.assertEqual(found["files"], 2)

    def test_captions_in_file_names(self):
        folder = self.dir / "Named"
        folder.mkdir()

        def send(name, data, caption):
            s, r = post("/v1/uploads/begin", {"folder": "Named", "name": name, "size": len(data), "sha256": sha(data), "modifiedMs": 0, "caption": caption})
            self.assertEqual(s, 200, r)
            if r["status"] == "upload":
                call("PUT", f"/v1/uploads/{r['id']}/chunk?offset=0", data)
                return call("POST", f"/v1/uploads/{r['id']}/finish")[1]["name"]
            return r["name"]
        photo, clip, other = os.urandom(800), os.urandom(800), os.urandom(800)
        self.assertEqual(send("IMG_1.HEIC", photo, None), "IMG_1.HEIC")
        self.assertEqual(send("IMG_1.HEIC", photo, "At the beach"), "IMG_1 (At the beach).HEIC") # Renamed, not copied.
        self.assertEqual(send("IMG_1.MOV", clip, "At the beach"), "IMG_1 (At the beach).MOV")
        self.assertEqual(send("IMG_1.HEIC", photo, "Home"), "IMG_1 (Home).HEIC")
        self.assertEqual(send("IMG_1.HEIC", photo, None), "IMG_1 (Home).HEIC")
        self.assertEqual(send("IMG_1.HEIC", other, "Home"), "IMG_1 (Home) (2).HEIC")
        self.assertEqual(send("IMG_1.HEIC", other, "Home"), "IMG_1 (Home) (2).HEIC")
        # IMG_12 is another photo, even with the same content.
        self.assertEqual(send("IMG_12.HEIC", photo, "Home"), "IMG_12 (Home).HEIC")
        # What Windows doesn't allow in a name, hidden direction marks, and very long text.
        self.assertEqual(send("a.jpg", os.urandom(9), ' 12/24: "why?"\n<me>\u202egpj.exe '), "a (12-24 'why ' me gpj.exe).jpg")
        long = send("b.jpg", os.urandom(9), "\U0001F468\u200d\U0001F469\u200d\U0001F467 " * 40)
        self.assertTrue(long.endswith("\u2026).jpg") and len(long.encode("utf-16-le")) // 2 <= 90, long)
        self.assertEqual(send("c.jpg", os.urandom(9), "../../x"), "c (..-..-x).jpg")
        self.assertEqual(len(list(folder.iterdir())), 7)

    def test_folders_cannot_escape(self):
        for bad in ["..", "../x", "a/../../x", "C:/Windows", "/etc", "a\\..\\..", ".pcupload", "a//b", "CON", "x."]:
            self.assertEqual(self.begin("a.jpg", b"1", bad)[0], 400, bad)
            self.assertEqual(post("/v1/folders/list", {"path": bad})[0], 400, bad)

    def test_awkward_names(self):
        self.assertEqual(self.upload("../../evil.jpg", b"1", "Names")["name"], ".._.._evil.jpg")
        self.assertEqual(self.upload("CON.jpg", b"2", "Names")["name"], "_CON.jpg")
        self.assertEqual(self.upload("חופשה 🏖️.jpg", b"3", "Names")["name"], "חופשה 🏖️.jpg")
        self.assertEqual(self.upload("empty.jpg", b"", "Names")["name"], "empty.jpg")
        self.assertEqual(len(list((self.dir / "Names").iterdir())), 4)

    def test_folders(self):
        self.assertEqual(post("/v1/folders/create", {"parent": "", "name": "משפחה"})[0], 200)
        s, b = post("/v1/folders/create", {"parent": "משפחה", "name": "2026"})
        self.assertEqual(b["path"], "משפחה/2026")
        self.assertEqual(post("/v1/folders/create", {"parent": "", "name": "משפחה"})[0], 409)
        self.upload("a.jpg", b"1", "משפחה/2026")
        s, b = post("/v1/folders/list", {"path": "משפחה"})
        self.assertEqual(b["folders"], [{"name": "2026", "path": "משפחה/2026", "files": 1, "folders": 0}])
        names = [f["name"] for f in post("/v1/folders/list", {"path": ""})[1]["folders"]]
        self.assertIn("משפחה", names)
        self.assertNotIn(".pcupload", names)


if __name__ == "__main__":
    unittest.main()
