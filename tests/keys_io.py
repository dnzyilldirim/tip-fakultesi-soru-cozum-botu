"""Cevap anahtarı içe aktarma: handoff/anahtar-sonuc.json ({exam_id: {"no": "C"} | null}) → questions.answer_key (key_src='pdf').
  python tests/keys_io.py import     → anahtarları yazar; null sınavlar Gemini API ile çözülmek üzere listelenir
Dosyalar soru metni içermez ama handoff/ git'e girmez."""
import json, sqlite3, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parents[1]
con = sqlite3.connect(Path.home() / "Library/Caches/CikmisCozucu/sorubot.db")
try:
    con.execute("ALTER TABLE questions ADD COLUMN key_src TEXT")
except sqlite3.OperationalError:
    pass
if sys.argv[1:] == ["import"]:
    res = json.loads((ROOT / "handoff/anahtar-sonuc.json").read_text())
    n = miss = 0
    for eid, keys in res.items():
        if not keys:
            miss += 1
            continue
        for no, k in keys.items():
            k = str(k).strip().upper()[:1]
            if k in "ABCDE" and k:
                n += con.execute("UPDATE questions SET answer_key=?, key_src='pdf' WHERE exam_id=? AND q_number=?", (k, eid, int(no))).rowcount
    con.commit()
    print(f"{n} soruya anahtar yazıldı; anahtarsız sınav: {miss} (Gemini API ile çözülecek)")
