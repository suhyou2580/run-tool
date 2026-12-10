#!/usr/bin/env python3
"""Append classes.dex and assets/xposed_init to an aapt2-linked APK skeleton.

aapt2 link produces a manifest-only APK. An Xposed/LSPosed module additionally
needs the dex and an assets/xposed_init file naming the entry class; this script
appends both as zip entries without re-signing (signing happens afterwards).

Invocation
----------
Always run it *through* an interpreter, which works everywhere:

    python tools/add_dex.py --base apkbuild            # Windows, macOS, Linux
    py -3 tools/add_dex.py --base apkbuild             # Windows py launcher
    python3 tools/add_dex.py --base apkbuild           # POSIX with python3

The ``#!/usr/bin/env python3`` shebang above is a POSIX convenience only. It is
ignored by Windows (which never reads shebangs), and on systems without
``/usr/bin/env`` it is equally irrelevant as long as an interpreter is named
explicitly on the command line. ``tools/build.ps1`` resolves
python / python3 / py -3 by itself, so you rarely call this directly.

Exit codes
----------
0  success, 1  a required input was missing (the missing paths are printed).
"""
import argparse
import os
import shutil
import sys
import zipfile


def main() -> int:
    ap = argparse.ArgumentParser(description="pack classes.dex + assets/xposed_init into an APK")
    ap.add_argument("--base", default="apkbuild", help="build root (default: apkbuild)")
    ap.add_argument("--manifest", default=None, help="path to the manifest-only APK (overrides --base)")
    ap.add_argument("--out", default=None, help="output APK path (default: <base>/build/unsigned.apk)")
    ap.add_argument("--repo", default=None, help="repository root (default: parent of this script)")
    args = ap.parse_args()

    here = os.path.dirname(os.path.abspath(__file__))
    repo = os.path.abspath(args.repo) if args.repo else os.path.dirname(here)
    base = args.base if os.path.isabs(args.base) else os.path.join(repo, args.base)
    base = os.path.abspath(base)

    src = args.manifest or os.path.join(base, "build", "base.apk")
    dst = args.out or os.path.join(base, "build", "unsigned.apk")
    dex = os.path.join(base, "build", "dex", "classes.dex")

    # xposed_init lives with the module sources; fall back to the extract dir
    entry = os.path.join(repo, "module", "assets", "xposed_init")
    if not os.path.exists(entry):
        entry = os.path.join(base, "assets", "xposed_init")

    missing = [p for p in (src, dex, entry) if not os.path.exists(p)]
    if missing:
        for p in missing:
            print("MISSING", p, file=sys.stderr)
        return 1

    shutil.copy(src, dst)
    with zipfile.ZipFile(dst, "a", zipfile.ZIP_DEFLATED) as z:
        z.write(dex, "classes.dex")
        z.write(entry, "assets/xposed_init")

    with zipfile.ZipFile(dst) as z:
        names = sorted(i.filename for i in z.infolist())
    print("entries:", ", ".join(names))
    print("OK", dst, os.path.getsize(dst))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
