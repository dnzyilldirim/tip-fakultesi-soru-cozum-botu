# Değişiklikler

## 0.9.0 — 2026-12-07

İlk yayımlanan sürüm.

### Eklenenler
- Giriş ekranı: logo, animasyonlu bağlantı kontrolü, giriş yapılmamış servisler için **Giriş yap** butonu, ilk açılışta dönem/modül seçimi, son çözülen sorular, **Nasıl kullanılır?** sayfası.
- Drive dönem klasörü seçici: tarama, kullanıcının seçtiği toplu klasörden başlar.
- Çıkmış tarayıcı: Drive'dan yıl yıl listeleme; toplu PDF'lerde yıl bölümleri.
- Soru ayrıştırıcı: çift sütun, öncül listeleri, cevap anahtarı (tablo biçimi dahil), taranmış sayfalar için OCR.
- 5 aşamalı çözüm; Tekil, Birlikte ve Ekstra detay modları; Claude, Gemini ve GPT (Codex) desteği.
- Çözümün altında sohbet bölmesi; geçmiş soru başına saklanır.
- Ders/hoca bilgisi, ders özeti ve tam ders notu paneli.
- Ders notlarının yerelde aranması (hızlı kaynak); NotebookLM isteğe bağlı.
- NotebookLM defteri olmayan modüller için otomatik defter oluşturma.
- Ayarlar: yazı tipi, boyut, satır aralığı; hesaplar ve Drive klasörleri.
- `TEST=1 ./build.sh` ile sıfırdan açılan, ayrı profilli test kopyası.
