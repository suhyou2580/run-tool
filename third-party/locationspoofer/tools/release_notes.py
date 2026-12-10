"""用 docs/release-notes 里的英文说明生成 GitHub Release 的正文。

用法（在仓库根目录）：
    python tools/release_notes.py v4.0.2 > release-notes.md
    gh release create v4.0.2 *.apk --title v4.0.2 --notes-file release-notes.md

Release 标题就是标签。正文是英文说明（<标签>-en.md），开头的 "[简体中文 →](<标签>-zh-CN.md)"
（中文说明没有 -zh-CN 后缀时是 <标签>.md）和其他指向仓库文件的相对链接改成完整网址，点了跳到中文说明。
App 检查更新时，中文界面直接从仓库下载 <标签>.md，所以两份都要先推送到 main。
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NOTES = ROOT / "docs" / "release-notes"
RELATIVE = re.compile(r"\]\((?!https?://|#|mailto:)([^)\s]+)\)")


def repo_url() -> str:
    url = subprocess.run(["git", "remote", "get-url", "origin"], cwd=ROOT, capture_output=True,
                         text=True, check=True).stdout.strip()
    url = re.sub(r"\.git$", "", url)
    url = re.sub(r"^git@github\.com:", "https://github.com/", url)
    return url


def read(path: Path, repo: str) -> str:
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n").strip()

    def absolute(m: re.Match) -> str:
        target = (NOTES / m.group(1)).resolve().relative_to(ROOT).as_posix()
        return f"]({repo}/blob/main/{target})"

    return RELATIVE.sub(absolute, text)


def build(tag: str) -> str:
    repo = repo_url()
    en = NOTES / f"{tag}-en.md"
    zh = next((p for p in (NOTES / f"{tag}-zh-CN.md", NOTES / f"{tag}.md") if p.exists()), None)
    if not en.exists() or zh is None:
        raise SystemExit(f"docs/release-notes 里要有 {tag}-en.md 和 {tag}-zh-CN.md（或 {tag}.md）")
    return read(en, repo) + "\n"


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stdout.write(build(sys.argv[1]))
