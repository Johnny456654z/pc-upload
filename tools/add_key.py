"""Puts your secret key into an IPA, on your own PC, so the key never has to be on GitHub.

usage: python tools/add_key.py <input.ipa> <output.ipa> [key file]
"""
import pathlib
import plistlib
import re
import sys
import zipfile

source, target = sys.argv[1:3]
key = pathlib.Path(sys.argv[3] if len(sys.argv) > 3 else "secret-key.txt").read_text().strip()
assert key, "The key file is empty"
PLISTS = re.compile(r"Payload/[^/]+\.app/(PlugIns/[^/]+\.appex/)?Info\.plist")

changed = 0
with zipfile.ZipFile(source) as old, zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as new:
    for item in old.infolist():
        data = old.read(item)
        if PLISTS.fullmatch(item.filename):
            info = plistlib.loads(data)
            info["PUSecret"] = key
            data = plistlib.dumps(info, fmt=plistlib.FMT_BINARY)
            changed += 1
        new.writestr(item, data)
assert changed == 2, f"Expected the app and its share extension, found {changed}"
print("Key added to the app and its share extension")
