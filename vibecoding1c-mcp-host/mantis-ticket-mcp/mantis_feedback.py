"""Narrow, organization-authorized entry point into the existing write journal."""
from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path

from mantis_state import digest, object_id

PROJECT_ID = 931
PROJECT_NAME = "ITL AI Agent Workflow"
ACTOR = "ITL Workflow Feedback 931"
PREFIX = "itl-feedback-"
POLICY_FILE = "workflow-feedback.json"
CATEGORIES = {"defect": "Дефект", "suggestion": "Предложение"}
FIELD_NAMES = {"key": "ITL incident key", "generation": "ITL generation",
               "ready": "ITL ready commits", "affects": "ITL affects"}
KEY = r"[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+"
SHA = r"[a-f0-9]{40}"
VARIANT = r"(?:master|reason-[a-f0-9]{64})"


def positive(value):
    return type(value) is int and value > 0


def valid_text(value, limit=2000):
    return isinstance(value, str) and 0 < len(value) <= limit and "\0" not in value and bool(value.strip())


def keys(request, required, optional=()):
    if not isinstance(request, dict) or not set(required) <= set(request) <= set(required) | set(optional):
        raise ValueError("Invalid feedback request fields")


class Feedback:
    def __init__(self, writer, isolated, state_path):
        self.writer = writer
        self.isolated = isolated
        self.policy_path = Path(state_path) / POLICY_FILE

    def policy(self, *, require_enabled=True):
        """The operator owns this file; a missing/invalid file or untrusted scope fails closed."""
        if not self.isolated or not self.writer or require_enabled and not self.writer.write_enabled:
            return None
        try:
            with self.policy_path.open(encoding="utf-8-sig") as policy_file:
                policy = json.loads(policy_file.read(4097))
            if (isinstance(policy, dict) and (not require_enabled or policy.get("enabled") is True)
                    and policy.get("project_id") == PROJECT_ID and policy.get("project_name") == PROJECT_NAME
                    and positive(policy.get("ready_tag_id"))
                    and isinstance(policy.get("organization"), str)
                    and re.fullmatch(r"[A-Za-z0-9_.-]{1,100}", policy["organization"])):
                return policy
        except (OSError, ValueError):
            pass
        return None

    def authorize(self):
        policy = self.policy()
        if not policy:
            raise PermissionError("Workflow feedback is disabled for this endpoint")
        return policy

    def metadata(self, policy):
        if self.writer.index.sync_projects and PROJECT_ID not in self.writer.index.sync_projects:
            raise PermissionError("The Workflow feedback project is outside index scope")
        data = self.writer.api.metadata(PROJECT_ID)
        project = data["project"]
        if (object_id(project) != PROJECT_ID or project.get("name") != PROJECT_NAME
                or object_id(project.get("view_state")) != 50 or project.get("enabled") is not True):
            raise PermissionError("Workflow feedback project identity or visibility changed")
        categories = {}
        for kind, name in CATEGORIES.items():
            ids = [object_id(item) for item in project.get("categories", [])
                   if item.get("name") == name and object_id(item.get("project")) == PROJECT_ID
                   and str(item.get("status")) == "1"]
            if len(ids) != 1 or not positive(ids[0]):
                raise PermissionError("Workflow feedback category unavailable")
            categories[kind] = ids[0]
        fields = {}
        for key, name in FIELD_NAMES.items():
            definitions = [entry for entry in data["custom_fields"] if entry.get("field", {}).get("name") == name]
            if len(definitions) != 1 or not object_id(definitions[0]["field"]):
                raise PermissionError("Workflow feedback custom field unavailable")
            fields[key] = object_id(definitions[0]["field"])
        return {"enabled": True, "project_id": PROJECT_ID, "project_name": PROJECT_NAME, "actor": ACTOR,
                "categories": categories, "fields": fields, "ready_tag_id": policy["ready_tag_id"],
                "destination": digest([self.writer.api.settings.base_url.rstrip("/"), policy["organization"], PROJECT_ID])}

    def capabilities(self):
        policy = self.policy()
        if not policy:
            return {"enabled": False, "reason": "organization-disabled"}
        try:
            return self.metadata(policy)
        except PermissionError:
            return {"enabled": False, "reason": "project-configuration"}

    @staticmethod
    def verify_issue(issue, category):
        if (object_id(issue.get("project")) != PROJECT_ID
                or object_id(issue.get("category")) != category):
            raise PermissionError("Feedback target is outside the expected project or category")

    def execute(self, action, operation_id, request):
        if action == "capabilities":
            keys(request, ())
            return self.capabilities()
        if action == "configuration":
            # Read-only discovery for the explicit maintainer flow.
            keys(request, ())
            policy = self.policy(require_enabled=False)
            if not policy:
                return {"configured": False}
            configuration = self.metadata(policy)
            tags = self.writer.api.tags()
            tag = any(object_id(entry) == policy["ready_tag_id"] and entry.get("name") == "itl-ready" for entry in tags)
            return {**configuration, "configured": tag, "enabled": bool(self.policy())}
        policy = self.authorize()
        if not re.fullmatch(PREFIX + r"(?:create|observe|relate)-[a-f0-9]{64}", operation_id):
            raise ValueError("Use the feedback helper's operation ID")
        if action == "status":
            keys(request, ())
            row = self.writer.state.one("SELECT actor FROM operations WHERE id=?", (operation_id,))
            if row and row["actor"] == ACTOR:
                return self.writer.status(operation_id)
            return {"status": "not_found"}
        capability = self.metadata(policy)
        if not isinstance(request, dict) or request.get("kind") not in tuple(CATEGORIES):
            raise ValueError("Feedback kind must be defect or suggestion")
        kind = request["kind"]
        category = capability["categories"][kind]
        request_fields = {"kind"}
        if action == "create":
            if kind == "defect":
                keys(request, request_fields | {"key", "generation"}, {"variant"})
                key, generation, variant = request["key"], request["generation"], request.get("variant", "")
                if (not valid_text(key, 180) or not re.fullmatch(KEY, key) or type(generation) is not int
                        or not 0 <= generation <= 2147483646 or not isinstance(variant, str)
                        or variant and not re.fullmatch(VARIANT, variant)):
                    raise ValueError("Invalid incident key, generation or variant")
                # The request must have identical text and ID across installations.
                identity = "|".join([str(PROJECT_ID), kind, key, str(generation), variant])
                canonical = PREFIX + "create-" + hashlib.sha256(identity.encode()).hexdigest()
                if operation_id != canonical:
                    raise ValueError("Use the canonical defect creation ID")
                reference = f"{key} / {generation}"
                suffix = f" / {generation}" + (f" [{variant}]" if variant else "")
                summary = "ITL: " + key[:128 - len("ITL: ") - len(suffix)] + suffix
                fields = capability["fields"]
                issue_fields = {"summary": summary, "description": "ITL incident: " + reference,
                                "custom_fields": [{"field": {"id": fields["key"]}, "value": key},
                                                  {"field": {"id": fields["generation"]}, "value": str(generation)}]}
            else:
                keys(request, request_fields | {"title", "description", "ref", "commit"})
                if (not valid_text(request["title"], 128) or not valid_text(request["description"])
                        or not valid_text(request["ref"], 256) or not isinstance(request["commit"], str)
                        or not re.fullmatch(SHA, request["commit"])):
                    raise ValueError("Invalid feedback title, description or build")
                issue_fields = {"summary": request["title"], "description": request["description"],
                                "additional_information": request["ref"] + "@" + request["commit"]}
            step = {"action": "create_issue", "fields": {**issue_fields, "category": {"id": category}}}
        elif action == "observe":
            keys(request, request_fields | {"issue_id", "report"})
            report = request["report"]
            expected = ({"alias", "ref", "commit", "client", "report", "code", "component",
                         "symptom", "steps", "expected", "actual", "workaround", "fixedIn"}
                        if kind == "defect" else {"title", "description", "ref", "commit"})
            keys(report, expected)
            for key, value in report.items():
                limit = {"title": 128, "ref": 256, "report": 255, "alias": 64}.get(key, 2000)
                if not (key in {"workaround", "fixedIn"} and value == "") and not valid_text(value, limit):
                    raise ValueError(f"Invalid feedback field: {key}")
            if not re.fullmatch(SHA, report["commit"]):
                raise ValueError("Invalid installed commit")
            if kind == "defect" and (not re.fullmatch(r"[a-f0-9]{64}", report["alias"])
                                     or not re.fullmatch(r'[^<>:"/\\|?*\x00-\x1f]+\.md', report["report"])):
                raise ValueError("Invalid installation alias or report name")
            note = "\n\n".join(f"{key}: {report[key]}" for key in sorted(report) if report[key])
            step = {"action": "add_comment", "issue_id": request["issue_id"], "fields": {"text": note}}
        elif action == "relate":
            keys(request, request_fields | {"issue_id", "related_issue_id", "expected_version"})
            if kind != "defect" or not positive(request["related_issue_id"]) or not valid_text(request["expected_version"], 512):
                raise ValueError("Invalid feedback relation")
            step = {"action": "attach_relationship", "issue_id": request["issue_id"],
                    "related_issue_id": request["related_issue_id"], "relationship_type": "related-to",
                    "expected_version": request["expected_version"]}
        else:
            raise ValueError("Feedback supports capabilities, create, observe, relate and status")

        if not operation_id.startswith(PREFIX + action + "-"):
            raise ValueError("Feedback operation ID does not match its action")
        if action != "create" and not positive(step["issue_id"]):
            raise ValueError("A positive issue ID is required")

        def check_policy():
            if self.authorize() != policy:
                raise PermissionError("Workflow feedback policy changed; read capabilities again")

        def admit(issue, context):
            if action == "create":
                if not any(object_id(item) == category and item.get("name") == CATEGORIES[kind]
                           and object_id(item.get("project")) == PROJECT_ID and str(item.get("status")) == "1"
                           for item in context["project"].get("categories", [])):
                    raise PermissionError("Feedback category changed before dispatch")
            else:
                self.verify_issue(issue, category)
            if action == "relate":
                related, _ = self.writer.api.visible_issue(step["related_issue_id"])
                self.verify_issue(related, category)
            # This read is deliberately last. Revocation during the live Mantis
            # permission/category checks must prevent a new dispatch.
            check_policy()

        return self.writer.execute(operation_id, ACTOR, [{**step, "project_id": PROJECT_ID}], sign=False,
                                   authorize=check_policy, admit=admit)
