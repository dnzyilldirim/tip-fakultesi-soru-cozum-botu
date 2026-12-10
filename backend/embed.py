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
import urllib.parse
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
_SPENT: list[tuple[float, int]] = []
TPM = 25000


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


def embed_texts(texts: list[str], task: str = "RETRIEVAL_DOCUMENT", batch: int = 40) -> list[list[float]]:
    """Birim uzunlukta vektörler. Hız sınırında bekleyip tekrar dener."""
    key = api_key()
    if not key:
        raise RuntimeError("Gemini API anahtarı yok")
    global _CTX
    _CTX = _CTX or _ssl()
    out: list[list[float]] = []
    global _SPENT
    for b in range(0, len(texts), batch):
        # Ücretsiz kota ~30K token/dk: tahmini tokenı say, dolunca dakikanın sonunu bekle
        need = sum(len(t[:6000]) for t in texts[b:b + batch]) // 3 + 1
        now = time.time()
        _SPENT = [(t0, n) for t0, n in _SPENT if now - t0 < 60]
        if _SPENT and sum(n for _, n in _SPENT) + need > TPM:
            time.sleep(max(1.0, 61 - (now - _SPENT[0][0])))
            _SPENT = []
        _SPENT.append((time.time(), need))
        body = {"requests": [{"model": f"models/{MODEL}", "content": {"parts": [{"text": t[:6000] or " "}]},
                              "taskType": task, "outputDimensionality": DIM} for t in texts[b:b + batch]]}
        # Yeni biçim anahtarlar x-goog-api-key başlığıyla 400 veriyor; ?key= her iki biçimde çalışıyor
        req = urllib.request.Request(URL + "?key=" + urllib.parse.quote(key), data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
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
    con.execute("CREATE TABLE IF NOT EXISTS note_vecs (note_id TEXT, model TEXT, h TEXT, vec BLOB, PRIMARY KEY (note_id, model))")


def pack(v: list[float]) -> bytes:
    return struct.pack(f"{len(v)}f", *v)


def unpack(b: bytes) -> list[float]:
    return list(struct.unpack(f"{len(b) // 4}f", b))


def profile(lesson: str, chunks: list[str]) -> str:
    """Ders profili: ders adı + nottaki başlık satırları + ilk ~500 krk. Ders başına tek vektör (ücretsiz kota: ~30K token/dk)."""
    import re
    heads, seen = [], set()
    for c in chunks:
        for ln in (c or "").splitlines():
            t = " ".join(ln.split())
            k = t.lower()
            if 4 <= len(t) <= 70 and not t.endswith((".", ",", ";")) and sum(ch.isalpha() for ch in t) > 0.7 * len(t) \
                    and k not in seen and not re.search(r"prof|dr\.|doç|www|http|sayfa", k):
                seen.add(k)
                heads.append(t)
    body = " ".join(" ".join((chunks[0] if chunks else "").split())[:500].split())
    return f"Ders: {lesson}\nBaşlıklar: " + " | ".join(heads[:60])[:1400] + f"\nÖzet: {body}"


def ensure_vecs(con, rows: list[dict], progress=None) -> int:
    """Ders (not) profili vektörlerini tamamlar; profil değişmediyse dokunmaz. → üretilen sayı"""
    import hashlib
    ensure_table(con)
    by: dict[str, list[dict]] = {}
    for r in rows:
        by.setdefault(r["note_id"], []).append(r)
    have = {r[0]: r[1] for r in con.execute("SELECT note_id, h FROM note_vecs WHERE model=?", (MODEL,))}
    todo = []
    for nid, rs in by.items():
        rs = sorted(rs, key=lambda x: x["idx"])
        p = profile(rs[0].get("lesson") or "", [x["text"] for x in rs])
        h = hashlib.sha1(p.encode()).hexdigest()[:16]
        if have.get(nid) != h:
            todo.append((nid, h, p))
    for b in range(0, len(todo), 40):
        part = todo[b:b + 40]
        vecs = embed_texts([p for _, _, p in part])
        con.executemany("INSERT OR REPLACE INTO note_vecs VALUES (?,?,?,?)", [(n, MODEL, h, pack(v)) for (n, h, _), v in zip(part, vecs)])
        con.commit()
        if progress:
            progress(min(b + 40, len(todo)), len(todo))
    return len(todo)


class VecIndex:
    """Ders profili vektörleri; soru vektörüne göre not sıralaması."""

    def __init__(self, con, ix):
        ensure_table(con)
        got = {r[0]: unpack(r[1]) for r in con.execute("SELECT note_id, vec FROM note_vecs WHERE model=?", (MODEL,))}
        self.ix = ix
        self.first: dict[str, int] = {}
        for i, r in enumerate(ix.rows):
            self.first.setdefault(r["note_id"], i)
        self.vecs = {nid: got[nid] for nid in self.first if nid in got}
        # Eski yıl notları (modul ≥ 100) vektörsüz olabilir: kapsama yalnızca etkin modüllerin notlarıyla ölçülür
        active = [n for n in self.first if ix.note_mod.get(n, 0) < 100]
        self.ok = sum(n in self.vecs for n in active) > 0.8 * max(1, len(active))

    def rank_notes(self, qv: list[float], mods: set[int] | None = None) -> list[tuple[float, str, int]]:
        nm = self.ix.note_mod
        out = [(sum(a * b for a, b in zip(qv, v)), nid, self.first[nid]) for nid, v in self.vecs.items()
               if mods is None or nm[nid] in mods]
        return sorted(out, reverse=True)


def rrf(bm25: list[tuple[float, str, int]], vec: list[tuple[float, str, int]], k: int = RRF_K, top: int = 50,
        emb_w: float = 0.70) -> list[tuple[float, str, int]]:   # Gemini sweep: 1.2 top-1'i %69,5→%61 düşürüyor; 0.70 korur
    """Ağırlıklı Reciprocal Rank Fusion (not düzeyinde). Parça: BM25'in en iyi parçası, yoksa notun ilk parçası."""
    sc: dict[str, float] = {}
    chunk: dict[str, int] = {}
    for rank, (_, nid, ci) in enumerate(vec[:top]):
        sc[nid] = sc.get(nid, 0.0) + emb_w / (k + rank + 1)
        chunk[nid] = ci
    for rank, (_, nid, ci) in enumerate(bm25[:top]):
        sc[nid] = sc.get(nid, 0.0) + 1.0 / (k + rank + 1)
        chunk[nid] = ci
    return sorted(((s, nid, chunk[nid]) for nid, s in sc.items()), reverse=True)


GEN_MODEL = "gemini-3.5-flash"   # canlı M3 testi: flash %86, flash-lite %52 (kullanma); 2.5 serisi yeni anahtarlarda 404


def generate(prompt: str, model: str = GEN_MODEL, tries: int = 4) -> str:
    """Gemini API ile metin üretimi (temperature 0). 503/429/500'de üstel bekleyip tekrar dener; olmazsa hata (çağıran yedeğe düşer)."""
    global _CTX
    _CTX = _CTX or _ssl()
    key = api_key()
    if not key:
        raise RuntimeError("Gemini API anahtarı yok")
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent?key=" + urllib.parse.quote(key)
    body = {"contents": [{"role": "user", "parts": [{"text": prompt}]}], "generationConfig": {"temperature": 0.0}}
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    for attempt in range(tries):
        try:
            with urllib.request.urlopen(req, timeout=180, context=_CTX) as r:
                data = json.loads(r.read())
            return "".join(p.get("text", "") for p in data["candidates"][0]["content"].get("parts", []))
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 503) and attempt < tries - 1:
                time.sleep(5 * 2 ** attempt)
                continue
            raise RuntimeError(f"Gemini {model} hatası {e.code}") from e
        except (urllib.error.URLError, TimeoutError, KeyError, IndexError) as e:
            if attempt < tries - 1:
                time.sleep(5 * 2 ** attempt)
                continue
            raise RuntimeError(f"Gemini {model} yanıtı alınamadı: {e}") from e
    raise RuntimeError("Gemini yanıtı yok")
