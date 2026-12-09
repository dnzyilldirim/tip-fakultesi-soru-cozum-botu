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
    con.executescript(SCHEMA)
    return con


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
