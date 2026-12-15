#!/usr/bin/env python3
"""Checks project rules that used to live only as prose. Exits 1 on a violation.

    python3 Scripts/lint_rules.py

- User-facing text never names the reference projects (CodexBar, codex-island):
  the changelogs, the READMEs outside the credits table, and every L10n.t string.
- The READMEs' "recent updates" blocks match what sync_changelog.py would write,
  so nobody edits between the markers by hand or forgets to re-run it.
Standard library only, so it runs on a stock Mac and in CI.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Scripts"))
import sync_changelog  # noqa: E402

UPSTREAM = re.compile(r"codex[\s_-]?bar|codex[\s_-]?island", re.I)
# The credits table links the projects by URL; the MIT licence requires it.
CREDIT_LINE = re.compile(r"github\.com/(ericjypark/codex-island|steipete/CodexBar)")
L10N_CALL = re.compile(r'L10n\.t\(\s*"((?:[^"\\]|\\.)*)"\s*,\s*"((?:[^"\\]|\\.)*)"')

problems = []


def check_upstream_names():
    for name in ("CHANGELOG.md", "CHANGELOG.en.md", "README.md", "README.zh-CN.md"):
        for number, line in enumerate((ROOT / name).read_text(encoding="utf-8").splitlines(), 1):
            if UPSTREAM.search(line) and not CREDIT_LINE.search(line):
                problems.append(f"{name}:{number}: 用户可见文字里出现了参考项目名：{line.strip()[:120]}")
    for path in sorted((ROOT / "Sources").rglob("*.swift")):
        text = path.read_text(encoding="utf-8")
        for match in L10N_CALL.finditer(text):
            if UPSTREAM.search(match.group(1)) or UPSTREAM.search(match.group(2)):
                number = text.count("\n", 0, match.start()) + 1
                problems.append(f"{path.relative_to(ROOT)}:{number}: 界面文案里出现了参考项目名")


def check_readme_blocks():
    _, zh = sync_changelog.parse((ROOT / "CHANGELOG.md").read_text(encoding="utf-8"))
    _, en = sync_changelog.parse((ROOT / "CHANGELOG.en.md").read_text(encoding="utf-8"))
    block = re.compile(r"<!-- changelog:start -->.*?<!-- changelog:end -->", re.S)
    for name, releases, is_en in (("README.md", en, True), ("README.zh-CN.md", zh, False)):
        found = block.search((ROOT / name).read_text(encoding="utf-8"))
        if not found:
            problems.append(f"{name}: 没有 changelog:start / changelog:end 标记")
        elif found.group(0) != sync_changelog.readme_block(releases, en=is_en):
            problems.append(f"{name}: 最近更新块与更新日志不一致，运行 python3 Scripts/sync_changelog.py")


check_upstream_names()
check_readme_blocks()
for problem in problems:
    print(problem, file=sys.stderr)
sys.exit(1 if problems else 0)
