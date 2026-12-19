#!/bin/sh
# Build the release zip players install: dist/PalNav-<version>.zip, holding
# one PalNav/ folder (Info.json, thumbnail, Scripts, icons).
set -e
here=$(cd "$(dirname "$0")/.." && pwd)
exec python3 - "$here" <<'PY'
import json, pathlib, sys, zipfile
root = pathlib.Path(sys.argv[1])
version = json.loads((root / "PalNav/Info.json").read_text())["Version"]
out = root / "dist" / f"PalNav-{version}.zip"
out.parent.mkdir(exist_ok=True)
skip = lambda p: p.name in ("luac.out",) or "__pycache__" in p.parts or p.name.endswith(".settings.lua")
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for f in sorted((root / "PalNav").rglob("*")):
        if f.is_file() and not skip(f):
            z.write(f, f.relative_to(root))
print(out)
PY
