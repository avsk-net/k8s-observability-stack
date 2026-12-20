#!/usr/bin/env python3
"""Every alert we define must link to a runbook that exists, and every runbook must be linked from an alert.

Checks deploy/rules/alerts.yml and the Sloth annotations in deploy/rules/slo/*.yml. Upstream kube-prometheus-stack
alerts carry their own runbook links and are not our responsibility here.
"""
import pathlib
import re
import sys

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
URL = re.compile(r"^https://github\.com/avsk-net/k8s-observability-stack/blob/main/(docs/runbooks/[a-z0-9-]+\.md)$")
SECTIONS = ("## What this means", "## Check", "## Fix", "## Verify")


def alerts():
    for group in yaml.safe_load((ROOT / "deploy/rules/alerts.yml").read_text())["groups"]:
        for rule in group["rules"]:
            if "alert" in rule:
                yield rule["alert"], rule.get("annotations", {}).get("runbook_url"), rule.get("labels", {})
    for slo_file in (ROOT / "deploy/rules/slo").glob("*.yml"):
        for slo in yaml.safe_load(slo_file.read_text())["slos"]:
            a = slo["alerting"]
            yield a["name"], a.get("annotations", {}).get("runbook_url"), {"severity": "page"}


def main() -> int:
    problems, used = [], set()
    for name, url, labels in alerts():
        if not url:
            problems.append(f"{name}: no runbook_url")
            continue
        m = URL.match(url)
        if not m:
            problems.append(f"{name}: runbook_url is not a docs/runbooks link in this repo: {url}")
            continue
        path = ROOT / m.group(1)
        used.add(path)
        if not path.exists():
            problems.append(f"{name}: {m.group(1)} does not exist")
        else:
            text = path.read_text()
            for section in SECTIONS:
                if section not in text:
                    problems.append(f"{m.group(1)}: missing section '{section}'")
        if labels.get("severity") not in ("page", "ticket"):
            problems.append(f"{name}: severity must be page or ticket, got {labels.get('severity')!r}")
    for path in (ROOT / "docs/runbooks").glob("*.md"):
        if path not in used:
            problems.append(f"{path.relative_to(ROOT)}: no alert links to this runbook")
    for p in problems:
        print("FAIL", p)
    print(f"checked {len(used)} runbooks, {len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
