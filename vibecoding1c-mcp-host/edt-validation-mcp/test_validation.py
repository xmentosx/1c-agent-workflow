"""Offline contract checks. The native CLI and SDK are covered by qualify.py."""
import asyncio
import json
import queue
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from engine import Engine
from projection import delta, diagnostics, matches, parse, project_xml, sha
from review import review, syntax_findings
from canary_contract import assert_expected_result, CANARY_PATH

PATH = "CommonModules/Пример/Ext/Module.bsl"
CODE = "Функция Пример() Экспорт\nВозврат 1;\nКонецФункции\n"


def packet():
    return dict(version="8.3.27", files=[dict(path=PATH, before=CODE, after=CODE.replace("1;", ";"))],
                context={"CommonModules/Пример.xml": "<meta/>"}, incomplete=False)


def finding(tool="edt", line=2):
    return dict(tool=tool, line=line, path=PATH, rule="syntax", message="Ошибка", syntax=True)


class ModelTests(unittest.TestCase):
    def test_canary_result_contract_ignores_diagnostic_wording(self):
        path = CANARY_PATH
        assert_expected_result(
            {"count": 1, "findings": [{"path": path, "message": "different EDT wording"}]},
            True,
        )
        assert_expected_result({"count": 0, "findings": []}, False)
        with self.assertRaises(AssertionError):
            assert_expected_result({"count": 1, "findings": []}, False)
        with self.assertRaises(AssertionError):
            assert_expected_result(
                {"count": 1, "findings": [{"path": "CommonModules/Other/Ext/Module.bsl"}]},
                True,
            )

    def test_exact_address(self):
        for kind, location in (("DataProcessors", "Обработка"), ("Catalogs", "Справочник")):
            path = kind + "/Пример/Forms/Форма/Ext/Form/Module.bsl"
            actual = location + ".Пример.Форма.Форма.Форма.Модуль"
            self.assertTrue(matches(path, actual))
            self.assertFalse(matches(path, actual.replace("Форма.Форма.", "Форма.Другая.")))
            self.assertFalse(matches(path, actual.replace(location, "Документ")))
        self.assertTrue(matches(PATH, "ОбщийМодуль.Пример.Модуль"))
        self.assertFalse(matches(PATH, "Обработка.Пример.Модуль"))

    def test_inputs(self):
        self.assertEqual(parse(json.dumps(packet())), packet())
        for path in ("../../input.bsl", "CommonModules/CON/Ext/Module.bsl", "C:/fake.bsl",
                     "CommonModules/Пример/Ext/../Module.bsl", "CommonModules/Пример/Ext/Other.bsl"):
            with self.subTest(path=path), self.assertRaises(ValueError):
                data = packet()
                data["files"][0]["path"] = path
                parse(json.dumps(data))
        for kind in ("missing", "duplicate", "version", "extra"):
            data = packet()
            if kind == "missing":
                data["context"].clear()
            elif kind == "duplicate":
                data["files"] *= 2
            elif kind == "version":
                data["version"] = "8.5"
            else:
                data["cli"] = "unsafe"
            with self.subTest(kind=kind), self.assertRaises(ValueError):
                parse(json.dumps(data))
        with self.assertRaises(ValueError):
            project_xml(PATH, "<!DOCTYPE a><a/>", set())

    def test_snapshot_requires_current_text_and_private_witness(self):
        with tempfile.TemporaryDirectory(prefix="Общий проект ") as root:
            directory = Path(root)
            src = directory / "src/CommonModules/Пример/Module.bsl"
            src.parent.mkdir(parents=True)
            src.write_bytes(CODE.encode("utf-8-sig"))
            report = directory / "output.tsv"
            line = "t\tОшибка конфигурации\tОшибка\tp\trule\tОбщийМодуль.ITLProbex.Модуль\tстрока 1\tITLUnknownx()"
            report.write_text(line, encoding="utf-8")
            self.assertEqual(diagnostics(report, "p", "x", {PATH: CODE}, directory), [])
            for project, witness, code in (("p", "z", CODE), ("other", "x", CODE), ("p", "x", CODE+" ")):
                with self.assertRaises(ValueError):
                    diagnostics(report, project, witness, {PATH: code}, directory)

    def test_multiplicity_and_line_moves(self):
        self.assertEqual(list(delta([finding()], [finding(line=5)])), [])
        self.assertEqual(list(delta([finding()], [finding(line=5), finding(line=6)])), [finding(line=6)])

    def test_compact_syntax_response(self):
        text = ('diagnostics[1]{code,message,severity,start_line,start_column,end_line,end_column}:\n'
                '      ParseError,"Ошибка, ожидается выражение",Critical,2,1,2,2\n'
                'status: complete\n type: done\n total_files: 1\n total_diagnostics: 1\n failed_files: 0')
        item, = syntax_findings(text, PATH)
        self.assertTrue(item["syntax"])
        self.assertEqual(item["line"], 2)
        for incomplete in (text.replace("complete", "incomplete"), text.replace("failed_files: 0", "failed_files: 1"),
                           text.replace("diagnostics[1]", "diagnostics[2]")):
            with self.assertRaises(ValueError):
                syntax_findings(incomplete, PATH)


class Fake:
    def __init__(self):
        self.calls = []
        self.discards = []
        self.active = True

    def call(self, cmd, deadline):
        pass

    def alive(self):
        return self.active

    def snapshot(self, files, deadline):
        self.calls.append(files)
        return str(len(self.calls)), [finding()] if "Возврат ;" in files[PATH] else []

    def discard(self, name, deadline):
        self.discards.append(name)

    def close(self):
        self.active = False


class EngineTests(unittest.TestCase):
    def setUp(self):
        self.sessions = []

    def make(self):
        self.assertFalse(any(s.alive() for s in self.sessions))
        self.sessions.append(Fake())
        return self.sessions[-1]

    def test_private_reuse_capacity_and_restart(self):
        engine = Engine(self.make, projects=2)
        self.addCleanup(engine.close)
        for caller, source in [("A", "1"), ("A", "1"), ("B", "1"), ("A", "2")]:
            engine.submit(caller, [{PATH: source}]).result(3)
        self.assertEqual(len(self.sessions[0].calls), 3)
        self.assertEqual(self.sessions[0].discards, ["1"])
        self.sessions[0].active = False
        engine.submit("A", [{PATH: "2"}]).result(3)
        self.assertEqual(len(self.sessions), 2)

    def test_backpressure_and_timeout(self):
        started = threading.Event()
        resume = threading.Event()

        def hang(files, deadline):
            started.set()
            resume.wait(2)
            raise TimeoutError()

        engine = Engine(self.make, capacity=1)
        self.addCleanup(engine.close)
        with patch.object(Fake, "snapshot", side_effect=hang):
            running = engine.submit("A", [{PATH: CODE}])
            self.assertTrue(started.wait(2))
            pending = engine.submit("B", [{PATH: CODE}])
            with self.assertRaises(queue.Full):
                engine.submit("C", [{PATH: CODE}])
            self.assertTrue(pending.cancel())
            resume.set()
            with self.assertRaises(RuntimeError):
                running.result(3)
        self.assertEqual(engine.submit("C", [{PATH: CODE}]).result(3), [[]])
        self.assertEqual(len(self.sessions), 2)

    def test_only_corroborated_syntax_is_actionable(self):
        engine = Engine(self.make)
        self.addCleanup(engine.close)
        payload = json.dumps(packet())
        for n in (2, 4, None):
            async def syntax(url, files):
                return [[], [finding("syntaxcheck", n)]] if n else None
            with patch("review.syntax_compare", syntax):
                result = asyncio.run(review(engine, "u", payload, "a" * 32, "fake"))
            self.assertEqual(result["digest"], sha(payload))
            self.assertEqual(result["status"], "observed" if n else "partial")
            self.assertFalse(result["nativeVerified"])
            self.assertEqual([x["confirmed"] for x in result["findings"]], [n == 2] * (2 if n else 1))


if __name__ == "__main__":
    unittest.main()
