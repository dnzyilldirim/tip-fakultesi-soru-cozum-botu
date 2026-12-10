# Değişiklikler

## Geliştirme (yerel)
### Düzeltilenler
- Çalışma süresi sayacı: üst çubukta bugünkü süre ve hedef ilerlemesi; uygulama öndeyken sayar, 3 dk hareketsizlikte durur, hareketle sürer. İstatistik: günlük hedef, bu hafta hedefe ulaşılan gün, seri, son 14 gün (ders/soru/5'li çözüm dağılımı), derslere göre süre; ders ilerleme yüzdesi (not, ders kartı, bilgi kartları, sorular; ders başlığında da görünür); çıkmışlarda sınav başına incelenen, notuna bakılan, 5'li çözülen, kendin çözdüğün soru ve doğru oranı.
- Liquid Glass arayüz: Çözüm/Çalışma ve ders sekmeleri kayan cam kapsül; Not ve görsel kart araçları yüzen cam çubukta; bilgi kartı ve soru düğmeleri cam; şıklarda dairesel rozet, üzerine gelince vurgu, yumuşak geçişler. Ders kartında "Sınav Mantığı" ve "Altın Kural" vurgu kartında, okuma kolonu 740 pt. Okuma yüzeyleri düz kalır; "Saydamlığı azalt" açıkken cam yerine düz yüzey.
- Beni sına: "Eksik noktayı bilgi kartı yap" — değerlendirmede eksik çıkan bilgi tek tıkla tekrar kuyruğuna. Bugün: geciken maddeler "Kalan günlere yeniden dağıt" ile sınava kadar en boş günlere kayar (bitenler korunur). Görsel kart: "Hepsini gizle, sırayla sor" modu.
- Güncel notlarda karşılığı olmayan modül soruları 2028 ders notlarından eşleniyor ("[2028] …" dersleri; M3'te +25 soru).
- Eşleme Faz 1: çift token (6+8 harf), büyük harfli 3 harfli kısaltmalar, ders adı ağırlığı 2, kopya ve metinsiz (görsel) not ayıklama, modele 6–8 aday + not kesiti, belirsizlik eşiği 1,55. Modelsiz ders isabeti %69,1 → %72,9.
- Eşleme Faz 2: Ayarlar → Hesaplar'a Gemini API anahtarı girilirse soru–ders eşlemesi BM25 + anlamsal arama (RRF) ile yapılır; anahtar yoksa Faz 1 aynen çalışır.
- Bilgi kartları model ile yazılıyor (ayırt edici bilgiye boşluk; çıkmışlarda sorulan bilgi önce); Beni sına cevabı modelle de değerlendiriliyor.
- Uygulama Çözüm'den açılır; Çalışma'ya geçince en son çalışılan ders ve sekmesi açılır. Giriş ekranında "Son işlemler": çözülen sorular ve çalışılan dersler (tıklayınca kalınan sekmeyle açılır).
- Çalışma → ders → "Not" sekmesi: ders notunu doğrudan oku (PDF, soru çıkmış yerler turuncu; ya da büyütülebilir düz metin).
- Hepsini çöz: Durdur süren çözümleri de keser. Ders kartı/bilgi kartı üretimi sekme değişse de arka planda sürer.
- PDF madde işaretleri (Wingdings) artık "?" görünmüyor.
- Doğru cevap önceliği: 5 aşamalı çözüm (NotebookLM dâhil) → PDF anahtarı → model cevabı (anahtarsız sorular için, "model cevabı" diye gösterilir). Çözüm yapılınca aynı sorunun kopyalarına da yayılır.
- Aralıklı tekrar FSRS-4.5 (kartlar ve sorular).
- Metni okunamayan görsel slayt notları yazı tanımayla okunuyor; şıkları ayrılamayan sorular modelle bölünüyor; önkoşul önerisinde başka modülün oturum numarası karşılaştırılmıyor.
- NotebookLM'de "D<dönem> M<modül>" adlı yeni defter açılınca o modül arka planda kendiliğinden derlenir (açılışta ve 30 dk'da bir bakılır); uygulamanın oluşturduğu defterler bu adla açılır.
- Eşleme aday seçimi: önce Gemini API (gemini-3.5-flash, 503/429'da tekrar), olmazsa İndeksleme modeli (varsayılan Gemini 4 Hydrogen); adaylara ders alt başlıkları ve iki pasaj eklenir; tıbbi kısaltma açılımı.
- Drive bağlanıp sorular indekslenince model aşamaları (ders seçimi, eski yıl notları, tekrar grupları) kendiliğinden çalışır; kartı olmayan ders açılınca kart kendiliğinden oluşur.
- Ders kartı: örnek kartlardan çıkarılan biçim kuralları, kesin sayım satırı; modelin bulduğu yanlış eşlenmiş sorular otomatik doğru derse taşınıyor.

## Yayınlanmamış

### Görsel kart ve sesli özet
- Ders notu sayfasında etiketlerin üstüne kutu çizerek (ya da "Etiketleri bul" ile otomatik) görsel kapatma kartı; ders kartını Türkçe sesle dinleme.

### Soru çalışması
- Yeni "Soru çalışması" sekmesi: önce kendin çöz (şık seç, isteğe bağlı süre, A–E tuşları), hata türü, tekrar kutusu (Leitner), ders payına göre süreli deneme sınavı, istatistik (başarı, en zayıf dersler, son 14 gün). Plan zayıf dersleri öne alır.

### Ders öğrenme
- Yeni "Ders öğrenme" sekmesi: ders kartı (hedefler, en çok çıkan 5 nokta, kısaltmalar, yarışan şıklar), bilgi kartları (aralıklı tekrar, Anki'ye aktarma), Beni sına, Okurken sor, dersler arası bağlantılar. Hepsi modelsiz; model yalnızca "Model ile…" düğmelerinde.

### Çalışma planı
- Yeni "Çalışma planı" sekmesi: Bugün ekranı (açılışta günün planı, tekrar bekleyen kart/soru sayısı), sınav tarihine göre otomatik plan, ders ağırlık tablosu (soru sayısı, yıllık ortalama, pay, eğilim, not yılı).

### Altyapı
- Yerel veritabanı (SQLite): kayıtlı çözümler ve sohbetler veritabanına taşındı (eski dosyalar yedek olarak duruyor).
- Görev bazlı model seçimi: Ayarlar > Görev modelleri. Varsayılan: çözüm/özet/sohbet Gemini 4 Neon low, indeksleme Gemini 4 Carbon low, anahtarla çelişen sorular Orchestrator. Claude varsayılan olarak kapalı.
- Modül indeksleme: modüldeki sınavlar (2018 ve sonrası) ayrıştırılıp her soru ders notundaki ilgili paragrafa eşlenir; belirsiz olanlar ucuz modele sorulur. Sol menüde durum satırı.
- Tüm sınavı önceden çözme: soru şeridinin üstündeki "Hepsi" düğmesi.

### Doğruluk ve güven
- Çözümün üstünde güven şeridi: "Notla doğrulandı / Notta yok / Anahtarla çelişiyor".
- PDF'teki cevap anahtarı çözümle farklıysa uyarı ve "Güçlü modelle kontrol et" (varsayılan Orchestrator).
- Kaynak alıntısı: ders notundaki ilgili cümle ve sayfa; tıklayınca not o sayfada açılır.
- Soru ile ders notu farklı yıllara aitse uyarı.
- "Bu çözüm yanlış" düğmesi: gerekçe kaydedilir, soru yeniden çözülür.

### Isı haritası ve tekrar eden sorular
- Üstte ana sekmeler: Çözüm (değişmedi) · Isı haritası · Çalışma planı · Ders öğrenme.
- Isı haritası: derslere ve not paragraflarına göre kaç farklı soru çıktığı; paragrafa tıklayınca o sorular listelenir, not o sayfada işaretli açılır.
- Çözüm ekranında kısa sıklık bilgisi (bu dersten kaç soru, modülün yüzde kaçı, bu soru başka sınavlarda çıktı mı) ve tekrar eden/benzer sorular.
- Soru şeridinde başka yıllarda da çıkmış sorular turuncu noktayla işaretlenir.

### Düzeltilenler
- Tekrar eden / benzer soru grupları çok daha fazla eşleşme buluyor (toplu dosyalardaki kopyalar artık sayımı bozmuyor).
- Eşleme: dönemdeki tüm modüllerin notlarıyla karşılaştırma (final/büt'te başka modül soruları ayrılır), konusu notlarda olmayan sorular zorla eşlenmez, Türkçe büyük harf/NFD dosya adları, bozuk kodlanmış ders adları.
- İndeksleme: final/bütünlemedeki başka modül soruları ayrılır; eşleme–not bağlantısı kalıcı; bozuk metinli sayfalar OCR ile okunur.
- Ayrıştırıcı: noktalamasız cevap anahtarı tabloları, "Soru 12:" biçimli çözümler, tek hücreye düşen tablo satırları, tekrar basılmış soru numaraları ve karma (kısmen taranmış) sayfalar.

## 0.9.2 — 2026-12-07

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
