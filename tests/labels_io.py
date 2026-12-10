"""Gemini (Antigravity) ile modül sınavı ders etiketleme: dışa aktar → Gemini etiketler → içe aktar.
  python tests/labels_io.py export 4 5 6     → handoff/etiket-m<N>.json (tekrar grubu başına 1 soru + modülün ders listesi)
  python tests/labels_io.py import 4 5 6     → handoff/etiket-m<N>-sonuc.json'u veritabanına yazar (method='gemini')
  python tests/labels_io.py export-final 3   → handoff/etiket-m<N>-final.json (final/büt'te hâlâ modelsiz [idf] kalan sorular)
  python tests/labels_io.py import-final 3
Dosyalar soru metni içerir: handoff/ git'e girmez."""
import json, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "backend"))
sys_argv, sys.argv = sys.argv, ["x"]
import cikmis_backend as B  # noqa: E402
op, mods = sys_argv[1], [int(m) for m in sys_argv[2:]]
final = op.endswith("-final")
op = op.replace("-final", "")
sfx = "-final" if final else ""
con = B.DBM.connect(B.CACHE)
for m in mods:
    ix, todo, reps, lessons, notes_of = (B.remap_prepare(con, 3, m, only={"idf"}, multi=True) if final else B.remap_prepare(con, 3, m))
    keys = {f"Q{i + 1}": k for i, (k, _) in enumerate(reps)}
    f, out = ROOT / f"handoff/etiket-m{m}{sfx}.json", ROOT / f"handoff/etiket-m{m}{sfx}-sonuc.json"
    if op == "export":
        f.write_text(json.dumps({"modul": m, "dersler": lessons,
                                 "sorular": [{"id": q, "metin": " ".join(t.split())[:500]} for q, (_, t) in zip(keys, reps)]},
                                ensure_ascii=False, indent=0))
        (ROOT / f"handoff/.etiket-m{m}{sfx}-anahtar.json").write_text(json.dumps(keys))
        print(f"M{m}: {len(reps)} soru, {len(lessons)} ders → {f.name}")
    else:
        keys = json.loads((ROOT / f"handoff/.etiket-m{m}{sfx}-anahtar.json").read_text())
        res = json.loads(out.read_text())
        picks = {}
        for r in res:
            k = keys.get(r.get("id"))
            if not k:
                continue
            d = r.get("ders")
            picks[k] = lessons.index(d) if d in lessons else -1
        ok, none = B.remap_apply(con, ix, {k: v for k, v in todo.items() if k in picks}, picks, lessons, notes_of, "gemini")
        B.build_groups(con, 3, m)
        print(f"M{m}: {len(res)} etiket → derse {ok}, hiçbiri {none}, eşleşmeyen ders adı {sum(1 for r in res if r.get('ders') and r['ders'] not in lessons)}")
