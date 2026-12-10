-- Tıp Fakültesi Soru Çözüm Botu yerel veritabanı (arka uç db.py ve uygulama DB.swift aynı şemayı kullanır)
PRAGMA journal_mode=WAL;

-- Ayrıştırılmış sorular. id = "<exam_id>_<q_index>" (çözüm önbelleğinin eski dosya adıyla aynı)
CREATE TABLE IF NOT EXISTS questions (
    id TEXT PRIMARY KEY,
    exam_id TEXT NOT NULL, exam_name TEXT, exam_year TEXT,
    donem INTEGER, modul INTEGER,
    q_index INTEGER, q_number INTEGER, label TEXT, section TEXT, page INTEGER,
    text TEXT, answer_key TEXT,        -- answer_key: PDF'teki cevap anahtarı harfi (varsa)
    text_hash TEXT,                    -- normalize metnin özeti: tekrar eden soruları bulmak için
    updated REAL,
    multi INTEGER                      -- 1: final/büt/tüm (dönem sonu) sınavı: yalnızca çözümde kullanılır, istatistiklere girmez
);
CREATE INDEX IF NOT EXISTS q_mod ON questions(donem, modul);
CREATE INDEX IF NOT EXISTS q_hash ON questions(text_hash);

-- Model çözümleri (soru başına son çözüm)
CREATE TABLE IF NOT EXISTS solutions (
    qid TEXT PRIMARY KEY,
    markdown TEXT, mode TEXT, answer TEXT,   -- answer: çözümden çıkarılan şık harfi
    lesson TEXT, teacher TEXT, note_file TEXT, note_id TEXT,
    label TEXT, exam_id TEXT, exam_name TEXT, exam_year TEXT, q_index INTEGER, q_number INTEGER,
    donem INTEGER, modul INTEGER,
    chat TEXT,                               -- JSON [{role,text}]
    date REAL
);
CREATE INDEX IF NOT EXISTS s_date ON solutions(date);

-- Öğrencinin kendi denemeleri (madde 11–14)
CREATE TABLE IF NOT EXISTS attempts (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    qid TEXT, choice TEXT, correct INTEGER, seconds REAL, error_type TEXT, date REAL
);

-- Ders notu parçaları (indeksleme)
CREATE TABLE IF NOT EXISTS chunks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    donem INTEGER, modul INTEGER, note_id TEXT, note_name TEXT, lesson TEXT, teacher TEXT,
    idx INTEGER, page INTEGER, text TEXT
);
CREATE INDEX IF NOT EXISTS c_note ON chunks(note_id, idx);
CREATE INDEX IF NOT EXISTS c_mod ON chunks(donem, modul);

-- Soru → ders notu parçası eşlemesi. Parça (note_id, chunk_idx) ile bağlanır (chunks yeniden kurulsa da kopmaz).
-- method: idf | model | disi (Final/Büt'teki başka modül sorusu: note_id/lesson boş)
CREATE TABLE IF NOT EXISTS mappings (
    qid TEXT PRIMARY KEY,
    note_id TEXT, chunk_idx INTEGER, lesson TEXT, teacher TEXT,
    score REAL, margin REAL, method TEXT,
    date REAL
);
CREATE INDEX IF NOT EXISTS m_note ON mappings(note_id);

-- Bilgi kartları (madde 20)
CREATE TABLE IF NOT EXISTS cards (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    note_id TEXT, lesson TEXT, chunk_id INTEGER, kind TEXT, front TEXT, back TEXT,
    box INTEGER DEFAULT 1, due REAL, date REAL
);

-- Çalışma planı (madde 25)
CREATE TABLE IF NOT EXISTS plan (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    day TEXT, kind TEXT, ref TEXT, title TEXT, minutes INTEGER, done INTEGER DEFAULT 0,
    donem INTEGER, modul INTEGER
);
-- Soru tekrarı (Leitner kutuları; madde 13)
CREATE TABLE IF NOT EXISTS qreview (qid TEXT PRIMARY KEY, box INTEGER DEFAULT 1, due REAL, last REAL);

-- "Bu çözüm yanlış" geri bildirimleri (madde 10)
CREATE TABLE IF NOT EXISTS feedback (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    qid TEXT, reason TEXT, old_answer TEXT, date REAL
);

-- Anahtar-değer ayarlar / meta (sınav tarihi, şema sürümü vb.)
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT);

-- Tekrar eden / benzer soru grupları (madde 15–16). kind: ayni (aynı soru) | benzer (aynı kavram)
CREATE TABLE IF NOT EXISTS qgroups (qid TEXT, gid TEXT, kind TEXT, PRIMARY KEY (qid, kind));
CREATE INDEX IF NOT EXISTS g_gid ON qgroups(gid);

-- Güvenilir eşlemeler (ısı haritası, ağırlık, plan, öğrenme, çalışma bunu kullanır):
-- yalnızca son 4 yılın (en son sınav yılı − 3) tek sınav dosyaları (final/büt, toplu, haftalık ve 160+ soruluk derlemeler hariç), model/Opus kararı ya da belirgin idf (ders farkı ≥ 1.15).
-- uq: aynı soru farklı yıllarda/kopyalarda bir kez sayılsın diye tekrar grubu kimliği.
DROP VIEW IF EXISTS solid;
CREATE VIEW solid AS
SELECT m.qid, m.note_id, m.chunk_idx, m.lesson, m.method, q.donem, q.modul, q.exam_id, q.exam_year, q.text,
       COALESCE(g.gid, q.text_hash, q.id) AS uq
FROM mappings m JOIN questions q ON q.id = m.qid
LEFT JOIN qgroups g ON g.qid = m.qid AND g.kind = 'benzer'   -- aynı soru (yeniden yazılmış/şıkları karışık) bir kez
WHERE m.note_id IS NOT NULL AND COALESCE(q.multi, 0) = 0 AND q.exam_year GLOB '20[0-9][0-9]'
  AND CAST(q.exam_year AS INTEGER) >= (SELECT CAST(MAX(exam_year) AS INTEGER) - 3 FROM questions WHERE exam_year GLOB '20[0-9][0-9]')   -- son 4 yıl
  AND q.exam_id IN (SELECT exam_id FROM questions GROUP BY exam_id HAVING COUNT(*) <= 160)   -- 160+ soruluk dosya = yıllar boyu derleme
  AND lower(q.exam_name) NOT LIKE '%hafta%' AND q.exam_name NOT GLOB '*[Mm][0-9][Hh][0-9]*'   -- haftalık çıkmış derlemeleri (Hafta 1, D3M2H1…)
  AND (m.method IN ('opus', 'gemini', 'model') OR (m.method = 'idf' AND m.margin >= 1.15));
