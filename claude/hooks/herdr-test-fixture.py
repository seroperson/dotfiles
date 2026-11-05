#!/usr/bin/env python3
import json
import os
from pathlib import Path
import sys


root = Path(os.environ["FIXTURE_ROOT"])
state = json.loads((root / "state.json").read_text())
args = sys.argv[1:]
with (root / "calls.jsonl").open("a") as log:
    log.write(json.dumps(args) + "\n")
if args[:2] == ["pane", "list"]:
    print(json.dumps({"result": {"panes": [state["pane"]]}}))
elif args[:2] == ["pane", "get"]:
    print(json.dumps({"result": {"pane": state["pane"]}}))
elif args[:2] == ["tab", "get"]:
    print(json.dumps({"result": {"tab": {"label": state["label"]}}}))
