#!/usr/bin/env python3
"""Sinkronkan artikel Logtif (RSS Blogger) ke data/artikel.json.
Hanya menulis ulang bila ada perubahan nyata, agar commit terjadwal bersih."""
import html, json, re, sys, urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path

FEED = "https://logtif.blogspot.com/feeds/posts/default?alt=rss&max-results=20"
OUT = Path(__file__).resolve().parent.parent / "data" / "artikel.json"

def clean(text, limit=160):
    text = html.unescape(re.sub(r"<[^>]+>", " ", text or ""))
    text = re.sub(r"\s+", " ", text).strip()
    return text[:limit].rsplit(" ", 1)[0] + "…" if len(text) > limit else text

def main():
    req = urllib.request.Request(FEED, headers={"User-Agent": "fe-projects-sync/1.0"})
    try:
        raw = urllib.request.urlopen(req, timeout=30).read()
    except Exception as e:
        print(f"Feed gagal diambil, data lama dipertahankan: {e}")
        return 0
    root = ET.fromstring(raw)
    items, seen = [], set()
    for item in root.iter("item"):
        url = (item.findtext("link") or "").strip()
        title = clean(item.findtext("title"), 120)
        if not url or not title or url in seen:
            continue
        seen.add(url)
        items.append({
            "title": title,
            "url": url,
            "date": (item.findtext("pubDate") or "")[:16],
            "summary": clean(item.findtext("description")),
        })
    new = json.dumps(items, ensure_ascii=False, indent=1) + "\n"
    old = OUT.read_text() if OUT.exists() else ""
    if new == old:
        print("Tidak ada perubahan artikel.")
        return 0
    OUT.write_text(new)
    print(f"Artikel tersinkron: {len(items)}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
