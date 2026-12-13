"""Python client for the Forge harness (run.sh): one JSON request per line, one reply per line.

    from client import Harness, Pool
    with Harness() as h:
        h.send({"op": "setup", ...})

Pool runs several harness processes and maps a function over items with one harness per thread, restarting a
harness that dies or stops answering.
"""

import json
import os
import queue
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent


class HarnessError(RuntimeError):
    pass


class Harness:
    def __init__(self, verbose=False, timeout=60, forge_dir=None):
        self.verbose = verbose
        self.timeout = timeout
        env = dict(os.environ)
        if forge_dir:
            env["FORGE_DIR"] = str(forge_dir)
            env["FORGE_JAR"] = str(Path(forge_dir) / "forge-gui-desktop-2.0.16-jar-with-dependencies.jar")
        self.proc = subprocess.Popen(
            [str(HERE / "run.sh")], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=None if verbose else subprocess.DEVNULL, text=True, bufsize=1, env=env)
        self.lines = queue.Queue()
        threading.Thread(target=self._pump, daemon=True).start()
        ready = self._read(timeout=180)
        if not ready.get("ready"):
            raise HarnessError(f"harness did not start: {ready}")

    def _pump(self):
        for line in self.proc.stdout:
            self.lines.put(line)
        self.lines.put(None)

    def _read(self, timeout=None):
        try:
            line = self.lines.get(timeout=timeout or self.timeout)
        except queue.Empty:
            raise HarnessError("harness timed out")
        if line is None:
            raise HarnessError("harness exited")
        return json.loads(line)

    def send(self, req):
        if self.verbose:
            print(">>", json.dumps(req), file=sys.stderr)
        try:
            self.proc.stdin.write(json.dumps(req) + "\n")
            self.proc.stdin.flush()
        except (BrokenPipeError, OSError) as e:
            raise HarnessError(f"harness exited: {e}")
        reply = self._read()
        if self.verbose:
            print("<<", json.dumps(reply)[:2000], file=sys.stderr)
        return reply

    def close(self):
        if self.proc.poll() is None:
            try:
                self.proc.stdin.write('{"op":"quit"}\n')
                self.proc.stdin.flush()
                self.proc.wait(timeout=10)
            except Exception:
                self.proc.kill()
                self.proc.wait()

    def kill(self):
        if self.proc.poll() is None:
            self.proc.kill()
            self.proc.wait()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


class Pool:
    """map(fn, items): fn(harness, item) runs with one harness per worker thread. A harness that dies or times
    out is replaced and the item's result is the item (if a dict) plus {"error": ...}."""

    def __init__(self, workers=4, **harness_args):
        self.workers = workers
        self.harness_args = harness_args
        self.local = threading.local()
        self.all = []
        self.lock = threading.Lock()

    def _harness(self):
        h = getattr(self.local, "h", None)
        if h is None:
            h = Harness(**self.harness_args)
            self.local.h = h
            with self.lock:
                self.all.append(h)
        return h

    def _run(self, fn, item):
        h = self._harness()
        try:
            return fn(h, item)
        except HarnessError as e:
            h.kill()
            self.local.h = None
            return {**item, "error": str(e)} if isinstance(item, dict) else {"error": str(e)}

    def map(self, fn, items):
        """Yields results in the order of items."""
        with ThreadPoolExecutor(self.workers) as ex:
            futures = [ex.submit(self._run, fn, it) for it in items]
            for f in futures:
                yield f.result()

    def close(self):
        for h in self.all:
            h.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()
