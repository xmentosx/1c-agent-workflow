"""Feedback tests drive the production Writer and SQLite journal."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

from mantis_api import ApiError
from mantis_feedback import ACTOR, CATEGORIES, FIELD_NAMES, Feedback, PROJECT_ID, PROJECT_NAME
from mantis_index import Index
from mantis_state import State
from mantis_write import Writer
from test_index import FakeApi, ticket


class FeedbackApi(FakeApi):
    def __init__(self):
        super().__init__()
        self.project = {"id": PROJECT_ID, "name": PROJECT_NAME, "enabled": True, "view_state": {"id": 50},
                        "categories": [{"id": i, "name": name, "project": {"id": PROJECT_ID}, "status": "1"}
                                       for i, name in enumerate(CATEGORIES.values(), 10)]}
        self.project_list.append(self.project)
        self.definitions = [{"field": {"id": i, "name": name}, "access_level_rw": 55}
                            for i, name in enumerate(FIELD_NAMES.values(), 20)]
        self.hide_page = False
        self.before_write = None

    def context(self, project_id):
        if self.before_write:
            self.before_write()
        value = super().context(project_id)
        value["config"]["set_status_threshold"]["80"] = 25
        if project_id == PROJECT_ID:
            value["project"] = self.project
        return value

    def headers(self, project_id, page, size):
        return [] if self.hide_page else super().headers(project_id, page, size)

    def tags(self):
        return [{"id": 33, "name": "itl-ready"}]


def operation(action, value):
    return f"itl-feedback-{action}-" + hashlib.sha256(value.encode()).hexdigest()


def defect_create():
    return operation("create", "931|defect|FAIL@runner|0|"), {"kind": "defect", "key": "FAIL@runner", "generation": 0}


def set_policy(path, enabled=True):
    path.write_text(json.dumps({"enabled": enabled, "organization": "fixture-A", "project_id": PROJECT_ID,
                               "project_name": PROJECT_NAME, "ready_tag_id": 33}), encoding="utf-8")


class FeedbackTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="mantis workflow feedback ")
        self.addCleanup(self.directory.cleanup)
        self.path = Path(self.directory.name)
        self.api = FeedbackApi()
        self.state = State(self.path / "state", self.path / "attachments")
        self.index = Index(self.state, self.api, sync_projects=[PROJECT_ID])
        self.writer = Writer(self.index, True)
        self.feedback = Feedback(self.writer, True, self.path)
        self.addCleanup(self.state.close)

    def test_policy_and_foreign_category_fail_closed(self):
        self.assertFalse(self.feedback.capabilities()["enabled"])
        set_policy(self.feedback.policy_path)
        self.assertTrue(self.feedback.capabilities()["enabled"])
        denied = Feedback(self.writer, False, self.path)
        self.assertFalse(denied.capabilities()["enabled"])
        op, request = defect_create()
        with self.assertRaises(PermissionError):
            denied.execute("create", op, request)
        self.api.items[2] = {**ticket(2), "project": {"id": PROJECT_ID}, "category": {"id": 11}}
        self.api.items[3] = {**ticket(3), "project": {"id": PROJECT_ID}, "category": {"id": 10}}
        _, version = self.api.visible_issue(3)
        for related in (1, 2):
            result = self.feedback.execute("relate", operation("relate", str(related)), {
                "kind": "defect", "issue_id": 3, "related_issue_id": related, "expected_version": version,
            })
            self.assertEqual(result["status"], "failed")
        self.assertEqual(self.api.sent, [])

    def test_revoke_after_live_checks_and_resume_same_operation(self):
        set_policy(self.feedback.policy_path)
        op, request = defect_create()
        previous_validate = self.writer.validate

        def revoke(step, issue):
            context = previous_validate(step, issue)
            set_policy(self.feedback.policy_path, False)
            return context

        self.writer.validate = revoke
        self.assertEqual(self.feedback.execute("create", op, request)["status"], "failed")
        self.assertEqual(self.api.sent, [])
        with self.assertRaises(PermissionError):
            self.feedback.execute("status", op, {})
        self.writer.validate = previous_validate
        set_policy(self.feedback.policy_path)
        self.assertEqual(self.feedback.execute("create", op, request)["status"], "succeeded")
        self.assertEqual(len(self.api.sent), 1)

    def test_concurrent_create_and_lost_response_do_not_duplicate(self):
        set_policy(self.feedback.policy_path)
        op, request = defect_create()
        self.api.lost = True
        self.api.hide_page = True
        with ThreadPoolExecutor(max_workers=2) as pool:
            outcomes = list(pool.map(lambda _: self.feedback.execute("create", op, request), range(2)))
        self.assertTrue(all(result["status"] in {"unknown", "busy"} for result in outcomes))
        self.assertEqual(self.feedback.execute("status", op, {})["actor"], ACTOR)
        self.assertEqual(len(self.api.sent), 1)
        self.assertEqual(self.feedback.execute("create", op, request)["status"], "unknown")
        self.assertEqual(len(self.api.sent), 1)
        self.api.hide_page = False
        self.api.lost = False
        result = self.feedback.execute("create", op, request)
        self.assertEqual(result["status"], "succeeded")
        self.assertEqual(result["steps"][0]["result"]["issue_id"], 2)
        self.assertEqual(len(self.api.sent), 1)

    def test_conflicting_report_can_only_use_the_proven_observation(self):
        set_policy(self.feedback.policy_path)
        create_id, request = defect_create()
        result = self.feedback.execute("create", create_id, request)
        issue = result["issue_id"]
        draft = {name: name for name in ("client", "code", "component", "symptom", "steps", "expected", "actual", "workaround", "fixedIn")}
        draft.update(alias="a"*64, commit="b"*40, ref="develop", report="отчёт о сбое.md")
        op = operation("observe", "same build")
        row = self.feedback.execute("observe", op, {"kind": "defect", "issue_id": issue, "report": draft})
        self.assertEqual(row["status"], "succeeded")
        self.assertGreater(row["steps"][0]["result"]["note_id"], 0)
        with self.assertRaisesRegex(ValueError, "another payload"):
            self.feedback.execute("observe", op, {"kind": "defect", "issue_id": issue, "report": {**draft, "symptom": "changed"}})
        self.assertEqual(self.feedback.execute("status", op, {})["status"], "succeeded")
        self.assertEqual(len(self.api.items[issue]["notes"]), 1)

    def test_explicit_publication_resumes_between_proof_and_status(self):
        set_policy(self.feedback.policy_path)
        self.api.level = 55
        self.api.items[2] = {**ticket(2), "project": {"id": PROJECT_ID}, "category": {"id": 10},
                             "status": {"id": 80}}
        _, old_version = self.api.visible_issue(2)
        proof = [{"action": "add_comment", "issue_id": 2, "project_id": PROJECT_ID,
                  "fields": {"text": "ITL workflow publication: master " + "a"*40}}]
        proof_id = "itl-source-feedback-proof-" + "b"*64
        self.assertEqual(self.writer.execute(proof_id, "maintainer", proof)["status"], "succeeded")
        self.assertEqual(self.writer.execute(proof_id, "maintainer", proof)["status"], "succeeded")
        update = {"action": "update_issue", "issue_id": 2, "project_id": PROJECT_ID,
                  "expected_version": old_version, "fields": {"status": {"id": 90}, "resolution": {"name": "fixed"}}}
        self.assertEqual(self.writer.execute("source-stale-inspect", "maintainer", [update])["status"], "conflict")
        _, update["expected_version"] = self.api.visible_issue(2)
        for _ in range(2):
            self.assertEqual(self.writer.execute("source-close-after-proof", "maintainer", [update])["status"], "succeeded")
        self.assertEqual(self.api.items[2]["status"]["id"], 90)
        self.assertEqual([(method, path) for method, path, *_ in self.api.sent], [("POST", "issues/2/notes"), ("PATCH", "issues/2")])

    def test_mantis_validation_failure_before_post_can_retry(self):
        set_policy(self.feedback.policy_path)
        op, request = defect_create()
        self.api.level = 10
        self.assertEqual(self.feedback.execute("create", op, request)["status"], "failed")
        self.assertEqual(self.api.sent, [])
        self.api.level = 55
        self.assertEqual(self.feedback.execute("create", op, request)["status"], "succeeded")
        with self.assertRaises(ValueError):
            self.feedback.execute("create", op, {**request, "steps": [{"action": "update_issue"}]})
        self.assertEqual(len(self.api.sent), 1)


if __name__ == "__main__":
    unittest.main()
