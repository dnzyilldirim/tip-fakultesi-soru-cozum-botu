<h1 align="center"><a href="https://github.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu/releases/latest">⬇️ İndirmek için tıklayınız</a></h1>

# Tıp Fakültesi Soru Çözüm Botu

> Bağımsız bir öğrenci projesidir; herhangi bir üniversite ya da fakülteyle resmî bir bağlantısı yoktur ve onlar tarafından onaylanmamıştır.

Legal sebeplerle adını yazamadığım ama herkesin bildiği tıp fakültesinin preklinik dönemlerinin (Dönem 1–3) çıkmış sorularını, **kendi ders notlarına dayanarak** 5 aşamalı teknikle çözen bir macOS uygulaması.

Çıkmış PDF'ini açıp soru numarasına tıklıyorsun. Uygulama konunun hangi derste anlatıldığını, dersin hocasını ve ders notundaki ilgili bölümü buluyor. Ardından seçtiğin yapay zekâ modelleriyle (Claude, Gemini, GPT) açıklamalı bir çözüm yazıyor.

![Giriş ekranı](docs/giris-ekrani.png)

## Özellikler

- **Çıkmış tarayıcı:** Seçilen modülün çıkmışları Google Drive'dan yıl yıl listelenir. Birden çok yılı içeren toplu PDF'ler yıl bölümlerine ayrılır.
- **Soru şeridi:** PDF'teki sorular numaralarıyla bulunur. Numaraya tıklayınca PDF o soruya kayar ve çözüm başlar. Çift sütunlu sayfalar, öncül listeleri ve sondaki cevap anahtarları ayrıştırılır; taranmış sayfalar için yazı tanıma (OCR) kullanılır.
- **5 aşamalı çözüm:** Birincil kaynak her zaman ders notudur. Model internette arama yapmaz, notta olmayanı uydurmaz.
- **Modlar:**
  - *Tekil:* Tek model; model ve düşünme eforu seçilebilir.
  - *Birlikte:* Ana model çözümü yazar, diğer modeller ikinci görüş verir.
  - *Ekstra detay:* Modeller paralel çözer, sonuçlar eşit ağırlıkla birleştirilir ve çıkma potansiyeli olan 2 yeni soru eklenir.
- **Sohbet:** Çözümün altında, o soru üzerine ek sorular sorabilirsin. Geçmiş soru başına saklanır.
- **Ders / hoca, özet, ders notu:** Konunun dersi ve hocası gösterilir. Dersin özeti ya da notun tamamı yan panelde veya PDF alanında açılır.
- **NotebookLM (isteğe bağlı):** Modül not defterleriyle daha kapsamlı tarama yapılır. Defteri olmayan modül için Drive'daki notlarla otomatik defter oluşturulabilir.
- **Bağlantı kontrolü:** Açılışta tüm servisler denetlenir. Giriş yapılmamış servisler gizlenir; giriş yapılanlar kullanılır.
- **Görünüm:** Bölmeler kenarından sürüklenerek boyutlandırılır. Yazı tipi, boyutu ve satır aralığı ayarlanabilir.

## Gereksinimler

| Bileşen | Ne için | Zorunlu mu |
| --- | --- | --- |
| macOS 14 (Sonoma) veya üstü, Apple Silicon | Uygulama | Evet |
| Xcode Command Line Tools (`xcode-select --install`) | Derleme | Evet |
| [uv](https://docs.astral.sh/uv/) + `notebooklm-mcp-server` | Python arka ucu ve NotebookLM | Evet |
| Google Drive erişimi (Antigravity `gdrive` eklentisi) | Ders notları ve çıkmışlar | Evet |
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | Claude modelleri | En az bir model |
| Antigravity (`agy` CLI) | Gemini modelleri | En az bir model |
| [Codex CLI](https://github.com/openai/codex) | GPT modelleri (uygulama içinden kurulabilir) | En az bir model |

Python arka ucu şu yorumlayıcıyla çalışır:

```bash
uv tool install notebooklm-mcp-server
# → ~/.local/share/uv/tools/notebooklm-mcp-server/bin/python
```

## Kurulum

### Yöntem 1 — Terminal'den tek satır (önerilen, izin sorunu çıkmaz)

1. **Terminal'i aç:** `⌘ + Boşluk` ile Spotlight'ı aç, `Terminal` yaz, Enter'a bas.
2. **Şu satırı yapıştır ve Enter'a bas:**
   ```bash
   curl -fsSL https://raw.githubusercontent.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu/main/install.sh | bash
   ```
3. **Onay ver:** Script neyin kurulu (✓), neyin eksik (○) olduğunu listeler ve **"otomatik kurulmasını istiyor musunuz?"** diye sorar. Enter'a bas. GPT için Codex'i isteyip istemediğin ayrıca sorulur.
4. **Antigravity'yi kur:** Gemini ve Google Drive için gerekir, otomatik kurulamaz. Script indirme sayfasını açar: Antigravity'yi kur, Google hesabınla giriş yap ve **Google Drive eklentisini** etkinleştir.
5. **Uygulama açılır:** Kurulum bitince **Tıp Fakültesi Soru Çözüm Botu** kendiliğinden açılır.
6. **Giriş yap:** Giriş ekranında bağlı olmayan hesapların yanındaki **Giriş yap** düğmelerine bas.
7. **Klasörü ve modülü seç:** Drive'a giriş yaptıktan sonra kendi döneminin **toplu klasörünü** seç, ardından modülü ve ders notlarının nereden okunacağını (yerel indirme / NotebookLM) belirle. **Başla**'ya bas.

Kurulum scripti şunları kurar:

- **uv** ve **notebooklm-mcp-server:** uygulamanın Python arka ucu
- **Claude Code:** Claude modelleri
- **Uygulama:** son sürüm GitHub'dan indirilip Uygulamalar klasörüne kopyalanır
- **Codex CLI** (isteğe bağlı): GPT modelleri
- **Antigravity** (Gemini ve Google Drive eklentisi): elle kurulur, script yol gösterir

Sonraki açılışlarda uygulamayı Launchpad'den ya da Uygulamalar klasöründen açman yeterli.

### Yöntem 2 — Dosyayı indirerek

[Sürümler sayfasından](https://github.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu/releases/latest) **Kurulum.zip** dosyasını indir, çift tıklayıp aç ve çıkan **Kurulum.command** dosyasına çift tıkla. Sonrası Yöntem 1'deki 3–7. adımlarla aynı.

Yalnızca uygulamayı istiyorsan **.dmg** dosyasını indirip uygulamayı Uygulamalar klasörüne sürükleyebilirsin. Bu durumda gerekli araçları (Claude Code, notebooklm-mcp-server vb.) kendin kurman gerekir.

### "Açılamadı" uyarısı çıkarsa

Uygulama Apple'ın ücretli geliştirici programıyla onaylanmadığı için macOS, internetten indirilen dosyalarda **"Apple, … kötü amaçlı yazılım içermediğini doğrulayamadı"** der ve pencerede "Aç" düğmesi göstermez. Yöntem 1'de bu uyarı hiç çıkmaz. Dosyayı indirerek kurduysan:

1. Uyarıda **Bitti**'ye bas.
2. **Sistem Ayarları → Gizlilik ve Güvenlik**'i aç ve en alta kaydır.
3. *"… engellendi"* yazısının yanındaki **Yine de Aç** düğmesine bas, Mac parolanı gir.
4. Dosyayı yeniden aç ve çıkan pencerede **Yine de Aç**'ı seç.

Ya da Terminal'de şunu çalıştır:

```bash
xattr -dr com.apple.quarantine "/Applications/Tıp Fakültesi Soru Çözüm Botu.app"
```

### Kaynak koddan

```bash
git clone https://github.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu.git
cd tip-fakultesi-soru-cozum-botu
./install.sh        # eksikleri kurar ve uygulamayı derler
# ya da yalnızca derlemek için:
./build.sh
```

`build.sh`, uygulamayı derleyip `/Applications/Tıp Fakültesi Soru Çözüm Botu.app` olarak kurar. Apple Developer sertifikası yoksa yerel (ad-hoc) imza kullanılır. İlk açılışta macOS uyarı verirse uygulamaya sağ tıklayıp **Aç**'ı seç.

Kişisel ayarlar ve önbellek olmadan, sıfırdan açılan ayrı bir test kopyası derlemek için:

```bash
TEST=1 ./build.sh     # → /Applications/Soru Botu TEST.app
```

## İlk kullanım

1. Giriş ekranındaki **Giriş yap** butonlarıyla Drive'a ve en az bir modele giriş yap.
2. Drive'a giriş yaptıktan sonra **Klasör seç** ile dönemin toplu klasörünü göster (ör. `d3 2030 toplu`). İçinde `d3 2029`, `d3 2028` gibi yıl klasörleri olmalı.
3. Dönemi ve modülü seçip **Başla**'ya bas.
4. Sağ üstten bir çıkmış aç ve soru numarasına tıkla.

Ayrıntılı anlatım uygulamadaki **Nasıl kullanılır?** sayfasında.

## Gizlilik

- Giriş bilgileri yalnızca bu bilgisayarda, ilgili aracın kendi alanında saklanır. Uygulama bunları hiçbir yere göndermez ve repoda giriş bilgisi bulunmaz.
- Drive'a yalnızca okuma amaçlı erişilir; Drive'da hiçbir şey değiştirilmez.
- Çözümler, sohbetler ve indirilen dosyalar `~/Library/Caches/CikmisCozucu` altında saklanır.

## Proje yapısı

```
app/                    SwiftUI arayüzü
  App.swift             Pencere, ana yerleşim, çözüm ve sohbet bölmesi
  AppState.swift        Uygulama durumu, çözüm/sohbet akışı, önbellek
  Welcome.swift         Giriş ekranı
  DrivePicker.swift     Drive klasör seçici, "Nasıl kullanılır?" sayfası
  Sidebar.swift         Sol panel (modül, bağlantılar, mod, ders, özet) ve ayarlar
  RightPane.swift       Çıkmış seçici, sekmeler, soru şeridi, PDF görüntüleyici
  QuestionParser.swift  PDF'ten soru ayrıştırma (PDFKit + Vision OCR)
  MarkdownView.swift    Markdown görüntüleme (WKWebView + marked.js)
  SplitView.swift       Sürüklenebilir bölmeler (NSSplitView)
  Backend.swift         Python arka ucuyla NDJSON iletişimi
  Resources/            Logo (Asklepios asası), marked.js
backend/
  cikmis_backend.py     Drive tarama, ders notu arama, model çağrıları, sohbet
  prompt5.txt           5 aşamalı çözüm şablonu
  vendor/               Drive ve NotebookLM yardımcıları
tools/pdftext.swift     PDF metin çıkarıcı (arka uç için)
tools/makelogo.swift    Logoyu çizen script
build.sh                Derleme scripti
install.sh              Bağımlılıkları kontrol edip kuran kurulum scripti
Kurulum.command         Çift tıklanabilir kurulum (install.sh'yi çalıştırır)
```

## Sürüm

Güncel sürüm: **0.9.2**. Değişiklikler için [CHANGELOG.md](CHANGELOG.md) dosyasına bak.

## Notlar

- Uygulama simgesi tıbbın evrensel sembolü olan Asklepios asasıdır ve `tools/makelogo.swift` ile çizilmiştir.
- Uygulama bir çalışma yardımcısıdır. Çözümleri her zaman ders notlarınla karşılaştır.

---

Deniz Yıldırım'ın Hayratıdır. Hata ve öneriler için: denizzyilldirimm@gmail.com
