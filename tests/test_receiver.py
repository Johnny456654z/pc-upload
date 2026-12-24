"""Runs the real receiver and talks to it the way the iPhone app does."""
import hashlib, hmac, http.client, json, os, pathlib, shutil, socket, subprocess, tempfile, time, unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
KEY = "TEST-TEST-TEST-TEST-TEST"
PORT = 47811


def sha(b):
    return hashlib.sha256(b).hexdigest()


def sign(text, key=KEY):
    return hmac.new(key.replace("-", "").encode(), text.encode(), hashlib.sha256).hexdigest()


def call(method, target, body=b"", key=KEY, at=None, body_hash=None):
    t = str(int(at or time.time()))
    h = body_hash or sha(body)
    c = http.client.HTTPConnection("127.0.0.1", PORT, timeout=60)
    c.request(method, target, body, {
        "X-PU-Time": t, "X-PU-Body": h, "X-PU-Sign": sign(f"{method}\n{target}\n{t}\n{h}", key),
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
        cls.start()

    @classmethod
    def start(cls):
        cls.proc = subprocess.Popen(["dotnet", str(cls.dll), str(cls.dir), KEY, str(PORT)], stdout=subprocess.PIPE, text=True)
        assert cls.proc.stdout.readline().strip() == "ready"

    @classmethod
    def stop(cls):
        cls.proc.kill()
        cls.proc.wait()
        cls.proc.stdout.close()

    @classmethod
    def tearDownClass(cls):
        cls.stop()
        shutil.rmtree(cls.dir)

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

    def test_hello_proves_the_pc_knows_the_key(self):
        s, b = call("GET", "/v1/hello?n=abc123")
        self.assertEqual(s, 200)
        self.assertEqual(b["proof"], sign("hello\nabc123"))
        self.assertGreater(b["freeBytes"], 0)

    def test_wrong_key_old_time_and_unsigned_are_refused(self):
        self.assertEqual(call("GET", "/v1/hello?n=a", key="WRONG")[0], 401)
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
        s.sendall((f"PUT {target} HTTP/1.1\r\nHost: x\r\nContent-Length: {len(rest)}\r\nX-PU-Time: {t}\r\n"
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
