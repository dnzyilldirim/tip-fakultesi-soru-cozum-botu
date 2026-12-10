"""Ders öğrenme (madde 19, 20, 22, 23, 24): ders kartı, bilgi kartı, Beni sına, okurken sor, dersler arası bağlantılar.

Hepsi model KULLANMADAN, indeks (chunks + mappings + questions) üzerinden çalışır. Model yalnızca kullanıcı
"Model ile…" düğmesine basınca çağrılır (cikmis_backend: card_ai / explain / grade_ai).
"""
from __future__ import annotations

import math
import re
import sqlite3
import time
from collections import Counter, defaultdict

from indexer import norm, toks

SENT_SPLIT = re.compile(r"(?<=[.!?;])\s+|\n(?=[•\-–▪●○◦*]|\d+[.)]\s)|\s*[•▪●○◦]\s*")
OPT_SPLIT = re.compile(r"(?:^|\n|\s)\(?([A-Ea-e])\s?[\)\.\-:]\s*")


def options(text: str) -> tuple[str, dict[str, str]]:
    """Soru metni → (kök, {harf: şık}). Şıklar A'dan başlayıp sırayla gelmiyorsa boş sözlük."""
    parts = OPT_SPLIT.split(text or "")
    stem, opts, want = parts[0], {}, "A"
    for i in range(1, len(parts) - 1, 2):
        parts[i] = parts[i].upper()
        if parts[i] != want:
            if not opts:
                stem += parts[i] + ") " + parts[i + 1]
                continue
            break
        opts[parts[i]] = " ".join(parts[i + 1].split())
        want = chr(ord(want) + 1)
    if len(opts) < 3:
        return " ".join((text or "").split()), {}
    return " ".join(stem.split()), opts


def sentences(text: str) -> list[str]:
    out = []
    for s in SENT_SPLIT.split(text.replace("\f", "\n")):
        s = " ".join(s.split())
        if 35 <= len(s) <= 260 and sum(c.isalpha() for c in s) > len(s) * 0.6:
            out.append(s)
    return out


class Ctx:
    """Bir dönemin parçaları + idf; derse ait sorular ve parçalara eşlenen sorular."""

    def __init__(self, con: sqlite3.Connection, donem: int):
        self.con, self.donem = con, donem
        rows = con.execute("SELECT note_id, lesson, modul, idx, page, text FROM chunks WHERE donem = ? AND modul < 100", (donem,)).fetchall()
        self.chunks: dict[str, list[tuple[int, int, str]]] = defaultdict(list)
        self.lesson: dict[str, str] = {}
        self.modul: dict[str, int] = {}
        df: Counter = Counter()
        for nid, les, mod, idx, page, text in rows:
            self.chunks[nid].append((idx, page or 0, text or ""))
            self.lesson[nid], self.modul[nid] = les or "", mod or 0
            df.update(set(toks(text or "")))
        for v in self.chunks.values():
            v.sort()
        self.n = max(1, len(rows))
        self.idf = {t: math.log(1 + self.n / c) for t, c in df.items()}
        self._boiler: dict[str, set[str]] = {}

    def w(self, t: str) -> float:
        return self.idf.get(t, math.log(1 + self.n))

    def boiler(self, nid: str) -> set[str]:
        """Notun çoğu sayfasında tekrar eden satırlar (başlık/altlık): kart ve sorulara alınmaz."""
        if nid not in self._boiler:
            cs = self.chunks.get(nid, [])
            c = Counter(l.strip() for _, _, t in cs for l in set(t.splitlines()) if l.strip())
            self._boiler[nid] = {l for l, k in c.items() if len(cs) >= 4 and k >= max(3, len(cs) * 0.3)}
        return self._boiler[nid]

    def clean(self, nid: str, text: str) -> str:
        b = self.boiler(nid)
        return "\n".join(l for l in text.splitlines() if l.strip() not in b)

    def questions(self, nid: str) -> list[dict]:
        rows = self.con.execute("""
            SELECT q.id, q.text, q.answer_key, q.exam_year, q.exam_name, q.q_index, m.uq, m.chunk_idx,
                   (SELECT s.answer FROM solutions s WHERE s.qid = q.id) AS sol
            FROM solid m JOIN questions q ON q.id = m.qid
            WHERE m.note_id = ?""", (nid,)).fetchall() if self._has_sol() else \
            self.con.execute("""
            SELECT q.id, q.text, q.answer_key, q.exam_year, q.exam_name, q.q_index, m.uq, m.chunk_idx, NULL
            FROM solid m JOIN questions q ON q.id = m.qid
            WHERE m.note_id = ?""", (nid,)).fetchall()
        seen, out = set(), []
        for qid, text, key, yr, en, qi, h, ci, sol in rows:
            if h in seen:
                continue
            seen.add(h)
            out.append(dict(id=qid, uq=h, text=text or "", key=((sol or "").strip() or (key or "")).strip()[:1].upper(), year=yr, exam=en, q_index=qi, chunk=ci))
        return out

    def _has_sol(self) -> bool:
        if not hasattr(self, "_sol"):
            cols = [r[1] for r in self.con.execute("PRAGMA table_info(solutions)")]
            self._sol = "answer" in cols
        return self._sol

    def top_terms(self, text: str, k: int = 8, extra: Counter | None = None) -> list[str]:
        """Metnin en ayırt edici terimleri (tf × idf, sorularda geçenler öne)."""
        tf = Counter(toks(text))
        sc = {t: c * self.w(t) * (1 + (extra or {}).get(t, 0) * 0.5) for t, c in tf.items() if self.w(t) > 2.0}
        return [t for t, _ in sorted(sc.items(), key=lambda x: -x[1])[:k]]


def surface(text: str, stem: str) -> str | None:
    """Kök tokenin (6 harf) metindeki ilk gerçek yazılışı"""
    for m in re.finditer(r"[\wÇĞİÖŞÜçğıöşü\-]+", text):
        w = m.group(0)
        if norm(w)[:6] == stem and len(w) >= 3:
            return w
    return None


ABBR_A = re.compile(r"\b([A-ZÇĞİÖŞÜ][A-Za-z0-9ÇĞİÖŞÜ\-]{1,9})\s*\(([^()\n]{4,80})\)")
ABBR_B = re.compile(r"([A-Za-zÇĞİÖŞÜçğıöşü][^()\n]{3,70}?)\s*\(([A-ZÇĞİÖŞÜ][A-Za-z0-9ÇĞİÖŞÜ\-]{1,9})\)")


def _is_abbr(s: str) -> bool:
    return sum(c.isupper() for c in s) >= 2 and len(s) <= 10 and not s.isdigit()


def _initials_ok(abbr: str, long: str) -> bool:
    letters = [c for c in norm(abbr) if c.isalpha()]
    words = [w for w in re.findall(r"[a-z0-9]+", norm(long))]
    if not letters or not words:
        return False
    return norm(words[0])[0] == letters[0] or sum(1 for w in words if w[0] in letters) >= min(2, len(letters))


def abbreviations(text: str) -> list[dict]:
    found: dict[str, str] = {}
    for a, b in ABBR_A.findall(text):
        if _is_abbr(a) and not _is_abbr(b) and _initials_ok(a, b):
            found.setdefault(a, b.strip())
    for b, a in ABBR_B.findall(text):
        if not _is_abbr(a):
            continue
        n = len([c for c in a if c.isalpha()])
        words = b.split()
        long = " ".join(words[-max(1, min(len(words), n + 1)):])
        if _initials_ok(a, long):
            found.setdefault(a, long.strip(" ,:-"))
    return [dict(abbr=a, long=l) for a, l in sorted(found.items())]


def headings(ctx: Ctx, nid: str) -> list[str]:
    """Konu başlıkları: kısa, nokta ile bitmeyen, büyük harfle başlayan satırlar (parça başları öncelikli)."""
    out, seen = [], set()
    for _, _, t in ctx.chunks.get(nid, []):
        for line in ctx.clean(nid, t).splitlines()[:6]:
            l = " ".join(line.split())
            k = norm(l)
            if 6 <= len(l) <= 70 and l[0].isupper() and not l.endswith((".", ",", ";")) and sum(c.isdigit() for c in l) < 4 \
                    and k not in seen and len(toks(l)) >= 1:
                seen.add(k)
                out.append(l)
                break
    return out


def objectives(ctx: Ctx, nid: str) -> list[str]:
    """Notta "hedef/amaç/öğrenim" bölümü varsa maddeleri; yoksa boş."""
    text = "\n".join(ctx.clean(nid, t) for _, _, t in ctx.chunks.get(nid, [])[:4])
    m = re.search(r"(?im)^.*(öğrenim hedef|ogrenim hedef|ders(in)? hedef|amaç|hedefler).*$", text)
    if not m:
        return []
    out = []
    for line in text[m.end():].splitlines():
        l = " ".join(line.strip(" •-–▪●○◦*").split())
        if not l:
            continue
        if len(out) >= 8 or (len(l) < 60 and l[0].isupper() and not l.endswith(".") and out and len(out[-1]) > 0 and l.isupper()):
            break
        if len(l) >= 12:
            out.append(l)
    return out[:8]


def best_sentence(ctx: Ctx, nid: str, chunk_text: str, qtexts: list[str]) -> str:
    q = Counter(t for qt in qtexts for t in set(toks(qt)))
    best, bs = "", -1.0
    for s in sentences(ctx.clean(nid, chunk_text)):
        st = set(toks(s))
        sc = sum(ctx.w(t) * q[t] for t in st) / (1 + 0.15 * max(0, len(st) - 12))
        if sc > bs:
            best, bs = s, sc
    return best


def card(con, donem: int, nid: str) -> dict:
    """Ders kartı (19), Gemini şablonu: hedefler, karşılaştırma (sorularda yarışan şıklar), en çok çıkan 5 nokta,
    kısaltmalar, doğru cevap olan ifadeler (tuzaklar için), anahtar terimler."""
    ctx = Ctx(con, donem)
    cs = ctx.chunks.get(nid, [])
    qs = ctx.questions(nid)
    by_chunk = defaultdict(list)
    for q in qs:
        by_chunk[q["chunk"]].append(q)
    top = []
    for idx, page, text in sorted(cs, key=lambda c: -len(by_chunk.get(c[0], [])))[:5]:
        qq = by_chunk.get(idx, [])
        if not qq:
            break
        top.append(dict(idx=idx, page=page, count=len(qq), years=sorted({q["year"] for q in qq if q["year"]}),
                        text=best_sentence(ctx, nid, text, [options(q["text"])[0] for q in qq]),
                        qids=[q["id"] for q in qq]))
    full = "\n".join(ctx.clean(nid, t) for _, _, t in cs)
    # Doğru cevap ifadeleri ve sorularda en sık yarışan şıklar
    correct, opt_c = [], Counter()
    for q in qs:
        stem, opts = options(q["text"])
        for o in opts.values():
            k = " ".join(toks(o))
            if k and len(o) <= 60:
                opt_c[o.strip(" .")] += 1
        if q["key"] and q["key"] in opts and len(opts[q["key"]]) <= 160:
            correct.append(dict(stem=stem[:200], answer=opts[q["key"]], year=q["year"], qid=q["id"]))
    rivals = [o for o, c in opt_c.most_common(40) if c >= 2][:12]
    qtok = Counter(t for q in qs for t in set(toks(q["text"])))
    return dict(note_id=nid, lesson=ctx.lesson.get(nid, ""), questions=len(qs), objectives=objectives(ctx, nid),
                headings=headings(ctx, nid)[:14], top=top, abbreviations=abbreviations(full)[:30],
                correct=correct[:15], rivals=rivals,
                terms=[surface(full, t) or t for t in ctx.top_terms(full, 16, qtok)])


# ---------------------------------------------------------------------------
# Bilgi kartları (20): boşluk doldurma, aralıklı tekrar (cards tablosu, Leitner)
# ---------------------------------------------------------------------------

DEF_RE = re.compile(r"(denir|adı verilir|adi verilir|olarak tanımlanır|olarak tanimlanir|olarak adlandırılır|en sık|en sik|en önemli|"
                    r"ilk tercih|endikedir|kontrendike|neden olur|yol açar|etkilidir|bulunur|görülür)", re.I)
NUM_RE = re.compile(r"(%\s?\d+(?:[.,]\d+)?|\d+(?:[.,]\d+)?\s?(?:mg|mcg|µg|g|ml|mL|mmHg|mV|mEq|mmol|saat|gün|hafta|ay|yıl|dk|dakika|kg|cm|mm|°C|%))")


def cloze_for(ctx: Ctx, s: str, qtok: Counter) -> tuple[str, str] | None:
    """Cümleden tek boşluklu kart. Öncelik: birimli sayı → sorularda geçen en ayırt edici terim."""
    m = NUM_RE.search(s)
    if m and DEF_RE.search(s):
        return s[:m.start()] + "_____" + s[m.end():], m.group(0)
    cand = [(ctx.w(t) * (1 + qtok.get(t, 0)), t) for t in set(toks(s)) if ctx.w(t) > 3.0 and qtok.get(t, 0) > 0]
    if not cand:
        return None
    _, t = max(cand)
    w = surface(s, t)
    if not w or len(w) < 4:
        return None
    i = s.find(w)
    return s[:i] + "_____" + s[i + len(w):], w


def make_cards(con, donem: int, nid: str, limit: int = 40) -> dict:
    ctx = Ctx(con, donem)
    qs = ctx.questions(nid)
    heat = Counter(q["chunk"] for q in qs)
    qtok = Counter(t for q in qs for t in set(toks(q["text"])))
    have = {r[0] for r in con.execute("SELECT front FROM cards WHERE note_id = ?", (nid,))}
    lesson = ctx.lesson.get(nid, "")
    cards, now = [], time.time()
    # Sıcak paragraflardan başla; her paragraftan en fazla 3 kart
    for idx, page, text in sorted(ctx.chunks.get(nid, []), key=lambda c: (-heat.get(c[0], 0), c[0])):
        per = 0
        scored = []
        for s in sentences(ctx.clean(nid, text)):
            st = set(toks(s))
            sc = sum(ctx.w(t) * (1 + qtok.get(t, 0)) for t in st) / (1 + 0.1 * len(st)) + (4 if DEF_RE.search(s) else 0)
            scored.append((sc, s))
        for _, s in sorted(scored, reverse=True):
            c = cloze_for(ctx, s, qtok)
            if not c or c[0] in have:
                continue
            cards.append((nid, lesson, idx, "cloze", c[0], c[1], 1, now, now))
            have.add(c[0])
            per += 1
            if per >= 3 or len(cards) >= limit:
                break
        if len(cards) >= limit:
            break
    con.executemany("INSERT INTO cards (note_id, lesson, chunk_id, kind, front, back, box, due, date) VALUES (?,?,?,?,?,?,?,?,?)", cards)
    con.commit()
    return dict(added=len(cards))


# ---------------------------------------------------------------------------
# Beni sına (22): açık uçlu soru + nota göre (anahtar terim) değerlendirme
# ---------------------------------------------------------------------------

def quiz(con, donem: int, nid: str, n: int = 8) -> list[dict]:
    """Önce çıkmış soruların şıksız kökü (cevabı biliniyorsa), sonra sıcak paragrafların başlığından 'açıkla' soruları."""
    ctx = Ctx(con, donem)
    cs = {i: (p, t) for i, p, t in ctx.chunks.get(nid, [])}
    qs = ctx.questions(nid)
    heat = Counter(q["chunk"] for q in qs)
    out = []
    for q in qs:
        stem, opts = options(q["text"])
        if q["key"] in opts and q["chunk"] in cs and 25 < len(stem) < 400 and not re.search(r"(?i)hangisi (yanlış|yanlis|değildir|degildir)|hariç|haric", stem):
            page, text = cs[q["chunk"]]
            out.append(dict(kind="cikmis", question=stem, expected=opts[q["key"]], idx=q["chunk"], page=page, year=q["year"],
                            terms=ctx.top_terms(opts[q["key"]] + " " + best_sentence(ctx, nid, text, [stem]), 6)))
        if len(out) >= n // 2:
            break
    hs = headings(ctx, nid)
    for idx, _ in heat.most_common(n * 2):
        if idx not in cs or len(out) >= n:
            continue
        page, text = cs[idx]
        clean = ctx.clean(nid, text)
        first = next((" ".join(l.split()) for l in clean.splitlines() if 6 <= len(l.strip()) <= 70), None) or (hs[0] if hs else "")
        if not first:
            continue
        out.append(dict(kind="paragraf", question=f"\"{first}\" konusunu kendi cümlelerinle açıkla: ne, neden, nasıl, en çok sorulan nokta.",
                        expected=best_sentence(ctx, nid, text, [q["text"] for q in qs if q["chunk"] == idx]), idx=idx, page=page, year=None,
                        terms=ctx.top_terms(clean, 8)))
    return out


def grade(con, donem: int, nid: str, idx: int, answer: str, terms: list[str]) -> dict:
    """Modelsiz: beklenen anahtar terimlerin ne kadarı cevapta geçiyor (kök eşleşmesi) + paragrafla örtüşme."""
    ctx = Ctx(con, donem)
    at = set(toks(answer))
    hit = [t for t in terms if t in at]
    miss = [t for t in terms if t not in at]
    text = next((t for i, _, t in ctx.chunks.get(nid, []) if i == idx), "")
    pt = set(ctx.top_terms(ctx.clean(nid, text), 25))
    overlap = len(at & pt) / max(1, min(len(pt), 12))
    score = round(100 * (0.7 * len(hit) / max(1, len(terms)) + 0.3 * min(1.0, overlap)))
    return dict(score=score, hit=[surface(text, t) or t for t in hit], miss=[surface(text, t) or t for t in miss],
                paragraph=ctx.clean(nid, text)[:2500])


# ---------------------------------------------------------------------------
# Okurken sor (23): paragrafın soruları, terimleri, benzer paragraflar
# ---------------------------------------------------------------------------

def paragraph(con, donem: int, nid: str, idx: int) -> dict:
    ctx = Ctx(con, donem)
    text = next((t for i, _, t in ctx.chunks.get(nid, []) if i == idx), "")
    clean = ctx.clean(nid, text)
    v = Counter(t for t in toks(clean) if ctx.w(t) > 2.0)
    sims = []
    for oid, cs in ctx.chunks.items():
        if oid == nid:
            continue
        for i, p, t in cs:
            ov = sum(ctx.w(k) for k in v if k in set(toks(t)))
            if ov > 0:
                sims.append((ov, oid, i, p))
    sims.sort(reverse=True)
    seen, related = set(), []
    for ov, oid, i, p in sims:
        if oid in seen:
            continue
        seen.add(oid)
        t = next(t for j, _, t in ctx.chunks[oid] if j == i)
        related.append(dict(note_id=oid, lesson=ctx.lesson.get(oid, ""), modul=ctx.modul.get(oid), idx=i, page=p,
                            text=best_sentence(ctx, oid, t, [clean]), score=round(ov, 1)))
        if len(related) >= 4:
            break
    return dict(terms=[surface(clean, t) or t for t in ctx.top_terms(clean, 10)], abbreviations=abbreviations(clean),
                related=related)


# ---------------------------------------------------------------------------
# Dersler arası bağlantılar (24)
# ---------------------------------------------------------------------------

SESSION = re.compile(r"\bs(\d+)")


def links(con, donem: int, modul: int, nid: str | None = None) -> list[dict]:
    """Ders–ders benzerliği (tf-idf kosinüs, tüm dönem). Önkoşul önerisi: aynı branşta daha önceki oturum (s-numarası)
    ya da daha önceki modüldeki benzer ders."""
    ctx = Ctx(con, donem)
    vec = {}
    for oid, cs in ctx.chunks.items():
        tf = Counter(t for _, _, tx in cs for t in toks(ctx.clean(oid, tx)))
        v = {t: (1 + math.log(c)) * ctx.w(t) for t, c in tf.items() if ctx.w(t) > 2.5}
        n = math.sqrt(sum(x * x for x in v.values())) or 1
        vec[oid] = {t: x / n for t, x in v.items()}
    srcs = [nid] if nid else [o for o in ctx.chunks if ctx.modul.get(o) == modul]

    def sess(o):
        m = SESSION.search(ctx.lesson.get(o, ""))
        return int(m.group(1)) if m else None

    def branch(o):
        return norm(re.split(r"\s+s\d", ctx.lesson.get(o, ""))[0])[:10]

    out = []
    for a in srcs:
        va = vec.get(a, {})
        sims = []
        for b, vb in vec.items():
            if b == a:
                continue
            s = sum(x * vb.get(t, 0) for t, x in va.items())
            if s > 0.08:
                sims.append((s, b))
        sims.sort(reverse=True)
        for s, b in sims[:6 if nid else 3]:
            shared = sorted((t for t in va if t in vec[b]), key=lambda t: -va[t] * vec[b][t])[:6]
            words = []
            full = " ".join(tx for _, _, tx in ctx.chunks[a][:30])
            for t in shared:
                words.append(surface(full, t) or t)
            # Önkoşul: daha önceki modül, ya da AYNI modülde aynı branşın daha önceki oturumu (başka modülün s-numarası karşılaştırılmaz)
            ma, mb = ctx.modul.get(a, 0), ctx.modul.get(b, 0)
            pre = mb < ma or (mb == ma and branch(a) == branch(b) and sess(a) is not None and sess(b) is not None and sess(b) < sess(a))
            out.append(dict(a=a, a_lesson=ctx.lesson.get(a, ""), b=b, b_lesson=ctx.lesson.get(b, ""), b_modul=ctx.modul.get(b),
                            score=round(s, 2), shared=words, prereq=pre))
    out.sort(key=lambda x: -x["score"])
    return out[:60]
