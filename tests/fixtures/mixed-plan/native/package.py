"""Verify the release DLL in an isolated Python process and package exactly those bytes."""
import ctypes
import hashlib
from pathlib import Path
import struct
import sys
import zipfile


def package(dll: Path) -> None:
    data = dll.read_bytes()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe:pe+6] != b"PE\x00\x00\x64\x86":
        raise RuntimeError("The pilot requires a Windows x64 DLL")
    module = ctypes.CDLL(str(dll.resolve()))
    module.GetClassNames.restype = ctypes.c_wchar_p
    if module.GetClassNames() != "PlanDates":
        raise RuntimeError("Wrong Native API class")
    for name in ("GetClassObject", "DestroyObject", "SetPlatformCapabilities", "GetAttachType"):
        getattr(module, name)
    manifest = b'<?xml version="1.0" encoding="UTF-8"?>\n<bundle xmlns="http://v8.1c.ru/8.2/addin/bundle">\n  <component os="Windows" path="itl_plan.dll" type="native" arch="x86_64"/>\n</bundle>\n'
    archive = dll.with_suffix(".zip")
    with zipfile.ZipFile(archive, "w") as out:
        for name, blob in (("MANIFEST.XML", manifest), ("itl_plan.dll", data)):
            out.writestr(zipfile.ZipInfo(name), blob, compress_type=zipfile.ZIP_DEFLATED)
    with zipfile.ZipFile(archive) as check:
        if check.read("itl_plan.dll") != data or check.read("MANIFEST.XML") != manifest:
            raise RuntimeError("Invalid Native API package")
    print("verified DLL", hashlib.sha256(data).hexdigest())
    print("package", archive, hashlib.sha256(archive.read_bytes()).hexdigest())


if __name__ == "__main__":
    package(Path(sys.argv[1]))
