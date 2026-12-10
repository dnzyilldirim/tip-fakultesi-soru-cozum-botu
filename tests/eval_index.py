"""Eşleme algoritmasını model kullanmadan ölçer (modül ve ders doğruluğu).
Altın veri: handoff/eslem-denetim.json, handoff/parser-beklenen.json (+ varsa handoff/modul-ders-etiket.json).
Kullanım: python tests/eval_index.py [fixture_sorular.json]   — ekrana yalnızca oranlar basılır."""
import json
import re
import sqlite3
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
import indexer as IX  # noqa: E402

con = sqlite3.connect(Path.home() / "Library/Caches/CikmisCozucu/sorubot.db")
con.row_factory = sqlite3.Row
fq = json.loads(Path(sys.argv[1]).read_text()) if len(sys.argv) > 1 and Path(sys.argv[1]).exists() else {}


def lname(s):
    return re.sub(r"\s+", " ", IX.norm(re.sub(r"\.(pdf|pptx?|docx?)$", "", s or "", flags=re.I))).strip()


def same_lesson(a, b):
    a, b = lname(a), lname(b)
    if not (a and b):
        return False
    if len(b.split()) == 1:          # altın veride yalnızca branş adı: branş düzeyinde karşılaştır (yazım hatasına toleranslı)
        return a.replace(" ", "")[:7] == b[:7] or b[:7] in a.replace(" ", "")
    return a in b or b in a or a[:22] == b[:22]


def qtext(qid=None, exam=None, num=None):
    if qid:
        r = con.execute("SELECT text FROM questions WHERE id=?", (qid,)).fetchone()
        return r[0] if r else None
    r = con.execute("SELECT text FROM questions WHERE exam_id=? AND q_number=?", (exam, num)).fetchone()
    if r:
        return r[0]
    for q in fq.get(exam, []):
        if q["number"] == num:
            return q["text"]
    return None


gold = []   # (metin, sınavın modülü, doğru modül, doğru ders|None, kaynak)
for g in json.loads((ROOT / "handoff/eslem-denetim.json").read_text()):
    t = qtext(g["qid"])
    m = re.search(r"D3\s*M(\d)", g.get("dogru_ders") or "")
    if t:
        gold.append((t, 3, int(m.group(1)) if m else 3, None if m else g.get("dogru_ders"), "denetim"))
for e in json.loads((ROOT / "handoff/parser-beklenen.json").read_text()):
    mod = int(e["modul"][-1])
    for s in e.get("ornekler", []):
        t = qtext(exam=e["file_id"], num=s["no"])
        if t:
            gold.append((t, mod, mod, s.get("ders"), "fixture"))
lab = ROOT / "handoff/modul-ders-etiket.json"
if lab.exists():
    for g in json.loads(lab.read_text()):
        t = qtext(g["qid"])
        if t and g.get("emin", True):
            gold.append((t, 3, int(g["modul"]), g.get("ders") if int(g["modul"]) <= 5 else None, "etiket"))

lab6 = ROOT / "handoff/etiket-sonuc.json"
if lab6.exists():
    mod_of = {q["qid"]: q["modul"] for q in json.loads((ROOT / "handoff/etiket-ornek.json").read_text())["sorular"]}
    for g in json.loads(lab6.read_text()):
        t = qtext(g["qid"])
        if t and g.get("ders") and g.get("emin", True) and g["qid"] in mod_of:
            gold.append((t, mod_of[g["qid"]], mod_of[g["qid"]], g["ders"], "etiket6"))
for mn in (3, 4):   # Gemini modül etiketleri (anahtar: Q → "ayni:<qid>")
    res, key = ROOT / f"handoff/etiket-m{mn}-sonuc.json", ROOT / f"handoff/.etiket-m{mn}-anahtar.json"
    if res.exists() and key.exists():
        km = json.loads(key.read_text())
        for g in json.loads(res.read_text()):
            k = km.get(g["id"], "")
            r = con.execute("SELECT text FROM questions WHERE id=? OR text_hash=? LIMIT 1", (k.split(":", 1)[-1], k)).fetchone()
            t = g.get("ders") and r and r[0]
            if t:
                gold.append((t, mn, mn, g["ders"], "etiket6"))
rows = [dict(r) for r in con.execute("SELECT note_id, idx, modul, lesson, teacher, page, text FROM chunks WHERE donem=3 AND modul < 100")]
if "--dedup" in sys.argv or "--prod" in sys.argv:
    import cikmis_backend as CB  # noqa: E402
    rows = CB.dedup_note_rows(rows)
lesson_of = {r["note_id"]: r["lesson"] for r in rows}


_cache = {}


def run(**kw):
    key = (kw.get("k1", 1.2), kw.get("b", 0.6))
    ix = _cache.get(key) or _cache.setdefault(key, IX.DonemIndex(rows, k1=key[0], b=key[1]))
    mod_ok = les_ok = les_n = 0
    for t, exam_mod, gm, gd, _ in gold:
        q = ix.query_weights(t, kw.get("opt_w", 0.5))
        ranked = ix.rank_notes(ix.chunk_scores(q), kw.get("second_w", 0.35), q, kw.get("title_w", 0.0), kw.get("nb_w", 0.0),
                               ix.cues(t), kw.get("cue_w", 1.0))
        mod_best = {}
        for s, nid, _ in ranked:
            mod_best.setdefault(ix.note_mod[nid], s)
        pm = max(mod_best, key=mod_best.get) if mod_best else None
        # Modüle özgü sınavda modül sabittir; dönem sonu sınavında tahmin (sınavın modülüne küçük öncelik)
        if exam_mod in mod_best and pm != exam_mod and mod_best[exam_mod] >= kw.get("own_bias", 0.85) * mod_best[pm]:
            pm = exam_mod
        mod_ok += pm == gm
        if gd:
            les_n += 1
            inmod = [x for x in ranked if ix.note_mod[x[1]] == gm]
            les_ok += bool(inmod) and same_lesson(lesson_of[inmod[0][1]], gd)
    return mod_ok, les_ok, les_n


if __name__ == "__main__":
    print(f"altın örnek: {len(gold)} (ders etiketli {sum(1 for g in gold if g[3])})")
    if "--title" in sys.argv:
        for tw in (0.0, 1.0):
            for nb in (0.0, 0.3):
                for cw in (1.0, 1.25, 1.5):
                    d = run(k1=1.6, b=0.6, opt_w=1.0, second_w=0.7, own_bias=0.85, title_w=tw, nb_w=nb, cue_w=cw)
                    print(f"title_w={tw} nb_w={nb} cue_w={cw}: modül {d[0]}/{len(gold)} · ders {d[1]}/{d[2]}")
        sys.exit()
    if "--modul" in sys.argv:
        gold[:] = [g for g in gold if g[4] in ("fixture", "etiket6")]
        print("yalnızca modül sınavları:", len(gold))
        for tw in (0.0, 1.0, 2.0, 3.0):
            for sw in (0.0, 0.35, 0.7):
                for nb in (0.0, 0.3):
                    d = run(k1=1.6, b=0.6, opt_w=1.0, second_w=sw, own_bias=0.85, title_w=tw, nb_w=nb)
                    print(f"title_w={tw} second_w={sw} nb_w={nb}: ders {d[1]}/{d[2]}")
        sys.exit()
    if "--multi" in sys.argv:
        gold[:] = [g for g in gold if g[4] in ("denetim", "etiket")]
        print("yalnızca dönem sonu:", len(gold))
        for ob in (0.85, 1.0, 1.1, 1.25, 1.5):
            d = run(k1=1.6, b=0.6, opt_w=1.0, second_w=0.7, own_bias=ob, title_w=1.0, nb_w=0.3)
            print(f"own_bias={ob}: modül {d[0]}/{len(gold)} · ders {d[1]}/{d[2]}")
        sys.exit()
    if "--prod" in sys.argv:   # üretim ayarları: ders top-1 ve top-8 kapsama (yalnızca modül sınavları)
        import cikmis_backend as CB  # noqa: E402
        P = CB.IX_PARAMS
        ix = IX.DonemIndex(rows, k1=P["k1"], b=P["b"])
        g2 = [g for g in gold if g[4] in ("fixture", "etiket6") and g[3]]
        t1 = t8 = 0
        sub = []
        vx = qv = None
        if "--hybrid" in sys.argv:   # Faz 2: BM25 + Gemini embedding (RRF)
            import embed as E  # noqa: E402
            vx = CB.hybrid_index(con, ix, rows)
            qv = CB.query_vecs(con, {str(i): g[0] for i, g in enumerate(g2)}) if vx else {}
            print("anlamsal indeks:", "açık" if vx else "yok (anahtar/vektör eksik)")
        for gi, (t, em, gm, gd, _) in enumerate(g2):
            q = ix.query_weights(t, P["opt_w"])
            ranked = ix.rank_notes(ix.chunk_scores(q), P["second_w"], q, P["title_w"], P["nb_w"])
            inmod = [x for x in ranked if ix.note_mod[x[1]] == gm]
            if vx and str(gi) in qv:
                b1 = bool(inmod) and same_lesson(lesson_of[inmod[0][1]], gd)
                b8 = any(same_lesson(lesson_of[x[1]], gd) for x in inmod[:6])
                inmod = E.rrf(inmod, vx.rank_notes(qv[str(gi)], {gm}))
                sub.append((b1, b8, bool(inmod) and same_lesson(lesson_of[inmod[0][1]], gd),
                            any(same_lesson(lesson_of[x[1]], gd) for x in inmod[:6])))
            t1 += bool(inmod) and same_lesson(lesson_of[inmod[0][1]], gd)
            t8 += any(same_lesson(lesson_of[x[1]], gd) for x in inmod[:8])
        if sub:
            n = len(sub)
            print(f"vektörlü {n} soru: BM25 top-1 {sum(x[0] for x in sub)} top-6 {sum(x[1] for x in sub)} · hibrit top-1 {sum(x[2] for x in sub)} top-6 {sum(x[3] for x in sub)}")
        print(f"üretim: ders top-1 {t1}/{len(g2)} (%{100*t1/max(1,len(g2)):.1f}) · top-8 {t8}/{len(g2)} (%{100*t8/max(1,len(g2)):.1f})")
        sys.exit()
    if "--quick" in sys.argv:
        d = run(k1=1.6, b=0.6, opt_w=1.0, second_w=0.7, own_bias=0.85)
        print(f"seçili ayar: modül {d[0]}/{len(gold)} · ders {d[1]}/{d[2]}")
        sys.exit()
    best = None
    for k1 in (0.9, 1.2, 1.6):
        for b in (0.4, 0.6, 0.8):
            for opt_w in (0.3, 0.6, 1.0):
                for second_w in (0.0, 0.35, 0.7):
                    for own_bias in (0.7, 0.85, 1.0):
                        r = run(k1=k1, b=b, opt_w=opt_w, second_w=second_w, own_bias=own_bias)
                        key = (r[0] + r[1], r)
                        if best is None or key > best[0]:
                            best = (key, dict(k1=k1, b=b, opt_w=opt_w, second_w=second_w, own_bias=own_bias))
    d = run()
    print(f"varsayılan: modül {d[0]}/{len(gold)} · ders {d[1]}/{d[2]}")
    (m, l, n) = best[0][1]
    print(f"en iyi: modül {m}/{len(gold)} · ders {l}/{n} · {best[1]}")
