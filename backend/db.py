"""Yerel SQLite veritabanı (uygulamanın DB.swift'iyle ortak dosya ve şema)."""
from __future__ import annotations

import hashlib
import re
import sqlite3
import unicodedata
from pathlib import Path

SCHEMA = (Path(__file__).parent / "schema.sql").read_text(encoding="utf-8")


def connect(cache: Path) -> sqlite3.Connection:
    con = sqlite3.connect(cache / "sorubot.db", timeout=8)
    con.row_factory = sqlite3.Row
    cols = {r[1] for r in con.execute("PRAGMA table_info(mappings)")}
    if cols and "chunk_idx" not in cols:
        con.execute("DROP TABLE mappings")   # eski şema: chunk_id kopuk; eşlemeler yeniden kurulur
    try:
        con.execute("ALTER TABLE questions ADD COLUMN multi INTEGER")
    except sqlite3.OperationalError:
        pass
    con.executescript(SCHEMA)
    todo = con.execute("SELECT id, exam_name FROM questions WHERE multi IS NULL").fetchall()
    if todo:
        con.executemany("UPDATE questions SET multi = ? WHERE id = ?", [(int(is_multi(n)), i) for i, n in todo])
        con.commit()
    return con


def is_multi(exam_name: str | None) -> bool:
    """Dönem sonu (final/büt/tüm) sınavı mı? Drive adları NFD ve Türkçe büyük İ olabilir."""
    t = unicodedata.normalize("NFC", exam_name or "").replace("İ", "i").replace("I", "ı").lower().replace("ı", "i")
    t = "".join(c for c in unicodedata.normalize("NFKD", t) if not unicodedata.combining(c))
    return bool(re.search(r"final|\bbut\b|butunleme|\btum\b", t))


def broken(text: str) -> bool:
    """Bozuk metin katmanı: kopuk harfler ya da 'sssss' tekrarları (idf eşlemesine güvenilmez)."""
    words = re.findall(r"[^\W\d_]+", text)
    if len(words) < 30:
        return False
    short = sum(1 for w in words if len(w) <= 2)
    return short / len(words) > 0.4 or len(re.findall(r"([^\W\d_])\1{4,}", text)) > 3


def norm(text: str) -> str:
    t = unicodedata.normalize("NFKD", text.lower().replace("ı", "i"))
    t = "".join(c for c in t if not unicodedata.combining(c))
    return re.sub(r"[^a-z0-9]+", " ", t).strip()


def text_hash(text: str) -> str:
    """Soru kökünün (şıklar hariç, ilk ~200 harf) normalize özeti: yıllar arası aynı soruyu yakalar."""
    stem = re.split(r"\n\s*[A-Ea-e][\)\.]\s", text, maxsplit=1)[0]
    return hashlib.sha1(norm(stem)[:200].encode()).hexdigest()[:16]


def rows(con: sqlite3.Connection, sql: str, args=()) -> list[dict]:
    return [dict(r) for r in con.execute(sql, args)]
