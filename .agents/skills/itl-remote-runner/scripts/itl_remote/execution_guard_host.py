"""Private stdio host which holds one execution guard for a caller process."""

from __future__ import annotations

import base64
import json
import sys

from .common import WorkError
from .execution_guard import ExecutionGuard, canonical_resources


def emit(value):
    sys.stdout.write(json.dumps(value, ensure_ascii=False, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def read_request():
    line = sys.stdin.readline()
    if not line:
        raise WorkError("EXECUTION_GUARD_REQUEST_REQUIRED")
    # Windows PowerShell 5.1's redirected StandardInput prepends a UTF-8 BOM
    # to its first write. Accept it only at the start of the initial record.
    if line.startswith("\ufeff"):
        line = line[1:]
    try:
        request = json.loads(line)
    except json.JSONDecodeError as error:
        raise WorkError("EXECUTION_GUARD_REQUEST_INVALID") from error
    required = ("root", "bases", "operation", "executionId", "timeout")
    if request.get("schemaVersion") != 1 or any(name not in request for name in required):
        raise WorkError("EXECUTION_GUARD_REQUEST_INVALID")
    return request


def serve():
    request = read_request()
    resources = canonical_resources(request["bases"])
    inherited = request.get("inheritedContext")
    inherited_key = (base64.urlsafe_b64decode(request["inheritedContextKey"].encode("ascii"))
                     if inherited else None)

    def progress(record):
        if record.get("state") == "waiting":
            emit({"event": "waiting", "status": "waiting-for-base",
                  "executionId": record["executionId"], "resources": record["resources"],
                  "waitSeconds": record.get("waitSeconds", 0.0),
                  "waitRemainingSeconds": record.get("waitRemainingSeconds", 0.0),
                  "waitReason": record.get("waitReason", "")})

    guard = ExecutionGuard(request["root"], resources, request["operation"],
                           execution_id=request["executionId"], timeout=float(request["timeout"]),
                           progress=progress, cancel_path=request.get("cancelPath"),
                           phase_deadline=request.get("phaseDeadline"),
                           inherited_context=inherited, context_key=inherited_key,
                           project_root=request.get("projectRoot"),
                           holder_state=request.get("holderState"))
    entered = False
    terminal = False
    try:
        guard.__enter__()
        entered = True
        context = guard.context()
        emit({"event": "admitted", "status": "running", "executionId": guard.execution_id,
              "resources": guard.resources, "executionContext": context["encoded"],
              "executionContextKey": base64.urlsafe_b64encode(context["key"]).decode("ascii")})
        for line in sys.stdin:
            try:
                command = json.loads(line)
            except json.JSONDecodeError:
                emit({"event": "error", "status": "failed", "error": "EXECUTION_GUARD_COMMAND_INVALID"})
                continue
            action = command.get("action")
            if action == "release":
                result = command.get("result", "succeeded")
                guard.terminal(result, error=command.get("error"), artifacts=command.get("artifacts"))
                terminal = True
                emit({"event": "released", "status": result, "executionId": guard.execution_id})
                return 0
            if action == "state":
                try:
                    guard.set_holder_state(command.get("holderState"))
                except WorkError as error:
                    emit({"event": "error", "status": "failed", "error": str(error)})
                    continue
                emit({"event": "state", "status": "running", "executionId": guard.execution_id,
                      "holderState": guard.holder_state})
                continue
            if action == "validate":
                emit({"event": "validated", "status": "running", "executionId": guard.execution_id})
                continue
            emit({"event": "error", "status": "failed", "error": "EXECUTION_GUARD_COMMAND_INVALID"})
        return 0
    except (WorkError, ValueError, TypeError) as error:
        emit({"event": "error", "status": "failed", "error": str(error)})
        return 1
    finally:
        if entered and not terminal:
            if guard.inherited_context:
                guard.__exit__(WorkError, WorkError("EXECUTION_GUARD_PARENT_PIPE_CLOSED"), None)
            elif guard.handles:
                guard.terminal("interrupted", error="EXECUTION_GUARD_PARENT_PIPE_CLOSED")


if __name__ == "__main__":
    raise SystemExit(serve())
