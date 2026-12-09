"""İndeksleme doğruluğu: handoff/parser-beklenen.json'daki örnek soruların dersi ile veritabanındaki eşlemeyi karşılaştırır.
Kullanım: python3 tests/check_mapping.py  (ilgili modül uygulamada indekslenmiş olmalı)
Ekrana yalnızca oranlar; ayrıntı handoff/eslem-test-sonuc.md'ye yazılır."""
import json
import re
import sqlite3
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
fixture = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "handoff/parser-beklenen.json"
con = sqlite3.connect(Path.home() / "Library/Caches/CikmisCozucu/sorubot.db")


def norm(s):
    s = unicodedata.normalize("NFKD", (s or "").lower().replace("ı", "i"))
    return re.sub(r"[^a-z0-9]+", " ", "".join(c for c in s if not unicodedata.combining(c))).strip()


ok = tot = 0
lines = ["# Eşleme testi\n"]
for e in json.loads(fixture.read_text()):
    for s in e.get("ornekler", []):
        r = con.execute("SELECT m.lesson, m.method FROM questions q JOIN mappings m ON m.qid = q.id WHERE q.exam_id=? AND q.q_number=?",
                        (e["file_id"], s["no"])).fetchone()
        if not r:
            continue
        tot += 1
        exp, got = norm(s.get("ders")), norm(r[0])
        hit = bool(exp) and (exp in got or got in exp or exp[:25] == got[:25])
        ok += hit
        if not hit:
            lines.append(f"- {e['name']} soru {s['no']}: beklenen «{s.get('ders')}» bulunan «{r[0]}» ({r[1]})")
print(f"ESLEME {ok}/{tot}" + (f" (%{100 * ok // tot})" if tot else " (bu modüller henüz indekslenmedi)"))
(ROOT / "handoff/eslem-test-sonuc.md").write_text("\n".join(lines) + "\n")
