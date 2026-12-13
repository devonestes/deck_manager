"""Play models as a JSON-lines service for the Elixir game runner (DeckManager.Play.Models).

    uv run python play/serve.py

One request per line on stdin, one reply per line on stdout; the first line out is {"ready": true}.

    {"op": "mulligan", "hands": [{"hand": [name, ...], "deck": {name: n}, "on_play": true, "mulligans": 0}, ...]}
      -> {"keep": [p, ...], "threshold": t}   P(a strong player keeps it); keep when p >= t

Models load on first use, so a runner that only asks for some kinds doesn't pay for the others.
"""

import json
import sys
import traceback
from pathlib import Path

import torch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import mulligan  # noqa: E402


class Models:
    def __init__(self):
        self._mulligan = None
        self._fz = None

    def mulligan(self, hands):
        if self._mulligan is None:
            self._mulligan = mulligan.load()
            self._fz = mulligan.Featurizer()
        X = [self._fz.features(h["hand"], h["deck"], h["on_play"], h["mulligans"]) for h in hands]
        return {"keep": [float(p) for p in mulligan.keep_probability(self._mulligan, X)],
                "threshold": self._mulligan.threshold}


def main():
    torch.set_num_threads(1)
    models = Models()
    out = sys.stdout
    sys.stdout = sys.stderr  # keep stray prints off the protocol
    out.write(json.dumps({"ready": True}) + "\n")
    out.flush()
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            req = json.loads(line)
            op = req.get("op")
            if op == "mulligan":
                reply = models.mulligan(req["hands"])
            else:
                reply = {"error": f"unknown op {op!r}"}
        except Exception as e:  # noqa: BLE001 - report every failure to the caller
            traceback.print_exc()
            reply = {"error": str(e)}
        out.write(json.dumps(reply) + "\n")
        out.flush()


if __name__ == "__main__":
    main()
