"""Veritabanındaki gerçek eşlemeleri (model kararları dahil) altın veriyle karşılaştırır: modül ve ders doğruluğu."""
import json
import re
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
import os
con = sqlite3.connect(Path.home() / "Library/Caches" / os.environ.get("CIKMIS_CACHE_NAME", "CikmisCozucu") / "sorubot.db")


def lname(s):
    sys.path.insert(0, str(ROOT / "backend"))
    import indexer as IX
    return re.sub(r"\s+", " ", IX.norm(re.sub(r"\.(pdf|pptx?|docx?)$", "", s or "", flags=re.I))).strip()


gold = []
for g in json.loads((ROOT / "handoff/eslem-denetim.json").read_text()):
    m = re.search(r"D3\s*M(\d)", g.get("dogru_ders") or "")
    gold.append((g["qid"], int(m.group(1)) if m else 3, None if m else g.get("dogru_ders")))
lab = ROOT / "handoff/modul-ders-etiket.json"
if lab.exists():
    for g in json.loads(lab.read_text()):
        if g.get("emin", True):
            gold.append((g["qid"], int(g["modul"]), g.get("ders")))
mod_ok = n = les_ok = les_n = 0
by = {}
for qid, gm, gd in gold:
    r = con.execute("SELECT method, lesson FROM mappings WHERE qid=?", (qid,)).fetchone()
    if not r:
        continue
    n += 1
    method, lesson = r
    m = re.match(r"D\d M(\d) · (.*)", lesson or "")
    pm = int(m.group(1)) if m else (None if method in ("disi", "yok") else 3)
    pl = m.group(2) if m else lesson
    ok = pm == gm
    mod_ok += ok
    by.setdefault(method, [0, 0]); by[method][0] += ok; by[method][1] += 1
    if gd and pl:
        les_n += 1
        a, b = lname(pl), lname(gd)
        les_ok += a in b or b in a or a[:22] == b[:22]
print(f"DB: modül {mod_ok}/{n} · ders {les_ok}/{les_n} · yönteme göre modül {by}")
