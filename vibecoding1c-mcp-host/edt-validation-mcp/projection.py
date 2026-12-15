"""Wire format and restricted XML projection for the shared EDT diagnostic host."""
from __future__ import annotations

import hashlib
import json
import re
import uuid
from collections import Counter
from pathlib import Path
from xml.dom import minidom

VERSION = "8.3.27"
MAX_BYTES = 8 * 1024 * 1024
MAX_FILES = 32
KINDS = {"CommonModules": "CommonModule", "CommonForms": "CommonForm",
         "Catalogs": "Catalog", "Documents": "Document", "InformationRegisters": "InformationRegister",
         "AccumulationRegisters": "AccumulationRegister", "DataProcessors": "DataProcessor",
         "Reports": "Report", "Enums": "Enum"}
TITLES = {"Catalogs": "Справочник", "Documents": "Документ", "Reports": "Отчет",
          "DataProcessors": "Обработка", "CommonModules": "ОбщийМодуль", "CommonForms": "ОбщаяФорма",
          "InformationRegisters": "РегистрСведений", "AccumulationRegisters": "РегистрНакопления"}
MODULES = {"ObjectModule": "МодульОбъекта", "ManagerModule": "МодульМенеджера",
           "RecordSetModule": "МодульНабораЗаписей", "Module": "Модуль"}


def sha(value: str) -> str:
    return hashlib.sha256(value.encode("utf-8")).hexdigest()


def require(condition):
    if not condition:
        raise ValueError("Invalid or incomplete validation input")


def identifier(text):
    require(isinstance(text, str) and re.fullmatch(r"[^\W\d]\w{0,110}", text))
    require(not re.fullmatch(r"(?i:CON|PRN|AUX|NUL|COM\d|LPT\d)", text))
    return text


def owner(path):
    parts = path.split("/")
    require(2 <= len(parts) <= 7 and parts[0] in KINDS)
    for part in parts[:-1]:
        identifier(part)
    stem, ext = parts[-1].split(".")
    identifier(stem)
    require(ext in ("xml", "bsl"))
    name = stem if len(parts) == 2 else parts[1]
    form = parts[0] == "CommonForms"
    if len(parts) > 2:
        rest = "/".join(parts[2:])
        if parts[2] == "Forms":
            require(parts[0] not in ("CommonForms", "CommonModules", "Enums"))
            if len(parts) == 4:
                require(ext == "xml")
                return parts[0], name
            form, rest = True, "/".join(parts[4:])
        if form:
            require(rest in ("Ext/Form/Module.bsl", "Ext/Form.xml"))
        elif parts[0] == "CommonModules":
            require(rest == "Ext/Module.bsl")
        else:
            require(parts[0] != "Enums" and rest in (
                "Ext/ObjectModule.bsl", "Ext/ManagerModule.bsl", "Ext/RecordSetModule.bsl"))
    else:
        require(ext == "xml")
    return parts[0], name


def parse(payload):
    require(isinstance(payload, str) and len(payload.encode("utf-8")) <= MAX_BYTES)
    packet = json.loads(payload)
    require(set(packet) == {"version", "files", "context", "incomplete"} and packet["version"] == VERSION)
    files, context = packet["files"], packet["context"]
    require(type(packet["incomplete"]) is bool and isinstance(files, list) and 0 < len(files) <= MAX_FILES)
    require(isinstance(context, dict) and len(context) <= 512)
    paths = []
    for item in files:
        require(set(item) == {"path", "before", "after"} and item["path"].endswith(".bsl"))
        for key in ("before", "after"):
            require(isinstance(item[key], str) and "\0" not in item[key] and len(item[key].encode()) <= 2**21)
        paths.append(item["path"])
    for key, value in context.items():
        require(isinstance(value, str) and value and "\0" not in value)
        require(key.endswith(".xml") or (key.startswith("CommonModules/") and key.endswith(".bsl")))
        paths.append(key)
    require(len({p.casefold() for p in paths}) == len(paths))
    canonical = {}
    for path in paths:
        kind, name = owner(path)
        root = kind + "/" + name + ".xml"
        require(root in context)
        for i in range(1, len(path.split("/"))):
            prefix = "/".join(path.split("/")[:i])
            require(canonical.setdefault(prefix.casefold(), prefix) == prefix)
        if path.endswith("/Ext/Form/Module.bsl"):
            require(path[:-len("/Module.bsl")] + ".xml" in context)
            if "/Forms/" in path:
                require(path[:-len("/Ext/Form/Module.bsl")] + ".xml" in context)
    return packet


def element(node, tag):
    return next(x for x in node.childNodes if x.nodeType == x.ELEMENT_NODE and x.localName == tag)


def project_xml(path, text, forms):
    """No client-controlled import roots, internal paths, templates or external entities."""
    require(not re.search(r"<!\s*(?:DOCTYPE|ENTITY)|<\?(?!xml\s)|\b(?:xml:base|schemaLocation)\s*=", text, re.I))
    doc = minidom.parseString(text)
    root = doc.documentElement
    if path.endswith("/Ext/Form.xml"):
        require(root.localName == "Form")
        return text
    kind, name = owner(path)
    require(root.localName == "MetaDataObject")
    expected = KINDS[kind]
    if "/Forms/" in path:
        expected, name = "Form", Path(path).stem
    node = element(root, expected)
    props = element(node, "Properties")
    require(element(props, "Name").firstChild.data == name)
    for child in list(node.childNodes):
        if child.localName == "ChildObjects":
            for entry in list(child.childNodes):
                if entry.nodeType == entry.ELEMENT_NODE and entry.localName in ("Form", "Template", "Command"):
                    if entry.localName != "Form" or not entry.firstChild or entry.firstChild.data not in forms:
                        child.removeChild(entry)
    for prop in list(props.childNodes):
        if prop.localName and re.fullmatch(r"(Default|Auxiliary).*Form|MainDataCompositionSchema", prop.localName):
            while prop.firstChild:
                prop.removeChild(prop.firstChild)
    return doc.toxml(encoding="UTF-8").decode()


def projected(packet, field):
    return {**packet["context"], **{f["path"]: f[field] for f in packet["files"]}}


def render(template, folder, files, witness):
    """Build fresh import XML. The canary is separate from all submitted modules."""
    data = dict(files)
    probe = "ITLProbe" + witness
    xml = next((template / "CommonModules").glob("ITL*.xml")).read_text("utf-8-sig")
    old = re.search(r"<Name>(\w+)</Name>", xml)[1]
    data[f"CommonModules/{probe}.xml"] = re.sub(
        'uuid="[^"]+"', f'uuid="{uuid.uuid4()}"', xml.replace(old, probe))
    data[f"CommonModules/{probe}/Ext/Module.bsl"] = (
        f"Функция Проверить() Экспорт\nВозврат ITLUnknown{witness}();\nКонецФункции\n")
    config = (template / "Configuration.xml").read_text("utf-8-sig")
    entries = ["<Language>Русский</Language>", "<Role>ПолныеПрава</Role>"]
    for path in sorted(data):
        if path.count("/") == 1:
            kind, name = owner(path)
            tag = KINDS[kind]
            entries.append(f"<{tag}>{name}</{tag}>")
    data["Configuration.xml"] = re.sub(r"<ChildObjects>.*?</ChildObjects>",
        "<ChildObjects>\n" + "\n".join(entries) + "\n</ChildObjects>", config, flags=re.S)
    for rel in ("Languages/Русский.xml", "Roles/ПолныеПрава.xml"):
        data[rel] = (template / rel).read_text("utf-8-sig")
    for path, text in data.items():
        if path.endswith(".xml") and path in files:
            base = path[:-4] + "/Forms/"
            forms = {Path(p).stem for p in data if p.startswith(base) and p.count("/") == 3}
            text = project_xml(path, text, forms)
        dest = folder / path
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(text.encode("utf-8-sig"))


def edt_module(path):
    return path.replace("/Ext/Form/Module.bsl", "/Module.bsl").replace("/Ext/", "/")


def matches(path, location):
    kind, name = owner(path)
    parts = location.split(".")
    if len(parts) < 3 or parts[:2] != [TITLES[kind], name]:
        return False
    if "/Forms/" in path:
        return parts[2:] == ["Форма", path.split("/")[3], "Форма", "Модуль"]
    if path.endswith("Ext/Form/Module.bsl"):
        return kind == "CommonForms" and parts[2:] == ["Форма", "Модуль"]
    return len(parts) == 3 and parts[-1] == MODULES[Path(path).stem]


def diagnostics(report, project, witness, files, directory):
    paths = [p for p in files if p.endswith(".bsl")]
    for path in paths:
        actual = (directory / "src" / edt_module(path)).read_text(encoding="utf-8-sig")
        require(actual == files[path].replace("\r\n", "\n").replace("\r", "\n"))
    seen = False
    result = []
    with report.open(encoding="utf-8-sig") as stream:
        for line in stream:
            row = line.rstrip("\r\n").split("\t")
            require(len(row) >= 8 and row[3] == project)
            if row[5] == f"ОбщийМодуль.ITLProbe{witness}.Модуль" and "ITLUnknown"+witness in row[7]:
                seen = True
                continue
            if row[2] == "Стандарты кодирования":
                continue
            if row[1] != "Ошибка конфигурации" and not row[4].startswith("com._1c.g5.v8.dt.bsl:"):
                continue
            for path in paths:
                if matches(path, row[5]):
                    loc = re.search(r"\d+", row[6])
                    result.append(dict(path=path, line=int(loc[0]) if loc else 0,
                        tool="edt", rule=row[4] or row[1], message=row[7][:260],
                        syntax="Синтаксическая ошибка" in row[7]))
                    require(len(result) <= 20000)
                    break
    require(seen)
    return result


def delta(before, after):
    """Multiset subtraction survives shifted line numbers and repeated findings."""
    def key(d):
        return d["path"], d["tool"], d["rule"], d["message"]
    counts = Counter(map(key, before))
    for item in after:
        if counts[key(item)]:
            counts[key(item)] -= 1
        else:
            yield item
