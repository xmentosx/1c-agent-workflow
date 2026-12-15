"""The single owner of private EDT sessions. Never operate a user's workspace."""
from __future__ import annotations

import json
import queue
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
from pathlib import Path


from projection import diagnostics, render, require, sha


def quote(path):
    value = path.as_posix()
    require(not any(c in value for c in '"$' + chr(96) + '\n\r'))
    return '"' + value + '"'


class Session:
    def __init__(self, exe, template, parent):
        import psutil
        self.home = Path(tempfile.mkdtemp(prefix="edt-", dir=parent))
        self.template = template
        self.replies = queue.Queue()
        self.process = None
        self.names = set()
        try:
            self.process = subprocess.Popen([str(exe), "-data", str(self.home / "ws")],
                cwd=self.home, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
            self.owner = psutil.Process(self.process.pid)
            self.descendants = set()
            threading.Thread(target=self._read, daemon=True).start()
        except BaseException:
            self.close()
            raise

    def _read(self):
        try:
            while True:
                data = bytearray()
                while not data.endswith(b"1C:EDT> "):
                    b = self.process.stdout.read(1)
                    if not b or len(data) >= 65536:
                        return
                    data.extend(b)
                self.replies.put(bytes(data[:-8]))
        finally:
            self.replies.put(None)

    def call(self, cmd, deadline):
        require(time.monotonic() < deadline)
        if cmd:
            self.process.stdin.write((cmd + "\n").encode())
            self.process.stdin.flush()
        while True:
            try:
                result = self.replies.get(timeout=min(0.5, max(0, deadline - time.monotonic())))
                break
            except queue.Empty:
                self.descendants.update(self.owner.children(recursive=True))
                if time.monotonic() >= deadline:
                    raise TimeoutError("EDT command timed out")
        require(result is not None)
        result = result.decode("utf-8").strip()
        self.descendants.update(self.owner.children(recursive=True))
        if result not in ("", "Warning: NLS unused message: declared_name_mismatches_file_name in: com._1c.g5.v8.dt.md.resource.messages"):
            raise RuntimeError("EDT command unavailable")

    def alive(self):
        return self.process.poll() is None

    def snapshot(self, files, deadline):
        name = "p" + uuid.uuid4().hex
        project = self.home / name
        source = self.home / ("xml" + name)
        report = self.home / (name + ".tsv")
        witness = uuid.uuid4().hex
        self.names.add(name)
        render(self.template, source, files, witness)
        self.call(f"import --version 8.3.27 --configuration-files {quote(source)} --project {quote(project)} --build true", deadline)
        require((project / ".project").is_file())
        self.call(f"validate --file {quote(report)} --project-name-list [{name}]", deadline)
        require(report.stat().st_size <= 24 * 1024**2)
        result = diagnostics(report, name, witness, files, project)
        report.unlink()
        shutil.rmtree(source)
        return name, result

    def discard(self, name, deadline):
        # Only private, generated project names from this invocation can be evicted.
        require(name in self.names and len(name) == 33 and name.startswith("p") and name[1:].isalnum())
        project = self.home / name
        require(project.parent == self.home and project.resolve() == project)
        self.call(f"delete -y true -d true [{name}]", deadline)
        require(not project.exists())
        self.names.remove(name)

    def close(self):
        import psutil
        proc = self.process
        if proc is not None:
            owned = set(getattr(self, "descendants", ()))
            try:
                owned.update(self.owner.children(recursive=True))
            except (AttributeError, psutil.NoSuchProcess):
                pass
            if proc.poll() is None:
                try:
                    proc.stdin.write(b"exit\n")
                    proc.stdin.close()
                    proc.wait(timeout=12)
                except (OSError, ValueError, subprocess.TimeoutExpired):
                    proc.kill()
                    proc.wait(timeout=5)
            if not proc.stdin.closed:
                proc.stdin.close()
            _, alive = psutil.wait_procs(owned, timeout=3)
            for child in alive:
                try:
                    child.kill()
                except psutil.NoSuchProcess:
                    pass
            _, alive = psutil.wait_procs(alive, timeout=5)
            require(not alive)
            proc.stdout.close()
        for attempt in range(5):
            try:
                if self.home.exists():
                    shutil.rmtree(self.home)
                return
            except OSError:
                if attempt == 4:
                    raise
                time.sleep(0.25 * (attempt + 1))


class Engine:
    """One bounded FIFO per host, no simultaneous owners of CLI or workspace."""
    def __init__(self, factory, *, capacity=8, projects=12, lifetime=300, timeout=75):
        require(capacity >= 1 and projects >= 2 and lifetime > 0 and timeout > 0)
        self.factory, self.limit, self.lifetime, self.timeout = factory, projects, lifetime, timeout
        self.session = None
        self.tasks = queue.Queue(capacity)
        self.done = threading.Event()
        self.cache = {}
        self.failed = False
        self.thread = threading.Thread(target=self._run, daemon=True)
        self.thread.start()

    def _reset(self):
        self.cache.clear()
        if self.session:
            self.session.close()
            self.session = None

    def _perform(self, principal, snapshots, deadline):
        # Rotate only between requests. A failed cleanup disables further work.
        requests = [(files, (principal, sha(json.dumps(files, ensure_ascii=False, sort_keys=True)))) for files in snapshots]
        keys = {key for _, key in requests}
        if self.session and (time.monotonic() >= self.expires or not self.session.alive()):
            self._reset()
        if not self.session:
            self.session = self.factory()
            self.expires = time.monotonic() + self.lifetime
            self.session.call("", deadline)
        while len(keys | self.cache.keys()) > self.limit:
            oldest = next(k for k in self.cache if k not in keys)
            self.session.discard(self.cache.pop(oldest)[0], deadline)
        results = []
        for files, key in requests:
            if key in self.cache:
                self.cache[key] = self.cache.pop(key)
            else:
                self.cache[key] = self.session.snapshot(files, deadline)
            results.append(self.cache[key][1])
        return results

    def _run(self):
        while not self.done.is_set():
            try:
                if self.session and time.monotonic() >= self.expires:
                    self._reset()
                job = self.tasks.get(timeout=0.5)
            except queue.Empty:
                continue
            except Exception:
                self.failed = True
                return
            principal, inputs, deadline, future = job
            if not future.set_running_or_notify_cancel():
                continue
            if time.monotonic() >= deadline:
                future.set_exception(TimeoutError())
                continue
            try:
                result = self._perform(principal, inputs, deadline)
                if time.monotonic() >= deadline:
                    raise TimeoutError()
                future.set_result(result)
            except Exception:
                future.set_exception(RuntimeError("EDT unavailable"))
                try:
                    self._reset()
                except Exception:
                    self.failed = True
                    return
        try:
            self._reset()
        except Exception:
            self.failed = True

    def submit(self, principal, inputs):
        from concurrent.futures import Future
        if self.done.is_set() or self.failed:
            raise RuntimeError("worker unavailable")
        future = Future()
        self.tasks.put_nowait((principal, inputs, time.monotonic() + self.timeout, future))
        return future

    def close(self):
        self.done.set()
        while True:
            try:
                self.tasks.get_nowait()[-1].cancel()
            except queue.Empty:
                break
        self.thread.join(self.timeout + 30)
        require(not self.failed and not self.thread.is_alive())
