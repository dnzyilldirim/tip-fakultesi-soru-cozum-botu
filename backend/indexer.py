"""Soru → ders notu eşleme motoru (model kullanmaz).

Dönemdeki TÜM modüllerin not parçaları üzerinde BM25 puanlaması yapar:
- Modül eşleme: soru en çok hangi modülün notuna benziyorsa o modüle aittir (final/büt'teki başka modül soruları ayrılır).
- Not eşleme: o modül içinde en iyi ders notu ve en iyi paragraf.
Kök kelimeleri tam ağırlık, yalnızca şıklarda geçen kelimeler daha düşük ağırlık alır.
"""
from __future__ import annotations

import math
import re
from collections import Counter

STOP = set("""asagidakilerden asagidaki hangisi hangisidir hangileri dogru yanlis olarak ilgili olan icin gibi daha kadar sonra
once bir iki uc veya ile olur olmaz degildir neden nedir nasil hasta hastada hastanin yasinda yasindaki erkek kadin
basvuran sikayetiyle sikayeti asagidakiler bulgu bulgular tani tanisi muayene muayenesinde tedavi tedavisinde
olarak bulunur bulunan gorulur gorulen yapilan yapilir durum durumda en cok sik siklikla ozellik ozellikleri
""".split())


def norm(text: str) -> str:
    import unicodedata
    # Drive adları/metinleri NFD olabilir ("u" + birleşik iki nokta): önce birleştir, sonra işaretleri at
    t = unicodedata.normalize("NFC", text).replace("İ", "i").replace("I", "ı").lower().replace("ı", "i")
    t = unicodedata.normalize("NFKD", t)
    return "".join(c for c in t if not unicodedata.combining(c))


import os as _os
EXPAND_W = float(_os.environ.get("IX_EXPAND", "0.5"))
ABBR = {k: v for k, v in (x.split("=") for x in """kbh=kronik böbrek hastalığı|abh=akut böbrek hasarı|kkka=kırım kongo kanamalı ateşi|koah=kronik obstrüktif akciğer hastalığı
kah=koroner arter hastalığı|ky=kalp yetmezliği|af=atriyal fibrilasyon|mi=miyokard infarktüsü|ht=hipertansiyon|dm=diyabet mellitus
sle=sistemik lupus eritematozus|fmf=ailevi akdeniz ateşi|gerd=gastroözofageal reflü|gorh=gastroözofageal reflü|hiv=insan immün yetmezlik virüsü retrovirüs
hsv=herpes simpleks virüs|vzv=varisella zoster virüs|gfr=glomerüler filtrasyon hızı|tsh=tiroid stimülan hormon|adh=antidiüretik hormon
ppi=proton pompa inhibitörü|ibs=irritabl barsak sendromu|bos=beyin omurilik sıvısı|psa=prostat spesifik antijen|bph=benign prostat hiperplazisi
men=multipl endokrin neoplazi|kok=kombine oral kontraseptif|ekg=elektrokardiyografi|eko=ekokardiyografi|hbv=hepatit b virüsü|hcv=hepatit c virüsü
tb=tüberküloz|ards=akut solunum sıkıntısı sendromu|dvt=derin ven trombozu|pte=pulmoner tromboemboli|ace=anjiyotensin dönüştürücü enzim
arb=anjiyotensin reseptör blokeri|nsaid=nonsteroid antiinflamatuvar|cmv=sitomegalovirüs|ebv=epstein barr virüsü|hpv=insan papilloma virüsü
rsv=respiratuvar sinsityal virüs|sars=koronavirüs|ige=immünoglobulin e|crp=c reaktif protein|ldl=düşük dansiteli lipoprotein|hdl=yüksek dansiteli lipoprotein
vsd=ventriküler septal defekt|asd=atriyal septal defekt|pda=patent duktus arteriyozus|mr=mitral yetmezlik|ms=mitral stenoz|as=aort stenozu""".replace("\n", "|").split("|"))}


def toks(text: str) -> list[str]:
    """4+ harfli kelimelerin ilk 6 harfi (Türkçe ekleri kabaca atar); sayılı terimler (ör. 'il-6', 'b12') korunur."""
    out = []
    # 3 harfli tıbbi kısaltmalar (GFR, TSH, KOK…): metinde BÜYÜK harfle geçenler korunur
    abbr = {norm(a) for a in re.findall(r"\b[A-ZÇĞİÖŞÜ]{3}\b", text or "")} - STOP
    for w in re.findall(r"[a-z0-9]+(?:-[a-z0-9]+)?", norm(text)):
        if len(w) < 3 or w in STOP or w.isdigit():
            continue
        if len(w) == 3 and not any(c.isdigit() for c in w) and w not in abbr:
            continue
        out.append(w[:6])
        if len(w) > 6:   # çift token: 6 harflik kök çarpışmasını (hipert-ansiyon/-rofi/-iroidi) ayırır
            out.append("~" + w[:8])
    return out


# Soru kalıbından branş ipucu: ipucu geçiyorsa o branşın notlarına çarpan uygulanır
BRANCH_CUES = {
    "farmak": r"ilac|etki mekanizma|yan etki|advers|kontrendik|doz|agonist|antagonist|inhibit|blokaj|bloke ed|farmakokinetik|ilac etkilesim",
    "patolo": r"histopatoloj|mikroskobik|mikroskopik|biyopsi|morfoloj|histoloj|makroskop|boyanma|immunohistokim|granulom|neoplaz|tumor",
    "mikrob": r"etken|bakteri|virus|kultur|besiyer|gram|ureme|patojen|toksin|antijen tespit|seroloj",
    "parazi": r"parazit|kist|trofozoit|yumurta|larva|protozoa|helmint",
    "genetik": r"gen |genet|mutasyon|kalitim|kromozom|delesyon|allel|otozomal",
    "kdt": r"arastirma|prevalans|insidans|calisma|orneklem|risk orani|odds|kohort|vaka kontrol|epidemiyoloj",
    "fizyop": r"fizyopatoloj|mekanizmasi|patogenez",
}
_CUE_RE = {k: re.compile(v) for k, v in BRANCH_CUES.items()}


def branch_of(lesson: str) -> str | None:
    n = norm(lesson or "")[:40]
    for k in BRANCH_CUES:
        if k in n.replace(" ", ""):
            return k
    if "fizyopat" in n:
        return "fizyop"
    return None


def _line_key(line: str) -> str:
    return re.sub(r"[^a-z]+", "", norm(line))[:60]


def boilerplate(rows: list[dict], min_share: float = 0.3) -> dict[str, set[str]]:
    """Not başına, paragrafların ≥%30'unda (en az 3) geçen satırlar ve satır başları (ilk 4 kelime)."""
    by: dict[str, list[dict]] = {}
    for r in rows:
        by.setdefault(r["note_id"], []).append(r)
    out: dict[str, set[str]] = {}
    for nid, lst in by.items():
        cnt: Counter = Counter()
        for r in lst:
            keys = set()
            for line in r["text"].split("\n"):
                k = _line_key(line)
                if len(k) >= 6:
                    keys.add(k)
                    keys.add("^" + _line_key(" ".join(line.split()[:4])))
            cnt.update(keys)
        need = max(3, int(min_share * len(lst)))
        out[nid] = {k for k, c in cnt.items() if c >= need}
    return out


def strip_boiler(text: str, keys: set[str]) -> str:
    if not keys:
        return text
    kept = []
    for line in text.split("\n"):
        k = _line_key(line)
        if k in keys:
            continue
        head = "^" + _line_key(" ".join(line.split()[:4]))
        if head in keys and len(line.split()) > 4:
            line = " ".join(line.split()[4:])   # satır başındaki tekrar eden başlığı at, gerisini tut
        kept.append(line)
    return "\n".join(kept)


def split_stem(text: str) -> tuple[str, str]:
    parts = re.split(r"\n\s*(?=[A-Ea-e]\s*[\)\.\-]\s)", text, maxsplit=1)
    return parts[0], (parts[1] if len(parts) > 1 else "")


class DonemIndex:
    """rows: [{note_id, idx, modul, lesson, teacher, page, text}] — dönemin tüm modüllerinin parçaları."""

    def __init__(self, rows: list[dict], k1: float = 1.2, b: float = 0.6):
        self.rows = rows
        self.k1, self.b = k1, b
        self.post: dict[str, list[tuple[int, int]]] = {}
        self.lens = []
        # Slayt başlığı/altbilgisi gibi notun paragraflarının çoğunda tekrar eden satırlar ("Antifungal İlaçlar Prof. Dr. …")
        # puanlamadan çıkarılır: aksi halde "ilaç" geçen her soru o notun tüm paragraflarına çekilir.
        self.boiler = boilerplate(rows)
        for i, r in enumerate(rows):
            tf = Counter(toks(strip_boiler(r["text"], self.boiler.get(r["note_id"], set()))))
            self.lens.append(sum(tf.values()))
            for w, c in tf.items():
                self.post.setdefault(w, []).append((i, c))
        n = max(1, len(rows))
        self.avg = sum(self.lens) / n if n else 1
        self.idf = {w: math.log(1 + (n - len(p) + 0.5) / (len(p) + 0.5)) for w, p in self.post.items()}
        self.note_mod = {r["note_id"]: r["modul"] for r in rows}
        # Ders adı kelimeleri (ör. "Diüretikler" → 'diuret'): adı geçen soruya ek puan
        self.title = {}
        for r in rows:
            if r["note_id"] not in self.title:
                name = re.sub(r"(?i)\b(s|ders)\s*\d+[\)\-.]?|dr\.?|prof\.?|doc\.?|grup yorum|lab", " ", r["lesson"] or "")
                self.title[r["note_id"]] = set(toks(name))
        self.branch = {nid: branch_of(next(r["lesson"] for r in rows if r["note_id"] == nid)) for nid in self.note_mod}
        self.title_post: dict[str, list[str]] = {}
        for nid, ws in self.title.items():
            for w in ws:
                self.title_post.setdefault(w, []).append(nid)

    def query_weights(self, text: str, opt_w: float = 0.5) -> dict[str, float]:
        stem, opts = split_stem(text)
        q: dict[str, float] = {}
        for w in toks(stem):
            q[w] = 1.0
        for w in toks(opts):
            q.setdefault(w, opt_w)
        # Tıbbi kısaltma açılımı: notta açık adı geçen konuyu yakalar (açılım kelimeleri yarım ağırlık)
        if EXPAND_W:
            for ab in re.findall(r"\b[A-ZÇĞİÖŞÜ]{2,5}\b", text or ""):
                for w in toks(ABBR.get(norm(ab), "")):
                    q.setdefault(w, EXPAND_W)
        return q

    def chunk_scores(self, q: dict[str, float]) -> dict[int, float]:
        sc: dict[int, float] = {}
        for w, qw in q.items():
            idf = self.idf.get(w)
            if not idf:
                continue
            for i, c in self.post[w]:
                denom = c + self.k1 * (1 - self.b + self.b * self.lens[i] / self.avg)
                sc[i] = sc.get(i, 0.0) + qw * idf * c * (self.k1 + 1) / denom
        return sc

    def cues(self, text: str) -> set[str]:
        stem = norm(split_stem(text)[0])
        return {k for k, r in _CUE_RE.items() if r.search(stem)}

    def rank_notes(self, sc: dict[int, float], second_w: float = 0.35, q: dict[str, float] | None = None,
                   title_w: float = 0.0, nb_w: float = 0.0, cues: set[str] | None = None, cue_w: float = 1.0) -> list[tuple[float, str, int]]:
        """Not puanı = en iyi parça (+ nb_w × komşu parçalar) + second_w × ikinci en iyi parça + title_w × ders adı eşleşmesi.
        Dönüş: [(puan, note_id, en iyi parça)] azalan."""
        if nb_w:
            sm = {}
            for i, s in sc.items():
                nbs = [sc.get(j, 0.0) for j in (i - 1, i + 1)
                       if 0 <= j < len(self.rows) and self.rows[j]["note_id"] == self.rows[i]["note_id"]]
                sm[i] = s + nb_w * (max(nbs) if nbs else 0.0)
            sc = sm
        per: dict[str, list[tuple[float, int]]] = {}
        for i, s in sc.items():
            per.setdefault(self.rows[i]["note_id"], []).append((s, i))
        tb: dict[str, float] = {}
        if q and title_w:
            for w, qw in q.items():
                for nid in self.title_post.get(w, []):
                    tb[nid] = tb.get(nid, 0.0) + qw * self.idf.get(w, 1.0)
        out = []
        for nid, lst in per.items():
            lst.sort(reverse=True)
            v = lst[0][0] + (second_w * lst[1][0] if len(lst) > 1 else 0.0) + title_w * tb.get(nid, 0.0)
            if cues and self.branch.get(nid) in cues:
                v *= cue_w
            out.append((v, nid, lst[0][1]))
        out.sort(reverse=True)
        return out

    def classify(self, text: str, modul: int) -> dict:
        """Sonuç: modul (tahmin), note_id/chunk (modül içindeki en iyi), margin (ilk iki ders farkı), mod_margin."""
        q = self.query_weights(text)
        ranked = self.rank_notes(self.chunk_scores(q))
        if not ranked:
            return {"modul": None, "note_id": None, "chunk": None, "score": 0.0, "margin": 0.0, "mod_margin": 0.0}
        # Modül puanı: modüldeki en iyi notun puanı
        mod_best: dict[int, float] = {}
        for s, nid, _ in ranked:
            m = self.note_mod[nid]
            if m not in mod_best:
                mod_best[m] = s
        mods = sorted(mod_best.items(), key=lambda x: -x[1])
        pred_mod = mods[0][0]
        mod_margin = mods[0][1] / mods[1][1] if len(mods) > 1 and mods[1][1] > 0 else 9.0
        inmod = [x for x in ranked if self.note_mod[x[1]] == modul]
        best = inmod[0] if inmod else None
        second = inmod[1][0] if len(inmod) > 1 else 0.0
        return {"modul": pred_mod, "mod_margin": mod_margin,
                "note_id": best[1] if best else None, "chunk": self.rows[best[2]] if best else None,
                "score": best[0] if best else 0.0,
                "margin": (best[0] / second) if best and second > 0 else (9.0 if best else 0.0),
                "own_score": mod_best.get(modul, 0.0), "top_score": mods[0][1]}
