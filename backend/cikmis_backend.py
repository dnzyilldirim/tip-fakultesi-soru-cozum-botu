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
import embed as E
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
    p = subprocess.Popen([sys.executable, str(script), f"d{donem}", f"m{modul}", "--reuse-existing",
                          "--title", f"D{donem} M{modul}"],   # otomatik derleme bu adla tanır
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


def cmd_nbmodules():
    """NotebookLM'de "D<dönem> M<modül>" adlı defterler → otomatik derlenecek modüller (taze liste, önbelleği de yeniler)."""
    titles = {n.title.strip(): n.id for n in nlm().list_notebooks()}
    (CACHE / "notebooks.json").write_text(json.dumps(titles, ensure_ascii=False))
    mods = sorted({(int(m.group(1)), int(m.group(2))) for t in titles
                   if (m := re.fullmatch(r"D\s*(\d)\s*M\s*(\d)", t.strip(), re.I))})
    emit(type="nbmodules", data=[list(x) for x in mods])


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
    elif service == "claude":
        claude_login()
    cmd_check()


def claude_login(timeout: int = 600):
    """`claude auth login`'i sahte terminalde çalıştırır; giriş adresini tarayıcıda açar, girişin bitmesini bekler.
    (Uygulama Terminal açmaz.)"""
    import pty
    import select
    pid, fd = pty.fork()
    if pid == 0:
        os.execv(CLAUDE, [CLAUDE, "auth", "login", "--claudeai"])
    buf, opened, t0 = "", False, time.time()
    while time.time() - t0 < timeout:
        if select.select([fd], [], [], 1)[0]:
            try:
                data = os.read(fd, 4096).decode(errors="ignore")
            except OSError:
                break
            if not data:
                break
            buf += re.sub(r"\x1b\[[0-9;?]*[A-Za-z]", "", data)
            m = re.search(r"https://[^\s'\"]+", buf)
            if m and not opened:
                subprocess.run(["open", m.group(0)])
                opened = True
                emit(type="status", text="Tarayıcıda Claude girişini tamamla…")
        if os.waitpid(pid, os.WNOHANG)[0]:
            break
    else:
        os.kill(pid, 9)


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
    prompt = prompt.replace("\x00", "")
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


def year_notes(donem: int, modul: int, year: int) -> list[dict]:
    """Belirli bir yılın (ör. 2028) ders notları, yalnızca o yıl klasöründen (yedek yıl yok). Kalıcı önbellek."""
    cache = CACHE / f"notes_d{donem}_m{modul}_{year}.json"
    if cache.exists():
        return json.loads(cache.read_text())
    import contextlib
    emit(type="status", text=f"Drive'da {year} ders notları aranıyor…")
    sc = drive()
    exts = (".pdf", ".pptx", ".ppt", ".docx", ".doc")
    try:
        with contextlib.redirect_stdout(sys.stderr):
            items, _ = S.discover_sources(sc, donem, modul, year, None, None, False, True, True, True, False)
        out = [{"id": it.file_id, "name": it.name, "mime": it.mime_type, "year": year} for it in items
               if it.category == "not" and Path(it.name).suffix.lower() in exts]
    except Exception:
        # Eski yıl düzeni: "d3 2028" → "2028 notlar" → "D3 M3 ders notları" → (alt klasörler) dosyalar
        FOLDER = "application/vnd.google-apps.folder"
        yf = dict(year_folders(sc, donem)).get(year)
        if not yf:
            raise
        top = next((f for f in sc.ls(yf["id"]) if f.get("mimeType") == FOLDER and "not" in f["name"].lower()), None)
        mod = top and next((f for f in sc.ls(top["id"]) if f.get("mimeType") == FOLDER
                            and re.search(rf"\bm\s*{modul}\b|mod[üu]l\s*{modul}\b", f["name"].lower())), None)
        if not mod:
            raise
        out, stack = [], [(mod["id"], 0)]
        while stack:
            fid, d = stack.pop()
            for f in sc.ls(fid):
                if f.get("mimeType") == FOLDER and d < 3:
                    stack.append((f["id"], d + 1))
                elif Path(f["name"]).suffix.lower() in exts:
                    out.append({"id": f["id"], "name": f["name"], "mime": f.get("mimeType", ""), "year": year})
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


def fix_mojibake(t: str) -> str:
    """Yanlış kodlanmış Drive adları: 'yÃ¶ntemler' → 'yöntemler'."""
    if "Ã" in t or "Ä" in t or "Å" in t:
        try:
            return t.encode("latin-1").decode("utf-8")
        except (UnicodeEncodeError, UnicodeDecodeError):
            return t
    return t


def lesson_name(note_name: str) -> str:
    note_name = fix_mojibake(note_name)
    import unicodedata
    n = unicodedata.normalize("NFC", re.sub(r"\.(pdf|pptx?|docx?)$", "", strip_copy(note_name), flags=re.I))
    return re.sub(r"\s+", " ", n).strip(" -_")


_MULTI = re.compile(r"final|\bbut|butunleme|\btum\b")


class _Multi:
    """Dönem sonu (çok modüllü) sınav adı mı? Türkçe büyük harf ('FİNAL', 'BÜT') için önce normalize edilir."""
    @staticmethod
    def search(name: str):
        import indexer as IX
        return _MULTI.search(IX.norm(name or ""))


MULTI_MODULE = _Multi()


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


# PDF'lerin Wingdings/Symbol madde işaretleri (U+F0B7 vb., Unicode özel kullanım alanı): yazı tipi olmadan "?" görünür
PUA = re.compile("[\ue000-\uf8ff]")


def is_ghost(full: str) -> bool:
    """Metin katmanı neredeyse boş ya da birkaç karakterin tekrarı olan (görsel/taranmış) not."""
    return len({c for c in full.lower() if c.isalpha()}) < 20 or sum(c.isalpha() for c in full) < 150


def build_chunks(con, donem: int, modul: int, notes: list | None = None, target: int | None = None, prefix: str = "") -> int:
    """Modülün ders notlarını parçalayıp chunks tablosuna yazar (not listesi değişmediyse dokunmaz).
    notes/target/prefix: eski yıl notları için (ör. 2028 notları modul=100+m, ders adı "[2028] …")."""
    notes = notes if notes is not None else module_notes(donem, modul)
    tgt = target if target is not None else modul
    key = f"chunks_{donem}_{tgt}_v2"
    want = ",".join(sorted(n["id"] for n in notes))
    got = con.execute("SELECT v FROM meta WHERE k=?", (key,)).fetchone()
    # Metni okunamayan (görsel) notlar bir kez yazı tanımayla yeniden okunur
    ocr_key = f"ocr_v1_{donem}_{tgt}"
    ghosts = [r["note_id"] for r in DBM.rows(con, "SELECT note_id, GROUP_CONCAT(text, '') t FROM chunks WHERE donem=? AND modul=? GROUP BY note_id",
                                             (donem, tgt)) if is_ghost(r["t"] or "")]
    if got and got[0] == want and not (ghosts and not con.execute("SELECT 1 FROM meta WHERE k=?", (ocr_key,)).fetchone()):
        return len(notes)
    for g in ghosts:
        (NOTES / f"{g}.txt").unlink(missing_ok=True)
    con.execute("INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)", (ocr_key, ",".join(ghosts)))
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

    con.execute("DELETE FROM chunks WHERE donem=? AND modul=?", (donem, tgt))
    with cf.ThreadPoolExecutor(6) as ex:
        for i, (n, t) in enumerate(ex.map(load, notes)):
            tm = TEACHER_PAT.search(t[:5000])
            teacher = tm.group(1).strip() if tm else ""
            con.executemany(
                "INSERT INTO chunks (donem, modul, note_id, note_name, lesson, teacher, idx, page, text) VALUES (?,?,?,?,?,?,?,?,?)",
                [(donem, tgt, n["id"], n["name"], prefix + lesson_name(n["name"]), teacher, k, pg, c)
                 for k, (pg, c) in enumerate(split_chunks(PUA.sub("•", t)))])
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
    for b in range(0, len(items), batch_n):
        batch = items[b:b + batch_n]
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
        emit(type="index", stage="Belirsiz sorular modele soruluyor", done=min(b + batch_n, len(items)), total=len(items))
    return out


def answer_from_expl(expl: str) -> str | None:
    m = re.search(r"Cevap\s*:\s*([A-E])\b", expl or "")
    return m.group(1) if m else None


CANDIDATES = """Tıp fakültesi sınav soruları ve her biri için ADAY DERS NOTLARI var. Her sorunun hangi adayın konusu olduğunu seç.
Araç kullanma, dosya okuma; yalnızca metin olarak yanıt ver. Her soru için TAM OLARAK bir satır yaz, başka hiçbir şey yazma:
<soru kimliği>: <aday numarası>
Her adayın yanında dersin alt başlıkları ve soruya en yakın iki ipucu kesit var. Kesitler dersin yalnızca küçük parçalarıdır;
kesitte tam cümle geçmese bile branş, alt başlıklar ve tıp bilginle sorunun hangi derse ait olduğunu seç.
Adaylar farklı modüllerden olabilir (D3 M1, D3 M2 …): konu hangi modülün dersindeyse onu seç, aynı branş diye başka modülün sorusunu bu modüle bağlama.
Yalnızca sorudaki ana konu/etken adayların HİÇBİRİNE ait değilse 0 yaz.

{items}"""


def rerank_call(pt: dict | None, prompt: str) -> str:
    """Aday seçimi: Gemini API (gemini-3.5-flash, tekrar denemeli) varsa önce o; hata/yoğunlukta seçili katılımcıya (ör. Opus) düşer."""
    prompt = prompt.replace("\x00", "")   # PDF/OCR metnindeki boş bayt alt süreç argümanını bozuyor
    if E.available():
        try:
            return E.generate(prompt)
        except Exception as e:  # noqa: BLE001
            log(f"Gemini API aday seçimi başarısız, yedek modele geçiliyor: {e}")
    if not pt:
        raise RuntimeError("aday seçimi için model yok")
    return run_model(pt, prompt)


_HEADS: dict[str, list[str]] = {}


def note_heads(ix, nid: str, n: int = 8) -> list[str]:
    """Notun alt başlıkları (ders rehberi): bölünmüş derslerde (Nematodlar 1/2) ayrımı kolaylaştırır."""
    if nid not in _HEADS:
        prof = E.profile("", [r["text"] for r in ix.rows if r["note_id"] == nid])
        hs = prof.split("\nBaşlıklar: ", 1)[-1].split("\nÖzet:", 1)[0]
        _HEADS[nid] = [h.strip() for h in hs.split(" | ") if h.strip()]
    return _HEADS[nid][:n]


def cand_text(ix, qw: dict, donem: int, nid: str, ci: int, lesson: str) -> str:
    """Aday satırı: ders + alt başlıklar + en iyi 2 pasaj (her biri ~320 krk)."""
    import indexer as IX
    idxs = [i for i, r in enumerate(ix.rows) if r["note_id"] == nid]
    sc = sorted(idxs, key=lambda i: -sum(qw.get(w, 0) * ix.idf.get(w, 0) for w in set(IX.toks(ix.rows[i]["text"] or ""))))
    second = next((i for i in sc if i != ci), None)
    ev = [evidence(ix, qw, ci, 320)] + ([evidence(ix, qw, second, 320)] if second is not None else [])
    hs = note_heads(ix, nid)
    return (f"D{donem} M{ix.note_mod[nid]} · {lesson}" + (f" | Başlıklar: {'; '.join(hs)}" if hs else "")
            + " | Kesitler: " + " … ".join(f'"{e}"' for e in ev if e))


def evidence(ix, qw: dict, ci: int, n: int = 200) -> str:
    """Notun en iyi parçasından soruya en çok terim paylaşan cümle(ler): pasaj-kanıtlı reranking için ~200 krk kesit."""
    import indexer as IX
    text = " ".join((ix.rows[ci].get("text") or "").split())
    sents = re.split(r"(?<=[.!?;:])\s+|\s+[•▪·-]\s+", text) or [text]
    best = max(range(len(sents)), key=lambda i: sum(qw.get(w, 0) for w in set(IX.toks(sents[i]))), default=0)
    out = sents[best]
    if len(out) < n and best + 1 < len(sents):
        out += " " + sents[best + 1]
    return out[:n]


def pick_with_model(pt: dict, items: list[tuple[str, str, list[str]]], maxlen: int = 450, batch_n: int = 30) -> dict[str, int]:
    """items: (qid, metin, aday adları) → {qid: seçilen aday sırası (0 tabanlı) | -1 hiçbiri}. 50'şerli, kısa metin."""
    out: dict[str, int] = {}
    for b in range(0, len(items), batch_n):
        batch = items[b:b + batch_n]
        keys = {f"S{b + i + 1}": it for i, it in enumerate(batch)}
        body = "\n\n".join(f"{k}: {' '.join(t.split())[:maxlen]}\n" + "\n".join(f"  {j + 1}) {c}" for j, c in enumerate(cands))
                            for k, (_, t, cands) in keys.items())
        try:
            ans = rerank_call(pt, CANDIDATES.format(items=body))
        except Exception as e:  # noqa: BLE001
            log(f"aday seçimi başarısız: {e}")
            continue
        for m in re.finditer(r"(S\d+)\s*[:\-]\s*(\d+)", ans):
            k, j = m.group(1), int(m.group(2)) - 1
            if k in keys and -1 <= j < len(keys[k][2]):
                out[keys[k][0]] = j
        emit(type="index", stage="Belirsiz sorular modele soruluyor", done=min(b + batch_n, len(items)), total=len(items))
    return out


FROM_LIST = """Tıp fakültesi modül sınavı soruları ve bu modülün DERS LİSTESİ var. Her soru hangi dersin konusu? Tıp bilgine ve ders adlarına göre seç.
Araç kullanma, dosya okuma; yalnızca metin olarak yanıt ver. Her soru için TAM OLARAK bir satır yaz, başka hiçbir şey yazma:
<soru kimliği>: <ders numarası>
Hiçbir derse uymuyorsa 0 yaz.

DERS LİSTESİ:
{lessons}

SORULAR:
{items}"""


def pick_from_list(pt: dict, items: list[tuple[str, str]], lessons: list[str], maxlen: int = 700, batch_n: int = 40) -> dict[str, int]:
    """items: (qid, metin); lessons: modülün tüm dersleri → {qid: ders sırası (0 tabanlı) | -1 hiçbiri}.
    Ders listesi çağrı başına bir kez gider (aday listesinden ucuz ve tavanı yok)."""
    out: dict[str, int] = {}
    les = "\n".join(f"{j + 1}) {l}" for j, l in enumerate(lessons))
    for b in range(0, len(items), batch_n):
        batch = items[b:b + batch_n]
        keys = {f"S{b + i + 1}": it for i, it in enumerate(batch)}
        body = "\n\n".join(f"{k}: {' '.join(t.split())[:maxlen]}" for k, (_, t) in keys.items())
        try:
            ans = run_model(pt, FROM_LIST.format(lessons=les, items=body))
        except Exception as e:  # noqa: BLE001
            log(f"ders seçimi başarısız: {e}")
            continue
        for m in re.finditer(r"(S\d+)\s*[:\-]\s*(\d+)", ans):
            k, j = m.group(1), int(m.group(2)) - 1
            if k in keys and -1 <= j < len(lessons):
                out[keys[k][0]] = j
        emit(type="index", stage="Dersler modele soruluyor", done=min(b + batch_n, len(items)), total=len(items))
    return out


# Eşleme eşikleri (tests/eval_index.py ile altın veride ayarlandı)
def hybrid_index(con, ix, rows):
    """Gemini API anahtarı varsa parça vektörlerini tamamlar ve anlamsal indeksi döndürür; yoksa None (Faz 1)."""
    if not E.available():
        return None
    try:
        E.ensure_vecs(con, rows, lambda d, t: emit(type="index", stage="Notlar anlamsal indeksleniyor", done=d, total=t))
        vx = E.VecIndex(con, ix)
        return vx if vx.ok else None
    except Exception as e:  # noqa: BLE001
        log(f"anlamsal indeks atlandı: {e}")
        return None


def query_vecs(con, texts: dict[str, str]) -> dict[str, list[float]]:
    """Soru vektörleri (q_vecs önbelleği, metin özetine göre)."""
    con.execute("CREATE TABLE IF NOT EXISTS q_vecs (h TEXT PRIMARY KEY, vec BLOB)")
    hs = {q: DBM.text_hash(t or "") for q, t in texts.items()}
    got = {r[0]: E.unpack(r[1]) for r in con.execute("SELECT h, vec FROM q_vecs")}
    todo = sorted({h for h in hs.values() if h not in got})
    by_h = {hs[q]: texts[q] for q in texts}
    try:
        for b in range(0, len(todo), 100):
            part = todo[b:b + 100]
            vs = E.embed_texts([by_h[h][:2000] for h in part], task="RETRIEVAL_QUERY")
            con.executemany("INSERT OR REPLACE INTO q_vecs VALUES (?,?)", [(h, E.pack(v)) for h, v in zip(part, vs)])
            con.commit()
            got.update(zip(part, vs))
    except Exception as e:  # noqa: BLE001
        log(f"soru vektörleri eksik: {e}")
    return {q: got[h] for q, h in hs.items() if h in got}


def dedup_note_rows(rows: list[dict]) -> list[dict]:
    """Karakteri karakterine aynı kopya notları tekilleştirir (puanı bölüp marjı 1,00'e düşürüyorlar); daha uzun adlı olan kalır."""
    import hashlib
    by: dict[str, list[dict]] = {}
    for r in rows:
        by.setdefault(r["note_id"], []).append(r)
    keep: dict[str, str] = {}
    ghosts = []
    for nid, rs in by.items():
        full = "".join(x["text"] or "" for x in sorted(rs, key=lambda x: x["idx"]))
        # Hayalet (görsel/taranmış) PDF: metin katmanı neredeyse boş ya da birkaç karakterin tekrarı → indekse gürültü katar
        if is_ghost(full):
            ghosts.append(rs[0]["lesson"])
            continue
        h = hashlib.sha1(full.encode()).hexdigest()
        if h not in keep or len(rs[0]["lesson"] or "") > len(by[keep[h]][0]["lesson"] or ""):
            keep[h] = nid
    ok = set(keep.values())
    if ghosts:
        log(f"metni okunamayan (görsel) {len(ghosts)} not indeks dışı: {', '.join(g[:40] for g in ghosts[:5])}")
    return [r for r in rows if r["note_id"] in ok]


IX_PARAMS = dict(k1=1.6, b=0.6, opt_w=1.0, second_w=0.35, own_bias=0.85, title_w=2.0, nb_w=0.3)
NOTE_MISSING = 0.7        # modül sınavında: modülün en iyi notu, dönemdeki en iyi notun bu oranından düşükse "notta yok"
MOD_MARGIN_ASK = 1.4      # dönem sonu sorusunda iki modülün puanı bu orandan yakınsa modele sor
LESSON_MARGIN_ASK = 1.55  # modül içinde iki dersin puanı bu orandan yakınsa aday olur…
LESSON_ASK_MAX = 250      # …ama token için yalnızca en belirsiz 250 benzersiz soru modele gider (~5 kısa çağrı)
MOD_ASK_MAX = 250         # dönem sonu sorularında da en belirsiz 250 benzersiz soru (~5 kısa çağrı)


def cmd_index(req: dict):
    import indexer as IX
    donem, modul = int(req["donem"]), int(req["modul"])
    con = DBM.connect(CACHE)
    # Dönemin tüm modüllerinin notları: soru başka modülünse bunu notlarla anlamak için (model gerekmez)
    mods = sorted({int(m) for m in req.get("modules") or []} | {modul})
    for m in mods:
        try:
            build_chunks(con, donem, m)
        except Exception as e:  # noqa: BLE001
            log(f"M{m} notları hazırlanamadı: {e}")
    for r in DBM.rows(con, "SELECT DISTINCT lesson FROM chunks WHERE lesson LIKE '%Ã%' OR lesson LIKE '%Ä%' OR lesson LIKE '%Å%'"):
        con.execute("UPDATE chunks SET lesson=? WHERE lesson=?", (fix_mojibake(r["lesson"]), r["lesson"]))
    con.commit()
    rows = [r for r in DBM.rows(con, "SELECT note_id, idx, modul, lesson, teacher, page, text FROM chunks WHERE donem=? AND modul < 100", (donem,))
            if not DBM.broken(r["text"])]
    if not any(r["modul"] == modul for r in rows):
        raise RuntimeError("Ders notu parçası yok (Drive'da bu modülün notu bulunamadı)")
    rows = dedup_note_rows([dict(r) for r in rows])
    ix = IX.DonemIndex(rows, k1=IX_PARAMS["k1"], b=IX_PARAMS["b"])
    lesson_of = {r["note_id"]: r["lesson"] for r in rows}
    vx = hybrid_index(con, ix, rows)
    now = time.time()
    qs = []
    for ex in req.get("exams", []):
        for q in ex.get("questions", []):
            qid = f"{ex['id']}_{q['index']}"
            label = f"{q['section']} · Soru {q['number']}" if q.get("section") else f"Soru {q['number']}"
            qs.append(qid)
            con.execute("""INSERT OR REPLACE INTO questions (id, exam_id, exam_name, exam_year, donem, modul, q_index, q_number,
                           label, section, page, text, answer_key, text_hash, updated, multi) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
                        (qid, ex["id"], ex.get("name"), ex.get("year"), donem, modul, q["index"], q["number"], label,
                         q.get("section"), q.get("page"), q["text"], answer_from_expl(q.get("explanation", "")),
                         DBM.text_hash(q["text"]), now, int(DBM.is_multi(ex.get("name")))))
    con.commit()
    if req.get("remap") == "missing":
        qs = [r["id"] for r in DBM.rows(con, "SELECT q.id FROM questions q LEFT JOIN mappings m ON m.qid = q.id WHERE q.donem=? AND q.modul=? AND m.qid IS NULL", (donem, modul))]
    elif req.get("remap") == "multi_redo":
        # Dönem sonu (final/büt) sorularında modelsiz ve "model" kararları yeniden kurulur (opus/gemini korunur)
        qs = [r["id"] for r in DBM.rows(con, """SELECT q.id FROM questions q LEFT JOIN mappings m ON m.qid = q.id
                                               WHERE q.donem=? AND q.modul=? AND COALESCE(q.multi, 0) = 1
                                                 AND (m.method IS NULL OR m.method NOT IN ('opus', 'gemini'))""", (donem, modul))]
    elif req.get("remap") == "keep_model":
        # Modelin verdiği kararlar korunur (yeniden token harcanmaz); geri kalanı modelsiz yeniden kurulur
        qs = [r["id"] for r in DBM.rows(con, """SELECT q.id FROM questions q LEFT JOIN mappings m ON m.qid = q.id
                                               WHERE q.donem=? AND q.modul=? AND (m.method IS NULL OR m.method NOT IN ('model', 'opus', 'gemini'))""", (donem, modul))]
    elif req.get("remap"):
        qs = [r["id"] for r in DBM.rows(con, "SELECT id FROM questions WHERE donem=? AND modul=?", (donem, modul))]
    if not qs:
        build_groups(con, donem, modul)
        emit(type="indexed", questions=0, ambiguous=0, by_model=0, outside=0, lessons={})
        emit(type="done")
        return
    qrows = {r["id"]: r for r in DBM.rows(con, f"SELECT id, text, exam_name, text_hash FROM questions WHERE id IN ({','.join('?' * len(qs))})", qs)}
    base_of: dict[str, tuple[list, set | None]] = {}   # Faz 2: belirsiz soruların BM25 listesi (sonradan RRF ile yeniden sıralanır)

    # 1) Modelsiz karar: modül (dönem sonu sınavlarında) + modül içindeki en iyi ders ve paragraf
    decided: dict[str, dict] = {}
    ask: list[tuple[str, str, list[str]]] = []
    ask_opts: dict[str, list[tuple[str, int | None]]] = {}   # qid → [(note_id, chunk_idx)] aday sırasıyla
    ask_margin: dict[str, tuple[float, bool]] = {}   # (fark oranı, dönem sonu mu): en belirsizler önce
    for i, qid in enumerate(qs):
        text = qrows[qid]["text"]
        multi = bool(MULTI_MODULE.search(qrows[qid]["exam_name"] or ""))
        qw = ix.query_weights(text, IX_PARAMS["opt_w"])
        ranked = ix.rank_notes(ix.chunk_scores(qw), IX_PARAMS["second_w"], qw, IX_PARAMS["title_w"], IX_PARAMS["nb_w"])
        mod_best: dict[int, tuple[float, str, int]] = {}
        for s_, nid, ci_ in ranked:
            mod_best.setdefault(ix.note_mod[nid], (s_, nid, ci_))
        inmod = [x for x in ranked if ix.note_mod[x[1]] == modul]
        if not ranked:
            decided[qid] = {"method": "disi" if multi else "yok"}
            continue
        pm = max(mod_best, key=lambda m: mod_best[m][0])
        ms = sorted((v[0] for v in mod_best.values()), reverse=True)
        mod_margin = ms[0] / ms[1] if len(ms) > 1 and ms[1] > 0 else 9.0
        if modul in mod_best and pm != modul and mod_best[modul][0] >= IX_PARAMS["own_bias"] * mod_best[pm][0]:
            pm = modul
        broken = DBM.broken(text)
        lmargin = inmod[0][0] / inmod[1][0] if len(inmod) > 1 and inmod[1][0] > 0 else 9.0
        if multi and (mod_margin < MOD_MARGIN_ASK or broken):
            # Aday: en iyi 4 not (farklı modüllerden olabilir)
            cands = ranked[:8]
        elif multi and pm != modul:
            s_, nid, ci_ = mod_best[pm]
            decided[qid] = {"method": "disi", "lesson": f"D{donem} M{pm} · {lesson_of[nid]}", "score": s_, "margin": mod_margin}
            continue
        elif not multi and inmod and inmod[0][0] < NOTE_MISSING * ranked[0][0] and not broken:
            # Konu bu modülün notlarında yok (başka modülün notu çok daha iyi uyuyor): zorla en yakın nota bağlama
            s_, nid, ci_ = ranked[0]
            decided[qid] = {"method": "yok", "lesson": f"D{donem} M{ix.note_mod[nid]} · {lesson_of[nid]}", "score": inmod[0][0], "margin": lmargin}
            continue
        elif inmod and (lmargin < LESSON_MARGIN_ASK or broken):
            # Dönem sonu sorusunda modül de belirsiz olabilir: yarı bu modülden, yarı diğer modüllerden aday
            # (İstek 11: yalnızca modül içi aday verilince modül dışı soruların 9/20'si zorla bir M3 dersine bağlanıyordu)
            cands = (inmod[:4] + [x for x in ranked if ix.note_mod[x[1]] != modul][:4]) if multi else inmod[:6]
        elif inmod:
            s_, nid, ci_ = inmod[0]
            decided[qid] = {"method": "idf", "note_id": nid, "chunk": ix.rows[ci_], "score": s_, "margin": lmargin}
            continue
        else:
            decided[qid] = {"method": "yok"}
            continue
        if vx:
            base_of[qid] = (ranked, None) if len(cands) == 8 else (inmod, {modul})
        ask_opts[qid] = [(nid, ci_) for _, nid, ci_ in cands]
        ask.append((qid, text, [cand_text(ix, qw, donem, nid, ci_, lesson_of[nid]) for _, nid, ci_ in cands]))
        ask_margin[qid] = (mod_margin if multi else lmargin, multi)
        # model yoksa ilk aday geçerli
        s_, nid, ci_ = cands[0]
        decided[qid] = ({"method": "disi", "lesson": f"D{donem} M{ix.note_mod[nid]} · {lesson_of[nid]}", "score": s_, "margin": mod_margin}
                        if ix.note_mod[nid] != modul else
                        {"method": "idf", "note_id": nid, "chunk": ix.rows[ci_], "score": s_, "margin": lmargin})
        if (i + 1) % 50 == 0 or i + 1 == len(qs):
            emit(type="index", stage="Sorular notlarla eşleniyor", done=i + 1, total=len(qs))

    # Faz 2: belirsiz sorularda adaylar BM25 + ders profili embedding (RRF) ile yeniden seçilir
    if vx and base_of:
        emit(type="index", stage="Belirsiz sorular anlamsal aranıyor", done=0, total=len(base_of))
        qv = query_vecs(con, {q: qrows[q]["text"] for q in base_of})
        for i_, (qid, (base, mods)) in enumerate(base_of.items()):
            if qid not in qv:
                continue
            fused = E.rrf(base, vx.rank_notes(qv[qid], mods))[:len(ask_opts[qid])]
            ask_opts[qid] = [(nid, ci_) for _, nid, ci_ in fused]
            qw = ix.query_weights(qrows[qid]["text"], IX_PARAMS["opt_w"])
            for k_, it in enumerate(ask):
                if it[0] == qid:
                    ask[k_] = (qid, it[1], [cand_text(ix, qw, donem, nid, ci_, lesson_of[nid]) for _, nid, ci_ in fused])
                    break
            # Modelsiz varsayılan BM25'in ilk adayı kalır (ölçüm: hibrit top-1 %65,9 < BM25 %71,6; hibrit top-6 kapsama %94,6 > %90,9)

    # 2) Yalnızca belirsizler modele (aday listesiyle, kısa); aynı soru bir kez
    pt = (req.get("participants") or [None])[0]
    by_model = 0
    if ask and pt and req.get("use_model", True):
        rep_of: dict[str, str] = {}
        uniq = []
        used = {True: 0, False: 0}
        for it in sorted(ask, key=lambda it: ask_margin[it[0]][0]):
            kind = ask_margin[it[0]][1]
            if qrows[it[0]]["text_hash"] not in rep_of:
                if used[kind] >= int(req.get("ask_max") or (MOD_ASK_MAX if kind else LESSON_ASK_MAX)):
                    continue
                used[kind] += 1
            h = qrows[it[0]]["text_hash"]
            if h not in rep_of:
                rep_of[h] = it[0]
                uniq.append(it)
        emit(type="index", stage="Belirsiz sorular modele soruluyor", done=0, total=len(uniq))
        picks = pick_with_model(pt, uniq)
        for qid in ask_opts:
            j = picks.get(rep_of.get(qrows[qid]["text_hash"], ""))
            if j is None:
                continue
            by_model += 1
            if j < 0:
                multi = bool(MULTI_MODULE.search(qrows[qid]["exam_name"] or ""))
                if multi:
                    decided[qid] = {"method": "disi", "lesson": None, "score": 0.0, "margin": 0.0}
                continue   # modüle özgü sınavda "hiçbiri" → modelsiz karar kalır
            nid, ci_ = ask_opts[qid][j]
            if ix.note_mod[nid] != modul:
                decided[qid] = {"method": "disi", "lesson": f"D{donem} M{ix.note_mod[nid]} · {lesson_of[nid]}", "score": 0.0, "margin": 0.0}
            else:
                decided[qid] = {"method": "model", "note_id": nid, "chunk": ix.rows[ci_], "score": 0.0, "margin": 0.0}

    # 3) Yaz
    lessons_count: dict[str, int] = {}
    outside = 0
    for qid, d in decided.items():
        if d["method"] in ("disi", "yok"):
            outside += d["method"] == "disi"
            con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,NULL,NULL,?,NULL,?,?,?,?)",
                        (qid, d.get("lesson"), d.get("score", 0.0), d.get("margin", 0.0), d["method"], now))
            continue
        ch = d["chunk"]
        con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,?,?,?,?,?,?,?,?)",
                    (qid, d["note_id"], ch["idx"], ch["lesson"], ch["teacher"], d["score"], d["margin"], d["method"], now))
        lessons_count[ch["lesson"]] = lessons_count.get(ch["lesson"], 0) + 1
    con.execute("INSERT OR REPLACE INTO meta (k, v) VALUES (?, ?)", (f"index_v7_{donem}_{modul}", str(now)))
    con.commit()
    build_groups(con, donem, modul)
    emit(type="indexed", questions=len(qs), ambiguous=len(ask), by_model=by_model, outside=outside, lessons=lessons_count)
    emit(type="done")


def split_stem(text: str) -> tuple[str, str]:
    parts = re.split(r"\n\s*(?=[A-Ea-e]\s*[\)\.\-]\s)", text, maxsplit=1)
    return parts[0], (parts[1] if len(parts) > 1 else "")


def build_groups(con, donem: int, modul: int, same_t: float = 0.55, sim_t: float = 0.25, rare_frac: float = 0.03) -> dict:
    """Yıllar arası tekrar eden (ayni) ve benzer (benzer) soruları gruplar; model kullanmaz.
    ayni: kök+şık kelimeleri çok örtüşüyor (şıklar karışık da olsa). benzer: kök kelimeleri örtüşüyor ve aynı ders."""
    rows = DBM.rows(con, """SELECT q.id, q.text, q.text_hash, m.note_id FROM questions q LEFT JOIN mappings m ON m.qid = q.id
                           WHERE q.donem=? AND q.modul=? AND COALESCE(q.multi, 0) = 0""", (donem, modul))
    # Toplu dosyalarda aynı soru çok kez geçer: kelime sıklığı (df) tekil metinler üzerinden sayılır
    full, stem = [], []
    for r in rows:
        st, opts = split_stem(r["text"])
        stem.append(set(toks(st)))
        full.append(set(toks(st)) | set(toks(opts)))
    rep: dict[str, int] = {}
    for i, r in enumerate(rows):
        rep.setdefault(r["text_hash"] or f"_{i}", i)
    uniq = sorted(rep.values())
    df: dict[str, int] = {}
    for i in uniq:
        for w in full[i]:
            df[w] = df.get(w, 0) + 1
    import math
    n = max(1, len(uniq))
    idf = {w: math.log(n / c) for w, c in df.items()}

    def wj(a, b):   # idf ağırlıklı Jaccard
        inter = sum(idf[w] for w in a & b)
        uni = sum(idf[w] for w in a | b)
        return inter / uni if uni else 0.0

    parent = list(range(len(rows)))
    sparent = list(range(len(rows)))

    def find(p, i):
        while p[i] != i:
            p[i] = p[p[i]]
            i = p[i]
        return i
    # Aday çiftler: ortak nadir kelime içerenler (hepsini karşılaştırmamak için)
    post: dict[str, list[int]] = {}
    rare = max(12, int(n * rare_frac))
    for i in uniq:
        for w in full[i]:
            if df[w] <= rare:
                post.setdefault(w, []).append(i)
    # Aynı metnin kopyaları doğrudan "ayni"
    for i, r in enumerate(rows):
        j = rep.get(r["text_hash"] or f"_{i}", i)
        if j != i:
            parent[find(parent, i)] = find(parent, j)
    seen = set()
    for lst in post.values():
        for a in range(len(lst)):
            for b in range(a + 1, len(lst)):
                i, j = lst[a], lst[b]
                if (i, j) in seen:
                    continue
                seen.add((i, j))
                if rows[i]["text_hash"] == rows[j]["text_hash"] or wj(full[i], full[j]) >= same_t:
                    parent[find(parent, i)] = find(parent, j)
                elif wj(stem[i], stem[j]) >= sim_t and rows[i]["note_id"] and rows[i]["note_id"] == rows[j]["note_id"]:
                    sparent[find(sparent, i)] = find(sparent, j)
    groups: dict[tuple, list[int]] = {}
    for i in range(len(rows)):
        groups.setdefault(("ayni", find(parent, i)), []).append(i)
    # benzer: aynı soru grupları da benzerdir (tekrar edenler + aynı kavram)
    for i in range(len(rows)):
        sparent[find(sparent, i)] = find(sparent, find(parent, i))
    for i in range(len(rows)):
        groups.setdefault(("benzer", find(sparent, i)), []).append(i)
    con.execute(f"DELETE FROM qgroups WHERE qid IN (SELECT id FROM questions WHERE donem=? AND modul=?)", (donem, modul))
    out = {"ayni": 0, "benzer": 0}
    for (kind, root), members in groups.items():
        if len(members) < 2:
            continue
        gid = f"{kind}:{rows[root]['id']}"
        out[kind] += 1
        con.executemany("INSERT OR REPLACE INTO qgroups (qid, gid, kind) VALUES (?,?,?)", [(rows[i]["id"], gid, kind) for i in members])
    con.commit()
    return out


def remap_prepare(con, donem: int, modul: int, redo: bool = False, keep=("opus", "gemini"), lesson_mod: int | None = None,
                  only: set | None = None, multi: bool = False):
    """Modül sınavı sorularını tekrar grubuna göre toplar. → (ix, todo grupları, temsilci soru listesi, dersler, ders→not)"""
    import indexer as IX
    lm0 = lesson_mod if lesson_mod is not None else modul
    rows = [dict(r) for r in con.execute("SELECT note_id, idx, modul, lesson, teacher, page, text FROM chunks WHERE donem=? AND (modul < 100 OR modul = ?)", (donem, lm0))]
    rows = dedup_note_rows([{**r, "lesson": fix_mojibake(r["lesson"] or "")} for r in rows])
    ix = IX.DonemIndex(rows, k1=IX_PARAMS["k1"], b=IX_PARAMS["b"])
    qs = con.execute("""SELECT q.id, q.text, q.exam_name, q.exam_year, COALESCE(g.gid, q.text_hash, q.id) AS uq, m.method
                        FROM questions q LEFT JOIN qgroups g ON g.qid = q.id AND g.kind = 'ayni' LEFT JOIN mappings m ON m.qid = q.id
                        WHERE q.donem = ? AND q.modul = ? AND COALESCE(q.multi, 0) = ?""", (donem, modul, int(multi))).fetchall()
    groups: dict[str, list] = {}
    for q in qs:
        groups.setdefault(q[4], []).append(q)
    if only:
        todo = {k: v for k, v in groups.items() if all(x[5] in only for x in v)}
    else:
        todo = {k: v for k, v in groups.items() if redo or any(x[5] not in keep for x in v)}
    lm = lesson_mod if lesson_mod is not None else modul
    lessons = sorted({r["lesson"] for r in rows if r["modul"] == lm})
    notes_of: dict[str, list[str]] = {}
    for r in rows:
        if r["modul"] == lm and r["note_id"] not in notes_of.get(r["lesson"], []):
            notes_of.setdefault(r["lesson"], []).append(r["note_id"])
    reps = [(k, max(v, key=lambda x: len(x[1] or ""))[1] or "") for k, v in todo.items()]
    return ix, todo, reps, lessons, notes_of


def remap_apply(con, ix, todo: dict, picks: dict[str, int], lessons: list[str], notes_of: dict, method: str) -> tuple[int, int]:
    """picks: {grup: ders sırası | -1 hiçbiri}. Grubun her sorusu o derse (en uygun paragrafla) ya da 'yok'a yazılır."""
    now, n_ok, n_none = time.time(), 0, 0
    for k, v in todo.items():
        j = picks.get(k)
        if j is None:
            continue
        for q in v:
            if j < 0:
                con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,NULL,NULL,NULL,NULL,0,0,'yok',?)",
                            (q[0], now))
                continue
            cands = notes_of.get(lessons[j], [])
            sc = ix.chunk_scores(ix.query_weights(q[1] or "", IX_PARAMS["opt_w"]))
            best = max(((s_, i) for i, s_ in sc.items() if ix.rows[i]["note_id"] in cands), default=None)
            if best is None:
                best = (0.0, next(i for i, r in enumerate(ix.rows) if r["note_id"] in cands))
            ch = ix.rows[best[1]]
            con.execute("INSERT OR REPLACE INTO mappings (qid, note_id, chunk_idx, lesson, teacher, score, margin, method, date) VALUES (?,?,?,?,?,?,9,?,?)",
                        (q[0], ch["note_id"], ch["idx"], ch["lesson"], ch["teacher"], best[0], method, now))
        n_ok += j >= 0
        n_none += j < 0
    con.commit()
    return n_ok, n_none


def cmd_remap_opus(req: dict):
    """Modül sınavı sorularını tüm ders listesinden modele seçtirir (seçici eşleme; altın veride %90).
    Tekrar grubu başına bir soru sorulur, kopyalar aynı dersi alır. Model "hiçbiri" derse: yok. Final/büt'e dokunmaz."""
    donem, modul = int(req["donem"]), int(req["modul"])
    pt = (req.get("participants") or [{"provider": "claude", "model": "opus", "effort": "low"}])[0]
    con = DBM.connect(CACHE)
    ix, todo, reps, lessons, notes_of = remap_prepare(con, donem, modul, req.get("redo", False))
    emit(type="status", text=f"M{modul}: {len(reps)} benzersiz soru modele soruluyor ({len(lessons)} ders)")
    picks = pick_from_list(pt, reps, lessons, maxlen=int(req.get("maxlen", 600)), batch_n=int(req.get("batch", 60)))
    n_ok, n_none = remap_apply(con, ix, todo, picks, lessons, notes_of, "opus" if pt.get("provider") == "claude" else "gemini")
    build_groups(con, donem, modul)
    emit(type="remap", modul=modul, asked=len(reps), answered=len(picks), lessons=n_ok, none=n_none)
    emit(type="done")

def cmd_old_notes(req: dict):
    """Güncel notlarda karşılığı olmayan ("yok") modül sınavı soruları için eski yıl (ör. 2028) notlarından ders seçtirir.
    Eski notlar modul=100+m ile tutulur (dönem indeksine, ders listesine girmez); soru alan eski dersler "[2028] …" adıyla görünür."""
    donem, modul, year = int(req["donem"]), int(req["modul"]), int(req.get("year", 2028))
    pt = (req.get("participants") or [{"provider": "claude", "model": "opus", "effort": "low"}])[0]
    con = DBM.connect(CACHE)
    notes = year_notes(donem, modul, year)
    emit(type="status", text=f"{year}: {len(notes)} not")
    build_chunks(con, donem, modul, notes=notes, target=100 + modul, prefix=f"[{year}] ")
    ix, todo, reps, lessons, notes_of = remap_prepare(con, donem, modul, lesson_mod=100 + modul, only={"yok"})
    emit(type="status", text=f"{len(reps)} soru, {len(lessons)} eski ders modele soruluyor")
    picks = pick_from_list(pt, reps, lessons, maxlen=600, batch_n=60)
    ok, none = remap_apply(con, ix, todo, {k: v for k, v in picks.items() if v >= 0}, lessons, notes_of,
                           "opus" if pt.get("provider") == "claude" else "gemini")
    build_groups(con, donem, modul)
    emit(type="old_notes", notes=len(notes), asked=len(reps), mapped=ok, none=sum(1 for v in picks.values() if v < 0))
    emit(type="done")


def cmd_pipeline(req: dict):
    """Drive bağlanıp sorular indekslendikten sonra otomatik çalışan model aşamaları (modül başına, soru sayısı değişince):
    1) modül sınavı sorularını tüm ders listesinden modele seçtir (opus/gemini kararları korunur),
    2) hâlâ karşılıksız ("yok") kalanlar için bir önceki kohortun (ör. 2028) notlarına bak,
    3) tekrar gruplarını yeniden kur."""
    donem, modul = int(req["donem"]), int(req["modul"])
    pt = (req.get("participants") or [{"provider": "claude", "model": "opus", "effort": "low"}])[0]
    method = "opus" if pt.get("provider") == "claude" else "gemini"
    con = DBM.connect(CACHE)
    emit(type="index", stage="Dersler modele soruluyor", done=0, total=1)
    ix, todo, reps, lessons, notes_of = remap_prepare(con, donem, modul)
    if reps:
        picks = pick_from_list(pt, reps, lessons, maxlen=600, batch_n=60)
        remap_apply(con, ix, todo, picks, lessons, notes_of, method)
    old = 0
    try:
        ys = [y for y, _ in year_folders(drive(), donem)]
        for year in ys[2:3]:   # birincil + yedek kohorttan sonraki ilk yıl
            notes = year_notes(donem, modul, year)
            if not notes:
                continue
            emit(type="index", stage=f"{year} notları hazırlanıyor", done=0, total=1)
            build_chunks(con, donem, modul, notes=notes, target=100 + modul, prefix=f"[{year}] ")
            ix2, todo2, reps2, lessons2, notes2 = remap_prepare(con, donem, modul, lesson_mod=100 + modul, only={"yok"})
            if reps2 and lessons2:
                picks2 = pick_from_list(pt, reps2, lessons2, maxlen=600, batch_n=60)
                old, _ = remap_apply(con, ix2, todo2, {k: v for k, v in picks2.items() if v >= 0}, lessons2, notes2, method)
    except Exception as e:  # noqa: BLE001
        log(f"eski yıl notları atlandı: {e}")
    build_groups(con, donem, modul)
    try:
        cmd_fix_options({**req, "_inner": True})
        cmd_model_keys({**req, "_inner": True})
    except Exception as e:  # noqa: BLE001
        log(f"şık bölme atlandı: {e}")
    emit(type="pipeline", asked=len(reps), old=old)
    emit(type="done")


SPLIT_OPTS = """Aşağıdaki tıp sınavı sorularının metni PDF'ten bozuk çıktı; kök ile şıkları ayır. Metni DEĞİŞTİRME, yeniden yazma,
yalnızca böl (satır sonu/boşluk düzeltmesi serbest). Şık harfleri metinde kaybolmuşsa sırayla A, B, C, D, E ver.
Gerçekten şık yoksa (açık uçlu, görselli) "siklar": {{}} yaz.
Çıktı yalnızca JSON dizi: [{{"id": "S1", "kok": "…", "siklar": {{"A": "…", "B": "…"}}}}]

{items}"""


def cmd_fix_options(req: dict):
    """Şıkları kuralla ayrılamayan (< 4 şık) sayım kümesindeki soruları modele böldürür → qopts tablosu (uygulama önce buna bakar)."""
    import study as ST
    donem, modul = int(req["donem"]), int(req["modul"])
    pt = (req.get("participants") or [None])[0]
    con = DBM.connect(CACHE)
    con.execute("CREATE TABLE IF NOT EXISTS qopts (qid TEXT PRIMARY KEY, stem TEXT, opts TEXT)")
    done = {r[0] for r in con.execute("SELECT qid FROM qopts")}
    rows = [r for r in con.execute("SELECT DISTINCT q.id, q.text FROM solid s JOIN questions q ON q.id = s.qid WHERE s.donem=? AND s.modul=?",
                                   (donem, modul)).fetchall() if r[0] not in done and len(ST.options(r[1])[1]) < 4]
    fixed = 0
    for b in range(0, len(rows), 20):
        part = rows[b:b + 20]
        keys = {f"S{i + 1}": r[0] for i, r in enumerate(part)}
        body = "\n\n".join(f"{k}: {(r[1] or '')[:1500]}" for k, r in zip(keys, part))
        try:
            raw = rerank_call(pt, SPLIT_OPTS.format(items=body))
            m = re.search(r"\[.*\]", raw, re.S)
            items = json.loads(m.group(0)) if m else []
        except Exception as e:  # noqa: BLE001
            log(f"şık bölme başarısız: {e}")
            continue
        for it in items:
            qid, opts = keys.get(str(it.get("id"))), it.get("siklar") or {}
            if qid and isinstance(opts, dict):
                ok = {k.upper(): str(v).strip() for k, v in opts.items() if k.upper() in "ABCDE" and str(v).strip()}
                con.execute("INSERT OR REPLACE INTO qopts VALUES (?,?,?)", (qid, str(it.get("kok", "")).strip(), json.dumps(ok, ensure_ascii=False)))
                fixed += len(ok) >= 3
        con.commit()
        emit(type="index", stage="Şıklar ayrıştırılıyor", done=min(b + 20, len(rows)), total=len(rows))
    emit(type="fix_options", asked=len(rows), fixed=fixed)
    if not req.get("_inner"):
        emit(type="done")


MODEL_KEYS = """Tıp fakültesi sınav soruları. Her sorunun doğru şıkkını tıp bilginle seç. Araç kullanma.
Her soru için TAM OLARAK bir satır yaz, başka hiçbir şey yazma:
<soru kimliği>: <harf>
Emin olamıyorsan yine en olası şıkkı yaz.

{items}"""


def cmd_model_keys(req: dict):
    """Anahtarı (PDF/özgün) ve 5 aşamalı çözümü olmayan sayım kümesi sorularına model cevabı (key_src='model').
    Öncelik uygulamada: 5 aşamalı çözüm → PDF/özgün anahtar → model cevabı."""
    import study as ST
    donem, modul = int(req["donem"]), int(req["modul"])
    pt = (req.get("participants") or [None])[0]
    con = DBM.connect(CACHE)
    try:
        con.execute("ALTER TABLE questions ADD COLUMN key_src TEXT")
    except Exception:  # noqa: BLE001
        pass
    rows = con.execute("""SELECT q.id, q.text, q.text_hash FROM questions q
                          WHERE q.id IN (SELECT qid FROM solid WHERE donem=? AND modul=?) AND COALESCE(q.answer_key, '') = ''
                            AND NOT EXISTS (SELECT 1 FROM solutions s WHERE s.qid = q.id AND COALESCE(s.answer, '') <> '')""",
                       (donem, modul)).fetchall()
    seen, uniq = set(), []
    for r in rows:
        if r[2] not in seen:
            seen.add(r[2])
            uniq.append(r)
    got = 0
    for b in range(0, len(uniq), 20):
        part = uniq[b:b + 20]
        keys = {f"S{i + 1}": r for i, r in enumerate(part)}
        body = "\n\n".join(f"{k}: {' '.join((r[1] or '').split())[:1200]}" for k, r in keys.items())
        try:
            ans = rerank_call(pt, MODEL_KEYS.format(items=body))
        except Exception as e:  # noqa: BLE001
            log(f"model cevabı alınamadı: {e}")
            continue
        for m in re.finditer(r"(S\d+)\s*[:\-]\s*([A-Ea-e])\b", ans):
            r = keys.get(m.group(1))
            if r:
                got += con.execute("""UPDATE questions SET answer_key=?, key_src='model'
                                      WHERE COALESCE(answer_key, '') = '' AND (id=? OR text_hash=?)""",
                                   (m.group(2).upper(), r[0], r[2])).rowcount
        con.commit()
        emit(type="index", stage="Model cevapları", done=min(b + 20, len(uniq)), total=len(uniq))
    emit(type="model_keys", asked=len(uniq), set=got)
    if not req.get("_inner"):
        emit(type="done")


def cmd_groups(donem: int, modul: int):
    con = DBM.connect(CACHE)
    emit(type="groups", **build_groups(con, donem, modul))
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


# ---------------------------------------------------------------------------
# Ders öğrenme (19–24): modelsiz işler study.py'de; model yalnızca kullanıcı düğmeye basınca
# ---------------------------------------------------------------------------

CARD_NLM = """"{lesson}" dersi için YALNIZCA bu not defterindeki kaynaklara (ders notları, slaytlar, çıkmışlar) dayanarak yanıt ver:
1) Dersin ana konuları ve temel mekanizmaları, madde madde (hocanın slaytlarındaki sıra ve terimlerle).
2) Hocanın özellikle vurguladığı noktalar, sayısal değerler, sınıflamalar ve karşılaştırmalar (tablo varsa aynen aktar).
3) Aşağıdaki çıkmış sorularda hangi bilgiler soruluyor; her biri için doğru cevabı destekleyen not bilgisi.
ÇIKMIŞ SORULAR:
{questions}"""

CARD5 = """Sen tıp fakültesi komite hazırlığında uzman bir eğitimcisin. Aşağıdaki DERS için, öğrencinin çözüm ekranında kullandığı 5 aşamalı tekniğin ders düzeyine uyarlanmış hâliyle bir DERS KARTI yaz.
Selamlaşma ya da giriş cümlesi yazma; doğrudan "### 1." başlığıyla başla. Markdown. Kısa, yoğun, sınav odaklı (en fazla ~1 sayfa).

### 1. Dersin Özü ve Temel Mekanizmalar
- 4-6 madde: dersin omurgası, hücresel/biyokimyasal/fizyopatolojik mekanizmalar.
### 2. Sınav Mantığı (Hocanın Vurguları ve Çeldiriciler)
- Hocanın altını çizdiği noktalar; sık karıştırılan kavram çiftleri ve sorularda çeldirici olarak kullanılan şıklar.
### 3. Çıkmış Soru Frekansı ve Kalıplar
- Bu dersten son yıllarda kaç soru geldiği (aşağıdaki listeye göre), hangi 2-4 kalıpla soruldu; banko derecesi (Kesin Banko / Yüksek / Orta).
### 4. Çalışma Önceliği ve Tetikleyici Kelimeler
- Önerilen çalışma süresi; soruyu 20-30 saniyede çözdüren anahtar kelimeler ve eşleştirmeler (ok ile: kelime → cevap).
### 5. %80 Başarı Odaklı Hızlı Özet (High-Yield)
- Mutlaka bir Markdown karşılaştırma tablosu ya da oklu akış şeması.
- Sonunda 1-2 maddelik "Sınavın Altın Kuralı".

BİÇİM (iyi örnek kartlardan çıkarılan kurallar):
- Anahtar terim, sayı ve cevapları **kalın** yaz; alt öğeleri iç içe madde yap; her madde tek bilgi.
- Sayısal değerleri (doz, yüzde, eşik, oran) notta geçtiği gibi koru.
- Karıştırılan çiftleri "A ↔ B", tetikleyicileri "ipucu → **cevap**", mekanizmaları "X → Y → Z" biçiminde yaz.
- Bölüm 2'de klasik çeldiriciyi soru kalıbıyla ver ("Hangisi … değildir?" → cevap).
- Bölüm 3'teki sayıyı aşağıdaki SAYIM satırından al, kendin sayma; kalıpları numaralı yaz.
- Bölüm 5 tablosu 3-5 sütunlu, en çok soru üreten sınıflamayı kapsasın; tablodan sonra tek satır oklu akış.

YANLIŞ EŞLEME: Listedeki bir soru bu dersin konusu değilse kartta onu kullanma, sayıma katma; kartın EN SONUNA tek satır ekle:
<!--KAYDIR: #3=Doğru dersin adı; #7=Doğru dersin adı-->
(Ders adlarını AYNI MODÜLÜN DERSLERİ listesinden aynen seç; emin değilsen yazma. Hepsi bu dersse satırı hiç yazma.)

{priority}

DERS: {lesson}

KÜRSÜ / DERS NOTU REFERANSI (NotebookLM):
{reference}

AYNI MODÜLÜN DERSLERİ:
{lessons}

SAYIM: {stats}

BU DERSTEN ÇIKMIŞ SORULAR (2026-2029, aynı soru bir kez; doğru cevap biliniyorsa yanında):
{questions}"""


def lesson_card_prompt(con, req: dict, ST) -> str:
    """Ders kartı istemi: NotebookLM (yoksa Drive notu) referansı + dersin çıkmışları → 5 aşamalı ders kartı."""
    d, nid, lesson = int(req.get("donem", 3)), req.get("note_id"), req.get("lesson", "")
    ctx = ST.Ctx(con, d)
    qs = ctx.questions(nid)
    lines = []
    for i, q in enumerate(qs[:30], 1):
        stem, opts = ST.options(q["text"])
        ans = f" → Doğru: {q['key']}) {opts.get(q['key'], '')}" if q["key"] and q["key"] in opts else ""
        lines.append(f"- #{i} [{q['year']}] {stem[:220]}" + (" | " + " ".join(f"{k}) {v[:40]}" for k, v in opts.items()) if opts else "") + ans)
    qtext = "\n".join(lines) or "(bu derse eşlenmiş çıkmış soru yok)"
    try:
        reference, _ = get_reference({**req, "note_id": nid}, lesson, CARD_NLM.format(lesson=lesson, questions=qtext[:6000]))
    except Exception as e:  # noqa: BLE001
        log(f"NotebookLM referansı alınamadı: {e}")
        reference = ""
    if not reference.strip():
        reference = "\n".join(ctx.clean(nid, t) for _, _, t in ctx.chunks.get(nid, []))[:40000]
    yrs = DBM.rows(con, "SELECT uq, COUNT(DISTINCT exam_year) n, GROUP_CONCAT(DISTINCT exam_year) y FROM solid WHERE note_id=? GROUP BY uq", (nid,))
    allyrs = sorted({y for r in yrs for y in (r["y"] or "").split(",") if y})
    stats = (f"{len(yrs)} benzersiz soru; yıllar: {', '.join(allyrs) or '-'}; "
             f"{sum(1 for r in yrs if r['n'] > 1)} tanesi birden çok yılda çıktı")
    return CARD5.format(priority=PRIORITY, lesson=lesson, reference=reference[:40000], questions=qtext,
                        stats=stats, lessons="\n".join(f"- {x}" for x in module_lessons(con, nid)) or "-")


def module_lessons(con, nid: str) -> list[str]:
    """Notun modülündeki güncel ders adları (eski yıl notları dâhil değil)."""
    r = DBM.rows(con, "SELECT donem, modul FROM chunks WHERE note_id=? LIMIT 1", (nid,))
    if not r:
        return []
    d, m = r[0]["donem"], r[0]["modul"] % 100
    return [x["lesson"] for x in DBM.rows(con, "SELECT DISTINCT lesson FROM chunks WHERE donem=? AND modul=? ORDER BY lesson", (d, m))]


def apply_card_moves(con, ST, req: dict, md: str) -> tuple[str, int]:
    """Kartın sonundaki <!--KAYDIR: #n=Ders--> satırına göre yanlış eşlenmiş soruları doğru derse taşır.
    Kart metninden satırı siler. → (temiz kart, taşınan soru sayısı)"""
    m = re.search(r"<!--\s*KAYDIR:(.*?)-->", md, re.S)
    if not m:
        return md, 0
    clean = (md[:m.start()] + md[m.end():]).rstrip()
    nid = req.get("note_id")
    qs = ST.Ctx(con, int(req.get("donem", 3))).questions(nid)[:30]
    r = DBM.rows(con, "SELECT donem, modul FROM chunks WHERE note_id=? LIMIT 1", (nid,))
    if not r:
        return clean, 0
    d, mo = r[0]["donem"], r[0]["modul"] % 100
    notes = {x["lesson"]: x["note_id"] for x in DBM.rows(con, "SELECT lesson, MIN(note_id) note_id FROM chunks WHERE donem=? AND modul=? GROUP BY lesson", (d, mo))}
    norm = lambda t: re.sub(r"[^a-z0-9çğıöşü]+", " ", (t or "").lower()).split()
    moved = 0
    for no, name in re.findall(r"#(\d+)\s*=\s*([^;]+)", m.group(1)):
        i = int(no) - 1
        if not (0 <= i < len(qs)):
            continue
        want = set(norm(name))
        best = max(notes, key=lambda L: len(want & set(norm(L))) / max(1, len(want)), default=None)
        if not best or len(want & set(norm(best))) / max(1, len(want)) < 0.6 or notes[best] == nid:
            continue
        qids = [x["qid"] for x in DBM.rows(con, "SELECT qid FROM solid WHERE note_id=? AND uq=?", (nid, qs[i]["uq"]))]
        for q in qids:
            con.execute("UPDATE mappings SET note_id=?, lesson=?, chunk_idx=0, method='opus', date=? WHERE qid=?",
                        (notes[best], best, time.time(), q))
        moved += len(qids) and 1
    con.commit()
    return clean, moved


CARDS_AI = """Tıp fakültesi öğrencisi için "{lesson}" dersinden BOŞLUK DOLDURMA bilgi kartları yaz. Yalnızca aşağıdaki NOT PARAGRAFLARINA dayan.
Kurallar:
- {n} kart. Her kart tek bir sınav bilgisini sorar; boşluk "____" ile gösterilir, cevap 1-4 kelime.
- Boşluğa dersin başlık kelimesini ya da paragrafta zaten geçen genel terimi koyma; ayırt edici bilgiyi koy: ilaç/etken adı, mekanizma, sayısal değer (birimiyle), sınıflama, ilk tercih, tanı yöntemi, karakteristik bulgu.
- Önce ÇIKMIŞ SORULARDA sorulan bilgileri karta çevir, sonra notta vurgulanan diğer bilgileri.
- Çıkmış sorunun metnini ya da şıklarını karta kopyalama; bilgiyi kendi cümlenle, notun terimleriyle yaz.
- Ön yüz tek cümle (en çok ~25 kelime) ve bağlamı yeterli olsun (cevap tahmin edilebilir değil, ama tek doğru cevabı olsun).
Çıktı: yalnızca JSON dizi, başka hiçbir şey yazma:
[{{"on": "… ____ …", "arka": "cevap", "p": <paragraf numarası>}}]

ÇIKMIŞ SORULAR (doğru cevap biliniyorsa yanında):
{questions}

NOT PARAGRAFLARI:
{paras}"""


def card_complete(md: str) -> bool:
    """5 başlığın hepsi var ve ret/kesilme metni yok."""
    return all(f"### {i}" in md for i in range(1, 6)) and not re.search(r"(?i)güvenlik filtresi|yarıda kesildi|tamamlayamıyorum|can't help|cannot help", md)


def card_with_fallback(main: dict, prompt: str) -> str:
    """Ders kartı: önce seçili model (Opus). Yanıt reddedilir/yarım kalırsa (ör. variola gibi konularda güvenlik filtresi)
    aynı istem Gemini API'ye, o da olmazsa Hydrogen'e gider."""
    out = ""
    try:
        out = run_model(main, prompt)
    except Exception as e:  # noqa: BLE001
        log(f"ders kartı birincil model hatası: {e}")
    if card_complete(out):
        return out
    emit(type="status", text="Kart tamamlanamadı, başka modelle yeniden yazılıyor…")
    for alt in (None, {"provider": "gemini", "model": "gemini-4-hydrogen", "effort": "low"}):
        try:
            o2 = E.generate(prompt) if alt is None else run_model(alt, prompt)
        except Exception as e:  # noqa: BLE001
            log(f"ders kartı yedeği başarısız: {e}")
            continue
        if card_complete(o2):
            return o2
        out = o2 if len(o2) > len(out) else out
    return out


def make_cards_ai(con, ST, req: dict) -> dict:
    """Model ile boşluk doldurma kartları (Gemini API flash → yedek katılımcı). Tekrara girmemiş modelsiz kartların yerini alır."""
    from collections import Counter
    d, nid, lesson = int(req.get("donem", 3)), req.get("note_id"), req.get("lesson", "")
    ctx = ST.Ctx(con, d)
    qs = ctx.questions(nid)
    heat = Counter(q["chunk"] for q in qs)
    chunks = sorted(ctx.chunks.get(nid, []), key=lambda c: (-heat.get(c[0], 0), c[0]))
    paras, size = [], 0
    for idx, _, text in chunks:
        t = " ".join(ctx.clean(nid, text).split())
        if len(t) < 80:
            continue
        paras.append(f"[{idx}] {t[:1400]}")
        size += len(paras[-1])
        if size > 14000:
            break
    lines = []
    for q in qs[:25]:
        stem, opts = ST.options(q["text"])
        ans = f" → {opts.get(q['key'], '')}" if q["key"] and q["key"] in opts else ""
        lines.append(f"- {stem[:200]}{ans}")
    n = int(req.get("limit", 20))
    prompt = CARDS_AI.format(lesson=lesson, n=n, questions="\n".join(lines) or "(yok)", paras="\n\n".join(paras))
    pt = (req.get("participants") or [None])[0]
    raw = rerank_call(pt, prompt)
    m = re.search(r"\[.*\]", raw, re.S)
    items = json.loads(m.group(0)) if m else []
    valid_idx = {c[0] for c in chunks}
    now = time.time()
    rows = []
    for it in items:
        on, arka = str(it.get("on", "")).strip(), str(it.get("arka", "")).strip()
        if "____" not in on or not arka or len(arka.split()) > 6 or arka.lower() in on.lower():
            continue
        p = it.get("p") if it.get("p") in valid_idx else None
        rows.append((nid, lesson, p, "ai", on, arka, 1, now, now))
    if rows:
        # Hiç tekrar edilmemiş modelsiz kartlar (kutu 1, ileri tarihli değil) yerini model kartlarına bırakır
        con.execute("DELETE FROM cards WHERE note_id=? AND kind='cloze' AND box=1", (nid,))
        have = {r[0] for r in con.execute("SELECT front FROM cards WHERE note_id=?", (nid,))}
        rows = [r for r in rows if r[4] not in have]
        con.executemany("INSERT INTO cards (note_id, lesson, chunk_id, kind, front, back, box, due, date) VALUES (?,?,?,?,?,?,?,?,?)", rows)
        con.commit()
    return dict(added=len(rows))


def cmd_study(req: dict):
    import study as ST
    con = DBM.connect(CACHE)
    op, d = req["op"], int(req.get("donem", 3))
    nid = req.get("note_id")
    if op == "card":
        emit(type="card", data=ST.card(con, d, nid))
    elif op == "make_cards":
        emit(type="cards", **ST.make_cards(con, d, nid, int(req.get("limit", 40))))
    elif op == "card_from_gap":
        emit(type="status", text="Kart yazılıyor…")
        prompt = f"""Tıp öğrencisinin açık uçlu cevabı değerlendirildi. Değerlendirmede EKSİK/YANLIŞ çıkan bilgileri 1-3 boşluk doldurma kartına çevir.
Her kart tek bilgi; boşluk "____", cevap 1-4 kelime. Yalnızca JSON dizi yaz: [{{"on": "… ____ …", "arka": "cevap"}}]
DERS: {req.get('lesson', '')}
SORU: {req.get('question', '')}
BEKLENEN: {req.get('expected', '')}
ÖĞRENCİ CEVABI: {req.get('answer', '')}
DEĞERLENDİRME: {req.get('review', '')[:3000]}"""
        raw = rerank_call((req.get("participants") or [None])[0], prompt)
        m = re.search(r"\[.*\]", raw, re.S)
        items = json.loads(m.group(0)) if m else []
        now = time.time()
        rows = [(nid, req.get("lesson", ""), None, "ai", str(x.get("on", "")).strip(), str(x.get("arka", "")).strip(), 1, now, now)
                for x in items if "____" in str(x.get("on", "")) and str(x.get("arka", "")).strip()]
        con.executemany("INSERT INTO cards (note_id, lesson, chunk_id, kind, front, back, box, due, date) VALUES (?,?,?,?,?,?,?,?,?)", rows)
        con.commit()
        emit(type="cards", added=len(rows))
    elif op == "make_cards_ai":
        emit(type="status", text="Model kartları yazıyor…")
        emit(type="cards", **make_cards_ai(con, ST, req))
    elif op == "quiz":
        emit(type="quiz", items=ST.quiz(con, d, nid))
    elif op == "grade":
        emit(type="grade", **ST.grade(con, d, nid, int(req["idx"]), req.get("answer", ""), req.get("terms") or []))
    elif op == "paragraph":
        emit(type="paragraph", **ST.paragraph(con, d, nid, int(req["idx"])))
    elif op == "links":
        emit(type="links", items=ST.links(con, d, int(req.get("modul", 0)), nid))
    elif op in ("card_ai", "explain", "grade_ai"):
        main = (req.get("participants") or [{"provider": "gemini", "model": GEMINI_MODEL}])[0]
        emit(type="status", text="Model çalışıyor…")
        if op == "card_ai":
            prompt = lesson_card_prompt(con, req, ST)
        elif op == "explain":
            prompt = f"""Tıp fakültesi öğrencisi ders notunda ("{req.get('lesson', '')}") şu paragrafı okuyor. {('Sorusu: ' + req['ask']) if req.get('ask') else 'Paragrafı sade Türkçeyle açıkla, mekanizmayı adım adım anlat, sınavda nasıl sorulabileceğini 1-2 cümleyle söyle.'}
Önce paragrafın kendisine dayan; genel bilgi eklersen "(not dışı)" diye belirt. Kısa tut (en fazla 12 satır), Markdown.

PARAGRAF:
{req.get('text', '')[:4000]}"""
        else:
            prompt = f"""Öğrencinin açık uçlu cevabını ders notu paragrafına göre değerlendir. 0-100 puan ver, eksik/yanlış noktaları madde madde yaz, doğru kısa cevabı 2-3 cümleyle ver. Yalnızca paragrafa dayan. Markdown, kısa.
SORU: {req.get('question', '')}
BEKLENEN (çıkmış doğru şık ya da paragraf özü): {req.get('expected', '')}
ÖĞRENCİ CEVABI: {req.get('answer', '')}
PARAGRAF:
{req.get('text', '')[:4000]}"""
        # Ders kartı Opus (kalite); açıklama ve değerlendirme önce Gemini API (ücretsiz, hızlı), olmazsa seçili model
        if op == "card_ai":
            out = card_with_fallback(main, prompt)
        else:
            out = rerank_call(main, prompt)
        if op == "card_ai":
            out, moved = apply_card_moves(con, ST, req, out)
            if moved:
                emit(type="status", text=f"{moved} soru doğru derse taşındı")
        emit(type="markdown", markdown=out)
    emit(type="done")


def main():
    cmd, args = sys.argv[1], sys.argv[2:]
    try:
        if cmd == "check":
            cmd_check()
        elif cmd == "reconnect":
            cmd_reconnect(args[0])
        elif cmd == "nbmodules":
            cmd_nbmodules()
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
        elif cmd == "groups":
            cmd_groups(int(args[0]), int(args[1]))
        elif cmd == "download":
            cmd_download(args[0], args[1])
        elif cmd == "study":
            cmd_study(json.loads(sys.stdin.read()))
        elif cmd in ("solve", "summary", "notefile", "chat", "index", "remap_opus", "old_notes", "pipeline", "fix_options", "model_keys"):
            req = json.loads(sys.stdin.read())
            {"solve": cmd_solve, "summary": cmd_summary, "notefile": cmd_notefile, "chat": cmd_chat,
             "index": cmd_index, "remap_opus": cmd_remap_opus, "old_notes": cmd_old_notes, "pipeline": cmd_pipeline, "fix_options": cmd_fix_options, "model_keys": cmd_model_keys}[cmd](req)
        else:
            raise SystemExit(f"bilinmeyen komut: {cmd}")
    except Exception as e:  # noqa: BLE001
        emit(type="error", text=str(e)[:500])
        sys.exit(1)


if __name__ == "__main__":
    main()
