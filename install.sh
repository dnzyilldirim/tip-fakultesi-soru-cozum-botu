#!/bin/bash
# Tıp Fakültesi Soru Çözüm Botu — kurulum scripti (macOS 14+, Apple Silicon)
# Kullanım:  ./install.sh   veya
#   curl -fsSL https://raw.githubusercontent.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu/main/install.sh | bash
set -u
REPO="dnzyilldirim/tip-fakultesi-soru-cozum-botu"
APP_NAME="Tıp Fakültesi Soru Çözüm Botu"
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"
for d in "$HOME"/.nvm/versions/node/*/bin; do [ -d "$d" ] && PATH="$d:$PATH"; done

b=$(tput bold 2>/dev/null); n=$(tput sgr0 2>/dev/null); g=$'\033[32m'; y=$'\033[33m'; r=$'\033[31m'; x=$'\033[0m'
NOTTY=""; (exec </dev/tty) 2>/dev/null || NOTTY=1
ask() { local a; [ -n "$NOTTY" ] && return 1; read -r -p "$1 [E/h] " a < /dev/tty || return 1; [[ -z "$a" || "$a" =~ ^[EeYy] ]]; }
has() { command -v "$1" >/dev/null 2>&1; }

[ "$(uname)" = "Darwin" ] || { echo "${r}Bu uygulama yalnızca macOS'ta çalışır.${x}"; exit 1; }
[ "$(uname -m)" = "arm64" ] || echo "${y}Uyarı: Apple Silicon (M serisi) dışındaki Mac'ler desteklenmiyor.${x}"

echo
echo "${b}$APP_NAME — Kurulum${n}"
echo "Bilgisayarın kontrol ediliyor…"
echo

# --- Bileşen durumları
SRC_DIR=""; [ -f "$(dirname "$0")/build.sh" ] && SRC_DIR="$(cd "$(dirname "$0")" && pwd)"
st_uv=0;     has uv && st_uv=1
st_nlm=0;    [ -x "$HOME/.local/share/uv/tools/notebooklm-mcp-server/bin/python" ] && st_nlm=1
st_claude=0; has claude && st_claude=1
st_agy=0;    [ -x "$HOME/.gemini/bin/agy" ] && st_agy=1
st_gdrive=0; ls "$HOME"/.gemini/antigravity/plugin_data/gdrive/bin/gdrive-* >/dev/null 2>&1 && st_gdrive=1
st_codex=0;  has codex && st_codex=1
st_npm=0;    has npm && st_npm=1
st_app=0;    [ -d "/Applications/$APP_NAME.app" ] && st_app=1
st_clt=0;    xcode-select -p >/dev/null 2>&1 && st_clt=1

line() { if [ "$2" = 1 ]; then echo "  ${g}✓${x} $1 ${g}(kurulu)${x}"; else echo "  ${y}○${x} $1"; fi; }
echo "${b}Gerekli bileşenler${n}"
line "uv — Python araç yöneticisi" $st_uv
line "notebooklm-mcp-server — uygulamanın Python arka ucu ve NotebookLM bağlantısı" $st_nlm
line "Claude Code — Claude modelleri (çözüm yazan model)" $st_claude
line "Antigravity — Gemini modelleri ve Google Drive eklentisi (elle kurulur)" $(( st_agy && st_gdrive ))
line "Uygulama — /Applications/$APP_NAME.app" $st_app
echo
echo "${b}İsteğe bağlı${n}"
line "Codex CLI — GPT modelleri (Node.js/npm gerekir)" $st_codex
echo

TODO=()
[ $st_uv = 0 ]     && TODO+=("uv")
[ $st_nlm = 0 ]    && TODO+=("notebooklm-mcp-server")
[ $st_claude = 0 ] && TODO+=("Claude Code")
[ $st_app = 0 ]    && TODO+=("Uygulama")

if [ ${#TODO[@]} -eq 0 ]; then
  echo "${g}Gerekli bileşenlerin hepsi kurulu.${x}"
else
  echo "${b}Otomatik kurulacaklar:${n}"
  for t in "${TODO[@]}"; do echo "  • $t"; done
  echo
  if ask "Bunların otomatik kurulmasını istiyor musunuz?"; then
    if [ $st_uv = 0 ]; then
      echo "→ uv kuruluyor…"; curl -LsSf https://astral.sh/uv/install.sh | sh && export PATH="$HOME/.local/bin:$PATH"
    fi
    if [ $st_nlm = 0 ]; then
      echo "→ notebooklm-mcp-server kuruluyor…"; uv tool install notebooklm-mcp-server
    fi
    if [ $st_claude = 0 ]; then
      echo "→ Claude Code kuruluyor…"; curl -fsSL https://claude.ai/install.sh | bash
    fi
    if [ $st_app = 0 ]; then
      if [ -n "$SRC_DIR" ] && [ $st_clt = 1 ]; then
        echo "→ Uygulama kaynak koddan derleniyor…"; (cd "$SRC_DIR" && ./build.sh) | tail -1
      else
        echo "→ Uygulamanın son sürümü indiriliyor…"
        URL=$(curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" | grep -o '"browser_download_url": *"[^"]*\.dmg"' | head -1 | cut -d'"' -f4)
        if [ -n "$URL" ]; then
          TMP=$(mktemp -d); curl -fL --progress-bar "$URL" -o "$TMP/app.dmg"
          MNT=$(hdiutil attach -nobrowse "$TMP/app.dmg" | tail -1 | cut -f3-)
          rm -rf "/Applications/$APP_NAME.app"; cp -R "$MNT/$APP_NAME.app" /Applications/
          hdiutil detach -quiet "$MNT"; rm -rf "$TMP"
          xattr -dr com.apple.quarantine "/Applications/$APP_NAME.app" 2>/dev/null
          echo "  ${g}✓${x} /Applications/$APP_NAME.app"
        else
          echo "  ${r}Sürüm indirilemedi.${x} https://github.com/$REPO/releases adresinden DMG'yi elle indirin."
        fi
      fi
    fi
  else
    echo "Otomatik kurulum atlandı."
  fi
fi

# --- İsteğe bağlı: Codex
if [ $st_codex = 0 ]; then
  echo
  if [ $st_npm = 1 ]; then
    if ask "GPT için Codex CLI de kurulsun mu? (isteğe bağlı)"; then npm install -g @openai/codex; fi
  else
    echo "${y}GPT kullanmak isterseniz:${x} önce Node.js kurun (https://nodejs.org), sonra: npm install -g @openai/codex"
  fi
fi

# --- Elle yapılacaklar
if [ $st_agy = 0 ] || [ $st_gdrive = 0 ]; then
  echo
  echo "${b}Elle yapılması gereken:${n} Antigravity'yi kurun (Gemini modelleri ve Google Drive erişimi için)."
  echo "  1. https://antigravity.google adresinden indirip kurun ve Google hesabınızla giriş yapın."
  echo "  2. Antigravity'de Google Drive eklentisini etkinleştirin."
  if ask "İndirme sayfası şimdi açılsın mı?"; then open "https://antigravity.google"; fi
fi

echo
echo "${g}${b}Kurulum tamam.${n}${x} Uygulamayı açın; giriş ekranındaki ${b}Giriş yap${n} butonlarıyla hesaplarınıza bağlanın,"
echo "ardından Drive'dan kendi döneminizin toplu klasörünü seçin."
if [ -d "/Applications/$APP_NAME.app" ]; then
  echo "Uygulama açılıyor…"
  open "/Applications/$APP_NAME.app"
fi
