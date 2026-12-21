"""Read-only qualification of a reviewed PM5 / ERP+PM5 lab snapshot.

Requires an explicit owner snapshot and its expected SHA-256. No remote writes,
installer actions, credential discovery or persisted raw results.
"""

import argparse
import hashlib
import json
import os
from pathlib import Path

from stdio_support import Client

BUILD = Path(__file__).resolve().parents[1] / "build"
CODE = """Функция СуммаЧисел(Знач ПервоеЧисло, Знач ВтороеЧисло) Экспорт

    Возврат ПервоеЧисло + ВтороеЧисло;

КонецФункции"""


def checksum(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def validate_source(source):
    ids = {"pm5corp": "component/pm5corp", "erppm5-lts": "reference/erppm5-lts"}
    assert not source.get("write")
    if source["family"] in ("graph", "code"):
        assert ids[source["configId"]] == source["target"]


def run(cli, checker):
    visible = cli.init["instructions"]
    for category in (
        "graph",
        "code",
        "syntax",
        "checker",
        "ssl",
        "platform",
        "templates",
        "docs",
        "sppr",
        "mantis",
    ):
        assert category + " —" in visible, category
    schemas = cli.request("tools/list", {})["tools"]
    assert {s["name"] for s in schemas} == {"search", "execute"}
    assert all(s["annotations"]["readOnlyHint"] for s in schemas)
    print("map", len(visible.encode("utf-8")), "UTF-8 bytes")
    result = cli.execute("""
        const sources=[itl.component('pm5corp'),itl.catalog.config('erppm5-lts')]
        return Promise.all(sources.map(async c=>{
            const [m,g]=await Promise.all([
             c.code.search_function({name:'ОбработкаПроведения',limit:1,include_body:false}),
             c.graph.search_code({query:'ОбработкаПроведения',search_type:'fulltext',top_k:1})
            ])
            return {id:c.id,code:m.data.items_returned,graph:g.returned,scope:g.context?.project_id}
        }))
    """)
    assert len(result) == 2 and len(cli.last["outcomes"]) == 4
    for row in result:
        assert row["id"] == row["scope"] and row["code"] and row["graph"], row
    print("both dedicated indexes, scoped search and compact result passed")
    cli.execute(
        "return itl.component('pm5corp').graph.search_code({query:'x',project_id:'erppm5-lts'})",
        True,
    )
    assert cli.last["outcomes"][0]["status"] == "denied"
    xml = "const x=await itl.component('pm5corp').code.verify_xml({object_type:'CommonModule',xml_content:%s});"
    good = "<MetaDataObject><CommonModule><Properties><Name>Проверка</Name></Properties></CommonModule></MetaDataObject>"
    assert cli.execute(xml % json.dumps(good) + " return x.data.status") == "valid"
    assert cli.last["outcomes"][0]["validation"] == "valid"
    cli.execute(xml % json.dumps("<wrong/>") + 'return "success"', True)
    assert cli.last["outcomes"][0]["validation"] == "invalid"
    print("selector refusal and independent XML verdicts passed")
    assert (
        cli.execute(
            "return (await itl.syntax.syntaxcheck({code:"
            + json.dumps(CODE)
            + ",min_severity:'Error'})).summary.returned"
        )
        == 0
    )
    cli.execute(
        "return (await itl.syntax.syntaxcheck({code:'Процедура Ошибка()\\nЕсли Тогда\\nКонецПроцедуры'})).summary.returned",
        True,
    )
    assert cli.last["outcomes"][0]["validation"] == "diagnostics"
    assert (
        cli.execute("""
        const [p,s,t]=await Promise.all([itl.platform.docinfo({name:'Массив',top_k:1}),
            itl.ssl.ssl_search({query:'ЗначениеРеквизитаОбъекта',limit:1}),
            itl.templates.list_templates({limit:1})])
        return p.returned>0 && !!s.result && !!t.result
    """)
        is True
    )
    assert (
        cli.execute("""
        const [sp,bs,mt]=await Promise.all([itl.sppr.list_sppr_objects({limit:1}),
            itl.docs.search_docs({query:'Проект',mode:'text',limit:1}),itl.mantis.health({})])
        return Array.isArray(sp.items) && bs.ok && Array.isArray(bs.results) && mt.ok
    """)
        is True
    )
    print("syntax, platform, SSL, templates, SPPR, BookStack and Mantis health passed")
    if checker:
        answers = cli.execute(
            "const code="
            + json.dumps(CODE)
            + """;
            let received=[]
            for(const method of ['check_1c_code','review_1c_code','check_1c_logic']){
                const response=await itl.checker[method]({code})
                received.push(!!response.answer && !response.error)
            }
            return received
        """
        )
        assert answers == [True, True, True] and all(
            o["validation"] == "requires-review" for o in cli.last["outcomes"]
        )
        print("three checker responses ready for review")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    parser = argparse.ArgumentParser()
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("sha256")
    parser.add_argument(
        "--checker",
        action="store_true",
        help="also send the synthetic BSL text to the configured AI checker",
    )
    p = parser.parse_args()
    assert checksum(p.snapshot) == p.sha256
    document = json.loads(p.snapshot.read_text(encoding="utf-8"))
    assert not any(document.get(name) for name in ("local", "methods", "bindings", "memoryAtStart"))
    for source in document["sources"]:
        validate_source(source)
    binary = BUILD / "itl-code-mode.exe"
    sha = json.loads((BUILD / "local-build.json").read_text(encoding="utf-8"))["sha256"].lower()
    assert checksum(binary) == sha
    client = Client(
        [
            binary,
            "--binary-sha256",
            sha,
            "--catalog",
            p.snapshot.resolve(),
            "--sha256",
            p.sha256,
            "--read-only",
        ],
        os.environ.copy(),
        BUILD,
        budget=900,
    )
    try:
        run(client, p.checker)
    finally:
        client.close()
