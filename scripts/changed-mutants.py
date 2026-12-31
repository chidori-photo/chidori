#!/usr/bin/env python3
"""Cut a swift-mutation-testing plan down to changed lines, and report on its JSON result.

Called by scripts/changed-mutants.sh (docs/CI.md). The plan keeps every file's hash, so
`run --plan` still refuses code that changed since the plan was made; only the mutants
beside the changed lines stay in it.
"""

import json
import sys
from collections import Counter


def read_lines(path):
    lines = {}
    with open(path, encoding="utf-8") as file:
        for row in file:
            row = row.rstrip("\n")
            if not row:
                continue
            changed_file, line = row.split("\t")
            lines.setdefault(changed_file, set()).add(int(line))
    return lines


def cut_plan(lines_path, plan_path, out_path):
    lines = read_lines(lines_path)
    with open(plan_path, encoding="utf-8") as file:
        plan = json.load(file)
    mutants = plan.get("mutants")
    if not isinstance(mutants, list):
        raise ValueError("the plan has no mutants list")
    kept = [
        mutant
        for mutant in mutants
        if mutant.get("file") in lines and mutant.get("line") in lines[mutant["file"]]
    ]
    plan["mutants"] = kept
    with open(out_path, "w", encoding="utf-8") as file:
        json.dump(plan, file, indent=2, sort_keys=True)
        file.write("\n")
    print(len(kept))


def path_of(key, lines):
    if key in lines:
        return key
    if key.startswith("/") and key[1:] in lines:
        return key[1:]
    return None


def report(lines_path, report_path, base, commit):
    lines = read_lines(lines_path)
    with open(report_path, encoding="utf-8") as file:
        result = json.load(file)
    files = result.get("files")
    if not isinstance(files, dict):
        raise ValueError("the report has no files object")
    mutants = []
    for key, entry in files.items():
        path = path_of(key, lines)
        if path is None:
            continue
        for mutant in entry.get("mutants", []):
            line = mutant.get("location", {}).get("start", {}).get("line")
            if line in lines[path]:
                mutants.append((path, mutant))
    if not mutants:
        raise ValueError("the report holds no mutant on the changed lines")

    counts = Counter(mutant.get("status", "") for _, mutant in mutants)
    survived = counts.get("Survived", 0)
    uncovered = counts.get("NoCoverage", 0)
    timed_out = counts.get("Timeout", 0)
    unviable = counts.get("CompileError", 0)
    print(
        f"Changed lines of commit {commit[:8]} (base {base}): {len(mutants)} mutants, "
        f"{counts.get('Killed', 0)} noticed, {survived} survived, {uncovered} no coverage, "
        f"{timed_out} timed out, {unviable} left out (the change doesn't compile)."
    )

    undetected = [
        (path, mutant)
        for path, mutant in mutants
        if mutant.get("status") in ("Survived", "NoCoverage")
    ]
    undetected.sort(
        key=lambda item: (
            item[0],
            item[1].get("location", {}).get("start", {}).get("line", 0),
            item[1].get("location", {}).get("start", {}).get("column", 0),
            item[1].get("id", ""),
        )
    )
    if undetected:
        print("Undetected mutants on changed lines (at most two per line):")
    on_line = Counter()
    for path, mutant in undetected:
        start = mutant.get("location", {}).get("start", {})
        line = start.get("line", 0)
        key = (path, line)
        on_line[key] += 1
        if on_line[key] > 2:
            continue
        column = start.get("column", 0)
        status = "survived" if mutant.get("status") == "Survived" else "no coverage"
        description = mutant.get("description") or (
            f"{mutant.get('originalText', '')} → {mutant.get('replacement', '')}"
        )
        print(f"  {path}:{line}:{column}  {mutant.get('mutatorName', '')}  {description}  {status}")
    for (path, line), count in sorted(on_line.items()):
        if count > 2:
            print(f"  {path}:{line}: {count - 2} more on this line")
    return 1 if (survived + uncovered + timed_out) else 0


def main():
    if len(sys.argv) == 5 and sys.argv[1] == "plan":
        try:
            cut_plan(sys.argv[2], sys.argv[3], sys.argv[4])
        except (OSError, ValueError) as error:
            print(f"error: {error}", file=sys.stderr)
            raise SystemExit(2)
        return
    if len(sys.argv) == 6 and sys.argv[1] == "report":
        try:
            code = report(sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5])
        except (OSError, ValueError) as error:
            print(f"error: {error}", file=sys.stderr)
            raise SystemExit(2)
        raise SystemExit(code)
    print("usage: changed-mutants.py plan LINES PLAN OUT", file=sys.stderr)
    print("       changed-mutants.py report LINES RESULT BASE COMMIT", file=sys.stderr)
    raise SystemExit(2)


if __name__ == "__main__":
    main()
