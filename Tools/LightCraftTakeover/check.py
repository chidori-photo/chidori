#!/usr/bin/env python3
"""Checks what a run of the takeover from LightCraft has done, in a second way (#470). Not yet."""
import json
import pathlib
import sys

run = pathlib.Path(sys.argv[1])
text = "FAILED. Nothing is checked yet.\n"
(run / "check.txt").write_text(text, "utf-8")
(run / "check.json").write_text(json.dumps({"passed": False, "checks": []}), "utf-8")
print(text, end="")
sys.exit(1)
