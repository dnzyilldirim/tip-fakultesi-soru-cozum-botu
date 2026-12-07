#!/usr/bin/env python3
"""Google Drive -> NotebookLM Otomatik Modül Aktarım Aracı.

Belirtilen dönem ve modüle ait tüm ders notlarını, slayt/yansıları,
laboratuvar notlarını ve çıkmış soruları Google Drive'dan otomatik olarak
keşfeder; NotebookLM hesabında "D<Dönem> M<Modül>" (örn. "D3 M4")
formatında bir not defteri oluşturarak (veya güncelleyerek) kaynakları aktarır.
"""

from __future__ import annotations

import argparse
from collections import deque
import csv
from dataclasses import asdict, dataclass, field
from datetime import datetime, timezone
from difflib import SequenceMatcher
import glob
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from typing import Any
import unicodedata
import xml.etree.ElementTree as ET
import zipfile


# ---------------------------------------------------------------------------
# Sabitler ve MIME Türleri
# ---------------------------------------------------------------------------

FOLDER_MIME = "application/vnd.google-apps.folder"
SHORTCUT_MIME = "application/vnd.google-apps.shortcut"
GDOC_MIME = "application/vnd.google-apps.document"
GSLIDES_MIME = "application/vnd.google-apps.presentation"
GSHEETS_MIME = "application/vnd.google-apps.spreadsheet"
PDF_MIME = "application/pdf"
PPTX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
PPSX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.slideshow"
PPT_MIME = "application/vnd.ms-powerpoint"
DOCX_MIME = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
DOC_MIME = "application/msword"

DIRECT_DRIVE_MIMES = {
    PDF_MIME,
    GDOC_MIME,
    GSLIDES_MIME,
}

TEXT_EXTRACT_MIMES = {
    PPTX_MIME,
    PPSX_MIME,
    PPT_MIME,
    DOCX_MIME,
    DOC_MIME,
    "text/plain",
    "text/markdown",
}

SKIP_EXTENSIONS = {
    ".mp3", ".m4a", ".wav", ".ogg", ".aac", ".flac", ".wma",
    ".mp4", ".mov", ".mkv", ".avi", ".webm",
    ".zip", ".rar", ".7z", ".tar", ".gz",
    ".xlsm", ".xlsx", ".xls", ".csv", ".tsv",
    ".url", ".webloc", ".lnk", ".ds_store",
    ".jpg", ".jpeg", ".png", ".gif", ".heic", ".webp", ".bmp",
}

TEXT_EXTRACT_EXTENSIONS = {".pptx", ".ppsx", ".ppt", ".docx", ".doc", ".txt", ".md"}

CATEGORY_PRIORITY = {
    "cikmis": 0,
    "not": 1,
    "lab": 2,
    "slayt": 3,
}

CATEGORY_LABELS = {
    "cikmis": "Çıkmış",
    "not": "Not",
    "lab": "Lab",
    "slayt": "Slayt",
}


# ---------------------------------------------------------------------------
# Yardımcı Fonksiyonlar
# ---------------------------------------------------------------------------


def normalize_tr(text: str) -> str:
    """Türkçe büyük/küçük harf ve NFD/NFC farklarını normalize eder."""
    if not text:
        return ""
    text = text.replace("İ", "i").replace("I", "i").replace("ı", "i")
    nfkd = unicodedata.normalize("NFKD", text)
    stripped = "".join(ch for ch in nfkd if unicodedata.category(ch) != "Mn")
    return re.sub(r"\s+", " ", stripped).strip().lower()


def natural_sort_key(text: str) -> list[Any]:
    """Sayısal sıraya uygun doğal sıralama anahtarı üretir (s1, s2, ..., s10)."""
    norm = normalize_tr(text)
    parts = re.split(r"(\d+)", norm)
    return [int(p) if p.isdigit() else p for p in parts]


def extract_drive_id_from_input(raw: str) -> str:
    """Ham Drive ID'sini veya Drive klasör URL'sini temiz ID'ye çevirir."""
    match = re.search(r"/folders/([a-zA-Z0-9_-]+)", raw)
    if match:
        return match.group(1)
    match = re.search(r"/d/([a-zA-Z0-9_-]+)", raw)
    if match:
        return match.group(1)
    return raw.strip()


def infer_mime_from_name(name: str, current_mime: str = "") -> str:
    """Eksik veya genel MIME türlerini dosya uzantısından tamamlar."""
    if current_mime and current_mime != "application/octet-stream":
        return current_mime
    ext = Path(name).suffix.lower()
    mapping = {
        ".pdf": PDF_MIME,
        ".pptx": PPTX_MIME,
        ".ppsx": PPSX_MIME,
        ".ppt": PPT_MIME,
        ".docx": DOCX_MIME,
        ".doc": DOC_MIME,
        ".txt": "text/plain",
        ".md": "text/markdown",
        ".gdoc": GDOC_MIME,
        ".gslides": GSLIDES_MIME,
        ".gsheet": GSHEETS_MIME,
    }
    return mapping.get(ext, current_mime)


def parse_target_spec(
    tokens: list[str],
    donem: int | None,
    modul: int | None,
) -> tuple[int | None, int | None]:
    """'d3 m4', 'D3M4', 'Dönem 3 Modül 4' gibi serbest girişleri ayrıştırır."""
    if donem is not None and modul is not None:
        return donem, modul

    if tokens:
        joined = normalize_tr(" ".join(tokens))
        m = re.search(r"(?:donem|d)\s*(\d+)\s*(?:modul|m)[-\s_]*(\d+)", joined)
        if m:
            return donem or int(m.group(1)), modul or int(m.group(2))

        m_only = re.search(r"(?:modul|m)[-\s_]*(\d+)", joined)
        d_only = re.search(r"(?:donem|d)[-\s_]*(\d+)", joined)
        if m_only:
            parsed_d = donem or (int(d_only.group(1)) if d_only else None)
            return parsed_d, modul or int(m_only.group(1))

        m_nums = re.match(r"^(\d+)\s+(\d+)$", joined)
        if m_nums:
            return donem or int(m_nums.group(1)), modul or int(m_nums.group(2))

    return donem, modul


def has_kontrol_et_command(tokens: list[str]) -> bool:
    """Pozisyonel argümanlarda 'kontrol et' / 'kontrol-et' ifadesini algılar."""
    if not tokens:
        return False
    joined = normalize_tr(" ".join(tokens))
    return bool(re.search(r"\bkontrol\s*[-_]?\s*et\b", joined))


@dataclass
class LessonEntry:
    branch: str
    seq: str
    topic: str
    status: str
    is_lab: bool
    uploaded_in_sheet: bool
    key: str

    @property
    def label(self) -> str:
        seq_part = f" {self.seq}" if self.seq else ""
        return f"{self.branch}{seq_part} — {self.topic}".strip(" —")


@dataclass
class DriveItem:
    file_id: str
    name: str
    mime_type: str
    parent_id: str = ""
    rel_path: list[str] = field(default_factory=list)
    category: str = "not"
    display_title: str = ""
    import_method: str = "drive_direct"  # drive_direct | text_extract
    local_path: str | None = None
    owners: list[str] = field(default_factory=list)
    source_year: int | None = None
    lesson_key: str = ""
    lesson_label: str = ""


# ---------------------------------------------------------------------------
# Office Metin Çıkarma Motoru (.pptx, .ppt, .docx, .doc, .txt/.md)
# ---------------------------------------------------------------------------


def _extract_ole2_stream(data: bytes, target_name: str = "PowerPoint Document") -> bytes | None:
    """Saf Python OLE2 (CFBF) okuyucu: bellekten hedeflenen akışı birleştirir."""
    if len(data) < 512 or data[:8] != b"\xD0\xCF\x11\xE0\xA1\xB1\x1A\xE1":
        return None

    sector_shift = struct.unpack_from("<H", data, 0x1E)[0]
    mini_sector_shift = struct.unpack_from("<H", data, 0x20)[0]
    if sector_shift < 7 or sector_shift > 16 or mini_sector_shift > sector_shift:
        return None

    sector_size = 1 << sector_shift
    mini_sector_size = 1 << mini_sector_shift
    first_dir_sector = struct.unpack_from("<I", data, 0x30)[0]
    mini_cutoff = struct.unpack_from("<I", data, 0x38)[0]
    first_minifat_sector = struct.unpack_from("<I", data, 0x3C)[0]
    num_minifat_sectors = struct.unpack_from("<I", data, 0x40)[0]
    first_difat_sector = struct.unpack_from("<I", data, 0x44)[0]
    num_difat_sectors = struct.unpack_from("<I", data, 0x48)[0]

    end_of_chain = 0xFFFFFFFE
    max_reg_sect = 0xFFFFFFFA

    def sector_offset(sec_id: int) -> int:
        return (sec_id + 1) * sector_size

    def read_sector(sec_id: int) -> bytes:
        off = sector_offset(sec_id)
        if off < 0 or off + sector_size > len(data):
            return b""
        return data[off : off + sector_size]

    # DIFAT -> FAT sektör ID'leri
    fat_sectors: list[int] = []
    for i in range(109):
        sid = struct.unpack_from("<I", data, 0x4C + i * 4)[0]
        if sid <= max_reg_sect:
            fat_sectors.append(sid)

    difat_sid = first_difat_sector
    visited_difat: set[int] = set()
    for _ in range(num_difat_sectors):
        if difat_sid > max_reg_sect or difat_sid in visited_difat:
            break
        visited_difat.add(difat_sid)
        sec = read_sector(difat_sid)
        if len(sec) < sector_size:
            break
        entries = (sector_size // 4) - 1
        for i in range(entries):
            sid = struct.unpack_from("<I", sec, i * 4)[0]
            if sid <= max_reg_sect:
                fat_sectors.append(sid)
        difat_sid = struct.unpack_from("<I", sec, entries * 4)[0]

    fat: list[int] = []
    for sid in fat_sectors:
        sec = read_sector(sid)
        if not sec:
            continue
        fat.extend(struct.unpack(f"<{len(sec) // 4}I", sec))

    def read_chain(start_sid: int, max_bytes: int | None = None) -> bytes:
        out = bytearray()
        sid = start_sid
        seen: set[int] = set()
        while sid <= max_reg_sect and sid < len(fat) and sid not in seen:
            seen.add(sid)
            out.extend(read_sector(sid))
            if max_bytes is not None and len(out) >= max_bytes:
                break
            sid = fat[sid]
            if sid == end_of_chain:
                break
        return bytes(out[:max_bytes]) if max_bytes is not None else bytes(out)

    dir_bytes = read_chain(first_dir_sector)
    if not dir_bytes:
        return None

    root_entry_stream = b""
    target_start = None
    target_size = 0

    for idx in range(len(dir_bytes) // 128):
        entry = dir_bytes[idx * 128 : (idx + 1) * 128]
        name_len = struct.unpack_from("<H", entry, 0x40)[0]
        obj_type = entry[0x42]
        if name_len < 2 or name_len > 64:
            continue
        raw_name = entry[: name_len - 2]
        try:
            entry_name = raw_name.decode("utf-16le", errors="ignore")
        except Exception:
            continue
        start_sid = struct.unpack_from("<I", entry, 0x74)[0]
        stream_size = struct.unpack_from("<Q", entry, 0x78)[0] & 0xFFFFFFFF

        if idx == 0 and obj_type == 5:
            root_entry_stream = read_chain(start_sid, stream_size)
        elif entry_name == target_name:
            target_start = start_sid
            target_size = stream_size
            break

    if target_start is None or target_size == 0:
        return None

    if target_size >= mini_cutoff or not root_entry_stream:
        return read_chain(target_start, target_size)

    minifat_bytes = read_chain(first_minifat_sector, num_minifat_sectors * sector_size)
    if not minifat_bytes:
        return None
    minifat = list(struct.unpack(f"<{len(minifat_bytes) // 4}I", minifat_bytes))

    out = bytearray()
    sid = target_start
    seen_mini: set[int] = set()
    while sid <= max_reg_sect and sid < len(minifat) and sid not in seen_mini:
        seen_mini.add(sid)
        off = sid * mini_sector_size
        out.extend(root_entry_stream[off : off + mini_sector_size])
        if len(out) >= target_size:
            break
        sid = minifat[sid]
        if sid == end_of_chain:
            break
    return bytes(out[:target_size])


def _clean_ppt_text_chunk(raw_text: str) -> str:
    text = raw_text.replace("\r", "\n").replace("\x0b", "\n")
    lines = [re.sub(r"\s+", " ", line).strip() for line in text.split("\n")]
    lines = [line for line in lines if line]
    return "\n".join(lines)


def _walk_ppt_records(
    buf: bytes,
    start: int,
    end: int,
    chunks: list[str],
    depth: int = 0,
) -> None:
    """MS-PPT ikili kayıtlarını özyineli gezerek TextCharsAtom / TextBytesAtom çıkarır."""
    if depth > 25:
        return
    pos = start
    while pos + 8 <= end:
        ver_inst, rec_type, rec_len = struct.unpack_from("<HHI", buf, pos)
        payload_start = pos + 8
        payload_end = payload_start + rec_len
        if payload_end > end:
            break

        rec_ver = ver_inst & 0x000F
        if rec_type == 0x03EE and chunks and not chunks[-1].startswith("=== Slayt"):
            chunks.append("=== Slayt ===")

        if rec_ver == 0x000F:
            _walk_ppt_records(buf, payload_start, payload_end, chunks, depth + 1)
        elif rec_type == 0x0FA0:  # TextCharsAtom (UTF-16LE)
            decoded = buf[payload_start:payload_end].decode("utf-16le", errors="ignore")
            cleaned = _clean_ppt_text_chunk(decoded)
            if cleaned:
                chunks.append(cleaned)
        elif rec_type == 0x0FA8:  # TextBytesAtom (single-byte, Türkçe için cp1254)
            raw_bytes = buf[payload_start:payload_end]
            try:
                decoded = raw_bytes.decode("cp1254")
            except UnicodeDecodeError:
                decoded = raw_bytes.decode("latin-1", errors="ignore")
            cleaned = _clean_ppt_text_chunk(decoded)
            if cleaned:
                chunks.append(cleaned)

        pos = payload_end


def extract_ppt_text(file_path: Path) -> str:
    """Eski ikili .ppt dosyasından Türkçe uyumlu slayt metinlerini çıkarır."""
    data = file_path.read_bytes()
    stream = _extract_ole2_stream(data, "PowerPoint Document")
    buf = stream if stream else data
    chunks: list[str] = []
    _walk_ppt_records(buf, 0, len(buf), chunks)

    # Ardışık tekrarları, şablon yer tutucularını ve gürültü parçaları temizle
    master_placeholders = {
        "asil baslik stili icin tiklatin",
        "asil metin stillerini duzenlemek icin tiklatin",
        "ikinci duzey",
        "ucuncu duzey",
        "dorduncu duzey",
        "besinci duzey",
        "click to edit master title style",
        "click to edit master text styles",
        "second level",
        "third level",
        "fourth level",
        "fifth level",
    }
    deduped: list[str] = []
    slide_no = 0
    seen_recent: set[str] = set()
    for item in chunks:
        if item == "=== Slayt ===":
            slide_no += 1
            deduped.append(f"\n--- Slayt {slide_no} ---")
            continue
        cleaned_lines = [
            ln for ln in item.splitlines()
            if normalize_tr(ln) not in master_placeholders
        ]
        item = "\n".join(cleaned_lines).strip()
        if len(item) < 2:
            continue
        printable_ratio = sum(1 for c in item if c.isprintable() or c == "\n") / max(len(item), 1)
        if printable_ratio < 0.85:
            continue
        if item in seen_recent and len(item) < 35:
            continue
        if len(seen_recent) > 200:
            seen_recent.clear()
        seen_recent.add(item)
        deduped.append(item)

    return "\n".join(deduped).strip()


def _extract_xml_paragraphs(xml_bytes: bytes) -> list[str]:
    """OOXML slayt/belge XML'inden paragraf bazlı temiz metin listesi çıkarır."""
    root = ET.fromstring(xml_bytes)
    paragraphs: list[str] = []
    for elem in root.iter():
        if elem.tag.endswith("}p"):
            buf: list[str] = []
            for sub in elem.iter():
                if sub.tag.endswith("}t") and sub.text:
                    buf.append(sub.text)
                elif sub.tag.endswith("}tab"):
                    buf.append("\t")
                elif sub.tag.endswith("}br"):
                    buf.append("\n")
            line = re.sub(r"[ \t]+", " ", "".join(buf)).strip()
            if line:
                paragraphs.append(line)
    return paragraphs


def extract_pptx_text(file_path: Path) -> str:
    """PPTX sunusundan slayt ve konuşmacı notlarını sırayla çıkarır."""
    sections: list[str] = []
    with zipfile.ZipFile(file_path, "r") as zf:
        names = set(zf.namelist())
        slide_entries: list[tuple[int, str]] = []
        for name in names:
            m = re.match(r"^ppt/slides/slide(\d+)\.xml$", name)
            if m:
                slide_entries.append((int(m.group(1)), name))
        slide_entries.sort(key=lambda item: item[0])

        for slide_num, slide_path in slide_entries:
            slide_lines = _extract_xml_paragraphs(zf.read(slide_path))
            notes_lines: list[str] = []

            # Slayt ilişkilerinden gerçek notesSlide hedefini bul
            rels_path = f"ppt/slides/_rels/slide{slide_num}.xml.rels"
            notes_target: str | None = None
            if rels_path in names:
                rels_root = ET.fromstring(zf.read(rels_path))
                for rel in rels_root:
                    if "notesSlide" in rel.attrib.get("Type", ""):
                        target = rel.attrib.get("Target", "").lstrip("/")
                        normalized_target = (
                            f"ppt/{target[3:]}" if target.startswith("../") else f"ppt/slides/{target}"
                        )
                        if normalized_target in names:
                            notes_target = normalized_target
                            break
            if notes_target is None and f"ppt/notesSlides/notesSlide{slide_num}.xml" in names:
                notes_target = f"ppt/notesSlides/notesSlide{slide_num}.xml"

            if notes_target:
                for line in _extract_xml_paragraphs(zf.read(notes_target)):
                    if not line.isdigit():  # Sayfa numarası yer tutucusunu atla
                        notes_lines.append(line)

            if slide_lines or notes_lines:
                block = [f"--- Slayt {slide_num} ---", *slide_lines]
                if notes_lines:
                    block.append("[Konuşmacı Notları]")
                    block.extend(notes_lines)
                sections.append("\n".join(block))

    return "\n\n".join(sections).strip()


def _textutil_to_txt(file_path: Path) -> str:
    """macOS textutil aracıyla .doc/.docx dosyasından düz metin çıkarır."""
    textutil_bin = shutil.which("textutil") or "/usr/bin/textutil"
    if not Path(textutil_bin).exists():
        return ""
    res = subprocess.run(
        [textutil_bin, "-convert", "txt", "-stdout", str(file_path)],
        capture_output=True,
        text=True,
        timeout=60,
    )
    if res.returncode == 0:
        return res.stdout.strip()
    return ""


def extract_docx_text(file_path: Path) -> str:
    """DOCX belgesinden paragraf ve tablo metinlerini çıkarır."""
    try:
        with zipfile.ZipFile(file_path, "r") as zf:
            if "word/document.xml" in zf.namelist():
                lines = _extract_xml_paragraphs(zf.read("word/document.xml"))
                joined = "\n".join(lines).strip()
                if len(joined) >= 20:
                    return joined
    except Exception:
        pass
    return _textutil_to_txt(file_path)


def extract_office_text(file_path: Path, mime_type: str) -> str:
    """Dosya türüne göre uygun metin çıkarıcıyı seçer ve çalıştırır."""
    ext = file_path.suffix.lower()
    if mime_type in {PPTX_MIME, PPSX_MIME} or ext in {".pptx", ".ppsx"}:
        return extract_pptx_text(file_path)
    if mime_type == PPT_MIME or ext == ".ppt":
        return extract_ppt_text(file_path)
    if mime_type == DOCX_MIME or ext == ".docx":
        return extract_docx_text(file_path)
    if mime_type == DOC_MIME or ext == ".doc":
        return _textutil_to_txt(file_path)
    if ext in {".txt", ".md"} or mime_type.startswith("text/"):
        return file_path.read_text(encoding="utf-8", errors="replace").strip()
    return ""


# ---------------------------------------------------------------------------
# Google Drive Tarayıcıları (gdrive CLI + Yerel Mount Yedek)
# ---------------------------------------------------------------------------


def find_gdrive_binary() -> str | None:
    """Önce PATH içindeki gdrive CLI'yı, yoksa plugin_data altındaki yetkili CLI'yı bulur."""
    in_path = shutil.which("gdrive")
    if in_path:
        return in_path

    candidates = sorted(
        glob.glob(str(Path.home() / ".gemini/antigravity/plugin_data/gdrive/bin/gdrive-*")),
        reverse=True,
    )
    for cand in candidates:
        if os.access(cand, os.X_OK):
            check = subprocess.run([cand, "auth", "status"], capture_output=True, text=True, timeout=10)
            if check.returncode == 0:
                return cand
    return None


class GDriveCLIScanner:
    """Antigravity gdrive CLI kullanarak hızlı ve paralel Drive taraması yapar."""

    def __init__(self, binary: str):
        self.binary = binary

    def _run(self, args: list[str], stdin_data: str | None = None, timeout: int = 120) -> str:
        cmd = [self.binary, *args]
        backoff_schedule = [15, 30, 60]
        rate_limit_markers = (
            "rateLimitExceeded",
            "RATE_LIMIT_EXCEEDED",
            "userRateLimitExceeded",
            "Queries per minute",
            "Quota exceeded",
            "429",
        )
        for attempt in range(len(backoff_schedule) + 1):
            res = subprocess.run(
                cmd,
                input=stdin_data,
                capture_output=True,
                text=True,
                timeout=timeout,
            )
            if res.returncode == 0:
                return res.stdout

            err = (res.stderr or res.stdout).strip()
            is_rate_limit = any(marker.lower() in err.lower() for marker in rate_limit_markers)
            if is_rate_limit and attempt < len(backoff_schedule):
                wait = backoff_schedule[attempt]
                print(
                    f"[UYARI] Google Drive hız sınırına takıldı; {wait} sn bekleyip tekrar deneniyor...",
                    file=sys.stderr,
                    flush=True,
                )
                time.sleep(wait)
                continue
            raise RuntimeError(f"gdrive komutu başarısız ({' '.join(args[:3])}): {err}")
        raise RuntimeError(f"gdrive komutu başarısız ({' '.join(args[:3])})")

    def info(self, file_id: str) -> dict[str, Any]:
        out = self._run(["readonly", "info", file_id, "--json"])
        return json.loads(out)

    def search_folders(self, name_contains: str, max_results: int = 50) -> list[dict[str, Any]]:
        out = self._run(
            ["readonly", "search", "--type", "folder", "--name-contains", name_contains, "--json", "--max", str(max_results)]
        )
        data = json.loads(out) if out.strip() else []
        return data if isinstance(data, list) else []

    def ls(self, folder_id: str, max_results: int = 0) -> list[dict[str, Any]]:
        out = self._run(["readonly", "ls", folder_id, "--max", str(max_results), "--json"])
        data = json.loads(out) if out.strip() else []
        return data if isinstance(data, list) else []

    def stream_ls(self, folder_ids: list[str], concurrency: int = 10, max_per_item: int = 500) -> dict[str, list[dict[str, Any]]]:
        if not folder_ids:
            return {}
        payload = "\n".join(json.dumps({"id": fid}) for fid in folder_ids) + "\n"
        out = self._run(
            ["readonly", "stream", "ls", "-i", "-", "-c", str(concurrency), "--max", str(max_per_item)],
            stdin_data=payload,
            timeout=180,
        )
        results: dict[str, list[dict[str, Any]]] = {}
        for line in out.splitlines():
            line = line.strip()
            if not line:
                continue
            row = json.loads(line)
            fid = row.get("id") or row.get("target")
            if not fid:
                continue
            items = row.get("data") or []
            # Eğer max_per_item sınırına dayanıldıysa sınırsız ls ile tamamla
            if row.get("_ok") and len(items) >= max_per_item:
                items = self.ls(fid, max_results=0)
            results[fid] = items
        return results

    def download(self, file_id: str, out_path: Path) -> None:
        self._run(["readonly", "download", file_id, "--out", str(out_path)], timeout=180)

    def export_csv(self, file_id: str, out_path: Path) -> None:
        self._run(["readonly", "export", file_id, str(out_path), "--format", "csv"], timeout=60)


class LocalDriveMountScanner:
    """gdrive CLI erişilemediğinde yerel Google Drive mount'unu tarar (yedek arka uç)."""

    def __init__(self) -> None:
        candidates = [
            Path.home() / "Google Drive" / "Drive'ım",
            Path.home() / "Google Drive" / "My Drive",
        ]
        self.root = next((p for p in candidates if p.exists()), None)
        if self.root is None:
            raise RuntimeError("Ne gdrive CLI ne de yerel Google Drive klasörü bulunamadı.")
        self._id_to_path: dict[str, Path] = {}

    def _get_item_id(self, path: Path) -> str:
        ext = path.suffix.lower()
        if ext in {".gdoc", ".gslides", ".gsheet", ".gform"}:
            try:
                data = json.loads(path.read_text(encoding="utf-8", errors="ignore"))
                if data.get("doc_id"):
                    return str(data["doc_id"])
            except Exception:
                pass
        try:
            res = subprocess.run(
                ["xattr", "-p", "com.google.drivefs.item-id#S", str(path)],
                capture_output=True,
                text=True,
                timeout=5,
            )
            if res.returncode == 0 and res.stdout.strip():
                return res.stdout.strip()
        except Exception:
            pass
        return f"local:{path}"

    def info(self, file_id: str) -> dict[str, Any]:
        path = self._id_to_path.get(file_id)
        if path:
            return {"id": file_id, "name": path.name, "mimeType": FOLDER_MIME if path.is_dir() else infer_mime_from_name(path.name)}
        return {"id": file_id, "name": file_id, "mimeType": FOLDER_MIME}

    def search_folders(self, name_contains: str, max_results: int = 50) -> list[dict[str, Any]]:
        needle = normalize_tr(name_contains)
        matches: list[dict[str, Any]] = []
        for item in self.root.iterdir():
            if item.is_dir() and needle in normalize_tr(item.name):
                fid = self._get_item_id(item)
                self._id_to_path[fid] = item.resolve()
                matches.append({"id": fid, "name": item.name, "mimeType": FOLDER_MIME})
        return matches[:max_results]

    def ls(self, folder_id: str, max_results: int = 0) -> list[dict[str, Any]]:
        folder_path = self._id_to_path.get(folder_id)
        if folder_path is None or not folder_path.exists():
            return []
        entries: list[dict[str, Any]] = []
        for child in folder_path.iterdir():
            if child.name.startswith("."):
                continue
            resolved = child.resolve()
            fid = self._get_item_id(resolved)
            self._id_to_path[fid] = resolved
            mime = FOLDER_MIME if resolved.is_dir() else infer_mime_from_name(child.name)
            entries.append({"id": fid, "name": child.name, "mimeType": mime})
        return entries

    def stream_ls(self, folder_ids: list[str], concurrency: int = 10, max_per_item: int = 500) -> dict[str, list[dict[str, Any]]]:
        return {fid: self.ls(fid) for fid in folder_ids}

    def download(self, file_id: str, out_path: Path) -> None:
        src = self._id_to_path.get(file_id)
        if not src or not src.exists():
            raise RuntimeError(f"Yerel dosya bulunamadı: {file_id}")
        shutil.copy2(src, out_path)

    def export_csv(self, file_id: str, out_path: Path) -> None:
        raise RuntimeError("Yerel Google Drive mount'undan Google Sheets CSV dışa aktarılamıyor.")


# ---------------------------------------------------------------------------
# Klasör Keşfi, Filtreleme ve Sınıflandırma
# ---------------------------------------------------------------------------


def resolve_shortcut(item: dict[str, Any]) -> tuple[str, str, str]:
    """Kısayol ise hedef ID ve MIME türünü döndürür: (id, name, mime_type)."""
    name = item.get("name", "")
    mime = item.get("mimeType", "")
    if mime == SHORTCUT_MIME:
        details = item.get("shortcutDetails") or {}
        target_id = details.get("targetId") or item.get("id", "")
        target_mime = details.get("targetMimeType") or FOLDER_MIME
        return target_id, name, target_mime
    return item.get("id", ""), name, infer_mime_from_name(name, mime)


def folder_score(folder: dict[str, Any]) -> tuple[int, str]:
    """Birden fazla aynı isimli klasör varsa resmi dönem deposunu öne alır."""
    owners = " ".join(
        (o.get("emailAddress") or "") + " " + (o.get("displayName") or "")
        for o in (folder.get("owners") or [])
    ).lower()
    score = 0
    if "autf" in owners or "yukselresulnebi" in owners or "cikmislar" in owners:
        score += 10
    return (score, folder.get("modifiedTime") or "")


def pick_best_folder(folders: list[dict[str, Any]], exact_norm_name: str) -> dict[str, Any] | None:
    exact = [f for f in folders if normalize_tr(f.get("name", "")) == exact_norm_name]
    pool = exact if exact else folders
    if not pool:
        return None
    return max(pool, key=folder_score)


def strip_copy_prefix(name: str) -> str:
    """Google Drive 'Copy of ' kopya önekini temizler."""
    return re.sub(r"^Copy of\s+", "", name, flags=re.IGNORECASE).strip()


def module_folder_matches(name: str, donem: int, modul: int) -> bool:
    norm = normalize_tr(name)
    patterns = [
        rf"^modul\s*[-_ ]?0*{modul}\b",
        rf"^d0*{donem}\s*[-_ ]?m\s*0*{modul}\b",
        rf"^m\s*0*{modul}\b",
    ]
    return any(re.match(p, norm) for p in patterns)


def extract_explicit_module_numbers(norm_text: str) -> list[int]:
    """Metinde açıkça geçen M<sayı> / Modül <sayı> / D3M<sayı> numaralarını döndürür."""
    matches = re.findall(r"(?:\bd\d+\s*[-_ ]*m|\bmodul|\bm)\s*[-_ ]*0*(\d+)(?!\d)", norm_text)
    return [int(x) for x in matches]


def cikmis_file_matches(
    name: str,
    donem: int,
    modul: int,
    include_final: bool,
    include_but: bool = False,
    scope: str = "generic",
) -> bool:
    """Çıkmış dosyasının hedef modül veya Final kapsamında olup olmadığını belirler."""
    if scope == "target_module":
        return True
    if scope == "final":
        return include_final

    norm = normalize_tr(strip_copy_prefix(name))
    explicit_mods = extract_explicit_module_numbers(norm)
    belongs_to_other_module = bool(explicit_mods) and modul not in explicit_mods

    if include_final and re.search(r"\bfinal\b", norm) and not belongs_to_other_module:
        return True

    if include_but and re.search(r"\b(but|butunleme)\b", norm) and not belongs_to_other_module:
        return True

    if re.search(rf"\bd0*{donem}\s*[-_ ]?m\s*0*{modul}(?!\d)", norm):
        return True
    if re.search(rf"\bdonem\s*0*{donem}\s*modul\s*[-_ ]?0*{modul}(?!\d)", norm):
        return True
    if re.search(rf"\bmodul\s*[-_ ]?0*{modul}(?!\d)", norm):
        return True
    if re.search(rf"\bm\s*0*{modul}(?:\b|h\d)", norm):
        return True
    return False


def should_skip_folder(
    name: str,
    include_audio: bool,
    no_slides: bool,
    no_labs: bool,
    no_cikmis: bool,
) -> bool:
    norm = normalize_tr(name)
    if any(k in norm for k in ("reddedilen", "denetimdeki", "tuzuk", "ders programi")):
        return True
    if not include_audio and (norm == "ses" or norm.startswith("ses ") or "ses kay" in norm):
        return True
    if no_slides and norm in {"slayt", "yansi", "sunum", "slaytlar", "yansilar"}:
        return True
    if no_labs and ("laboratuvar" in norm or norm.startswith("lab ") or "nyus" in norm):
        return True
    if no_cikmis and "cikmis" in norm:
        return True
    return False


def classify_item(rel_segments: list[str], name: str, mime_type: str) -> str:
    norm_segs = [normalize_tr(s) for s in rel_segments]
    norm_name = normalize_tr(name)
    if any("cikmis" in s for s in norm_segs) or "cikmis" in norm_name:
        return "cikmis"
    if any("laboratuvar" in s or "nyus" in s for s in norm_segs):
        return "lab"
    if any(s in {"slayt", "yansi", "sunum", "slaytlar", "yansilar"} for s in norm_segs):
        return "slayt"
    if mime_type in {PPTX_MIME, PPT_MIME, GSLIDES_MIME} or Path(name).suffix.lower() in {".ppt", ".pptx"}:
        return "slayt"
    return "not"


def should_skip_file(name: str, mime_type: str) -> tuple[bool, str | None]:
    norm = normalize_tr(name)
    ext = Path(name).suffix.lower()

    if norm.startswith("."):
        return True, "gizli dosya"
    if ext in SKIP_EXTENSIONS:
        return True, f"hariç tutulan uzantı ({ext})"
    if mime_type == GSHEETS_MIME:
        return True, "Google Sheets (takip tablosu)"
    if any(k in norm for k in ("takip tablosu", "not durum")):
        return True, "takip tablosu"
    if mime_type in DIRECT_DRIVE_MIMES or mime_type in TEXT_EXTRACT_MIMES or ext in TEXT_EXTRACT_EXTENSIONS:
        return False, None
    return True, f"desteklenmeyen tür ({mime_type or ext or 'bilinmiyor'})"


def walk_folder_bfs(
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    root_folder_id: str,
    include_audio: bool,
    no_slides: bool,
    no_labs: bool,
    no_cikmis: bool,
    max_depth: int = 8,
) -> tuple[list[tuple[list[str], dict[str, Any]]], list[str]]:
    """Paralel seviye bazlı BFS ile klasör ağacını hızlıca tarar."""
    files: list[tuple[list[str], dict[str, Any]]] = []
    skipped_folders: list[str] = []
    visited_folders: set[str] = {root_folder_id}

    # Kuyruk elemanları: (folder_id, rel_segments)
    current_level: list[tuple[str, list[str]]] = [(root_folder_id, [])]

    for _depth in range(max_depth):
        if not current_level:
            break
        batch_ids = [fid for fid, _ in current_level]
        batch_results = scanner.stream_ls(batch_ids, concurrency=10, max_per_item=500)
        next_level: list[tuple[str, list[str]]] = []

        for fid, rel_segs in current_level:
            children = batch_results.get(fid, [])
            for child in children:
                cid, cname, cmime = resolve_shortcut(child)
                if cmime == FOLDER_MIME:
                    if should_skip_folder(cname, include_audio, no_slides, no_labs, no_cikmis):
                        skipped_folders.append("/".join([*rel_segs, cname]))
                        continue
                    if cid not in visited_folders:
                        visited_folders.add(cid)
                        next_level.append((cid, [*rel_segs, cname]))
                else:
                    normalized_child = dict(child)
                    normalized_child["id"] = cid
                    normalized_child["name"] = cname
                    normalized_child["mimeType"] = cmime
                    files.append((rel_segs, normalized_child))

        current_level = next_level

    return files, skipped_folders


def walk_cikmis_bfs(
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    root_folder_id: str,
    donem: int,
    modul: int,
    include_final: bool,
    include_but: bool,
    max_depth: int = 5,
) -> list[tuple[list[str], dict[str, Any], str]]:
    """Çıkmışlar ağacını modül/final alt klasörlerine duyarlı paralel BFS ile tarar."""
    files: list[tuple[list[str], dict[str, Any], str]] = []
    visited_folders: set[str] = {root_folder_id}
    current_level: list[tuple[str, list[str], str]] = [(root_folder_id, [], "generic")]

    for _depth in range(max_depth):
        if not current_level:
            break
        batch_ids = [fid for fid, _, _ in current_level]
        batch_results = scanner.stream_ls(batch_ids, concurrency=10, max_per_item=500)
        next_level: list[tuple[str, list[str], str]] = []

        for fid, rel_segs, scope in current_level:
            children = batch_results.get(fid, [])
            for child in children:
                cid, cname, cmime = resolve_shortcut(child)
                if cmime == FOLDER_MIME:
                    norm = normalize_tr(cname)
                    if "nyus" in norm or any(k in norm for k in ("reddedilen", "denetimdeki", "tuzuk")):
                        continue

                    next_scope = scope
                    m_sub = re.match(rf"^(?:d0*{donem}\s*[-_ ]*)?(?:m|modul)\s*[-_ ]*0*(\d+)\b", norm)
                    if m_sub:
                        sub_mod = int(m_sub.group(1))
                        if sub_mod != modul:
                            continue  # Başka modülün çıkmış klasörüne hiç girme
                        next_scope = "target_module"
                    elif "final" in norm:
                        if not include_final:
                            continue
                        next_scope = "final"
                    elif re.search(r"\b(but|butunleme)\b", norm) and not include_but:
                        continue

                    if cid not in visited_folders:
                        visited_folders.add(cid)
                        next_level.append((cid, [*rel_segs, cname], next_scope))
                else:
                    normalized_child = dict(child)
                    normalized_child["id"] = cid
                    normalized_child["name"] = cname
                    normalized_child["mimeType"] = cmime
                    files.append((rel_segs, normalized_child, scope))

        current_level = next_level

    return files


def discover_all_donem_year_folders(
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    donem: int,
    toplu_children: list[dict[str, Any]],
) -> list[tuple[int, dict[str, Any]]]:
    """İlgili döneme ait tüm yıl klasörlerini (örn. d3 2030, 2029, 2028, 2027, 2026) bulur."""
    by_year: dict[int, dict[str, Any]] = {}
    year_pat = re.compile(rf"^d0*{donem}\s+(20\d{{2}})\b")

    candidates: list[dict[str, Any]] = []
    for ch in toplu_children:
        tid, tname, tmime = resolve_shortcut(ch)
        if tmime == FOLDER_MIME:
            candidates.append({"id": tid, "name": tname, "owners": ch.get("owners", []), "modifiedTime": ch.get("modifiedTime", "")})

    for ch in scanner.search_folders(f"d{donem} ", max_results=50):
        candidates.append(ch)

    for cand in candidates:
        norm = normalize_tr(cand.get("name", ""))
        if "toplu" in norm or "cikmis" in norm or "nyus" in norm:
            continue
        m = year_pat.match(norm)
        if not m:
            continue
        year = int(m.group(1))
        existing = by_year.get(year)
        if existing is None or folder_score(cand) > folder_score(existing):
            by_year[year] = {"id": cand["id"], "name": cand["name"], "owners": cand.get("owners", []), "modifiedTime": cand.get("modifiedTime", "")}

    return sorted(by_year.items(), key=lambda kv: kv[0], reverse=True)


# ---------------------------------------------------------------------------
# Ders Listesi Okuma, 2030 vs 2029 Karşılaştırma ve Eşleştirme Motoru
# ---------------------------------------------------------------------------

MEDICAL_SYNONYMS = {
    "allerji": "alerji",
    "allerjik": "alerjik",
    "infeksiyon": "enfeksiyon",
    "infeksiyonlar": "enfeksiyonlar",
    "infeksiyonlardan": "enfeksiyonlardan",
    "fizyopataloji": "fizyopatoloji",
    "anaflaksi": "anafilaksi",
    "anaflaksili": "anafilaksili",
    "hipersensivite": "hipersensitivite",
    "hipersensitivite": "hipersensitivite",
    "immün": "immun",
    "semptomatolojisi": "semptom",
    "semptomatoloji": "semptom",
    "semptomlari": "semptom",
    "semptomlar": "semptom",
    "tyropansoma": "trypanosoma",
    "uygulama": "uyg",
}

STOPWORDS_TR = {
    "pdf", "docx", "pptx", "ppt", "ppsx", "doc", "txt", "md",
    "not", "notu", "notlari", "ders", "dersi", "dersler", "online",
    "slayt", "yansi", "sunum", "prof", "doc", "dr", "ogr", "uyesi",
    "manifest", "grubu", "duzeltilmis", "kopyasi", "copy", "of",
    "ve", "ile", "icin", "olan", "bir", "de", "da", "bu", "veya",
    "diger", "digerleri", "bordo", "bedelliler", "son", "genel",
    "yaklasim", "giris", "ozellikleri", "mekanizmasi", "mekanizmalari",
    "hastaliklari", "hastaliklar", "hastalik", "bozukluklarinin",
    "bozukluklari", "bozukluk", "sistem", "sistemi", "sistemler",
    "donem", "modul", "sinif", "tumu", "hakim", "kisi", "ekip",
}

KNOWN_BRANCH_KEYS = {
    "patoloji", "farmakoloji", "mikrobiyoloji", "fizyopatoloji",
    "parazitoloji", "hematoloji", "genetik", "enfeksiyon",
    "immunoloji", "alerji", "gogus", "onkoloji", "tibbi",
    "cocuk", "kdt", "biyofizik", "sitoloji", "endokrinoloji",
    "biyoistatistik", "uroloji", "kadin", "khvd",
}


def strip_year_tag(text: str) -> str:
    """Başlıktaki [2029] / [2030] gibi yıl etiketlerini temizler."""
    return re.sub(r"^\[20\d{2}\]\s*", "", text or "").strip()


def tokenize_medical_tr(text: str) -> tuple[list[str], set[str]]:
    """Tıp dersi başlıklarından anlamlı tokenları ve 5-harf kökleri çıkarır."""
    cleaned = strip_year_tag(strip_copy_prefix(text))
    cleaned = re.sub(r"\.(pdf|docx?|pptx?|ppsx|txt|md)$", "", cleaned, flags=re.IGNORECASE)
    norm = normalize_tr(cleaned)
    raw_tokens = re.findall(r"[a-z0-9]+", norm)
    tokens: list[str] = []
    stems: set[str] = set()
    for tok in raw_tokens:
        if len(tok) <= 1 or tok.isdigit():
            continue
        if re.match(r"^(?:s|uyg)\d+$", tok):
            continue
        tok = MEDICAL_SYNONYMS.get(tok, tok)
        if tok in STOPWORDS_TR:
            continue
        tokens.append(tok)
        stems.add(tok[:5] if len(tok) >= 5 else tok)
    return tokens, stems


def extract_sequences(text: str) -> set[tuple[str, int]]:
    """Metinden ders sıra numaralarını çıkarır: s5-s6 -> {('s',5), ('s',6)}, uyg1 -> {('uyg',1)}."""
    norm = normalize_tr(strip_year_tag(strip_copy_prefix(text)))
    seqs: set[tuple[str, int]] = set()
    # Aralıklar: s6-s7, s5-6, s2+s3, s13+s14, uyg1-2
    for kind, a, b in re.findall(r"\b(uyg|s)\s*0*(\d+)\s*[-–+/]\s*(?:uyg|s)?\s*0*(\d+)\b", norm):
        start_n, end_n = int(a), int(b)
        if start_n <= end_n and (end_n - start_n) <= 4:
            for n in range(start_n, end_n + 1):
                seqs.add((kind, n))
    for kind, n in re.findall(r"\b(uyg|s)\s*0*(\d+)\b", norm):
        seqs.add((kind, int(n)))
    return seqs


def extract_branch_tokens(branch_or_name: str, rel_path: list[str] | None = None) -> set[str]:
    """Branş adını ve klasör yolunu normalize ederek branş anahtar kümesi döndürür."""
    parts = [branch_or_name]
    if rel_path:
        parts.extend(rel_path)
    joined = normalize_tr(" ".join(parts))
    joined = joined.replace("khvd", "kadin hastaliklari").replace("allerji", "alerji").replace("infeksiyon", "enfeksiyon")
    toks = set(re.findall(r"[a-z]+", joined))
    return {t for t in toks if t in KNOWN_BRANCH_KEYS}


def extract_leading_branch_tokens(filename: str, rel_path: list[str] | None = None) -> set[str]:
    """Dosya adının başındaki branş önekini (varsa) ve klasör branşını çıkarır."""
    clean = strip_year_tag(strip_copy_prefix(filename))
    head = re.split(r"[)\-–:]|\bs\d+\b|\buyg\d+\b", normalize_tr(clean), maxsplit=1)[0]
    head = head.replace("khvd", "kadin hastaliklari").replace("allerji", "alerji").replace("infeksiyon", "enfeksiyon")
    head_toks = {t for t in re.findall(r"[a-z]+", head) if t in KNOWN_BRANCH_KEYS}
    if rel_path:
        path_toks = extract_branch_tokens("", rel_path)
        head_toks |= path_toks
    return head_toks


def make_lesson_key(branch: str, seq: str, topic: str) -> str:
    b_norm = normalize_tr(branch).replace(" ", "_")
    s_norm = normalize_tr(seq).replace(" ", "")
    t_toks, _ = tokenize_medical_tr(topic)
    t_part = "_".join(t_toks[:5]) if t_toks else normalize_tr(topic)[:24]
    return f"{b_norm}|{s_norm}|{t_part}"


def load_lesson_catalog_from_sheet(
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    module_children: list[dict[str, Any]],
) -> list[LessonEntry]:
    """Modül klasöründeki 'Not Durum Takip Tablosu' Google Sheet'inden ders listesini okur."""
    sheet_id: str | None = None
    for ch in module_children:
        tid, tname, tmime = resolve_shortcut(ch)
        norm = normalize_tr(tname)
        if tmime == GSHEETS_MIME and ("takip tablosu" in norm or "not durum" in norm):
            sheet_id = tid
            break
    if not sheet_id:
        return []

    lessons: list[LessonEntry] = []
    with tempfile.TemporaryDirectory(prefix="nlm_sheet_") as tmp_dir:
        csv_path = Path(tmp_dir) / "takip.csv"
        try:
            scanner.export_csv(sheet_id, csv_path)
        except Exception:
            return []

        with csv_path.open("r", encoding="utf-8-sig", newline="") as f:
            reader = csv.DictReader(f)
            for row in reader:
                norm_row = {normalize_tr(k or ""): (v or "").strip() for k, v in row.items()}
                branch = (
                    norm_row.get("dersin adi")
                    or norm_row.get("ders")
                    or norm_row.get("brans")
                    or ""
                ).strip()
                seq = (norm_row.get("sirasi") or norm_row.get("sira") or "").strip()
                topic = (norm_row.get("dersin konusu") or norm_row.get("konu") or "").strip()
                status = (norm_row.get("notun durumu") or norm_row.get("durum") or "").strip()
                if not branch or not topic:
                    continue
                norm_seq = normalize_tr(seq)
                is_lab = "uyg" in norm_seq or "lab" in norm_seq
                uploaded = "not yuklendi" in normalize_tr(status)
                lessons.append(
                    LessonEntry(
                        branch=branch,
                        seq=seq,
                        topic=topic,
                        status=status,
                        is_lab=is_lab,
                        uploaded_in_sheet=uploaded,
                        key=make_lesson_key(branch, seq, topic),
                    )
                )
    return lessons


def score_lesson_match(
    lesson: LessonEntry,
    candidate_name: str,
    candidate_rel_path: list[str] | None = None,
    candidate_is_lab: bool = False,
    allow_seq_boost: bool = True,
) -> tuple[float, bool, bool, int]:
    """Ders kaydı ile Drive/NotebookLM dosyası arasında eşleşme puanı hesaplar."""
    lesson_branches = extract_branch_tokens(lesson.branch)
    cand_branches = extract_leading_branch_tokens(candidate_name, candidate_rel_path)

    branch_exact = bool(lesson_branches and cand_branches and (lesson_branches <= cand_branches or cand_branches <= lesson_branches))
    branch_overlap = bool(lesson_branches and cand_branches and (lesson_branches & cand_branches))
    branch_matched = branch_exact
    branch_conflict = bool(lesson_branches and cand_branches and not branch_exact)

    score = 0.0
    if branch_matched:
        score += 0.25
    elif branch_conflict:
        score -= 0.30 if branch_overlap else 0.45

    cand_norm = normalize_tr(strip_year_tag(strip_copy_prefix(candidate_name)))
    cand_lab_flag = candidate_is_lab or ("uyg" in cand_norm and bool(re.search(r"\buyg\s*\d*\b", cand_norm)))
    if lesson.is_lab:
        score += 0.20 if cand_lab_flag else -0.20
    elif cand_lab_flag:
        score -= 0.25

    lesson_seqs = extract_sequences(lesson.seq)
    cand_seqs = extract_sequences(candidate_name)
    seq_matched = bool(lesson_seqs and (lesson_seqs & cand_seqs))
    if allow_seq_boost:
        if seq_matched:
            score += 0.35
        elif lesson_seqs and cand_seqs and not (lesson_seqs & cand_seqs):
            # Aynı yılda farklı sıra numarasına sahip dersleri ayır
            score -= 0.20

    l_toks, l_stems = tokenize_medical_tr(lesson.topic)
    c_toks, c_stems = tokenize_medical_tr(candidate_name)
    shared_stems = l_stems & c_stems
    stem_recall = len(shared_stems) / max(len(l_stems), 1)
    tok_recall = len(set(l_toks) & set(c_toks)) / max(len(set(l_toks)), 1)

    l_str = " ".join(l_toks)
    c_str = " ".join(c_toks)
    seq_ratio = SequenceMatcher(None, l_str, c_str).ratio() if l_str and c_str else 0.0

    topic_score = 0.45 * stem_recall + 0.15 * tok_recall + 0.10 * seq_ratio
    score += topic_score
    return score, branch_matched, seq_matched, len(shared_stems)


def match_lesson_in_items(
    lesson: LessonEntry,
    items: list[DriveItem],
    allow_seq_boost: bool,
) -> DriveItem | None:
    """Verilen ders için aday DriveItem listesinde en iyi eşleşen dosyayı döndürür."""
    best_item: DriveItem | None = None
    best_score = -1.0
    for item in items:
        cand_is_lab = item.category == "lab"
        score, branch_matched, seq_matched, shared_cnt = score_lesson_match(
            lesson=lesson,
            candidate_name=item.name,
            candidate_rel_path=item.rel_path,
            candidate_is_lab=cand_is_lab,
            allow_seq_boost=allow_seq_boost,
        )
        if allow_seq_boost:
            valid = (score >= 0.55) or (branch_matched and seq_matched and score >= 0.45)
        else:
            _, l_stems = tokenize_medical_tr(lesson.topic)
            min_shared = 1 if len(l_stems) <= 2 else 2
            valid = (not branch_matched or True) and score >= 0.48 and shared_cnt >= min_shared and (branch_matched or shared_cnt >= 3)
        if valid and score > best_score:
            best_score = score
            best_item = item
    return best_item


def _lesson_from_item(item: DriveItem) -> LessonEntry:
    """Takip Tablosu yoksa bir DriveItem'dan sentetik LessonEntry üretir."""
    clean = strip_year_tag(strip_copy_prefix(item.name))
    branches = extract_leading_branch_tokens(clean, item.rel_path)
    branch_str = " ".join(sorted(branches)) if branches else ""
    seqs = extract_sequences(clean)
    seq_str = " ".join(f"{k}{n}" for k, n in sorted(seqs))
    # Konu kısmını branş/sıra öneklerinden temizle
    topic = re.sub(r"^[^)\-–:]+[)\-–:]\s*", "", clean).strip() or clean
    return LessonEntry(
        branch=branch_str,
        seq=seq_str,
        topic=topic,
        status="",
        is_lab=(item.category == "lab"),
        uploaded_in_sheet=True,
        key=make_lesson_key(branch_str or "genel", seq_str, topic),
    )


def reconcile_cohort_notes(
    items_2030: list[DriveItem],
    items_2029: list[DriveItem],
    catalog: list[LessonEntry],
    no_slides: bool,
    no_2029_fill: bool,
) -> tuple[list[DriveItem], dict[str, Any]]:
    """2030 ders notlarını birincil alır; eksik kalanları ders listesine göre 2029'dan tamamlar."""
    reconcile_meta: dict[str, Any] = {
        "filled_from_2029": [],
        "still_missing_lessons": [],
        "fallback_2029_ids": set(),
    }

    for it in items_2030:
        it.source_year = 2030

    if not items_2030 and items_2029:
        # 2030 modül klasörü henüz yoksa tüm 2029 not/slayt/lab'larını [2029] olarak işaretle
        out_2029: list[DriveItem] = []
        for it in items_2029:
            it.source_year = 2029
            if not it.lesson_key:
                syn = _lesson_from_item(it)
                it.lesson_key = syn.key
                it.lesson_label = syn.label
            reconcile_meta["fallback_2029_ids"].add(it.file_id)
            out_2029.append(it)
        return out_2029, reconcile_meta

    result: list[DriveItem] = list(items_2030)
    if no_2029_fill or not items_2029:
        return result, reconcile_meta

    items_2030_notes = [it for it in items_2030 if it.category in {"not", "lab"}]
    items_2030_slides = [it for it in items_2030 if it.category == "slayt"]
    items_2029_notes = [it for it in items_2029 if it.category in {"not", "lab"}]
    items_2029_slides = [it for it in items_2029 if it.category == "slayt"]

    added_2029_ids: set[str] = set()

    if catalog:
        for lesson in catalog:
            matched_2030 = match_lesson_in_items(lesson, items_2030_notes, allow_seq_boost=True)
            if matched_2030 is not None:
                if not matched_2030.lesson_key:
                    matched_2030.lesson_key = lesson.key
                    matched_2030.lesson_label = lesson.label
                continue

            # 2030'da henüz yok -> 2029'dan tamamla (2029'da sıra numaraları farklı olabileceği için allow_seq_boost=False)
            matched_2029 = match_lesson_in_items(lesson, items_2029_notes, allow_seq_boost=False)
            if matched_2029 is not None and matched_2029.file_id not in added_2029_ids:
                matched_2029.source_year = 2029
                matched_2029.lesson_key = lesson.key
                matched_2029.lesson_label = lesson.label
                added_2029_ids.add(matched_2029.file_id)
                reconcile_meta["fallback_2029_ids"].add(matched_2029.file_id)
                reconcile_meta["filled_from_2029"].append(
                    {"lesson": lesson.label, "status": lesson.status, "file": matched_2029.name}
                )
                result.append(matched_2029)

                if not no_slides and match_lesson_in_items(lesson, items_2030_slides, allow_seq_boost=True) is None:
                    slide_2029 = match_lesson_in_items(lesson, items_2029_slides, allow_seq_boost=False)
                    if slide_2029 is not None and slide_2029.file_id not in added_2029_ids:
                        slide_2029.source_year = 2029
                        slide_2029.lesson_key = lesson.key
                        slide_2029.lesson_label = lesson.label
                        added_2029_ids.add(slide_2029.file_id)
                        reconcile_meta["fallback_2029_ids"].add(slide_2029.file_id)
                        result.append(slide_2029)
            elif matched_2029 is None:
                reconcile_meta["still_missing_lessons"].append(
                    {"lesson": lesson.label, "status": lesson.status or "Yok"}
                )
    else:
        # Takip tablosu yoksa dosya-dosya karşılaştır
        for it29 in items_2029_notes:
            syn = _lesson_from_item(it29)
            if match_lesson_in_items(syn, items_2030_notes, allow_seq_boost=False) is None:
                it29.source_year = 2029
                it29.lesson_key = syn.key
                it29.lesson_label = syn.label
                if it29.file_id not in added_2029_ids:
                    added_2029_ids.add(it29.file_id)
                    reconcile_meta["fallback_2029_ids"].add(it29.file_id)
                    reconcile_meta["filled_from_2029"].append(
                        {"lesson": syn.label, "status": "Dosya bazlı eksik", "file": it29.name}
                    )
                    result.append(it29)

    return result, reconcile_meta


def discover_sources(
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    donem: int | None,
    modul: int | None,
    cohort: int,
    fallback_cohort: int | None,
    drive_folder_id: str | None,
    include_audio: bool,
    no_slides: bool,
    no_labs: bool,
    no_cikmis: bool,
    include_final: bool,
    include_but: bool = False,
    no_2029_fill: bool = False,
) -> tuple[list[DriveItem], dict[str, Any]]:
    """Modül notlarını (2030 + 2029 eksik tamamlama), slaytları ve çıkmışları Drive'dan keşfeder."""
    meta: dict[str, Any] = {
        "notices": [],
        "module_folder": None,
        "fallback_module_folder": None,
        "cikmis_folders": [],
        "skipped_folders": [],
        "skipped_files": [],
        "catalog_count": 0,
        "filled_from_2029": [],
        "still_missing_lessons": [],
        "fallback_2029_ids": [],
    }

    collected: list[DriveItem] = []

    if drive_folder_id:
        folder_info = scanner.info(drive_folder_id)
        meta["module_folder"] = {"id": drive_folder_id, "name": folder_info.get("name", drive_folder_id)}
        raw_files, skipped_dirs = walk_folder_bfs(
            scanner, drive_folder_id, include_audio, no_slides, no_labs, no_cikmis
        )
        meta["skipped_folders"].extend(skipped_dirs)
        for rel_segs, child in raw_files:
            item = _to_drive_item(rel_segs, child)
            if isinstance(item, str):
                meta["skipped_files"].append({"name": child.get("name", ""), "reason": item})
            else:
                collected.append(item)
        return _finalize_items(collected, no_slides, no_labs, no_cikmis), meta

    assert donem is not None and modul is not None

    # 1. Dönem klasörlerini bul (örn. d3 2030, d3 2030 toplu, d3 2029)
    primary_name = f"d{donem} {cohort}"
    toplu_name = f"d{donem} {cohort} toplu"
    fallback_name = f"d{donem} {fallback_cohort}" if fallback_cohort is not None else None

    primary_candidates = scanner.search_folders(primary_name, max_results=30)
    primary_folder = pick_best_folder(primary_candidates, primary_name)

    toplu_folder = pick_best_folder(scanner.search_folders(toplu_name, max_results=20), toplu_name)
    toplu_children: list[dict[str, Any]] = []
    if toplu_folder:
        toplu_children = scanner.ls(toplu_folder["id"], max_results=100)
        if primary_folder is None:
            for ch in toplu_children:
                tid, tname, tmime = resolve_shortcut(ch)
                if tmime == FOLDER_MIME and normalize_tr(tname) == primary_name:
                    primary_folder = {"id": tid, "name": tname}
                    break

    fallback_folder: dict[str, Any] | None = None
    if fallback_name:
        for ch in toplu_children:
            tid, tname, tmime = resolve_shortcut(ch)
            if tmime == FOLDER_MIME and normalize_tr(tname) == fallback_name:
                fallback_folder = {"id": tid, "name": tname}
                break
        if fallback_folder is None:
            fb_candidates = scanner.search_folders(fallback_name, max_results=30)
            fallback_folder = pick_best_folder(fb_candidates, fallback_name)

    if primary_folder is None and fallback_folder is None:
        raise RuntimeError(
            f"Google Drive'da '{primary_name}'"
            + (f" veya '{fallback_name}'" if fallback_name else "")
            + " klasörü bulunamadı."
        )

    # 2. Hem birincil (2030) hem yedek (2029) dönemdeki modül klasörlerini bul
    primary_module_folder: dict[str, Any] | None = None
    fallback_module_folder: dict[str, Any] | None = None
    primary_children: list[dict[str, Any]] = []
    fallback_children: list[dict[str, Any]] = []

    if primary_folder:
        primary_children = scanner.ls(primary_folder["id"], max_results=200)
        for ch in primary_children:
            tid, tname, tmime = resolve_shortcut(ch)
            if tmime == FOLDER_MIME and module_folder_matches(tname, donem, modul):
                primary_module_folder = {"id": tid, "name": tname}
                break

    if fallback_folder is not None:
        fallback_children = scanner.ls(fallback_folder["id"], max_results=200)
        for ch in fallback_children:
            tid, tname, tmime = resolve_shortcut(ch)
            if tmime == FOLDER_MIME and module_folder_matches(tname, donem, modul):
                fallback_module_folder = {"id": tid, "name": tname}
                break

    if primary_module_folder is None and fallback_module_folder is None:
        raise RuntimeError(
            f"Dönem {donem} için Modül {modul} klasörü bulunamadı. "
            f"Doğrudan bir klasör vermek için --drive-folder-id kullanabilirsiniz."
        )

    if primary_module_folder is not None:
        meta["module_folder"] = {
            "id": primary_module_folder["id"],
            "name": f"{primary_folder['name']}/{primary_module_folder['name']}",
        }
        if fallback_module_folder is not None:
            meta["fallback_module_folder"] = {
                "id": fallback_module_folder["id"],
                "name": f"{fallback_folder['name']}/{fallback_module_folder['name']}",
            }
    else:
        assert fallback_module_folder is not None and fallback_folder is not None
        meta["module_folder"] = {
            "id": fallback_module_folder["id"],
            "name": f"{fallback_folder['name']}/{fallback_module_folder['name']}",
        }
        meta["notices"].append(
            f"[BİLGİ] {primary_folder['name'] if primary_folder else primary_name} içinde Modül {modul} "
            f"henüz bulunamadı; {fallback_folder['name']}/{fallback_module_folder['name']} klasörü kullanılıyor."
        )

    # 3. 2030 ve 2029 modül klasörlerini tara ve ders listesine göre karşılaştır
    items_2030: list[DriveItem] = []
    catalog: list[LessonEntry] = []
    if primary_module_folder is not None:
        raw_2030, skipped_dirs = walk_folder_bfs(
            scanner, primary_module_folder["id"], include_audio, no_slides, no_labs, no_cikmis
        )
        meta["skipped_folders"].extend(skipped_dirs)
        for rel_segs, child in raw_2030:
            item = _to_drive_item(rel_segs, child)
            if isinstance(item, str):
                meta["skipped_files"].append({"name": child.get("name", ""), "reason": item})
            else:
                items_2030.append(item)

        if not no_2029_fill:
            mod_root_children = scanner.ls(primary_module_folder["id"], max_results=100)
            catalog = load_lesson_catalog_from_sheet(scanner, mod_root_children)
            meta["catalog_count"] = len(catalog)

    items_2029: list[DriveItem] = []
    if fallback_module_folder is not None and (primary_module_folder is None or not no_2029_fill):
        raw_2029, skipped_dirs_29 = walk_folder_bfs(
            scanner, fallback_module_folder["id"], include_audio, no_slides, no_labs, no_cikmis
        )
        meta["skipped_folders"].extend(skipped_dirs_29)
        for rel_segs, child in raw_2029:
            item = _to_drive_item(rel_segs, child)
            if isinstance(item, str):
                meta["skipped_files"].append({"name": child.get("name", ""), "reason": item})
            else:
                items_2029.append(item)

    reconciled_notes, rec_meta = reconcile_cohort_notes(
        items_2030=items_2030,
        items_2029=items_2029,
        catalog=catalog,
        no_slides=no_slides,
        no_2029_fill=no_2029_fill,
    )
    collected.extend(reconciled_notes)
    meta["filled_from_2029"] = rec_meta["filled_from_2029"]
    meta["still_missing_lessons"] = rec_meta["still_missing_lessons"]
    meta["fallback_2029_ids"] = sorted(rec_meta["fallback_2029_ids"])

    # 4. Çıkmışlar klasörlerini tara (yıl sınırı olmadan dönemin tüm yılları + Final çıkmışları)
    if not no_cikmis:
        all_year_folders = discover_all_donem_year_folders(scanner, donem, toplu_children)
        year_folder_map: dict[str, str] = {}
        if primary_folder:
            year_folder_map[primary_folder["id"]] = primary_folder["name"]
        if fallback_folder:
            year_folder_map[fallback_folder["id"]] = fallback_folder["name"]
        for _yr, yfolder in all_year_folders:
            year_folder_map.setdefault(yfolder["id"], yfolder["name"])

        year_children_map: dict[str, list[dict[str, Any]]] = {}
        if primary_folder and primary_children:
            year_children_map[primary_folder["id"]] = primary_children
        if fallback_folder and fallback_children:
            year_children_map[fallback_folder["id"]] = fallback_children

        missing_year_ids = [fid for fid in year_folder_map if fid not in year_children_map]
        if missing_year_ids:
            year_children_map.update(scanner.stream_ls(missing_year_ids, concurrency=8, max_per_item=200))

        cikmis_roots: list[tuple[str, str]] = []
        for yid, yname in year_folder_map.items():
            for ch in year_children_map.get(yid, []):
                tid, tname, tmime = resolve_shortcut(ch)
                if tmime == FOLDER_MIME and "cikmis" in normalize_tr(tname):
                    cikmis_roots.append((tid, f"{yname}/{tname}"))

        seen_cikmis_ids: set[str] = set()
        for c_id, c_label in cikmis_roots:
            if c_id in seen_cikmis_ids:
                continue
            seen_cikmis_ids.add(c_id)
            meta["cikmis_folders"].append({"id": c_id, "name": c_label})
            c_files = walk_cikmis_bfs(
                scanner=scanner,
                root_folder_id=c_id,
                donem=donem,
                modul=modul,
                include_final=include_final,
                include_but=include_but,
                max_depth=5,
            )
            for rel_segs, child, scope in c_files:
                fname = child.get("name", "")
                if cikmis_file_matches(
                    fname,
                    donem=donem,
                    modul=modul,
                    include_final=include_final,
                    include_but=include_but,
                    scope=scope,
                ):
                    item = _to_drive_item(rel_segs, child, forced_category="cikmis")
                    if isinstance(item, str):
                        meta["skipped_files"].append({"name": fname, "reason": item})
                    else:
                        collected.append(item)

    return _finalize_items(collected, no_slides, no_labs, no_cikmis), meta


def _to_drive_item(
    rel_segs: list[str],
    child: dict[str, Any],
    forced_category: str | None = None,
) -> DriveItem | str:
    name = child.get("name", "")
    mime = infer_mime_from_name(name, child.get("mimeType", ""))
    skip, reason = should_skip_file(name, mime)
    if skip:
        return reason or "atlandı"

    cat = forced_category or classify_item(rel_segs, name, mime)
    method = "drive_direct" if mime in DIRECT_DRIVE_MIMES else "text_extract"
    return DriveItem(
        file_id=child["id"],
        name=name,
        mime_type=mime,
        rel_path=rel_segs,
        category=cat,
        display_title=name,
        import_method=method,
    )


def _finalize_items(
    items: list[DriveItem],
    no_slides: bool,
    no_labs: bool,
    no_cikmis: bool,
) -> list[DriveItem]:
    """Filtreleme, tekilleştirme ve öncelik sırasına göre sıralama yapar."""
    filtered: list[DriveItem] = []
    seen_ids: set[str] = set()
    seen_cat_names: set[tuple[str, str]] = set()

    # Önce kategori önceliğine, sonra doğal dosya adına göre sırala
    items_sorted = sorted(
        items,
        key=lambda x: (
            CATEGORY_PRIORITY.get(x.category, 9),
            natural_sort_key("/".join(x.rel_path)),
            natural_sort_key(strip_copy_prefix(x.name)),
        ),
    )

    not_stems: set[str] = {
        normalize_tr(Path(strip_copy_prefix(x.name)).stem) for x in items_sorted if x.category == "not"
    }

    for item in items_sorted:
        if no_slides and item.category == "slayt":
            continue
        if no_labs and item.category == "lab":
            continue
        if no_cikmis and item.category == "cikmis":
            continue

        clean_name = strip_copy_prefix(item.name)
        norm_name = normalize_tr(clean_name)
        if item.file_id in seen_ids:
            continue
        if (item.category, norm_name) in seen_cat_names:
            continue

        seen_ids.add(item.file_id)
        seen_cat_names.add((item.category, norm_name))

        # Aynı dosya adı hem Not hem Slayt'ta geçiyorsa ayırt edici etiket ekle
        if item.category == "slayt" and normalize_tr(Path(clean_name).stem) in not_stems:
            stem = Path(clean_name).stem
            suffix = Path(clean_name).suffix
            base_title = f"{stem} (Slayt){suffix}"
        else:
            base_title = clean_name

        if item.source_year == 2029 and item.category in {"not", "lab", "slayt"}:
            item.display_title = f"[2029] {base_title}"
        else:
            item.display_title = base_title

        filtered.append(item)

    return filtered


# ---------------------------------------------------------------------------
# NotebookLM İstemci ve Aktarım İşlemleri
# ---------------------------------------------------------------------------


STATE_DIR = Path(os.environ.get("NLM_SYNC_STATE_DIR") or (Path(__file__).resolve().parent / "state"))

DOC_TYPE_MAP = {
    GDOC_MIME: "application/vnd.google-apps.document",
    GSLIDES_MIME: "application/vnd.google-apps.presentation",
    PDF_MIME: "application/pdf",
}


def get_state_path(donem: int | None, modul: int | None, target_title: str) -> Path:
    if donem is not None and modul is not None:
        slug = f"d{donem}_m{modul}"
    else:
        slug = re.sub(r"[^a-z0-9]+", "_", normalize_tr(target_title)).strip("_") or "custom"
    return STATE_DIR / f"{slug}.json"


def load_state_manifest(state_path: Path) -> dict[str, Any]:
    if not state_path.exists():
        return {"sources": {}}
    try:
        data = json.loads(state_path.read_text(encoding="utf-8"))
        if isinstance(data, dict) and isinstance(data.get("sources"), dict):
            return data
    except Exception:
        pass
    return {"sources": {}}


def save_state_manifest(
    state_path: Path,
    notebook_id: str,
    notebook_title: str,
    sources_map: dict[str, dict[str, Any]],
) -> None:
    state_path.parent.mkdir(parents=True, exist_ok=True)
    payload = {
        "notebook_id": notebook_id,
        "notebook_title": notebook_title,
        "updated_at": datetime.now(timezone.utc).isoformat(),
        "sources": sources_map,
    }
    state_path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")


def connect_notebooklm() -> Any:
    """NotebookLMClient oluşturur; eski önbellek varsa önce CSRF yenilemeyi, ardından headless Chrome oturum yenilemeyi dener."""
    from notebooklm_mcp.api_client import NotebookLMClient
    from notebooklm_mcp.auth import load_cached_tokens
    from notebooklm_mcp.auth_cli import run_headless_auth

    tokens = load_cached_tokens()
    if tokens and tokens.cookies:
        client = NotebookLMClient(
            cookies=tokens.cookies,
            csrf_token=tokens.csrf_token,
            session_id=tokens.session_id,
        )
        try:
            client.list_notebooks()
            return client
        except Exception:
            try:
                client.close()
            except Exception:
                pass

    print(
        "[BİLGİ] NotebookLM önbellek oturumu geçersiz veya süresi dolmuş; "
        "kayıtlı Chrome profiliyle otomatik yenileme (run_headless_auth) deneniyor...",
        file=sys.stderr,
        flush=True,
    )
    fresh = run_headless_auth()
    if fresh and fresh.cookies:
        client = NotebookLMClient(
            cookies=fresh.cookies,
            csrf_token=fresh.csrf_token,
            session_id=fresh.session_id,
        )
        try:
            client.list_notebooks()
            print("[OK] NotebookLM oturumu kayıtlı Chrome profiliyle otomatik yenilendi.", file=sys.stderr, flush=True)
            return client
        except Exception as exc:
            try:
                client.close()
            except Exception:
                pass
            raise RuntimeError(
                f"NotebookLM oturumu yenilendikten sonra doğrulanamadı ({exc}). "
                "Lütfen terminalde `notebooklm-mcp-auth` çalıştırıp tekrar deneyin."
            ) from exc

    raise RuntimeError(
        "NotebookLM oturumu süresi dolmuş ve otomatik yenilenemedi. "
        "Lütfen terminalde `notebooklm-mcp-auth` komutunu çalıştırıp Google hesabınızla giriş yaptıktan sonra komutu tekrarlayın."
    )


def _is_auth_failure(exc: Exception) -> bool:
    """AuthenticationError (RPC Error 16) veya HTTP 401/403 hatasını tanır."""
    if type(exc).__name__ == "AuthenticationError":
        return True
    resp = getattr(exc, "response", None)
    if resp is not None and getattr(resp, "status_code", None) in (401, 403):
        return True
    msg = str(exc).lower()
    return "rpc error 16" in msg or "authentication expired" in msg


def add_single_source(
    client: Any,
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    notebook_id: str,
    item: DriveItem,
    tmp_dir: Path,
    idx: int,
    total: int,
) -> tuple[str, str | None, str | None]:
    """Tek bir kaynağı NotebookLM defterine ekler: ('added'|'empty'|'failed', source_id, error_msg)."""
    label = CATEGORY_LABELS.get(item.category, item.category)
    norm_title = normalize_tr(item.display_title)

    try:
        extracted: str | None = None
        mime: str | None = None
        if item.import_method == "drive_direct":
            mime = DOC_TYPE_MAP.get(item.mime_type, PDF_MIME)
        else:
            local_file = tmp_dir / f"{idx}_{Path(item.name).name}"
            scanner.download(item.file_id, local_file)
            extracted = extract_office_text(local_file, item.mime_type)
            if len(extracted.strip()) < 20:
                print(f"[{idx}/{total}] ⚠️  [{label}] Metin çıkarılamadı (atlandı): {item.display_title}")
                return "empty", None, "Yeterli metin çıkarılamadı (<20 karakter; görsel tabanlı slayt olabilir)"

        def _invoke_add() -> Any:
            if item.import_method == "drive_direct":
                return client.add_drive_source(
                    notebook_id=notebook_id,
                    document_id=item.file_id,
                    title=item.display_title,
                    mime_type=mime or PDF_MIME,
                )
            return client.add_text_source(
                notebook_id=notebook_id,
                text=extracted or "",
                title=item.display_title,
            )

        res: Any = None
        for auth_attempt in range(2):
            try:
                res = _invoke_add()
                if isinstance(res, dict) and res.get("status") == "timeout":
                    print(f"[{idx}/{total}] ⏳ [{label}] Zaman aşımı — kontrol ediliyor: {item.display_title}")
                    time.sleep(2.0)
                    srcs = client.get_notebook_sources_with_types(notebook_id)
                    matched = next((s for s in srcs if normalize_tr(s.get("title", "")) == norm_title), None)
                    if matched:
                        res = {"id": matched.get("id"), "title": item.display_title}
                    else:
                        res = _invoke_add()
                break
            except Exception as exc:
                if auth_attempt == 0 and _is_auth_failure(exc):
                    print(
                        f"[{idx}/{total}] 🔄 [{label}] Oturum CSRF belirteci yenileniyor: {item.display_title}",
                        file=sys.stderr,
                        flush=True,
                    )
                    client._refresh_auth_tokens()
                    client._client = None
                    continue
                raise

        if res and (not isinstance(res, dict) or res.get("status") != "timeout"):
            src_id = res.get("id") if isinstance(res, dict) else None
            print(f"[{idx}/{total}] ✅ [{label}] Eklendi: {item.display_title}")
            return "added", src_id, None

        print(f"[{idx}/{total}] ❌ [{label}] Eklenemedi: {item.display_title} -> {res}")
        return "failed", None, str(res)

    except Exception as exc:
        print(f"[{idx}/{total}] ❌ [{label}] Hata ({item.display_title}): {exc}")
        return "failed", None, str(exc)


def _record_manifest_entry(
    sources_map: dict[str, dict[str, Any]],
    source_id: str | None,
    item: DriveItem,
) -> None:
    if not source_id:
        return
    sources_map[source_id] = {
        "title": item.display_title,
        "drive_file_id": item.file_id,
        "source_year": item.source_year,
        "category": item.category,
        "lesson_key": item.lesson_key,
        "lesson_label": item.lesson_label,
    }


def upload_to_notebooklm(
    client: Any,
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    items: list[DriveItem],
    target_title: str,
    reuse_existing: bool,
    delay: float,
    state_path: Path | None = None,
) -> dict[str, Any]:
    """Not defterini oluşturur/bulur ve tüm kaynakları sırayla aktarır."""
    notebook_id: str | None = None
    existing_drive_ids: set[str] = set()
    existing_titles: set[str] = set()
    created_new = False

    manifest = load_state_manifest(state_path) if state_path else {"sources": {}}
    sources_map: dict[str, dict[str, Any]] = dict(manifest.get("sources") or {})

    if reuse_existing:
        notebooks = client.list_notebooks()
        for nb in notebooks:
            if normalize_tr(nb.title) == normalize_tr(target_title):
                notebook_id = nb.id
                sources = client.get_notebook_sources_with_types(notebook_id)
                for src in sources:
                    if src.get("drive_doc_id"):
                        existing_drive_ids.add(src["drive_doc_id"])
                    if src.get("title"):
                        existing_titles.add(normalize_tr(src["title"]))
                print(
                    f"[BİLGİ] Mevcut not defteri kullanılıyor: '{nb.title}' ({notebook_id}) — "
                    f"halihazırda {len(sources)} kaynak mevcut."
                )
                break

    if notebook_id is None:
        nb = client.create_notebook(title=target_title)
        if not nb:
            raise RuntimeError(f"NotebookLM not defteri oluşturulamadı: {target_title}")
        notebook_id = nb.id
        created_new = True
        sources_map = {}
        print(f"[OK] Yeni not defteri oluşturuldu: '{nb.title}' ({notebook_id})")

    notebook_url = f"https://notebooklm.google.com/notebook/{notebook_id}"
    added: list[dict[str, Any]] = []
    skipped_existing: list[dict[str, Any]] = []
    skipped_empty: list[dict[str, Any]] = []
    failed: list[dict[str, Any]] = []
    drive_direct_ok = 0
    consecutive_initial_drive_failures = 0

    total = len(items)
    with tempfile.TemporaryDirectory(prefix="nlm_sync_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)

        for idx, item in enumerate(items, start=1):
            label = CATEGORY_LABELS.get(item.category, item.category)
            norm_title = normalize_tr(item.display_title)

            if reuse_existing and (
                item.file_id in existing_drive_ids or norm_title in existing_titles
            ):
                skipped_existing.append({"title": item.display_title, "category": item.category})
                print(f"[{idx}/{total}] ⏭️  [{label}] Zaten mevcut: {item.display_title}")
                continue

            status, new_src_id, err = add_single_source(
                client=client,
                scanner=scanner,
                notebook_id=notebook_id,
                item=item,
                tmp_dir=tmp_dir,
                idx=idx,
                total=total,
            )
            if status == "added":
                added.append({"title": item.display_title, "category": item.category, "method": item.import_method})
                existing_drive_ids.add(item.file_id)
                existing_titles.add(norm_title)
                _record_manifest_entry(sources_map, new_src_id, item)
                if item.import_method == "drive_direct":
                    drive_direct_ok += 1
                    consecutive_initial_drive_failures = 0
                if state_path and len(added) % 10 == 0:
                    save_state_manifest(state_path, notebook_id, target_title, sources_map)
            elif status == "empty":
                skipped_empty.append({"title": item.display_title, "reason": err or ""})
            else:
                failed.append({"title": item.display_title, "error": err or ""})
                if item.import_method == "drive_direct" and drive_direct_ok == 0:
                    consecutive_initial_drive_failures += 1
                    if consecutive_initial_drive_failures >= 5:
                        print(
                            "[HATA] İlk 5 Doğrudan Drive aktarımı art arda başarısız oldu; "
                            "sistematik bir Drive/PDF aktarım hatası olabilir, işlem durduruluyor."
                        )
                        break

            if delay > 0 and idx < total:
                time.sleep(delay)

    if state_path:
        save_state_manifest(state_path, notebook_id, target_title, sources_map)

    return {
        "notebook_id": notebook_id,
        "notebook_title": target_title,
        "notebook_url": notebook_url,
        "created_new": created_new,
        "added_count": len(added),
        "skipped_existing_count": len(skipped_existing),
        "skipped_empty_count": len(skipped_empty),
        "failed_count": len(failed),
        "skipped_empty": skipped_empty,
        "failed": failed,
    }


def _find_2030_upgrade_for_old_source(
    old_src: dict[str, Any],
    manifest_entry: dict[str, Any],
    items_2030: list[DriveItem],
    fallback_2029_by_id: dict[str, DriveItem],
) -> DriveItem | None:
    """Eski 2029 NotebookLM kaynağı için yeni 2030 DriveItem karşılığını bulur."""
    old_title = old_src.get("title") or ""
    old_drive_id = old_src.get("drive_doc_id") or manifest_entry.get("drive_file_id") or ""
    old_cat = manifest_entry.get("category") or ""
    lesson_key = manifest_entry.get("lesson_key") or ""

    if not lesson_key and old_drive_id in fallback_2029_by_id:
        lesson_key = fallback_2029_by_id[old_drive_id].lesson_key

    # 1. Kesin lesson_key eşleşmesi (varsa)
    if lesson_key:
        for cand in items_2030:
            if cand.lesson_key == lesson_key:
                if not old_cat or old_cat == cand.category or (old_cat in {"not", "lab"} and cand.category in {"not", "lab"}):
                    return cand

    # 2. Başlıktan sentetik LessonEntry ile benzerlik eşleşmesi (self-healing)
    clean_old = strip_year_tag(strip_copy_prefix(old_title))
    branches = extract_leading_branch_tokens(clean_old)
    seqs = extract_sequences(clean_old)
    topic = re.sub(r"^[^)\-–:]+[)\-–:]\s*", "", clean_old).strip() or clean_old
    syn_lesson = LessonEntry(
        branch=" ".join(sorted(branches)),
        seq=" ".join(f"{k}{n}" for k, n in sorted(seqs)),
        topic=topic,
        status="",
        is_lab=("uyg" in normalize_tr(clean_old) or old_cat == "lab"),
        uploaded_in_sheet=True,
        key=lesson_key,
    )

    pool = items_2030
    if old_cat == "slayt":
        pool = [x for x in items_2030 if x.category == "slayt"]
    elif old_cat in {"not", "lab"}:
        pool = [x for x in items_2030 if x.category in {"not", "lab"}]

    best_item: DriveItem | None = None
    best_score = -1.0
    for cand in pool:
        score, branch_matched, _seq_matched, shared_cnt = score_lesson_match(
            lesson=syn_lesson,
            candidate_name=cand.name,
            candidate_rel_path=cand.rel_path,
            candidate_is_lab=(cand.category == "lab"),
            allow_seq_boost=False,
        )
        _, l_stems = tokenize_medical_tr(syn_lesson.topic)
        min_shared = 1 if len(l_stems) <= 2 else 2
        if score >= 0.50 and shared_cnt >= min_shared and (branch_matched or shared_cnt >= 3):
            if score > best_score:
                best_score = score
                best_item = cand

    return best_item


def kontrol_et_notebook(
    client: Any,
    scanner: GDriveCLIScanner | LocalDriveMountScanner,
    items: list[DriveItem],
    meta: dict[str, Any],
    target_title: str,
    state_path: Path,
    delay: float,
    dry_run: bool = False,
) -> dict[str, Any]:
    """Mevcut NotebookLM defterini kontrol eder: 2030'a yeni gelen derslerin 2030 halini ekler ve 2029 halini siler."""
    notebooks = client.list_notebooks()
    target_nb = next((nb for nb in notebooks if normalize_tr(nb.title) == normalize_tr(target_title)), None)
    if target_nb is None:
        raise RuntimeError(
            f"NotebookLM hesabında '{target_title}' isimli bir not defteri bulunamadı. "
            f"Önce normal modda defteri oluşturun."
        )

    notebook_id = target_nb.id
    notebook_url = f"https://notebooklm.google.com/notebook/{notebook_id}"
    live_sources = client.get_notebook_sources_with_types(notebook_id)
    manifest = load_state_manifest(state_path)
    sources_map: dict[str, dict[str, Any]] = dict(manifest.get("sources") or {})

    fallback_2029_ids = set(meta.get("fallback_2029_ids") or [])
    items_2030 = [it for it in items if it.source_year == 2030]
    fallback_2029_by_id = {it.file_id: it for it in items if it.source_year == 2029}

    live_drive_ids = {s["drive_doc_id"] for s in live_sources if s.get("drive_doc_id")}
    live_norm_titles = {normalize_tr(s["title"]) for s in live_sources if s.get("title")}

    # 1. Defterdeki 2029 kaynaklarını tespit et ve 2030 yükseltmesi var mı kontrol et
    upgrades: list[tuple[dict[str, Any], DriveItem]] = []
    still_2029: list[str] = []
    upgraded_new_ids: set[str] = set()

    for src in live_sources:
        sid = src.get("id") or ""
        stitle = src.get("title") or ""
        sdid = src.get("drive_doc_id") or ""
        m_entry = sources_map.get(sid) or {}

        is_2029 = (
            stitle.strip().startswith("[2029]")
            or m_entry.get("source_year") == 2029
            or (sdid and sdid in fallback_2029_ids)
        )
        if not is_2029:
            continue

        cand_2030 = _find_2030_upgrade_for_old_source(src, m_entry, items_2030, fallback_2029_by_id)
        if cand_2030 is not None:
            upgrades.append((src, cand_2030))
            upgraded_new_ids.add(cand_2030.file_id)
        else:
            still_2029.append(stitle)

    # 2. Defterde henüz hiç bulunmayan yeni kaynakları belirle
    additions: list[DriveItem] = []
    for it in items:
        if it.file_id in upgraded_new_ids:
            continue
        if it.file_id in live_drive_ids:
            continue
        if normalize_tr(it.display_title) in live_norm_titles:
            continue
        additions.append(it)

    if dry_run:
        return {
            "mode": "kontrol-et-dry-run",
            "notebook_id": notebook_id,
            "notebook_title": target_nb.title,
            "notebook_url": notebook_url,
            "upgrades": [{"old_title": s.get("title"), "old_id": s.get("id"), "new_title": n.display_title, "new_id": n.file_id} for s, n in upgrades],
            "additions": [{"title": it.display_title, "category": it.category, "source_year": it.source_year} for it in additions],
            "still_2029": still_2029,
            "still_missing_lessons": meta.get("still_missing_lessons", []),
        }

    upgraded_report: list[dict[str, str]] = []
    failed_upgrades: list[dict[str, str]] = []
    added_report: list[dict[str, str]] = []
    skipped_empty: list[dict[str, str]] = []
    failed_additions: list[dict[str, str]] = []

    total_ops = len(upgrades) + len(additions)
    op_idx = 0

    with tempfile.TemporaryDirectory(prefix="nlm_ctrl_") as tmp_dir_str:
        tmp_dir = Path(tmp_dir_str)

        # ÖNCE 2030'u ekle, YALNIZCA başarılıysa 2029'u sil (Atomik koruma)
        for old_src, new_item in upgrades:
            op_idx += 1
            old_id = old_src.get("id") or ""
            old_title = old_src.get("title") or ""
            already_in_nb = (
                new_item.file_id in live_drive_ids
                or normalize_tr(new_item.display_title) in live_norm_titles
            )

            upload_ok = already_in_nb
            new_src_id: str | None = None
            err_msg: str | None = None

            if not already_in_nb:
                print(f"[{op_idx}/{total_ops}] ⬆️  Yükseltiliyor: {old_title} -> {new_item.display_title}")
                status, new_src_id, err_msg = add_single_source(
                    client=client,
                    scanner=scanner,
                    notebook_id=notebook_id,
                    item=new_item,
                    tmp_dir=tmp_dir,
                    idx=op_idx,
                    total=total_ops,
                )
                upload_ok = status == "added"

            if not upload_ok:
                failed_upgrades.append({"old_title": old_title, "new_title": new_item.display_title, "error": err_msg or "Yüklenemedi"})
                print(f"    ⚠️  2030 sürümü eklenemediği için eski 2029 kaynağı KORUNDU: {old_title}")
                continue

            if new_src_id:
                _record_manifest_entry(sources_map, new_src_id, new_item)
            live_drive_ids.add(new_item.file_id)
            live_norm_titles.add(normalize_tr(new_item.display_title))

            try:
                deleted = client.delete_source(old_id)
                if deleted:
                    sources_map.pop(old_id, None)
                    upgraded_report.append({"old_title": old_title, "new_title": new_item.display_title})
                    print(f"    🗑️  Eski 2029 kaynağı silindi: {old_title}")
                else:
                    failed_upgrades.append({"old_title": old_title, "new_title": new_item.display_title, "error": "2030 eklendi ancak 2029 silinemedi"})
            except Exception as exc:
                failed_upgrades.append({"old_title": old_title, "new_title": new_item.display_title, "error": f"Silme hatası: {exc}"})

            if delay > 0 and op_idx < total_ops:
                time.sleep(delay)

        # Yeni eklenenleri aktar
        for new_item in additions:
            op_idx += 1
            status, new_src_id, err_msg = add_single_source(
                client=client,
                scanner=scanner,
                notebook_id=notebook_id,
                item=new_item,
                tmp_dir=tmp_dir,
                idx=op_idx,
                total=total_ops,
            )
            if status == "added":
                added_report.append({"title": new_item.display_title, "category": new_item.category})
                _record_manifest_entry(sources_map, new_src_id, new_item)
            elif status == "empty":
                skipped_empty.append({"title": new_item.display_title, "reason": err_msg or ""})
            else:
                failed_additions.append({"title": new_item.display_title, "error": err_msg or ""})

            if delay > 0 and op_idx < total_ops:
                time.sleep(delay)

    # Manifest'i güncel canlı kaynaklarla eşitle
    final_live_ids = {s.get("id") for s in client.get_notebook_sources_with_types(notebook_id) if s.get("id")}
    sources_map = {k: v for k, v in sources_map.items() if k in final_live_ids}
    save_state_manifest(state_path, notebook_id, target_nb.title, sources_map)

    return {
        "mode": "kontrol-et",
        "notebook_id": notebook_id,
        "notebook_title": target_nb.title,
        "notebook_url": notebook_url,
        "upgraded_count": len(upgraded_report),
        "upgraded": upgraded_report,
        "added_count": len(added_report),
        "added": added_report,
        "still_2029_count": len(still_2029),
        "still_2029": still_2029,
        "still_missing_lessons": meta.get("still_missing_lessons", []),
        "skipped_empty": skipped_empty,
        "failed_count": len(failed_upgrades) + len(failed_additions),
        "failed_upgrades": failed_upgrades,
        "failed_additions": failed_additions,
    }


# ---------------------------------------------------------------------------
# Ana Akış ve Raporlama
# ---------------------------------------------------------------------------


def build_arg_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Google Drive'daki dönem/modül ders notlarını (2030 + 2029 eksik tamamlama), slaytları ve çıkmışları NotebookLM'e aktarır.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Örnekler:\n"
            "  %(prog)s d3 m2 --dry-run\n"
            "  %(prog)s d3 m4\n"
            "  %(prog)s d3 m2 kontrol et\n"
            "  %(prog)s --donem 3 --modul 2 --reuse-existing\n"
            "  %(prog)s d3 m4 --no-slides --include-but\n"
        ),
    )
    parser.add_argument("target", nargs="*", help="Hedef modül ve opsiyonel 'kontrol et' (örn: d3 m2, d3 m2 kontrol et)")
    parser.add_argument("--donem", type=int, help="Dönem numarası (örn: 3)")
    parser.add_argument("--modul", type=int, help="Modül numarası (örn: 4)")
    parser.add_argument("--title", type=str, help="Özel NotebookLM not defteri başlığı (varsayılan: D<Dönem> M<Modül>)")
    parser.add_argument("--cohort", type=int, default=2030, help="Birincil dönem giriş yılı/klasörü (varsayılan: 2030)")
    parser.add_argument("--fallback-cohort", type=int, default=None, help="Yedek dönem klasörü (varsayılan: cohort - 1)")
    parser.add_argument("--no-fallback", action="store_true", help="Birincil dönemde modül yoksa önceki döneme düşme")
    parser.add_argument("--no-2029-fill", action="store_true", help="2030'da eksik kalan dersleri 2029'dan tamamlama")
    parser.add_argument("--kontrol-et", action="store_true", help="Mevcut defteri kontrol et: 2030'a yeni eklenen derslerin 2030 halini yükleyip 2029 halini sil")
    parser.add_argument("--drive-folder-id", type=str, help="Doğrudan taranacak Google Drive klasör ID'si veya URL'si")
    parser.add_argument("--no-slides", action="store_true", help="Slayt ve Yansı klasörlerini hariç tut")
    parser.add_argument("--no-cikmis", action="store_true", help="Çıkmış soruları hariç tut")
    parser.add_argument("--no-labs", action="store_true", help="Laboratuvar (NYUS) notlarını hariç tut")
    parser.add_argument("--no-final", action="store_true", help="Final çıkmışlarını hariç tut (varsayılan: Final çıkmışları her zaman dâhildir)")
    parser.add_argument("--include-final", action="store_true", help=argparse.SUPPRESS)
    parser.add_argument("--include-but", action="store_true", help="Bütünleme çıkmışlarını da dâhil et")
    parser.add_argument("--include-audio", action="store_true", help="Ses klasörlerini hariç tutma")
    parser.add_argument("--reuse-existing", action="store_true", help="Aynı isimli not defteri varsa üzerine eksik kaynakları ekle")
    parser.add_argument("--max-sources", type=int, default=290, help="Maksimum kaynak limiti (varsayılan: 290)")
    parser.add_argument("--delay", type=float, default=0.4, help="Kaynak eklemeleri arası bekleme saniyesi (varsayılan: 0.4)")
    parser.add_argument("--dry-run", action="store_true", help="NotebookLM'e yazmadan bulunacak kaynakları listele")
    parser.add_argument("--json", action="store_true", help="Sonucu JSON formatında yazdır")
    return parser


def main(argv: list[str] | None = None) -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(line_buffering=True)
    if hasattr(sys.stderr, "reconfigure"):
        sys.stderr.reconfigure(line_buffering=True)
    parser = build_arg_parser()
    args = parser.parse_args(argv)

    donem, modul = parse_target_spec(args.target, args.donem, args.modul)
    kontrol_et = args.kontrol_et or has_kontrol_et_command(args.target)
    folder_id = extract_drive_id_from_input(args.drive_folder_id) if args.drive_folder_id else None

    if folder_id is None:
        if modul is None:
            parser.error("Modül belirtmelisiniz (örn: 'd3 m4' veya '--donem 3 --modul 4') ya da --drive-folder-id verin.")
        if donem is None:
            donem = 3
            print("[BİLGİ] Dönem belirtilmediği için varsayılan Dönem 3 kullanılıyor.", file=sys.stderr)

    target_title = args.title or (f"D{donem} M{modul}" if donem and modul else "Modül Notları")
    fallback_cohort = None if args.no_fallback else (args.fallback_cohort if args.fallback_cohort is not None else args.cohort - 1)
    state_path = get_state_path(donem, modul, target_title)

    # Drive tarayıcı arka ucunu seç
    gdrive_bin = find_gdrive_binary()
    if gdrive_bin:
        scanner: GDriveCLIScanner | LocalDriveMountScanner = GDriveCLIScanner(gdrive_bin)
        backend_name = "gdrive CLI"
    else:
        scanner = LocalDriveMountScanner()
        backend_name = "Yerel Google Drive Mount"

    if not args.json:
        mode_tag = " [KONTROL ET]" if kontrol_et else ""
        print(f"=== {target_title}{mode_tag} | Drive Tarama Başlatılıyor ({backend_name}) ===")

    try:
        items, meta = discover_sources(
            scanner=scanner,
            donem=donem,
            modul=modul,
            cohort=args.cohort,
            fallback_cohort=fallback_cohort,
            drive_folder_id=folder_id,
            include_audio=args.include_audio,
            no_slides=args.no_slides,
            no_labs=args.no_labs,
            no_cikmis=args.no_cikmis,
            include_final=not args.no_final,
            include_but=args.include_but,
            no_2029_fill=args.no_2029_fill,
        )
    except Exception as exc:
        print(f"[HATA] Drive taraması başarısız: {exc}", file=sys.stderr)
        return 1

    # Kaynak sınırı uygula
    trimmed_count = 0
    if len(items) > args.max_sources:
        trimmed_count = len(items) - args.max_sources
        items = items[: args.max_sources]
        meta["notices"].append(
            f"[UYARI] Toplam kaynak sayısı {args.max_sources} sınırını aştığı için en düşük öncelikli {trimmed_count} dosya kırpıldı."
        )

    counts_by_cat: dict[str, int] = {}
    counts_by_method: dict[str, int] = {}
    for it in items:
        counts_by_cat[it.category] = counts_by_cat.get(it.category, 0) + 1
        counts_by_method[it.import_method] = counts_by_method.get(it.import_method, 0) + 1

    if args.dry_run and not kontrol_et:
        summary = {
            "mode": "dry-run",
            "target_title": target_title,
            "backend": backend_name,
            "module_folder": meta["module_folder"],
            "fallback_module_folder": meta["fallback_module_folder"],
            "cikmis_folders": meta["cikmis_folders"],
            "catalog_count": meta["catalog_count"],
            "filled_from_2029": meta["filled_from_2029"],
            "still_missing_lessons": meta["still_missing_lessons"],
            "notices": meta["notices"],
            "total_sources": len(items),
            "trimmed_count": trimmed_count,
            "counts_by_category": counts_by_cat,
            "counts_by_method": counts_by_method,
            "skipped_folders_count": len(meta["skipped_folders"]),
            "skipped_files": meta["skipped_files"],
            "items": [asdict(i) for i in items],
        }
        if args.json:
            print(json.dumps(summary, ensure_ascii=False, indent=2))
        else:
            for note in meta["notices"]:
                print(note)
            print(f"Modül Klasörü  : {meta['module_folder']['name']} ({meta['module_folder']['id']})")
            if meta["fallback_module_folder"]:
                print(f"Yedek Klasör   : {meta['fallback_module_folder']['name']} ({meta['fallback_module_folder']['id']})")
            if meta["cikmis_folders"]:
                c_names = ", ".join(c["name"] for c in meta["cikmis_folders"])
                print(f"Çıkmış Klasörü : {c_names}")
            if meta["catalog_count"]:
                print(f"Ders Listesi   : {meta['catalog_count']} ders (Takip Tablosu)")
            print(f"Toplam Kaynak  : {len(items)} (Atlanan klasör: {len(meta['skipped_folders'])}, Atlanan dosya: {len(meta['skipped_files'])})")
            print(
                "Kategori Dağılımı: "
                + ", ".join(f"{CATEGORY_LABELS.get(k, k)}={v}" for k, v in counts_by_cat.items())
            )
            print(
                "Aktarım Yöntemi  : "
                f"Doğrudan Drive={counts_by_method.get('drive_direct', 0)}, "
                f"Metin Çıkarma (.pptx/.ppt/.docx/.doc)={counts_by_method.get('text_extract', 0)}"
            )
            if meta["filled_from_2029"]:
                print(f"\n--- 2030'da Olmayıp 2029'dan Tamamlananlar ({len(meta['filled_from_2029'])}) ---")
                for f in meta["filled_from_2029"]:
                    st = f" [{f['status']}]" if f.get("status") else ""
                    print(f"  + {f['lesson']}{st} -> [2029] {f['file']}")
            if meta["still_missing_lessons"]:
                print(f"\n--- Eksik Dersler (Ne 2030'da Ne 2029'da Bulundu: {len(meta['still_missing_lessons'])}) ---")
                for m in meta["still_missing_lessons"]:
                    print(f"  ! {m['lesson']} [{m['status']}]")
            print("\n--- Bulunan Kaynaklar ---")
            for idx, it in enumerate(items, start=1):
                lbl = CATEGORY_LABELS.get(it.category, it.category)
                method_tag = "Drive" if it.import_method == "drive_direct" else "Metin"
                print(f"  {idx:3d}. [{lbl:<6} | {method_tag:<5}] {it.display_title}")
            print("\n[DRY-RUN] NotebookLM üzerinde herhangi bir değişiklik yapılmadı.")
        return 0

    # Canlı NotebookLM bağlantısı (--kontrol-et veya normal aktarım)
    for note in meta["notices"]:
        if not args.json:
            print(note)

    try:
        client = connect_notebooklm()
    except Exception as exc:
        print(f"\n[HATA] {exc}", file=sys.stderr)
        return 2

    try:
        if kontrol_et:
            ctrl_result = kontrol_et_notebook(
                client=client,
                scanner=scanner,
                items=items,
                meta=meta,
                target_title=target_title,
                state_path=state_path,
                delay=args.delay,
                dry_run=args.dry_run,
            )
            if args.json:
                print(json.dumps(ctrl_result, ensure_ascii=False, indent=2))
            else:
                print(f"\n=== KONTROL ET RAPORU ({ctrl_result['notebook_title']}) ===")
                print(f"NotebookLM Link : {ctrl_result['notebook_url']}")
                if args.dry_run:
                    print(f"Yükseltilecek (2029 -> 2030) : {len(ctrl_result['upgrades'])}")
                    for u in ctrl_result["upgrades"]:
                        print(f"  ⬆️  {u['old_title']}  ==>  {u['new_title']}")
                    print(f"Yeni Eklenecek Kaynak       : {len(ctrl_result['additions'])}")
                    for a in ctrl_result["additions"]:
                        print(f"  ➕ {a['title']}")
                    print(f"Hâlâ 2029 Yedeğinde Kalan   : {len(ctrl_result['still_2029'])}")
                    print("\n[DRY-RUN] NotebookLM üzerinde herhangi bir değişiklik yapılmadı.")
                else:
                    print(f"⬆️  2029 -> 2030 Yükseltilen : {ctrl_result['upgraded_count']}")
                    for u in ctrl_result["upgraded"]:
                        print(f"    {u['old_title']}  ==>  {u['new_title']}")
                    print(f"➕ Yeni Eklenen Kaynak      : {ctrl_result['added_count']}")
                    print(f"⏳ Hâlâ 2029'da Kalan       : {ctrl_result['still_2029_count']}")
                    if ctrl_result["still_missing_lessons"]:
                        print(f"⚠️  Hâlâ Eksik Dersler      : {len(ctrl_result['still_missing_lessons'])}")
                        for m in ctrl_result["still_missing_lessons"]:
                            print(f"    - {m['lesson']} [{m['status']}]")
                    if ctrl_result["failed_count"]:
                        print(f"❌ Başarısız İşlem         : {ctrl_result['failed_count']}")
            return 0 if ctrl_result.get("failed_count", 0) == 0 else 3

        upload_result = upload_to_notebooklm(
            client=client,
            scanner=scanner,
            items=items,
            target_title=target_title,
            reuse_existing=args.reuse_existing,
            delay=args.delay,
            state_path=state_path,
        )
    finally:
        try:
            client.close()
        except Exception:
            pass

    final_report = {
        "mode": "live",
        "module_folder": meta["module_folder"],
        "fallback_module_folder": meta["fallback_module_folder"],
        "cikmis_folders": meta["cikmis_folders"],
        "filled_from_2029": meta["filled_from_2029"],
        "still_missing_lessons": meta["still_missing_lessons"],
        "notices": meta["notices"],
        "total_discovered": len(items),
        "counts_by_category": counts_by_cat,
        **upload_result,
    }

    if args.json:
        print(json.dumps(final_report, ensure_ascii=False, indent=2))
    else:
        print("\n=== AKTARIM TAMAMLANDI ===")
        print(f"Not Defteri     : {upload_result['notebook_title']}")
        print(f"NotebookLM Link : {upload_result['notebook_url']}")
        print(f"Eklenen Kaynak  : {upload_result['added_count']}")
        print(f"Zaten Mevcut    : {upload_result['skipped_existing_count']}")
        print(f"Boş/Görsel Atln.: {upload_result['skipped_empty_count']}")
        if meta["filled_from_2029"]:
            print(f"2029 Tamamlama  : {len(meta['filled_from_2029'])} ders [2029] etiketiyle eklendi")
        if meta["still_missing_lessons"]:
            print(f"Eksik Dersler   : {len(meta['still_missing_lessons'])} ders henüz hiçbir dönemde yok")
        print(f"Başarısız       : {upload_result['failed_count']}")
        if upload_result["failed"]:
            print("Başarısız Dosyalar:")
            for f in upload_result["failed"]:
                print(f"  - {f['title']}: {f['error']}")

    return 0 if upload_result["failed_count"] == 0 else 3


if __name__ == "__main__":
    raise SystemExit(main())
