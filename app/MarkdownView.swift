import SwiftUI
import WebKit

/// Markdown'ı (tablolar dahil) HTML olarak gösteren görünüm. Yazı tipi/boyut ayarlardan gelir.
struct MarkdownView: NSViewRepresentable {
    let markdown: String
    var placeholder: String = ""
    var compact = false   // sol paneldeki küçük özet için
    var follow = false    // akış sürerken alttaysa aşağı kaydır
    var scrollKey = 0     // değişince en alta kaydır (yeni sohbet mesajı)

    @AppStorage("fontName") private var fontName = "System"
    @AppStorage("fontSize") private var fontSize = 16.0
    @AppStorage("lineSpacing") private var lineSpacing = 1.6

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded = false
        var pending: (() -> Void)?
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            loaded = true
            pending?(); pending = nil
        }
        // Bağlantılar varsayılan tarayıcıda açılsın
        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if a.navigationType == .linkActivated, let url = a.request.url {
                NSWorkspace.shared.open(url); decisionHandler(.cancel)
            } else { decisionHandler(.allow) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let w = WKWebView()
        w.setValue(false, forKey: "drawsBackground")
        w.navigationDelegate = context.coordinator
        let js = (try? String(contentsOf: Bundle.main.url(forResource: "marked", withExtension: "js")!, encoding: .utf8)) ?? ""
        w.loadHTMLString(Self.template(js: js), baseURL: nil)
        return w
    }

    func updateNSView(_ w: WKWebView, context: Context) {
        let family = fontName == "System" ? "-apple-system, system-ui" : "'\(fontName)', -apple-system"
        let size = fontSize
        let payload: [String: Any] = ["md": markdown, "ph": placeholder, "font": family,
                                      "size": size, "lh": lineSpacing,
                                      "follow": follow, "sk": scrollKey, "compact": compact]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        let run = { w.evaluateJavaScript("render(\(json))") }
        if context.coordinator.loaded { run() } else { context.coordinator.pending = run }
    }

    static func template(js: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">
        <style>
        :root { color-scheme: light dark; }
        body { margin: 0; padding: 18px 22px 40px; color: CanvasText; background: transparent;
               -webkit-font-smoothing: antialiased; word-wrap: break-word; }
        h1,h2,h3 { line-height: 1.3; margin: 1.3em 0 .5em; }
        h3 { font-size: 1.15em; padding-bottom: .25em; border-bottom: 1px solid color-mix(in srgb, CanvasText 15%, transparent); }
        body > :first-child { margin-top: 0; }
        p, li { margin: .45em 0; }
        strong { font-weight: 650; }
        table { border-collapse: collapse; width: 100%; margin: 1em 0; font-size: .92em; }
        th, td { border: 1px solid color-mix(in srgb, CanvasText 18%, transparent); padding: 6px 9px; text-align: left; vertical-align: top; }
        th { background: color-mix(in srgb, CanvasText 7%, transparent); }
        blockquote { margin: 1em 0; padding: .6em 1em; border-left: 4px solid #e8a33d;
                     background: color-mix(in srgb, #e8a33d 10%, transparent); border-radius: 6px; }
        blockquote p { margin: .3em 0; }
        code { font-family: ui-monospace, Menlo; font-size: .9em; background: color-mix(in srgb, CanvasText 8%, transparent);
               padding: 1px 4px; border-radius: 4px; }
        hr { border: none; border-top: 1px solid color-mix(in srgb, CanvasText 15%, transparent); margin: 1.4em 0; }
        body.compact { padding: 10px 12px 24px; }
        body.compact h1 { font-size: 1.12em; } body.compact h2 { font-size: 1.06em; }
        body.compact h3 { font-size: 1.0em; } body.compact h4 { font-size: .95em; }
        body.compact h1, body.compact h2, body.compact h3 { margin: .9em 0 .35em; }
        body.compact table { font-size: .85em; } body.compact th, body.compact td { padding: 4px 6px; }
        body.compact ul, body.compact ol { padding-left: 1.2em; }
        .me { margin: 1.6em 0 .8em auto; max-width: 80%; width: fit-content; padding: .6em .9em; border-radius: 14px;
               background: color-mix(in srgb, #3b82f6 18%, transparent); white-space: normal; }
        .typing { color: color-mix(in srgb, CanvasText 45%, transparent); font-style: italic; }
        body:not(.compact) { max-width: 740px; margin: 0 auto; }
        .callout { margin: 1.2em 0; padding: .2em 1.1em .6em; border-radius: 14px;
                   border: 1px solid color-mix(in srgb, var(--c) 45%, transparent);
                   background: color-mix(in srgb, var(--c) 7%, transparent); }
        .callout > h3 { border-bottom-color: color-mix(in srgb, var(--c) 35%, transparent); color: color-mix(in srgb, var(--c) 75%, CanvasText); }
        .callout.gold { --c: #d4a017; } .callout.exam { --c: #3b82f6; }
        .ph { color: color-mix(in srgb, CanvasText 45%, transparent); text-align: center; margin-top: 30vh; }
        </style>
        <script>\(js)</script>
        <script>
        function render(p) {
          document.body.style.fontFamily = p.font;
          // Dar panelde (özet): yazı panel genişliğine göre ölçeklenir, başlıklar orantılı küçülür
          window.__p = p;
          const size = p.compact ? Math.max(10.5, Math.min(p.size, window.innerWidth / 21)) : p.size;
          document.body.style.fontSize = size + 'px';
          document.body.classList.toggle('compact', !!p.compact);
          document.body.style.lineHeight = p.lh;
          // [!IMPORTANT] gibi uyarı etiketlerini temizle
          const md = (p.md || '').replace(/^>\\s*\\[!(IMPORTANT|NOTE|TIP|WARNING|CAUTION)\\]\\s*$/gm, '>');
          const atBottom = (window.innerHeight + window.scrollY) >= document.body.scrollHeight - 40;
          document.body.innerHTML = md.trim() ? marked.parse(md) : '<div class="ph">' + (p.ph || '') + '</div>';
          // "Sınav Mantığı" ve "Altın Kural" bölümlerini vurgu kartına al
          document.querySelectorAll('h3').forEach(h => {
            const t = h.textContent;
            const cls = t.includes('Altın Kural') ? 'gold' : t.includes('Sınav Mantığı') ? 'exam' : null;
            if (!cls) return;
            const box = document.createElement('div'); box.className = 'callout ' + cls;
            h.parentNode.insertBefore(box, h);
            let n = h; while (n && !(n !== h && /^H[1-3]$/.test(n.tagName))) { const nx = n.nextElementSibling; box.appendChild(n); n = nx; }
          });
          // Bölüm içindeki "Altın Kural" satırı (ve hemen ardındaki liste)
          document.querySelectorAll('p, li').forEach(el => {
            if (!el.textContent.includes('Altın Kural') || el.closest('.callout')) return;
            const host = el.tagName === 'LI' ? el.closest('ul, ol') : el;
            const box = document.createElement('div'); box.className = 'callout gold';
            host.parentNode.insertBefore(box, host);
            const nx = host.nextElementSibling; box.appendChild(host);
            if (host.tagName === 'P' && nx && /^(UL|OL)$/.test(nx.tagName)) box.appendChild(nx);
          });
          if ((atBottom && p.follow) || p.sk !== window.__sk) { window.__sk = p.sk; if (p.sk) window.scrollTo(0, document.body.scrollHeight); }
        }
        window.addEventListener('resize', () => { if (window.__p && window.__p.compact) render(window.__p); });
        </script></head><body></body></html>
        """
    }
}
