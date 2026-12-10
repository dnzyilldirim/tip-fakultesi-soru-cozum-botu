"""Eşleme Faz 2: Gemini embedding ile anlamsal arama + BM25 ile RRF birleştirme.

Anahtar: GEMINI_API_KEY ortam değişkeni ya da ~/Library/Application Support/CikmisCozucu/gemini_api_key (uygulama Ayarlar'dan yazar).
Anahtar yoksa hiçbir şey değişmez (Faz 1 aynen çalışır). numpy gerekmez.
Vektörler chunk_vecs tablosunda tutulur; yalnızca eksik parçalar için API çağrılır."""
from __future__ import annotations

import json
import math
import os
import struct
import time
import urllib.error
import urllib.request
from pathlib import Path

MODEL = "gemini-embedding-001"
DIM = 768
KEY_FILE = Path.home() / "Library/Application Support/CikmisCozucu/gemini_api_key"
URL = f"https://generativelanguage.googleapis.com/v1beta/models/{MODEL}:batchEmbedContents"
RRF_K = 60


def _ssl():
    """macOS python'larında sistem sertifikası bulunmayabiliyor (CERTIFICATE_VERIFY_FAILED): certifi varsa onu kullan."""
    import ssl
    try:
        import certifi
        return ssl.create_default_context(cafile=certifi.where())
    except Exception:  # noqa: BLE001
        return ssl.create_default_context()


_CTX = None


def api_key() -> str | None:
    k = os.environ.get("GEMINI_API_KEY") or os.environ.get("GOOGLE_API_KEY")
    if not k and KEY_FILE.exists():
        k = KEY_FILE.read_text().strip()
    return k or None


def available() -> bool:
    return api_key() is not None


def _norm(v: list[float]) -> list[float]:
    n = math.sqrt(sum(x * x for x in v)) or 1.0
    return [x / n for x in v]


def embed_texts(texts: list[str], task: str = "RETRIEVAL_DOCUMENT", batch: int = 100) -> list[list[float]]:
    """Birim uzunlukta vektörler. Hız sınırında bekleyip tekrar dener."""
    key = api_key()
    if not key:
        raise RuntimeError("Gemini API anahtarı yok")
    global _CTX
    _CTX = _CTX or _ssl()
    out: list[list[float]] = []
    for b in range(0, len(texts), batch):
        body = {"requests": [{"model": f"models/{MODEL}", "content": {"parts": [{"text": t[:6000] or " "}]},
                              "taskType": task, "outputDimensionality": DIM} for t in texts[b:b + batch]]}
        req = urllib.request.Request(URL, data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json", "x-goog-api-key": key})
        for attempt in range(6):
            try:
                with urllib.request.urlopen(req, timeout=120, context=_CTX) as r:
                    data = json.loads(r.read())
                break
            except urllib.error.HTTPError as e:
                if e.code in (429, 500, 503) and attempt < 5:
                    time.sleep(10 * (attempt + 1))
                    continue
                raise RuntimeError(f"Gemini embedding hatası {e.code}: {e.read()[:200]!r}") from e
        out += [_norm(x["values"]) for x in data["embeddings"]]
    return out


def ensure_table(con):
    con.execute("""CREATE TABLE IF NOT EXISTS chunk_vecs (note_id TEXT, idx INTEGER, model TEXT, vec BLOB,
                   PRIMARY KEY (note_id, idx, model))""")


def pack(v: list[float]) -> bytes:
    return struct.pack(f"{len(v)}f", *v)


def unpack(b: bytes) -> list[float]:
    return list(struct.unpack(f"{len(b) // 4}f", b))


def ensure_vecs(con, rows: list[dict], progress=None) -> int:
    """rows (chunks) için eksik vektörleri üretir. Başlık bağlamı eklenir: "[ders adı] metin". → üretilen sayı"""
    ensure_table(con)
    have = {(r[0], r[1]) for r in con.execute("SELECT note_id, idx FROM chunk_vecs WHERE model=?", (MODEL,))}
    todo = [r for r in rows if (r["note_id"], r["idx"]) not in have and (r.get("text") or "").strip()]
    for b in range(0, len(todo), 100):
        part = todo[b:b + 100]
        vecs = embed_texts([f"[{r.get('lesson') or ''}]\n{r['text']}" for r in part])
        con.executemany("INSERT OR REPLACE INTO chunk_vecs VALUES (?,?,?,?)",
                        [(r["note_id"], r["idx"], MODEL, pack(v)) for r, v in zip(part, vecs)])
        con.commit()
        if progress:
            progress(min(b + 100, len(todo)), len(todo))
    return len(todo)


class VecIndex:
    """ix.rows sırasıyla hizalı vektörler; soru vektörüne göre not sıralaması (not puanı = en iyi parçanın kosinüsü)."""

    def __init__(self, con, ix):
        ensure_table(con)
        got = {(r[0], r[1]): r[2] for r in con.execute("SELECT note_id, idx, vec FROM chunk_vecs WHERE model=?", (MODEL,))}
        self.ix = ix
        self.vecs = [unpack(got[(r["note_id"], r["idx"])]) if (r["note_id"], r["idx"]) in got else None for r in ix.rows]
        self.ok = sum(v is not None for v in self.vecs) > 0.8 * max(1, len(self.vecs))

    def rank_notes(self, qv: list[float], mods: set[int] | None = None) -> list[tuple[float, str, int]]:
        best: dict[str, tuple[float, int]] = {}
        nm = self.ix.note_mod
        for i, v in enumerate(self.vecs):
            if v is None:
                continue
            nid = self.ix.rows[i]["note_id"]
            if mods is not None and nm[nid] not in mods:
                continue
            s = sum(a * b for a, b in zip(qv, v))
            if s > best.get(nid, (-2.0, 0))[0]:
                best[nid] = (s, i)
        return sorted(((s, nid, i) for nid, (s, i) in best.items()), reverse=True)


def rrf(bm25: list[tuple[float, str, int]], vec: list[tuple[float, str, int]], k: int = RRF_K, top: int = 50) -> list[tuple[float, str, int]]:
    """Reciprocal Rank Fusion (not düzeyinde). Dönüş BM25 biçiminde: (rrf puanı, note_id, en iyi BM25 parçası, yoksa vektör parçası)."""
    sc: dict[str, float] = {}
    chunk: dict[str, int] = {}
    for rank, (_, nid, ci) in enumerate(vec[:top]):
        sc[nid] = sc.get(nid, 0.0) + 1.0 / (k + rank + 1)
        chunk[nid] = ci
    for rank, (_, nid, ci) in enumerate(bm25[:top]):
        sc[nid] = sc.get(nid, 0.0) + 1.0 / (k + rank + 1)
        chunk[nid] = ci
    return sorted(((s, nid, chunk[nid]) for nid, s in sc.items()), reverse=True)
