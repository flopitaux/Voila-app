#!/usr/bin/env python3
"""Point the website at a release: Download links, structured data, llms.txt and sitemap.

Usage: update_site_version.py DOCS_DIR VERSION TAG [YYYY-MM-DD]
Fails if any of the places it should update is missing, so the numbers never drift apart.
"""
import datetime
import pathlib
import re
import sys


def replace(path, pattern, new):
    text = path.read_text(encoding="utf-8")
    text, count = re.subn(pattern, lambda _: new, text)
    if not count:
        sys.exit(f"{path}: nothing matches {pattern}")
    path.write_text(text, encoding="utf-8")


docs, version, tag = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
day = datetime.date.fromisoformat(sys.argv[4]) if len(sys.argv) > 4 else datetime.date.today()

DMG = r'releases/download/v[^/"]+/Voila-[^/"]+\.dmg'
for name in ("index.html", "best-mac-app-google-calendar-google-tasks.html"):
    replace(docs / name, DMG, f"releases/download/{tag}/Voila-{version}.dmg")
replace(docs / "index.html", r'"softwareVersion": "[^"]+"', f'"softwareVersion": "{version}"')
replace(docs / "llms.txt", r"- Current version: .*", f"- Current version: {version} ({day:%B %Y})")
replace(docs / "sitemap.xml", r"(?<=<loc>https://voila-app\.dev/</loc><lastmod>)[^<]+", day.isoformat())
