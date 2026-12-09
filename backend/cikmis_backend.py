"""Çıkmış Çözücü arka ucu.

Uygulama bu scripti NotebookLM kütüphanesinin bulunduğu Python ile çalıştırır.
Her komut stdout'a satır satır JSON olay yazar: {"type": ..., ...}

Komutlar:
  check                         Bağlantıları kontrol eder (conn olayları + modules)
  reconnect <servis>            notebooklm | drive bağlantısını yeniden kurar
  modules <donem>               Dönemin modüllerini Drive klasörlerinden bulur
  exams <donem> <modul> [--refresh]   Modülün çıkmışlarını yıllara göre listeler
  download <file_id> <ad>       Drive dosyasını önbelleğe indirir
  solve                         stdin: {"question","mode","notebook","label","exam"}
  summary                       stdin: {"notebook","lesson","note_file"}
  notefile                      stdin: {"name"}  ders notu dosyasını Drive'da bulup indirir
  index                         stdin: {"donem","modul","exams":[{id,name,year,questions:[...]}],"participants"}
                                Soruları ders notu parçalarına eşler, veritabanına yazar
"""
from __future__ import annotations

import concurrent.futures as cf
import json
import os
import re
import subprocess
import sys
import threading
import time
import webbrowser
from difflib import SequenceMatcher
from pathlib import Path

# Test kopyası boş bir profille çalışır: araçlar gerçek ev klasöründen, giriş bilgileri profil klasöründen
HOME = Path(os.environ.get("CIKMIS_REAL_HOME") or Path.home())
PROFILE = Path.home()
# Drive/NotebookLM yardımcıları: uygulamayla gelen kopya (backend/vendor)
SYNC_DIR = Path(__file__).resolve().parent / "vendor"
sys.path.insert(0, str(SYNC_DIR))
import sync_module_to_notebooklm as S  # noqa: E402

sys.path.insert(0, str(Path(__file__).resolve().parent))
import db as DBM  # noqa: E402

CACHE = HOME / "Library/Caches" / os.environ.get("CIKMIS_CACHE_NAME", "CikmisCozucu")
FILES = CACHE / "files"
WORK = CACHE / "work"
for d in (CACHE, FILES, WORK):
    d.mkdir(parents=True, exist_ok=True)

CLAUDE = str(HOME / ".local/bin/claude")
AGY = str(HOME / ".gemini/bin/agy")
NLM_AUTH = str(HOME / ".local/bin/notebooklm-mcp-auth")
GEMINI_MODEL = "gemini-pro-orchestrator-neon"
GDRIVE_TOKEN = PROFILE / ".gemini/antigravity/plugin_data/gdrive/token.json"
PDFTEXT = next((p for p in (Path(__file__).resolve().parents[2] / "MacOS" / "pdftext",
                             Path("/Applications/Tıp Fakültesi Soru Çözüm Botu.app/Contents/MacOS/pdftext")) if p.exists()),
               Path("pdftext"))
NOTES = CACHE / "notes"


def _find_gdrive() -> str | None:
    """gdrive CLI gerçek ev klasöründe; yetki kontrolü profilin giriş bilgisiyle yapılır."""
    for cand in sorted((HOME / ".gemini/antigravity/plugin_data/gdrive/bin").glob("gdrive-*"), reverse=True):
        if os.access(cand, os.X_OK):
            r = subprocess.run([str(cand), "auth", "status"], capture_output=True, text=True, timeout=10)
            if r.returncode == 0:
                return str(cand)
    return None


S.find_gdrive_binary = _find_gdrive


class Absent(Exception):
    """Servis kurulu değil / giriş yapılmamış: arayüzde gizlenir."""


def tool_env() -> dict:
    """Finder'dan açılan uygulamada PATH kısa olur: node/homebrew yollarını ekle."""
    extra = [str(p) for p in sorted((HOME / ".nvm/versions/node").glob("*/bin"))] + \
            ["/opt/homebrew/bin", "/usr/local/bin", str(HOME / ".local/bin")]
    env = dict(os.environ)
    env["PATH"] = ":".join(extra + [env.get("PATH", "/usr/bin:/bin")])
    return env


def codex_bin() -> str | None:
    import shutil
    return shutil.which("codex", path=tool_env()["PATH"])
PROMPT5 = (Path(__file__).parent / "prompt5.txt").read_text(encoding="utf-8")

_out_lock = threading.Lock()


def emit(**obj):
    with _out_lock:
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def log(msg: str):
    print(msg, file=sys.stderr, flush=True)


# ---------------------------------------------------------------------------
# Drive yardımcıları
# ---------------------------------------------------------------------------

def drive_roots() -> dict:
    """Kullanıcının seçtiği dönem toplu klasörleri: {"3": {"id":..., "name":...}}"""
    try:
        return json.loads((CACHE / "drive_roots.json").read_text())
    except Exception:
        return {}


class RootedScanner(S.GDriveCLIScanner):
    """'d3 2030 toplu' aramasını kullanıcının seçtiği toplu klasöre yönlendirir."""
    def search_folders(self, name_contains: str, max_results: int = 50):
        m = re.match(r"^d(\d)\s+\d{4}\s+toplu$", name_contains.strip(), re.I)
        root = drive_roots().get(m.group(1)) if m else None
        if root:
            return [{"id": root["id"], "name": name_contains, "owners": [], "modifiedTime": ""}]
        return super().search_folders(name_contains, max_results)


def drive() -> S.GDriveCLIScanner:
    b = S.find_gdrive_binary()
    if not b:
        raise RuntimeError("Drive oturumu yok")
    return RootedScanner(b)


def year_folders(sc, donem: int) -> list[tuple[int, dict]]:
    root = drive_roots().get(str(donem))
    if not root:
        return S.discover_all_donem_year_folders(sc, donem, [])
    children = sc.ls(root["id"], max_results=200)
    found = S.discover_all_donem_year_folders(sc, donem, children)
    if found:
        return found
    # Adlandırma farklıysa: toplu klasördeki yıl içeren alt klasörler
    out = {}
    for ch in children:
        cid, cname, cmime = S.resolve_shortcut(ch)
        y = re.search(r"20\d{2}", cname)
        if cmime == S.FOLDER_MIME and y and "toplu" not in S.normalize_tr(cname):
            out.setdefault(int(y.group(0)), {"id": cid, "name": cname})
    return sorted(out.items(), reverse=True)


def cohorts(sc, donem: int) -> tuple[int, int | None]:
    """En yeni iki yıl klasörü (ör. 2030 birincil, 2029 yedek)."""
    ys = [y for y, _ in year_folders(sc, donem)]
    return (ys[0] if ys else 2030), (ys[1] if len(ys) > 1 else None)


def cmd_drivels(target: str):
    """Klasör seçici: hedef klasörün alt klasörleri ('root' = Drive'ım)."""
    sc = drive()
    items = sc.ls(target, max_results=0)
    out = []
    for it in items:
        fid, name, mime = S.resolve_shortcut(it)
        if mime == S.FOLDER_MIME:
            out.append({"id": fid, "name": name})
    out.sort(key=lambda x: S.natural_sort_key(x["name"]))
    emit(type="folders", target=target, data=out)


def cmd_drivesearch(text: str):
    sc = drive()
    res = sc.search_folders(text, max_results=40) if text.strip() else []
    out, seen = [], set()
    for it in res:
        fid, name, mime = S.resolve_shortcut(it)
        if fid not in seen:
            seen.add(fid); out.append({"id": fid, "name": name})
    emit(type="folders", target="search", data=out)


def strip_copy(name: str) -> str:
    return re.sub(r"^(copy of|kopyası)\s+", "", name, flags=re.I).strip()


TOPLU_PAT = re.compile(r"toplu|tum |tüm |28e kadar|gecmis yil|geçmiş yıl|dagilmis|dağılmış|yillar|yıllar", re.I)


def is_toplu(name: str, rel: list[str]) -> bool:
    text = S.normalize_tr(" ".join([*rel, name]))
    years = set(re.findall(r"20\d{2}", name)) | {"20" + y for y in re.findall(r"'\s?(\d{2})\b", name)}
    return bool(TOPLU_PAT.search(text)) or len(years) > 1


# ---------------------------------------------------------------------------
# NotebookLM
# ---------------------------------------------------------------------------

_nlm = None


def nlm():
    global _nlm
    if _nlm is None:
        _nlm = S.connect_notebooklm()
    return _nlm


def notebook_id(title: str) -> str:
    cache = CACHE / "notebooks.json"
    try:
        nbs = json.loads(cache.read_text())
    except Exception:
        nbs = {}
    if title not in nbs:
        nbs = {n.title.strip(): n.id for n in nlm().list_notebooks()}
        cache.write_text(json.dumps(nbs, ensure_ascii=False))
    if title not in nbs:
        raise RuntimeError(f"NotebookLM'de '{title}' adlı defter yok")
    return nbs[title]


# ---------------------------------------------------------------------------
# Komutlar
# ---------------------------------------------------------------------------

def cmd_check():
    def c_drive():
        b = S.find_gdrive_binary()
        if not b or not GDRIVE_TOKEN.exists():
            raise Absent("Drive'a giriş yapılmamış")
        return True, "Bağlı"

    def c_claude():
        if not Path(CLAUDE).exists():
            raise Absent("Claude Code kurulu değil")
        r = subprocess.run([CLAUDE, "auth", "status"], capture_output=True, text=True, timeout=18)
        if '"loggedIn": true' not in r.stdout:
            raise Absent("Claude'a giriş yapılmamış")
        return True, "Bağlı"

    def c_gpt():
        cx = codex_bin()
        if not cx:
            raise Absent("Codex CLI kurulu değil")
        r = subprocess.run([cx, "login", "status"], capture_output=True, text=True, timeout=18, env=tool_env())
        out = (r.stdout + r.stderr).lower()
        if r.returncode != 0 or "not logged" in out:
            raise Absent("ChatGPT'ye giriş yapılmamış")
        return True, "Bağlı"

    def c_gemini():
        if not Path(AGY).exists():
            raise Absent("Antigravity (agy) kurulu değil")
        r = subprocess.run([AGY, "models"], capture_output=True, text=True, timeout=43)
        if "sign in" in (r.stdout + r.stderr).lower():
            raise Absent("Gemini'ye (Antigravity) giriş yapılmamış")
        ok = r.returncode == 0 and GEMINI_MODEL in r.stdout
        if ok:
            models = []
            for line in r.stdout.splitlines():
                parts = line.split("\t")
                if len(parts) == 2 and parts[0].startswith("gemini"):
                    mid, title = parts
                    # Efor ayrı seçildiği için "-low/-medium/-high/-xhigh" eklerini tekilleştir
                    em = re.search(r"-(low|medium|high|xhigh)$", mid)
                    base = mid[:em.start()] if em else mid
                    btitle = re.sub(r"\s*\((Low|Medium|High|XHigh)\)$", "", title)
                    entry = next((m for m in models if m["id"] == base), None)
                    if entry is None:
                        entry = {"id": base, "title": btitle, "efforts": []}
                        models.append(entry)
                    if em:
                        entry["efforts"].append(em.group(1))
            emit(type="gemini_models", data=models)
        return ok, "Bağlı" if ok else (r.stderr.strip()[:200] or "Gemini erişilemiyor")

    def c_nlm():
        if not (PROFILE / ".notebooklm-mcp/auth.json").exists():
            raise Absent("NotebookLM'e giriş yapılmamış")
        nbs = nlm().list_notebooks()
        titles = {n.title.strip(): n.id for n in nbs}
        (CACHE / "notebooks.json").write_text(json.dumps(titles, ensure_ascii=False))
        emit(type="notebooks", data=sorted(titles))
        mods: dict[str, list[int]] = {}
        for t in titles:
            m = re.match(r"^D\s*(\d)\s*M\s*(\d+)$", t, re.I)
            if m:
                mods.setdefault(m.group(1), []).append(int(m.group(2)))
        emit(type="modules", source="notebooklm", data={k: sorted(v) for k, v in mods.items()})
        return True, f"{len(titles)} defter"

    checks = {"drive": c_drive, "claude": c_claude, "gemini": c_gemini, "notebooklm": c_nlm, "gpt": c_gpt}
    limits = {"drive": 20, "claude": 20, "gemini": 45, "notebooklm": 90, "gpt": 20}   # saniye
    ex = cf.ThreadPoolExecutor(5)
    futs = {name: ex.submit(fn) for name, fn in checks.items()}
    start = time.time()
    pending = set(futs)
    while pending:
        for name in list(pending):
            f = futs[name]
            if f.done():
                pending.discard(name)
                try:
                    ok, msg = f.result()
                    emit(type="conn", service=name, status="ok" if ok else "fail", msg=msg)
                except Absent as e:
                    emit(type="conn", service=name, status="absent", msg=str(e))
                except subprocess.TimeoutExpired:
                    emit(type="conn", service=name, status="timeout", msg=f"{limits[name]} sn içinde yanıt yok")
                except Exception as e:  # noqa: BLE001
                    emit(type="conn", service=name, status="fail", msg=str(e)[:300])
            elif time.time() - start > limits[name]:
                pending.discard(name)
                emit(type="conn", service=name, status="timeout", msg=f"{limits[name]} sn içinde yanıt yok")
        time.sleep(0.2)
    ex.shutdown(wait=False, cancel_futures=True)
    sys.stdout.flush()
    os._exit(0)   # takılı kalan kontrol iş parçacıklarını bekleme


def cmd_create(donem: int, modul: int):
    """Modül için NotebookLM not defterini aktarım scriptiyle oluşturur (Modül 3'teki gibi)."""
    script = SYNC_DIR / "sync_module_to_notebooklm.py"
    emit(type="status", text=f"D{donem} M{modul} için Drive taranıyor…")
    env = dict(os.environ, NLM_SYNC_STATE_DIR=str(CACHE / "sync_state"))
    p = subprocess.Popen([sys.executable, str(script), f"d{donem}", f"m{modul}", "--reuse-existing"],
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd=WORK, env=env)
    for line in p.stdout:
        line = line.strip()
        if line:
            emit(type="status", text=line[:200])
    p.wait()
    (CACHE / "notebooks.json").unlink(missing_ok=True)
    if p.returncode != 0:
        raise RuntimeError("Not defteri oluşturulamadı (ayrıntılar yukarıdaki durum satırlarında)")
    titles = {n.title.strip(): n.id for n in nlm().list_notebooks()}
    (CACHE / "notebooks.json").write_text(json.dumps(titles, ensure_ascii=False))
    emit(type="notebooks", data=sorted(titles))
    emit(type="done")


def cmd_reconnect(service: str):
    if service == "notebooklm":
        subprocess.run([NLM_AUTH], timeout=600)
    elif service == "drive":
        b = S.find_gdrive_binary() or sorted((HOME / ".gemini/antigravity/plugin_data/gdrive/bin").glob("gdrive-*"))[-1]
        p = subprocess.Popen([str(b), "auth", "login", "--timeout", "10m"], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True)
        for line in p.stdout:
            m = re.search(r"https://accounts\.google\.com\S+", line)
            if m:
                subprocess.run(["open", "-a", "Google Chrome", m.group(0)])
        p.wait()
    cmd_check()


def cmd_modules(donem: int):
    sc = drive()
    mods: set[int] = set()
    folders = year_folders(sc, donem)
    children = sc.stream_ls([f["id"] for _, f in folders], concurrency=8, max_per_item=200)
    for _, f in folders:
        for ch in children.get(f["id"], []):
            _, name, mime = S.resolve_shortcut(ch)
            if mime != S.FOLDER_MIME:
                continue
            n = S.normalize_tr(name)
            m = re.match(rf"^(?:d0*{donem}\s*[-_ ]*)?(?:m|modul)\s*[-_ ]*0*(\d+)\b", n) or \
                re.search(r"\bmodul\s*[-_ ]?0*(\d+)\b", n)
            if m and 0 < int(m.group(1)) < 10:
                mods.add(int(m.group(1)))
    emit(type="modules", source="drive", data={str(donem): sorted(mods)})


def cmd_exams(donem: int, modul: int, refresh: bool):
    cache = CACHE / f"exams_d{donem}_m{modul}.json"
    if cache.exists() and not refresh and time.time() - cache.stat().st_mtime < 86400:
        emit(type="exams", data=json.loads(cache.read_text()), cached=True)
        return
    sc = drive()
    folders = year_folders(sc, donem)
    children = sc.stream_ls([f["id"] for _, f in folders], concurrency=8, max_per_item=200)
    roots: list[tuple[str, str]] = []
    for yr, f in folders:
        for ch in children.get(f["id"], []):
            cid, cname, cmime = S.resolve_shortcut(ch)
            if cmime == S.FOLDER_MIME and "cikmis" in S.normalize_tr(cname):
                roots.append((cid, str(yr)))

    out, seen = [], set()

    def walk(root):
        cid, yr = root
        return yr, S.walk_cikmis_bfs(sc, cid, donem, modul, include_final=True, include_but=True, max_depth=5)

    with cf.ThreadPoolExecutor(4) as ex:
        for yr, files in ex.map(walk, roots):
            for rel, child, scope in files:
                name = child.get("name", "")
                if child.get("mimeType") != S.PDF_MIME and not name.lower().endswith(".pdf"):
                    continue
                if not S.cikmis_file_matches(name, donem, modul, True, True, scope):
                    continue
                if child["id"] in seen:
                    continue
                seen.add(child["id"])
                out.append({"id": child["id"], "name": strip_copy(name),
                            "year": "Toplu" if is_toplu(name, rel) else yr})
    out.sort(key=lambda x: (x["year"], S.natural_sort_key(x["name"])))
    cache.write_text(json.dumps(out, ensure_ascii=False))
    emit(type="exams", data=out, cached=False)


def cmd_download(file_id: str, name: str):
    ext = Path(name).suffix.lower() or ".pdf"
    path = FILES / f"{file_id}{ext}"
    dl(file_id, path)
    emit(type="file", id=file_id, path=str(path))


def dl(file_id: str, path: Path):
    """Drive'dan indir; gdrive uzantıyı kendisi düzeltebildiği için geçici adı esnek ele al."""
    if path.exists() and path.stat().st_size > 0:
        return
    tmp = path.with_name(path.stem + "_part" + path.suffix)
    drive().download(file_id, tmp)
    for cand in (tmp, tmp.with_suffix(""), path):
        if cand.exists() and cand.stat().st_size > 0:
            if cand != path:
                cand.rename(path)
            return
    got = sorted(path.parent.glob(tmp.stem.split(".")[0] + "*"), key=lambda x: x.stat().st_mtime)
    if got:
        got[-1].rename(path)
        return
    raise RuntimeError(f"İndirme başarısız: {file_id}")


# ---------------------------------------------------------------------------
# Model çağrıları
# ---------------------------------------------------------------------------

def run_claude(prompt: str, effort: str, on_delta=None, model: str = "opus") -> str:
    args = [CLAUDE, "-p", "--model", model, "--effort", effort, "--output-format", "stream-json",
            "--verbose", "--include-partial-messages", "--no-session-persistence", "--permission-mode", "plan"]
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         text=True, cwd=WORK)
    p.stdin.write(prompt)
    p.stdin.close()
    parts: list[str] = []
    final = ""
    for line in p.stdout:
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if ev.get("type") == "stream_event":
            d = ev.get("event", {}).get("delta", {})
            if d.get("type") == "text_delta":
                parts.append(d["text"])
                if on_delta:
                    on_delta(d["text"])
        elif ev.get("type") == "result":
            final = ev.get("result") or ""
    p.wait()
    text = final or "".join(parts)
    if not text.strip():
        raise RuntimeError("Claude yanıt vermedi: " + (p.stderr.read()[:300] if p.stderr else ""))
    return text


GEMINI_EFFORT_SUFFIXES = {"gemini-4-neon": ["low", "medium", "high", "xhigh"],
                          "gemini-4-carbon": ["low", "medium", "high"],
                          "gemini-4-hydrogen": ["low", "medium", "high", "xhigh"]}


def run_gemini(prompt: str, on_delta=None, model: str = GEMINI_MODEL, effort: str | None = None) -> str:
    args = [AGY, "-p", prompt, "--output-format", "stream-json", "--mode", "plan"]
    suffixes = GEMINI_EFFORT_SUFFIXES.get(model)
    if suffixes:
        # Efor modelin adında: istenen yoksa en yakın alt seviyeyi kullan
        order = ["low", "medium", "high", "xhigh", "max"]
        want = order.index(effort) if effort in order else 1
        pick = max((x for x in suffixes if order.index(x) <= want), key=order.index, default=suffixes[0])
        args += ["--model", f"{model}-{pick}"]
    else:
        # Orchestrator modelleri efor ayarını desteklemiyor
        args += ["--model", model]
    p = subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, cwd=WORK)
    parts: list[str] = []
    final = ""
    for line in p.stdout:
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if ev.get("event") == "step_update":
            su = ev["step_update"]
            if su.get("step_type") == "agent_response" and su.get("text_delta"):
                parts.append(su["text_delta"])
                if on_delta:
                    on_delta(su["text_delta"])
        elif ev.get("event") == "result":
            final = ev["result"].get("response") or ""
            if ev["result"].get("status") == "ERROR":
                err = ev["result"].get("error") or "bilinmeyen hata"
                raise RuntimeError(f"Gemini hatası: {err}")
    p.wait()
    text = final or "".join(parts)
    if not text.strip():
        raise RuntimeError("Gemini yanıt vermedi: " + (p.stderr.read()[:300] if p.stderr else ""))
    return text


GPT_EFFORTS = ["low", "medium", "high", "xhigh"]


def run_gpt(prompt: str, on_delta=None, model: str = "default", effort: str | None = None) -> str:
    cx = codex_bin()
    if not cx:
        raise RuntimeError("Codex CLI kurulu değil (Ayarlar > Hesaplar)")
    args = [cx, "exec", "--json", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never"]
    if model and model != "default":
        args += ["-m", model]
    if effort:
        args += ["-c", f"model_reasoning_effort={'high' if effort == 'max' else effort}"]
    args.append("-")
    p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                         text=True, cwd=WORK, env=tool_env())
    p.stdin.write(prompt)
    p.stdin.close()
    parts: list[str] = []
    err = ""
    for line in p.stdout:
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        item = ev.get("item") or {}
        if ev.get("type") == "item.completed" and item.get("type") in ("agent_message", "assistant_message"):
            t = item.get("text") or ""
            parts.append(t)
            if on_delta:
                on_delta(t)
        elif ev.get("type") in ("error", "turn.failed"):
            err = json.dumps(ev.get("error") or ev.get("message") or ev, ensure_ascii=False)[:300]
    p.wait()
    text = "\n".join(parts)
    if not text.strip():
        raise RuntimeError("GPT yanıt vermedi: " + (err or (p.stderr.read()[:300] if p.stderr else "")))
    return text


PROVIDER_TITLES = {"claude": "Claude", "gemini": "Gemini", "gpt": "GPT"}


def part_label(pt: dict) -> str:
    m = pt.get("model") or ""
    title = PROVIDER_TITLES.get(pt.get("provider"), "?")
    eff = pt.get("effort")
    return f"{title} ({m}{', ' + eff if eff else ''})"


def run_model(pt: dict, prompt: str, on_delta=None) -> str:
    prov, model, effort = pt.get("provider", "gemini"), pt.get("model"), pt.get("effort")
    if prov == "claude":
        return run_claude(prompt, effort or "medium", on_delta, model=model or "opus")
    if prov == "gpt":
        return run_gpt(prompt, on_delta, model=model or "default", effort=effort)
    return run_gemini(prompt, on_delta, model=model or GEMINI_MODEL, effort=effort)


# ---------------------------------------------------------------------------
# NotebookLM yokken: modülün ders notlarını Drive'dan bulup yerelde arama
# ---------------------------------------------------------------------------

STOP = set("asagidakilerden asagidaki hangisi hangisidir hangileri dogru yanlis olarak ilgili olan icin gibi daha kadar sonra once bir iki uc veya ile olur olmaz degildir neden nedir nasil".split())


def toks(text: str) -> list[str]:
    return [w[:6] for w in re.findall(r"[a-z0-9]{4,}", S.normalize_tr(text)) if w not in STOP]


def note_text(fid: str, name: str, mime: str) -> str:
    NOTES.mkdir(parents=True, exist_ok=True)
    txt = NOTES / f"{fid}.txt"
    if txt.exists():
        return txt.read_text(errors="ignore")
    ext = Path(name).suffix.lower()
    path = FILES / f"{fid}{ext or '.pdf'}"
    dl(fid, path)
    if ext == ".pdf" or mime == S.PDF_MIME:
        r = subprocess.run([str(PDFTEXT), str(path)], capture_output=True, text=True, timeout=300)
        text = r.stdout
    else:
        text = S.extract_office_text(path, mime)
    txt.write_text(text)
    return text


def module_notes(donem: int, modul: int) -> list[dict]:
    """Modülün ders notları listesi (2030 öncelikli, eksikler 2029), 7 gün önbellekli."""
    cache = CACHE / f"notes_d{donem}_m{modul}.json"
    if cache.exists() and time.time() - cache.stat().st_mtime < 7 * 86400:
        data = json.loads(cache.read_text())
        if not data or "year" in data[0]:    # eski önbellekte not yılı yok: bir kez yeniden tara
            return data
    import contextlib
    emit(type="status", text="Drive'da modülün ders notları aranıyor…")
    sc = drive()
    primary, fallback = cohorts(sc, donem)
    with contextlib.redirect_stdout(sys.stderr):
        items, _ = S.discover_sources(sc, donem, modul, primary, fallback, None, False,
                                      True, True, True, False)
    out = [{"id": it.file_id, "name": it.name, "mime": it.mime_type, "year": it.source_year} for it in items
           if it.category == "not" and Path(it.name).suffix.lower() in (".pdf", ".pptx", ".ppt", ".docx", ".doc")]
    cache.write_text(json.dumps(out, ensure_ascii=False))
    return out


def drive_reference(donem: int, modul: int, query: str, prefer_id: str | None = None) -> tuple[str, dict]:
    notes = module_notes(donem, modul)
    if not notes:
        raise RuntimeError("Drive'da bu modülün ders notu bulunamadı")
    texts: dict[str, str] = {}

    def load(n):
        try:
            return n["id"], note_text(n["id"], n["name"], n["mime"])
        except Exception as e:  # noqa: BLE001
            log(f"not okunamadı {n['name']}: {e}")
            return n["id"], ""

    missing = [n for n in notes if not (NOTES / f"{n['id']}.txt").exists()]
    if missing:
        emit(type="status", text=f"Ders notları indiriliyor ({len(missing)} dosya, ilk sefere özel)…")
    with cf.ThreadPoolExecutor(6) as ex:
        texts = dict(ex.map(load, notes))

    # Paragraf parçaları + idf ağırlıklı örtüşme
    chunks = []
    for n in notes:
        t = texts.get(n["id"], "")
        paras = [x.strip() for x in re.split(r"\n\s*\n", t) if x.strip()]
        buf = ""
        for para in paras:
            buf += para + "\n"
            if len(buf) > 900:
                chunks.append((n, buf)); buf = ""
        if buf:
            chunks.append((n, buf))
    import math
    df: dict[str, int] = {}
    ctoks = []
    for _, c in chunks:
        ts = set(toks(c)); ctoks.append(ts)
        for w in ts:
            df[w] = df.get(w, 0) + 1
    qt = set(toks(query))
    N = max(1, len(chunks))
    scores = [sum(math.log(N / df[w]) for w in qt & ts) for ts in ctoks]
    per_note: dict[str, list[float]] = {}
    for (n, _), sc in zip(chunks, scores):
        per_note.setdefault(n["id"], []).append(sc)
    if prefer_id and prefer_id in per_note:
        best_id = prefer_id
    else:
        best_id = max(per_note, key=lambda k: sum(sorted(per_note[k], reverse=True)[:3]))
    best = next(n for n in notes if n["id"] == best_id)
    ranked = sorted(((sc, c) for (n, c), sc in zip(chunks, scores) if n["id"] == best_id), reverse=True)
    ref, size = [], 0
    for sc, c in ranked:
        if size > 9000 or (ref and sc <= 0):
            break
        ref.append(c); size += len(c)
    head = texts.get(best_id, "")[:5000]
    tm = re.search(r"((?:Prof\.?\s*Dr\.?|Doç\.?\s*Dr\.?|Dr\.?\s*Öğr\.?\s*Üyesi|Uzm\.?\s*Dr\.?)\s+[A-ZÇĞİÖŞÜ][^\n,;|]{2,40})", head)
    lesson = re.sub(r"\.(pdf|pptx?|docx?)$", "", strip_copy(best["name"]), flags=re.I)
    info = {"ders": lesson, "hoca": tm.group(1).strip() if tm else "Belirtilmemiş",
            "not_dosyasi": best["name"], "not_id": best_id}
    reference = f"DERS NOTU: {best['name']}\n\n" + "\n---\n".join(ref)
    past = exam_matches(donem, modul, query)
    if past:
        reference += "\n\nGEÇMİŞ ÇIKMIŞLARDA BENZER SORULAR (modülün çıkmış PDF'lerinden):\n" + "\n---\n".join(past)
    return reference, info


def module_exams(donem: int, modul: int) -> list[dict]:
    cache = CACHE / f"exams_d{donem}_m{modul}.json"
    return json.loads(cache.read_text()) if cache.exists() else []


def exam_matches(donem: int, modul: int, query: str, k: int = 4) -> list[str]:
    """Çıkmış metinlerinde soruya en çok benzeyen parçalar (yalnızca önbellekte olanlar)."""
    qt = set(toks(query))
    if not qt:
        return []
    scored = []
    for ex in module_exams(donem, modul):
        txt = NOTES / f"{ex['id']}.txt"
        if not txt.exists():
            continue
        t = txt.read_text(errors="ignore")
        for part in re.split(r"\n(?=\s*\d{1,3}\s?[\.\)]\s)", t):
            ts = set(toks(part))
            ov = len(qt & ts) / (len(qt) ** 0.5 * max(1, len(ts)) ** 0.5)
            if ov > 0.25:
                scored.append((ov, ex["name"], part.strip()[:900]))
    scored.sort(reverse=True)
    return [f"[{n}]\n{p}" for _, n, p in scored[1:k + 1]]   # ilki büyük olasılıkla sorunun kendisi


def cmd_prepare(donem: int, modul: int):
    """Modülün ders notlarını ve çıkmışlarını önceden indirip metne çevirir (hızlı çözüm için)."""
    notes = module_notes(donem, modul)
    exams = [{"id": e["id"], "name": e["name"], "mime": S.PDF_MIME} for e in module_exams(donem, modul)]
    todo = [n for n in notes + exams if not (NOTES / f"{n['id']}.txt").exists()]
    done = 0

    def one(n):
        try:
            note_text(n["id"], n["name"], n["mime"])
        except Exception as e:  # noqa: BLE001
            log(f"hazırlanamadı {n['name']}: {e}")

    with cf.ThreadPoolExecutor(6) as ex:
        for _ in ex.map(one, todo):
            done += 1
            if done % 5 == 0 or done == len(todo):
                emit(type="prepare", done=done, total=len(todo))
    emit(type="prepared", notes=len(notes), exams=len(exams))


# ---------------------------------------------------------------------------
# İndeksleme: soru → ders notu parçası (model kullanmadan idf; belirsizse ucuz model)
# ---------------------------------------------------------------------------

TEACHER_PAT = re.compile(r"((?:Prof\.?\s*Dr\.?|Doç\.?\s*Dr\.?|Dr\.?\s*Öğr\.?\s*Üyesi|Uzm\.?\s*Dr\.?)\s+[A-ZÇĞİÖŞÜ][^\n,;|]{2,40})")


def lesson_name(note_name: str) -> str:
    import unicodedata
    n = unicodedata.normalize("NFC", re.sub(r"\.(pdf|pptx?|docx?)$", "", strip_copy(note_name), flags=re.I))
    return re.sub(r"\s+", " ", n).strip(" -_")


MULTI_MODULE = re.compile(r"final|b[uü]t|b[uü]t[uü]nleme|tüm|tum ", re.I)


def split_chunks(text: str) -> list[tuple[int, str]]:
    """Notu ~900 harflik paragraf parçalarına böler; (sayfa (1 tabanlı, bilinmiyorsa 0), metin)."""
    out = []
    pages = text.split("\f") if "\f" in text else [text]
    paged = "\f" in text
    for pi, pt in enumerate(pages):
        paras = [x.strip() for x in re.split(r"\n\s*\n", pt) if x.strip()]
        buf = ""
        for para in paras:
            buf += para + "\n"
            if len(buf) > 900:
                out.append((pi + 1 if paged else 0, buf)); buf = ""
        if buf:
            out.append((pi + 1 if paged else 0, buf))
    return out


def build_chunks(con, donem: int, modul: int) -> int:
    """Modülün ders notlarını parçalayıp chunks tablosuna yazar (not listesi değişmediyse dokunmaz)."""
    notes = module_notes(donem, modul)
    key = f"chunks_{donem}_{modul}_v2"
    want = ",".join(sorted(n["id"] for n in notes))
    got = con.execute("SELECT v FROM meta WHERE k=?", (key,)).fetchone()
    if got and got[0] == want:
        return len(notes)
    emit(type="index", stage="Ders notları parçalanıyor", done=0, total=len(notes))

    def load(n):
        try:
            t = note_text(n["id"], n["name"], n["mime"])
            # Eski önbellekte sayfa ayırıcı yok: PDF yerelde varsa yeniden çıkar (sayfa numarası için)
            pdf = FILES / f"{n['id']}.pdf"
            if ("\f" not in t or DBM.broken(t)) and pdf.exists():
                r = subprocess.run([str(PDFTEXT), str(pdf)], capture_output=True, text=True, timeout=300)
                if "\f" in r.stdout:
                    t = r.stdout
                    (NOTES / f"{n['id']}.txt").write_text(t)
            return n, t
        except Exception as e:  # noqa: BLE001
            log(f"not okunamadı {n['name']}: {e}")
            return n, ""

    con.execute("DELETE FROM chunks WHERE donem=? AND modul=?", (donem, modul))
    with cf.ThreadPoolExecutor(6) as ex:
        for i, (n, t) in enumerate(ex.map(load, notes)):
            tm = TEACHER_PAT.search(t[:5000])
            teacher = tm.group(1).strip() if tm else ""
            con.executemany(
                "INSERT INTO chunks (donem, modul, note_id, note_name, lesson, teacher, idx, page, text) VALUES (?,?,?,?,?,?,?,?,?)",
                [(donem, modul, n["id"], n["name"], lesson_name(n["name"]), teacher, k, pg, c)
                 for k, (pg, c) in enumerate(split_chunks(t))])
            emit(type="index", stage="Ders notları parçalanıyor", done=i + 1, total=len(notes))
    con.execute("INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)", (key, want))
    con.commit()
    return len(notes)


class ChunkIndex:
    """Modülün parçaları üzerinde idf ağırlıklı örtüşme puanı."""

    def __init__(self, con, donem: int, modul: int):
        import math
        # Bozuk metinli parçalar ("0sszsğsss", kopuk harfler) puanlamaya girmez
        self.rows = [r for r in DBM.rows(con, "SELECT id, note_id, idx, lesson, teacher, page, text FROM chunks WHERE donem=? AND modul=? ORDER BY note_id, idx",
                                         (donem, modul)) if not DBM.broken(r["text"])]
        self.toks = [set(toks(r["text"])) for r in self.rows]
        df: dict[str, int] = {}
        for ts in self.toks:
            for w in ts:
                df[w] = df.get(w, 0) + 1
        n = max(1, len(self.rows))
        self.idf = {w: math.log(n / c) for w, c in df.items()}

    def score(self, query: str) -> list[float]:
        qt = set(toks(query))
        return [sum(self.idf[w] for w in qt & ts) for ts in self.toks]

    def coverage(self, query: str, best: float) -> float:
        """En iyi parçanın puanı / sorunun tüm kelimelerinin idf toplamı (0–1): düşükse soru bu modülde olmayabilir."""
        import math
        tot = sum(self.idf.get(w, math.log(max(2, len(self.rows)))) for w in set(toks(query)))
        return best / tot if tot else 0.0

    def rank_notes(self, scores: list[float]) -> list[tuple[float, str]]:
        per: dict[str, list[float]] = {}
        for r, sc in zip(self.rows, scores):
            per.setdefault(r["note_id"], []).append(sc)
        return sorted(((sum(sorted(v, reverse=True)[:3]), k) for k, v in per.items()), reverse=True)

    def best_chunk(self, scores: list[float], note_id: str) -> dict | None:
        cand = [(sc, i) for i, (r, sc) in enumerate(zip(self.rows, scores)) if r["note_id"] == note_id]
        if not cand:
            return None
        return self.rows[max(cand)[1]]


CLASSIFY = """Aşağıda bir tıp fakültesi modülünün DERS LİSTESİ ve sınav soruları var. Soruların bir kısmı dönem sonu (final/bütünleme) sınavlarından olduğu için BAŞKA MODÜLLERE ait olabilir. Her sorunun bu listedeki hangi derse ait olduğunu belirle.
Araç kullanma, dosya okuma; yalnızca metin olarak yanıt ver. Her soru için TAM OLARAK bir satır yaz, başka hiçbir şey yazma:
<soru kimliği>: <ders numarası>
Soru listedeki derslerin hiçbirinin konusu değilse (başka modülün konusu) ders numarası olarak 0 yaz. Listedeki bir dersin konusuysa en olası dersi seç.

DERS LİSTESİ:
{lessons}

SORULAR:
{questions}"""


def classify_with_model(pt: dict, lessons: list[tuple[str, str]], items: list[tuple[str, str]]) -> dict[str, str]:
    """items: (qid, metin) → {qid: note_id; modül dışıysa ""}. Token tasarrufu: 50'şerli grup, soru başına ~250 harf."""
    out: dict[str, str] = {}
    ltxt = "\n".join(f"{i + 1}. {name}" for i, (_, name) in enumerate(lessons))
    for b in range(0, len(items), 50):
        batch = items[b:b + 50]
        keys = {f"S{b + i + 1}": qid for i, (qid, _) in enumerate(batch)}
        qtxt = "\n".join(f"{k}: {' '.join(t.split())[:250]}" for k, (_, t) in zip(keys, batch))
        try:
            ans = run_model(pt, CLASSIFY.format(lessons=ltxt, questions=qtxt))
        except Exception as e:  # noqa: BLE001
            log(f"sınıflandırma başarısız: {e}")
            continue
        for m in re.finditer(r"(S\d+)\s*[:\-]\s*(\d+)", ans):
            k, li = m.group(1), int(m.group(2)) - 1
            if k in keys and li == -1:
                out[keys[k]] = ""
            elif k in keys and 0 <= li < len(lessons):
                out[keys[k]] = lessons[li][0]
        emit(type="index", stage="Belirsiz sorular modele soruluyor", done=min(b + 50, len(items)), total=len(items))
    return out


def answer_from_expl(expl: str) -> str | None:
    m = re.search(r"Cevap\s*:\s*([A-E])\b", expl or "")
    return m.group(1) if m else None


def cmd_index(req: dict):
    donem, modul = int(req["donem"]), int(req["modul"])
    con = DBM.connect(CACHE)
    build_chunks(con, donem, modul)
    ci = ChunkIndex(con, donem, modul)
    if not ci.rows:
        raise RuntimeError("Ders notu parçası yok (Drive'da bu modülün notu bulunamadı)")
    now = time.time()
    # Modüle özgü sınavın sorusu "başka modül" olamaz: modelin 0 dediklerini idf ile en yakın derse bağla (model çağrısı yok)
    for r in DBM.rows(con, """SELECT q.id, q.text, q.exam_name FROM mappings m JOIN questions q ON q.id = m.qid
                             WHERE q.donem=? AND q.modul=? AND m.method='disi'""", (donem, modul)):
        if MULTI_MODULE.search(r["exam_name"] or ""):
            continue
        sc = ci.score(r["text"])
        best_s, best_n = ci.rank_notes(sc)[0]
        ch = ci.best_chunk(sc, best_n)
        if ch:
            con.execute("UPDATE mappings SET note_id=?, chunk_idx=?, lesson=?, teacher=?, score=?, method='idf', date=? WHERE qid=?",
                        (best_n, ch["idx"], ch["lesson"], ch["teacher"], best_s, now, r["id"]))
    con.commit()
    qs = []
    for ex in req.get("exams", []):
        for q in ex.get("questions", []):
            qid = f"{ex['id']}_{q['index']}"
            label = f"{q['section']} · Soru {q['number']}" if q.get("section") else f"Soru {q['number']}"
            qs.append(qid)
            con.execute("""INSERT OR REPLACE INTO questions (id, exam_id, exam_name, exam_year, donem, modul, q_index, q_number,
                           label, section, page, text, answer_key, text_hash, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                        (qid, ex["id"], ex.get("name"), ex.get("year"), donem, modul, q["index"], q["number"], label,
                         q.get("section"), q.get("page"), q["text"], answer_from_expl(q.get("explanation", "")),
                         DBM.text_hash(q["text"]), now))
    con.commit()
    if req.get("remap") == "missing":
        qs = [r["id"] for r in DBM.rows(con, "SELECT q.id FROM questions q LEFT JOIN mappings m ON m.qid = q.id WHERE q.donem=? AND q.modul=? AND m.qid IS NULL", (donem, modul))]
    elif req.get("remap"):
        qs = [r["id"] for r in DBM.rows(con, "SELECT id FROM questions WHERE donem=? AND modul=?", (donem, modul))]
    qrows = {r["id"]: r for r in DBM.rows(con, f"SELECT id, text, exam_name, text_hash FROM questions WHERE id IN ({','.join('?' * len(qs))})", qs)} if qs else {}
    texts = {k: r["text"] for k, r in qrows.items()}

    ambiguous, results, outside_idf = [], {}, set()
    for i, qid in enumerate(qs):
        sc = ci.score(texts[qid])
        ranked = ci.rank_notes(sc)
        best_s, best_n = ranked[0]
        second = ranked[1][0] if len(ranked) > 1 else 0.0
        margin = best_s / second if second > 0 else (9.0 if best_s > 0 else 0.0)
        results[qid] = (sc, best_n, best_s, margin)
        # Token tasarrufu: yalnızca gerçekten belirsiz olanlar modele gider
        multi = bool(MULTI_MODULE.search(qrows[qid]["exam_name"] or ""))
        cov = ci.coverage(texts[qid], max(sc))
        if multi and cov < 0.1 and not DBM.broken(texts[qid]):
            outside_idf.add(qid)                      # dönem sonu sınavında notla neredeyse hiç örtüşmüyor: başka modül
        elif best_s <= 0 or margin < 1.25 or DBM.broken(texts[qid]) or cov < 0.2 or (multi and (margin < 1.6 or cov < 0.3)):
            ambiguous.append(qid)
        if (i + 1) % 25 == 0 or i + 1 == len(qs):
            emit(type="index", stage="Sorular notlarla eşleniyor", done=i + 1, total=len(qs))

    if not qs:
        emit(type="indexed", questions=0, ambiguous=0, by_model=0, lessons={})
        emit(type="done")
        return
    by_model: dict[str, str] = {}
    pt = (req.get("participants") or [None])[0]
    if ambiguous and pt and req.get("use_model", True):
        lessons = [(r["note_id"], r["lesson"]) for r in DBM.rows(con, "SELECT DISTINCT note_id, lesson FROM chunks WHERE donem=? AND modul=?", (donem, modul))]
        # Aynı soru (toplu dosyalar, işaretli kopyalar) modele bir kez gider; daha önce sınıflanmışsa yeniden sorulmaz
        prev = {r["text_hash"]: (r["note_id"] or "") for r in DBM.rows(con, """SELECT q.text_hash, m.note_id FROM mappings m JOIN questions q ON q.id = m.qid
                 WHERE q.donem=? AND q.modul=? AND m.method IN ('model', 'disi')""", (donem, modul))}
        rep_of: dict[str, str] = {}
        ask = []
        for q in ambiguous:
            h = qrows[q]["text_hash"]
            if h in prev:
                by_model[q] = prev[h]
            elif h in rep_of:
                continue
            else:
                rep_of[h] = q
                ask.append((q, texts[q]))
        emit(type="index", stage="Belirsiz sorular modele soruluyor", done=0, total=len(ask))
        got = classify_with_model(pt, lessons, ask) if ask else {}
        for q in ambiguous:
            r = rep_of.get(qrows[q]["text_hash"])
            if r in got:
                by_model[q] = got[r]

    lessons_count: dict[str, int] = {}
    outside = 0
    for qid, (sc, best_n, best_s, margin) in results.items():
        note = "" if qid in outside_idf else by_model.get(qid, best_n)
        if note == "" and not MULTI_MODULE.search(qrows[qid]["exam_name"] or ""):
            note = best_n
        if note == "":
            outside += 1
            con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,NULL,NULL,NULL,NULL,?,?,'disi',?)",
                        (qid, best_s, margin, now))
            continue
        ch = ci.best_chunk(sc, note)
        if not ch:
            continue
        con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,?,?,?,?,?,?,?,?)",
                    (qid, note, ch["idx"], ch["lesson"], ch["teacher"], best_s, margin, "model" if qid in by_model else "idf", now))
        lessons_count[ch["lesson"]] = lessons_count.get(ch["lesson"], 0) + 1
    con.commit()
    emit(type="indexed", questions=len(qs), ambiguous=len(ambiguous), by_model=len(by_model), outside=outside, lessons=lessons_count)
    emit(type="done")


def mapping_for(qid: str | None) -> dict | None:
    if not qid:
        return None
    try:
        con = DBM.connect(CACHE)
        r = DBM.rows(con, "SELECT m.*, c.page, c.text AS chunk_text FROM mappings m LEFT JOIN chunks c ON c.note_id = m.note_id AND c.idx = m.chunk_idx WHERE m.qid=?", (qid,))
        return r[0] if r else None
    except Exception as e:  # noqa: BLE001
        log(f"eşleme okunamadı: {e}")
        return None


def get_reference(req: dict, query_text: str, nlm_prompt: str) -> tuple[str, dict]:
    """Birincil kaynak: NotebookLM defteri; yoksa Drive'daki ders notu."""
    if req.get("source", "notebooklm") == "notebooklm":
        emit(type="status", text="NotebookLM ders notları taranıyor…")
        res = nlm().query(notebook_id(req["notebook"]), nlm_prompt, timeout=180)
        return parse_lesson((res or {}).get("answer", ""))
    if req.get("source") == "drive":
        emit(type="status", text="Drive'daki ders notunda aranıyor…")
        prefer = req.get("note_id") or (mapping_for(req.get("qid")) or {}).get("note_id")
        return drive_reference(int(req["donem"]), int(req["modul"]), query_text, prefer)
    return "(Ders notu kaynağı bağlı değil: yalnızca genel tıp bilgisi kullanıldı)", {}


NLM_QUERY = """Aşağıdaki çıkmış soru için YALNIZCA bu not defterindeki kaynaklara (ders notları, slaytlar, çıkmışlar) dayanarak yanıt ver:

1) Sorunun konusuyla ilgili ders notlarındaki ve slaytlardaki temel bilgileri, hocanın vurguladığı noktaları ve doğru cevabı belirlemeye yarayan bilgileri madde madde özetle. Doğru cevabın hangisi olduğunu kaynaklara göre belirt.
2) Bu konu daha önce çıkmış sorularda sorulmuş mu? Hangi dosyada/yılda ve hangi kalıpla sorulduğunu yaz.
3) Yanıtının EN SONUNA tam olarak şu üç satırı ekle (köşeli parantez kullanma):
DERS: <bu konunun anlatıldığı dersin adı>
HOCA: <dersi anlatan öğretim üyesinin unvanı ve adı; kaynakta yoksa "Belirtilmemiş">
NOT_DOSYASI: <bu konunun anlatıldığı ders notu dosyasının kaynak adı>

SORU:
{question}"""

PRIORITY = """KAYNAK ÖNCELİĞİ (ZORUNLU): Aşağıdaki "KÜRSÜ / DERS NOTU REFERANSI" öğrencinin kendi fakültesinin ders notlarından ve çıkmışlarından alınmıştır ve BİRİNCİL KAYNAKTIR. Genel tıp bilgisi yalnızca tamamlayıcıdır. Çelişki varsa ders notundaki bilgiyi esas al ve bunu açıkça belirt. İnternette arama yapma, araç kullanma, dosya okuma; yalnızca metin olarak yanıt ver. Kaynakta olmayan bilgiyi kaynaktaymış gibi uydurma; notta yoksa "ders notunda geçmiyor" de."""


def build_prompt(question: str, reference: str, extra: str = "") -> str:
    return f"""{PROMPT5}

{PRIORITY}

KÜRSÜ / DERS NOTU REFERANSI (NotebookLM):
{reference}
{extra}
---
ÇÖZÜLECEK SORU:
{question}"""


def parse_lesson(text: str) -> tuple[str, dict]:
    info = {}
    for key in ("DERS", "HOCA", "NOT_DOSYASI"):
        m = re.search(rf"^\s*\**{key}\**\s*:\s*(.+)$", text, re.M)
        if m:
            info[key.lower()] = re.sub(r"\s*\[\d+(?:[,\s\-–]+\d+)*\]", "", m.group(1)).strip(" *")
    body = re.sub(r"^\s*\**(DERS|HOCA|NOT_DOSYASI)\**\s*:.*$", "", text, flags=re.M).strip()
    return body, info


def cmd_solve(req: dict):
    q, mode = req["question"], req.get("mode", "birlikte")
    pdf_note = (req.get("explanation") or "").strip()
    parts = req.get("participants") or [{"provider": "gemini", "model": GEMINI_MODEL}]

    try:
        reference, info = get_reference(req, q, NLM_QUERY.format(question=q))
    except Exception as e:  # noqa: BLE001
        reference, info = f"(Ders notuna ulaşılamadı: {e})", {}
    key, prev, fb = req.get("answer_key"), req.get("previous_answer"), req.get("feedback")
    if key and prev and key != prev:
        reference += (f"\n\nDİKKAT: PDF'teki cevap anahtarı {key}, önceki model çözümü {prev} dedi. İkisini ders notuna göre "
                      "tarafsızca değerlendir; hangisinin doğru olduğunu ve diğerinin neden yanlış olduğunu açıkça yaz. "
                      "Anahtar da hatalı olabilir (öğrenci işaretlemesi).")
    if fb:
        reference += (f"\n\nÖĞRENCİ GERİ BİLDİRİMİ: Önceki çözüm ({prev or 'cevap belirsiz'}) yanlış bulundu. Gerekçe: {fb}\n"
                      "Soruyu baştan, ders notuna dayanarak yeniden çöz; önceki cevabı körü körüne tekrarlama.")
    if pdf_note:
        reference += f"\n\nÇIKMIŞ PDF'İNDEKİ AÇIKLAMALI CEVAP (öğrenci notu; doğruluğunu ders notlarıyla kontrol et):\n{pdf_note}"
    if info:
        emit(type="lesson", lesson=info.get("ders", ""), teacher=info.get("hoca", ""),
             note_file=info.get("not_dosyasi", ""), note_id=info.get("not_id", ""))

    delta = lambda t: emit(type="delta", text=t)  # noqa: E731
    main, others = parts[0], parts[1:]

    if mode == "tekil" or not others:
        emit(type="status", text=f"{part_label(main)} çözüyor…")
        run_model(main, build_prompt(q, reference), delta)

    elif mode == "birlikte":
        # Hız için paralel: ana model hemen yazmaya başlar; ikinci görüşler aynı anda hazırlanıp sona eklenir
        emit(type="status", text=f"{part_label(main)} çözüyor · ikinci görüş: " + ", ".join(part_label(o) for o in others))
        second = SECOND_OPINION.format(question=q, reference=reference)
        with cf.ThreadPoolExecutor(len(others)) as ex:
            futs = [(o, ex.submit(run_model, o, second)) for o in others]
            run_model(main, build_prompt(q, reference), delta)
            for o, f in futs:
                if not f.done():
                    emit(type="status", text=f"{part_label(o)} ikinci görüşü tamamlıyor…")
                try:
                    v = f.result()
                    delta(f"\n\n---\n\n### İkinci Görüş — {part_label(o)}\n\n{v.strip()}\n")
                except Exception as e:  # noqa: BLE001
                    log(f"ikinci görüş alınamadı: {e}")

    else:  # ekstra: tümü paralel, eşit ağırlıklı sentez
        emit(type="status", text="Paralel analiz: " + ", ".join(part_label(p) for p in parts))
        with cf.ThreadPoolExecutor(len(parts)) as ex:
            views = list(ex.map(lambda o: (o, run_model(o, build_prompt(q, reference))), parts))
        emit(type="status", text="Analizler eşit ağırlıkla birleştiriliyor…")
        joined = "\n".join(f"\n### ANALİZ {chr(65 + i)} ({part_label(o)})\n{v}" for i, (o, v) in enumerate(views))
        extra = f"""
AŞAĞIDA AYNI SORU İÇİN {len(views)} BAĞIMSIZ ANALİZ VAR. Bunları EŞİT AĞIRLIKTA harmanlayarak tüm teknik detayları, alternatifleri ve argümanları eksiksiz içeren TEK bir 5 aşamalı yanıt yaz. Çıktıyı alt alta yapıştırma; sentezle.
{joined}

Yanıtın sonuna "### 6. Çıkma Potansiyeli Olan 2 Yeni Soru" başlığıyla, referanstaki çıkmış kalıplarına uygun, A–E şıklı ve doğru cevabı belirtilmiş 2 özgün soru ekle.
"""
        run_model(main, build_prompt(q, reference, extra), delta)

    emit(type="done")


SECOND_OPINION = """Bir tıp fakültesi çıkmış sorusu için KISA bir ikinci görüş yaz. Başka bir model ayrıntılı çözümü zaten yazıyor; sen yalnızca kontrol notu ver.

{priority}

KÜRSÜ / DERS NOTU REFERANSI:
{reference}

SORU:
{question}

Biçim (Markdown, en fazla ~12 satır):
**Doğru cevap:** <şık> — tek cümle gerekçe
- 2-4 maddede kilit ayırt edici bilgi (ders notuna dayanarak)
- Varsa dikkat edilmesi gereken tuzak / tartışmalı nokta""".replace("{priority}", PRIORITY)


CHAT_NLM = """Bir öğrenci aşağıdaki çıkmış soru üzerine ek bir soru soruyor. YALNIZCA bu not defterindeki kaynaklara dayanarak ek soruyla ilgili ders notu bilgilerini madde madde ver.

ÇIKMIŞ SORU:
{question}

EK SORU:
{message}"""


def cmd_chat(req: dict):
    q, msg = req.get("question", ""), req["message"]
    main = (req.get("participants") or [{"provider": "gemini", "model": GEMINI_MODEL}])[0]
    try:
        reference, _ = get_reference(req, q + "\n" + msg, CHAT_NLM.format(question=q, message=msg))
    except Exception as e:  # noqa: BLE001
        reference = f"(Ders notuna ulaşılamadı: {e})"
    history = "\n\n".join(f"{'ÖĞRENCİ' if h['role'] == 'user' else 'SEN'}: {h['text']}" for h in req.get("history", [])[-8:])
    prompt = f"""Sen tıp fakültesi öğrencisine çıkmış soru çalıştıran bir asistansın. Öğrenci aşağıdaki soru ve çözümü okudu, aklına takılan bir şeyi soruyor.

{PRIORITY}

KÜRSÜ / DERS NOTU REFERANSI:
{reference}

ÇIKMIŞ SORU:
{q}

ÖNCEKİ ÇÖZÜM (özet bağlam):
{(req.get("solution") or "")[:6000]}

ÖNCEKİ KONUŞMA:
{history or "(yok)"}

ÖĞRENCİNİN YENİ SORUSU:
{msg}

Türkçe, net ve odaklı yanıt ver (Markdown). Gereksiz tekrar yapma; gerekiyorsa kısa tablo kullan."""
    emit(type="status", text=f"{part_label(main)} yanıtlıyor…")
    run_model(main, prompt, lambda t: emit(type="delta", text=t))
    emit(type="done")


def cmd_summary(req: dict):
    lesson, note = req.get("lesson", ""), req.get("note_file", "")
    if req.get("source") != "notebooklm" and req.get("note_id"):
        main = (req.get("participants") or [{"provider": "gemini", "model": GEMINI_MODEL}])[0]
        emit(type="status", text="Ders notu okunuyor…")
        text = note_text(req["note_id"], note or "not.pdf", S.PDF_MIME if note.lower().endswith(".pdf") else "")
        prompt = f"""Aşağıdaki ders notunu ("{lesson}") YALNIZCA bu metne dayanarak sınava yönelik özetle; internetten bilgi ekleme, uydurma.
Biçim: Markdown. Önce 3-5 maddelik "Bu dersin özü", ardından konu başlıklarına göre high-yield maddeler, en az bir karşılaştırma tablosu ve sonunda "Hocanın vurguladıkları" bölümü.

DERS NOTU:
{text[:60000]}"""
        emit(type="summary", markdown=run_model(main, prompt))
        emit(type="done")
        return
    emit(type="status", text="NotebookLM özet çıkarıyor…")
    prompt = f"""Yalnızca bu not defterindeki kaynaklara dayanarak "{lesson}" dersinin notunu ({note}) sınava yönelik özetle.
Biçim: Markdown. Önce 3-5 maddelik "Bu dersin özü", ardından konu başlıklarına göre high-yield maddeler, en az bir karşılaştırma tablosu ve sonunda "Hocanın vurguladıkları" bölümü. Kaynak numarası ([1] gibi) yazma."""
    res = nlm().query(notebook_id(req["notebook"]), prompt, timeout=240)
    text = re.sub(r"\s*\[\d+(?:[,\s\-–]+\d+)*\]", "", (res or {}).get("answer", ""))
    emit(type="summary", markdown=text)
    emit(type="done")


def cmd_notefile(req: dict):
    name = req["name"].strip()
    if req.get("note_id"):
        cmd_download(req["note_id"], name if Path(name).suffix else name + ".pdf")
        return
    sc = drive()
    base = re.sub(r"\.(pdf|pptx?|docx?)$", "", strip_copy(name), flags=re.I)
    out = sc._run(["readonly", "search", "--name-contains", base[:80], "--json", "--max", "20"])
    items = json.loads(out) if out.strip() else []
    if not items:
        raise RuntimeError(f"Ders notu Drive'da bulunamadı: {name}")
    best = max(items, key=lambda it: (it.get("mimeType") == S.PDF_MIME,
                                      SequenceMatcher(None, S.normalize_tr(it.get("name", "")), S.normalize_tr(name)).ratio()))
    fid, fname, mime = S.resolve_shortcut(best)
    if mime != S.PDF_MIME and not fname.lower().endswith(".pdf"):
        raise RuntimeError(f"Ders notu PDF değil ({fname})")
    cmd_download(fid, fname)


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "check":
            cmd_check()
        elif cmd == "reconnect":
            cmd_reconnect(args[0])
        elif cmd == "modules":
            cmd_modules(int(args[0]))
        elif cmd == "exams":
            cmd_exams(int(args[0]), int(args[1]), "--refresh" in args)
        elif cmd == "drivels":
            cmd_drivels(args[0])
        elif cmd == "drivesearch":
            cmd_drivesearch(" ".join(args))
        elif cmd == "prepare":
            cmd_prepare(int(args[0]), int(args[1]))
        elif cmd == "create":
            cmd_create(int(args[0]), int(args[1]))
        elif cmd == "download":
            cmd_download(args[0], args[1])
        elif cmd in ("solve", "summary", "notefile", "chat", "index"):
            req = json.loads(sys.stdin.read())
            {"solve": cmd_solve, "summary": cmd_summary, "notefile": cmd_notefile, "chat": cmd_chat,
             "index": cmd_index}[cmd](req)
        else:
            raise SystemExit(f"bilinmeyen komut: {cmd}")
    except Exception as e:  # noqa: BLE001
        emit(type="error", text=str(e)[:500])
        sys.exit(1)


if __name__ == "__main__":
    main()
