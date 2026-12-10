"""Modül sınavı ders eşlemesi (DB'deki mappings) — Gemini etiketleri (handoff/etiket-sonuc.json, 150 soru) ile.
--vote: aynı-soru gruplarında çoğunluk oyu uygulanmış hâli de ölçer (DB'ye yazmaz)."""
import json, os, re, sqlite3, sys, unicodedata
from collections import Counter
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
con = sqlite3.connect(Path.home() / "Library/Caches" / os.environ.get("CIKMIS_CACHE_NAME", "CikmisCozucu") / "sorubot.db")

def n(s):
    s = unicodedata.normalize("NFKD", unicodedata.normalize("NFC", s or "").replace("İ", "i").lower())
    return re.sub(r"\s+", " ", "".join(c for c in s if not unicodedata.combining(c))).strip()

def br(s): return n(re.split(r"\s+s\d", s or "")[0])[:8]

gold = [g for g in json.loads((ROOT / "handoff/etiket-sonuc.json").read_text()) if g.get("ders")]
mp = {r[0]: (r[1], r[2]) for r in con.execute("SELECT qid, lesson, note_id FROM mappings")}

def score(m):
    ok = okb = tot = 0
    for g in gold:
        if g["qid"] not in m: continue
        tot += 1
        les = m[g["qid"]][0] or ""
        ok += n(les)[:25] == n(g["ders"])[:25]
        okb += br(les) == br(g["ders"])
    return ok, okb, tot

ok, okb, tot = score(mp)
print(f"DB: ders {ok}/{tot} (%{100*ok//max(1,tot)}) · branş {okb}/{tot} (%{100*okb//max(1,tot)})")
if "--vote" in sys.argv:
    grp = {}
    for qid, gid in con.execute("SELECT qid, gid FROM qgroups WHERE kind='ayni'"): grp.setdefault(gid, []).append(qid)
    voted = dict(mp)
    meth = {r[0]: r[1] for r in con.execute("SELECT qid, method FROM mappings")}
    for qs in grp.values():
        c = Counter(mp[q] for q in qs if q in mp and meth.get(q) not in ("disi", "yok"))
        if not c: continue
        (top, k), = c.most_common(1)
        if k * 2 > sum(c.values()):
            for q in qs:
                if q in mp and meth.get(q) == "idf": voted[q] = top
    ok, okb, tot = score(voted)
    print(f"Oylu: ders {ok}/{tot} (%{100*ok//max(1,tot)}) · branş {okb}/{tot} (%{100*okb//max(1,tot)})")
if "--detay" in sys.argv:
    meth = {r[0]: r[1] for r in con.execute("SELECT qid, method FROM mappings")}
    c = Counter()
    for g in gold:
        if g["qid"] not in mp: c[("eşlemesiz",)] += 1; continue
        c[(meth[g["qid"]], "emin" if g.get("emin") in (True, "True") else "emin-değil",
           "doğru" if n(mp[g["qid"]][0] or "")[:25] == n(g["ders"])[:25] else "yanlış")] += 1
    for k, v in sorted(c.items(), key=str): print(" ", k, v)
