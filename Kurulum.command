#!/bin/bash
# Çift tıklayınca Terminal'de açılır: gerekenleri sorarak kurar ve uygulamayı açar.
cd "$(dirname "$0")"
clear
if [ -f install.sh ]; then
  bash install.sh
else
  curl -fsSL https://raw.githubusercontent.com/dnzyilldirim/tip-fakultesi-soru-cozum-botu/main/install.sh | bash
fi
echo
read -r -p "Pencereyi kapatmak için Enter'a basın…" _
