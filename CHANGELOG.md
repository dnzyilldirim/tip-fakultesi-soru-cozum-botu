# Değişiklikler

## 0.9.2 — 2026-12-07

### Değişenler
- Uygulamanın adı **Tıp Fakültesi Soru Çözüm Botu** oldu; kurum adı ve logosu kaldırıldı, yerine özgün Asklepios asası logosu geldi.
- Giriş ekranındaki imza büyütüldü.
- Çözülmekte olan soru, soru şeridinde yumuşak "nefes alan" bir vurguyla gösterilir.
- Giriş yapılmadan önce arayüzde yalnızca "soru" ifadesi kullanılır.

### Eklenenler
- İlk açılışta ders notlarının **yerel indirmeden** mi **NotebookLM'den** mi okunacağı seçilir (sonradan Ayarlar'dan değiştirilebilir).
- Hiçbir hesaba giriş yapılmadan da uygulama açılır; ekranda "Giriş yapmanız gerekmektedir" uyarısı ve giriş düğmesi görünür.
- Çift tıklanabilir `Kurulum.command`; kurulum bitince uygulama otomatik açılır.

### Düzeltilenler
- Uygulama tek pencere olarak açılır (bazı ilk açılışlarda pencerenin görünmemesi giderildi).

## 0.9.1 — 2026-12-07

### Hız
- **Birlikte modu paralel:** Ana model hemen yazmaya başlar; ikinci görüş aynı anda hazırlanıp çözümün sonuna eklenir. Örnek soruda ilk yazı ~90 sn → ~8 sn, toplam ~2 dk → ~30 sn.
- **Sonraki soru önceden çözülür:** Bir çözümü okurken sıradaki soru arka planda çözülür, tıklayınca anında açılır (Ayarlar'dan kapatılabilir).
- Yavaş modeller (Gemini Orchestrator) model seçiminde işaretlenir.

### Eklenenler
- `install.sh`: neyin kurulacağını listeleyip onay alan kurulum scripti.
- Dönem, seçilen Drive klasörünün adından anlaşılır; dönem seçimi Ayarlar'a taşındı.

### Değişenler
- Tek modele giriş yapılmışsa Birlikte ve Ekstra detay modları gizlenir.
- Özet paneli dar alanda içeriği panel genişliğine göre ölçekler; başlıklar orantılı küçülür.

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
