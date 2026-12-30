#!/usr/bin/env python3
"""Scout peluang Figuring Existence — mode tes (dry-run).
Mengambil sinyal publik (RSS Google Trends ID), memberi skor kasar,
dan menulis scout-report.json. Tidak menerbitkan apa pun."""
import argparse, json, re, urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

TRENDS_RSS = "https://trends.google.com/trending/rss?geo=ID"
RELEVANT = ["aplikasi", "ai", "android", "website", "uang", "kurs", "dolar",
            "hp", "game", "kerja", "bisnis", "kuliah", "teknologi"]
BLOCKED = ["judi", "slot", "pinjol", "seks", "bunuh", "narkoba", "hoaks"]

def fetch_trends():
    req = urllib.request.Request(TRENDS_RSS, headers={"User-Agent": "fe-scout/1.0"})
    raw = urllib.request.urlopen(req, timeout=30).read()
    root = ET.fromstring(raw)
    topics = []
    for item in root.iter("item"):
        title = (item.findtext("title") or "").strip()
        if title:
            topics.append(title)
    return topics

def score(topic):
    t = topic.lower()
    if any(b in t for b in BLOCKED):
        return None
    relevance = sum(2 for k in RELEVANT if re.search(r"\b"+re.escape(k)+r"\b", t))
    tool_fit = 3 if any(k in t for k in ["hitung", "kalkulator", "konversi", "cek"]) else 0
    total = relevance + tool_fit
    return {
        "topic": topic,
        "score": total,
        "relevance": relevance,
        "tool_fit": tool_fit,
        "monetization": "micro-tool + AdSense" if tool_fit else "artikel kurasi + affiliate/jasa",
        "status": "candidate" if total >= 2 else "watch",
    }

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    try:
        topics = fetch_trends()
    except Exception as e:
        topics, err = [], str(e)
    else:
        err = None
    scored = [s for s in (score(t) for t in topics) if s]
    scored.sort(key=lambda s: -s["score"])
    report = {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "source": "google-trends-id",
        "error": err,
        "opportunities": scored[:10],
        "dry_run": args.dry_run,
    }
    Path("scout-report.json").write_text(json.dumps(report, ensure_ascii=False, indent=1))
    print(json.dumps(report, ensure_ascii=False, indent=1))

if __name__ == "__main__":
    main()
