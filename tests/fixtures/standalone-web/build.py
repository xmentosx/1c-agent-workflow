"""Package only the files needed to start a clean local application."""
from hashlib import sha256
import sys
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED

root = Path(__file__).resolve().parent
target = root / "dist" / "plan.zip"
target.parent.mkdir(exist_ok=True)
with ZipFile(target, "w", ZIP_DEFLATED) as bundle:
    for name in ("README.md", "server.py", "web/index.html", "web/style.css", "web/app.js"):
        bundle.writestr(ZipInfo(name), (root / name).read_bytes(), compress_type=ZIP_DEFLATED)
sys.stdout.reconfigure(encoding="utf-8")
print(target, sha256(target.read_bytes()).hexdigest())
