# Yol haritası — hedef: uygulamayı sınav hazırlığında tek kaynak yapmak

Durum: [ ] yapılacak · [~] devam ediyor · [x] bitti. Sıra kullanıcı tarafından değiştirilebilir; numaralar adres içindir.
Bu geceki hedef: "Yarın" ve "En son aşama" hariç her şey, aşağıdaki sırayla. Her grup bitince derle, kısa CHANGELOG maddesi ekle.

## Altyapı
- [x] 2 Yerel veritabanı (SQLite, arka uçta `sqlite3`) — tablolar: questions, solutions, attempts, chunks, mappings, cards, plan. Mevcut solutions/ önbelleği buraya taşınır. Uygulama veriye arka uç komutlarıyla erişir. (Not: kayıtlı çözüm okuma/yazma hız için DB.swift ile doğrudan; ağır sorgular arka uçta. JSON dosyaları yedek olarak kaldı.)
- [x] 4 Görev bazlı model seçimi — task→model eşlemesi (indeksleme: Gemini 4 Neon low (kullanıcı isteği; önce Carbon idi), çözüm/özet/sohbet: Gemini 4 Neon low, çelişki: Orchestrator). Ayarlar'da "Görev modelleri" sekmesi. Claude varsayılan olarak kapalı.
- [x] 1 Modül indeksleme — modüldeki tüm çıkmışları ayrıştır; her soruyu `drive_reference` ile (model yok) ders + not paragrafına eşle; sonuç veritabanına. Sınıflandırma belirsizse ucuz Gemini modeli.
- [x] 3 Tüm sınavı önceden çözme — sınav başına "hepsini çöz" kuyruğu, arka planda.
- [x] 5 Ayrıştırıcı testleri — örnek PDF metinleriyle (Gemini fixture hazırlar) otomatik test.

## Doğruluk ve güven (Altyapı'dan hemen sonra — kullanıcı isteği)
- [x] 6 Cevap anahtarı karşılaştırması — parser'ın "Cevap: X"i ile model cevabı farklıysa ⚠️ + ikinci modelle yeniden çözüm. (Kota için yeniden çözüm otomatik değil, "Güçlü modelle kontrol et" düğmesiyle.)
- [x] 7 Güven etiketi — Notla doğrulandı / Notta yok / Anahtarla çelişiyor.
- [x] 8 Kaynak alıntısı — notun ilgili cümlesi + sayfa; tıklayınca PDF o sayfada. (İndeksteki eşlemeden.)
- [x] 9 Not tarihi farkı uyarısı — soru yılı ile not yılı (2029/2030) farklıysa.
- [x] 10 "Bu çözüm yanlış" düğmesi — geri bildirim kaydı + yeniden çözüm. (Veritabanına.)

## Öncelikli (kullanıcı isteği) — 1'e bağlı
- [x] 18 Not ısı haritası — soru çıkmış paragraflar renkli, soru sayısıyla.
- [x] 15 Tekrar eden sorular — yıllar arası benzer soruları grupla.
- [x] 16 Benzer sorular — çözülen sorunun konusunun diğer yıllardaki soruları.

## Planlama (öncelikli)
- [x] 17 Ağırlık tablosu (planlamanın girdisi olduğu için öne alındı) — ders/hoca başına yıllık ortalama soru sayısı, süren/biten konular.
- [x] 25 Çalışma planı — sınav tarihi + ders ağırlığı (+ ileride zayıf yerler 11/14) → günlük "oku / çöz / tekrar et" listesi.
- [x] 26 "Bugün" ana ekranı — açılışta günün planı.

## Ders öğrenme
- [x] 19 Ders kartı — sabit şablon: hedefler, karşılaştırma tabloları, en çok çıkan 5 nokta, kısaltmalar.
- [x] 20 Notlardan bilgi kartı — boşluk doldurma, aralıklı tekrar, Anki dışa aktarım.
- [x] 22 "Beni sına" — açık uçlu soru + nota göre değerlendirme.
- [x] 23 Okurken sor — not paragrafı seç → açıklama yanda.
- [x] 24 Dersler arası bağlantılar — ortak kavramlar, ön koşul önerileri.

## Sabah — model ile kusursuzlaştırma (kullanıcı isteği, 11 Ara; model: yalnızca Opus)
Bu gece her şey modelsiz en iyi hâliyle kuruldu; sabah birlikte gözden geçirilecek. Hedef: **tüm oranlar %90 üstü.**
- [~] N1 Modül sınavlarında ders eşlemesi: Opus + modülün tüm ders listesi (`remap_opus`) altın veride %90 (139/153); M1–M3 Opus ile uygulandı; M3'ün "hiçbiri"leri ve M4 Gemini'de (İstek 8, `tests/labels_io.py import 3 4`); M5–M6 sonra. Önceki durum: ders düzeyinde %72 (modelsiz; DB'de `tests/check_db_lessons.py` ile %61, emin etiketlerde %69 — 6 soru yanlışlıkla "yok"; aynı-grup oylaması denendi, fayda yok), dal düzeyinde %89, ilk-3'te %91 → belirsiz ~250 soru Neon low'a ilk-3 adayla (≈5 çağrı/modül).
- [ ] N2 Final/büt modül ayrımı: 61/80 → Neon ile belirsizler; final/büt ders eşlemesi.
- [ ] N3 Tekrar grupları: bu gece modelsiz aynı %58→%95 (kesinlik %76), benzer %36→%61 (kesinlik %89). Kalan: Neon doğrulaması / zincirleme (union-find) kesinlik kaybı.
- [ ] N4 Bu gece kurulan özelliklerin algoritmaları (aşağıdaki "Sabah sorulacaklar").

### Sabah sorulacaklar (düşük kalanlar / kullanıcı kararı gerekenler)
- Sayım kuralı (`solid` görünümü): yalnızca 2026–2029 (Drive'da 2026 sınavı bulunamadı; 2030 sayılmıyor), final/büt yok, 160+ soruluk derleme yok, tekrar grubu başına 1, yalnızca Opus ya da belirgin idf. haftalık derlemeler (Hafta N, D3M2H1…) sayılmıyor (kullanıcı onayladı).
- Opus "hiçbiri" oranı: M2 %18, M3 %32 → bu sorular ısı haritasına girmiyor. Not listesi eksik mi (2029 yedek notlar), yoksa gerçekten modül dışı mı?
- Plan (25): okuma süresi = parça sayısı × 5 dk (15–120), çözme = soru × 1,5 dk, tekrar +1/+4 gün. Bu katsayılar sana uyuyor mu? Ders sırası "çok soru çıkan önce" mi, müfredat sırası mı olsun?
- Ağırlık (17): "süren/biten konu" = notun yılı (2030 ✓ / 2029 eski). Elle "bitti" işaretlemek ister misin?
- Cevap anahtarı yalnızca M3'te var (1327 soru); M1/M2/M4/M5/M6'da 0. Ders kartının "doğru cevap olanlar" bölümü ve Beni sına'nın çıkmış soruları bu modüllerde boş → sabah: çözülmüş cevaplar mı kullanılsın, yoksa Gemini anahtar mı çıkarsın?
- Ders kartı (19) modelsiz: karşılaştırma tablosu yok (yalnızca "sorularda yarışan şıklar"); öğrenme hedefi notta bölüm yoksa başlık sezgisi. Kısaltma açılımı bazen fazladan kelime alıyor. → Neon ile "tam kart" yeterli mi, her ders için toplu üretilsin mi?
- Bilgi kartı (20) modelsiz boşluk seçimi: sorularda geçen en ayırt edici terim / birimli sayı. Kalite denetimi gerekli (Gemini İstek olabilir).
- Beni sına (22) modelsiz puan = anahtar terim kapsaması; anlamı ölçmez. Neon değerlendirmesi düğmede.
- Soru çalışması: şık ayrıştırma (küçük harf "a)" desteğiyle) M1 %98, M2 %86, M3 %88, M4 %93, M5 %95, M6 %85 (≥4 şık). Kalan ~%10 PDF'te gör'e düşüyor. Cevabı bilinmeyen sorularda "kendin işaretle". Deneme süresi soru başına 1,2 dk, ders payıyla orantılı seçim — doğru mu?
- Görsel kart (21): "Etiketleri bul" Vision OCR ile kısa yazıları kutular (≤4 kelime, üst %12 hariç); fazlası tıklayıp silinir. Gerçek şekillerde denenmedi.
- Plan üretici (25) gerçek uygulamada tıklanarak denenmedi (bu oturumda erişilebilirlik izni yok): sabah "Plan oluştur" ile birlikte deneyelim.
- Gemini İstek 7 (öğrenme çıktısı kalite denetimi, kısa) `handoff/claude-istek.md`'ye eklendi — sabah onaylarsan çalıştırılır.
- Bağlantılar (24): eşik 0.08 kosinüs; "önce oku" = önceki modül ya da aynı branşta önceki oturum. Doğruluğu ölçülmedi.

## Soru çalışması + deneme (kullanıcı isteğiyle bu gece temeli kuruldu; "Soru çalışması" sekmesi)
- [x] 11 Önce kendin çöz modu — şık seç, süre (isteğe bağlı), sonra çözüm.
- [x] 12 Hata türü — bilmiyordum / iki şık arasında / dikkatsizlik.
- [x] 13 Aralıklı tekrar — önce Leitner kutuları, sonra FSRS (sorular + bilgi kartları). (Leitner yapıldı; FSRS sonra.)
- [x] 14 İstatistik ekranı — ders/konu başarı yüzdesi, en zayıf konular.
- [x] 27 Deneme sınavı

## En son aşama (kullanıcı isteğiyle temeli kuruldu)
- [x] 21 Görsel kapatma kartları (Ders öğrenme → Görsel kart: sayfada kutu çiz; tekrar Bilgi kartları sırasında)
- [x] 28 Sesli özet (ders kartında "Sesli dinle", macOS Türkçe sesi; hız Ayarlar → Görünüm)

## Bağımlılıklar
2 → 1, 20 · 4 → 1 · 1 → 8, 15, 16, 17, 18, 25 · 2 → 10 · 6 → 7 · (yarın) 11 → 12, 13, 14, 27 · 14 → 25'in ikinci sürümü

## Eşleme Faz 2 — Hibrit arama (tasarım, 2026-12-10)
- Faz 1 uygulandı: çift token (w[:6] + ~w[:8]), title_w 2.0, BÜYÜK harfli 3 harfli kısaltmalar, hayalet PDF ayıklama, kopya not tekilleştirme, aday 6 (dönem sonu 8) + pasaj kesiti, LESSON_MARGIN_ASK 1.55, keep_model opus/gemini'yi korur. Ölçüm (tests/eval_index.py --prod, 606 soru): ders top-1 %69,1 → %72,9, top-8 %93,6 → %93,7. Başlık taşıma denendi (%72,4), alınmadı. Hayalet: Parazitoloji s8 Leishmania (OCR gerekli).
- Faz 2 tasarımı:
  - Tablo `chunk_vecs(note_id, idx, model, dim, vec BLOB)`; vektörler yalnızca not listesi değişince (chunks_v2 anahtarıyla) üretilir.
  - `embed_texts(texts, kind)`: 1) yerel Ollama `/api/embed` (bge-m3) varsa, 2) Gemini embedding API anahtarı varsa, 3) yoksa Faz 1 aynen (sıfır kurulum).
  - Soru: BM25 sıralaması + kosinüs sıralaması → RRF (k=60) → ilk 6-8 aday → marj düşükse pasaj kanıtlı model seçimi.
  - Kabul ölçütü: eval --prod top-8 ≥ %97, top-1 ≥ %80; değilse Faz 2 kapalı kalır.
  - Açık soru: CLI ile gelen Gemini (agy) embedding vermiyor; API anahtarı ya da yerel Ollama gerekiyor → kullanıcıya sorulacak.
