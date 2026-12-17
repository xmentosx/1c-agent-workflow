from hashlib import sha256
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile


class DeliveryTests(unittest.TestCase):
    def test_clean_build_reports_exact_path_and_skips_local_data(self):
        source = Path(__file__).resolve().parents[1]
        expected = {"server.py", "README.md", "web/index.html", "web/app.js", "web/style.css"}
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "Сборка плана"
            root.mkdir()
            for name in expected | {"build.py"}:
                file = root / name
                file.parent.mkdir(exist_ok=True)
                shutil.copyfile(source / name, file)
            (root / "plan.sqlite3").write_bytes(b"private")
            (root / ".env").write_bytes(b"private")
            result = subprocess.run([sys.executable, "-I", "-S", "-B", root / "build.py"],
                                    cwd=tmp, capture_output=True, check=True, timeout=15)
            target = root / "dist" / "plan.zip"
            digest = sha256(target.read_bytes()).hexdigest()
            self.assertEqual(result.stdout.decode("utf-8").strip(), f"{target} {digest}")
            with zipfile.ZipFile(target) as archive:
                self.assertCountEqual(archive.namelist(), expected)
                for name in expected:
                    self.assertEqual(archive.read(name), (root / name).read_bytes())
