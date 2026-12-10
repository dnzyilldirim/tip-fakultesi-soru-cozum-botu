"""Tekrar/benzer soru gruplama doğruluğu: handoff/tekrar-gruplari.json (Gemini) ile qgroups tablosu.
Çift bazında: duyarlılık (Gemini'nin aynı dediği çiftlerin kaçını bulduk) ve kesinlik (bulduğumuz çiftlerin kaçı Gemini gruplarında da aynı)."""
import itertools
import json
import sqlite3
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
import os
con = sqlite3.connect(Path.home() / "Library/Caches" / os.environ.get("CIKMIS_CACHE_NAME", "CikmisCozucu") / "sorubot.db")
gold = json.loads((ROOT / "handoff/tekrar-gruplari.json").read_text())
gq = {q for g in gold for q in g["qids"]}
for kind in ("ayni", "benzer"):
    gpairs = {frozenset(p) for g in gold if g["tur"] == kind or kind == "benzer" for p in itertools.combinations(g["qids"], 2)}
    rows = con.execute("SELECT gid, qid FROM qgroups WHERE kind=?", (kind,)).fetchall()
    by: dict = {}
    for gid, q in rows:
        by.setdefault(gid, []).append(q)
    mine = {frozenset(p) for v in by.values() for p in itertools.combinations(v, 2) if set(p) <= gq}
    hit = len(gpairs & mine)
    print(f"{kind}: bulunan {hit}/{len(gpairs)} çift (duyarlılık %{100 * hit // max(1, len(gpairs))}) · "
          f"kesinlik %{100 * hit // max(1, len(mine))} ({len(mine)} çift) · toplam grup {len(by)}")
