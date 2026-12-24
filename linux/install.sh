#!/usr/bin/env bash
# install.sh — instala el receptor de iPhone Cam en Ubuntu, Zorin OS y derivados.
#
#   linux/install.sh              instala o actualiza
#   linux/install.sh --uninstall  quita los programas y el acceso directo
#
# No lo ejecutes con sudo: pide la contraseña solo si falta algo del sistema.

set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN="$HOME/.local/bin"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
DESKTOP="$APPS/io.github.jefer30039.iphonecam.desktop"
ICONS="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor"
ICON="$ICONS/scalable/apps/io.github.jefer30039.iphonecam.svg"
MODPROBE_CONF=/etc/modprobe.d/v4l2loopback.conf
MODULES_CONF=/etc/modules-load.d/v4l2loopback.conf

PACKAGES=(ffmpeg libusbmuxd-tools libimobiledevice-utils usbmuxd avahi-utils
  v4l2loopback-dkms python3-gi gir1.2-gtk-4.0 gir1.2-adw-1)

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

((EUID != 0)) || die "No lo ejecutes con sudo; el script lo pide cuando hace falta."

if [[ ${1:-} == --uninstall ]]; then
  rm -f "$BIN/iphone-cam" "$BIN/iphone-cam-gui" "$DESKTOP" "$ICON"
  say "Desinstalado. La configuración de v4l2loopback sigue en $MODPROBE_CONF y $MODULES_CONF."
  exit 0
fi
[[ $# -eq 0 ]] || die "Opción desconocida: $1"

# --- Paquetes ------------------------------------------------------------------

missing=()
for package in "${PACKAGES[@]}"; do
  [[ $(dpkg-query -W -f='${db:Status-Status}' "$package" 2>/dev/null) == installed ]] || missing+=("$package")
done
if ((${#missing[@]})); then
  say "Faltan paquetes (se usará sudo): ${missing[*]}"
  sudo apt install "${missing[@]}"
else
  say "Los paquetes necesarios ya están instalados."
fi

# --- Cámara virtual --------------------------------------------------------------

config=$(grep -hs '^options v4l2loopback' /etc/modprobe.d/*.conf || true)
if [[ $config =~ video_nr=([0-9]+,)*11([, ]|$) ]]; then
  say "v4l2loopback ya está configurado con /dev/video11."
elif [[ -n $config ]]; then
  # Puede ser de otra cámara virtual: no pisarla.
  die "Ya tienes una configuración de v4l2loopback sin /dev/video11:
  $config
Agrégale el dispositivo 11 a mano, por ejemplo:
  options v4l2loopback devices=2 video_nr=10,11 card_label=\"Otra Cam,iPhone Cam\" exclusive_caps=1,1"
else
  options='options v4l2loopback devices=1 video_nr=11 card_label="iPhone Cam" exclusive_caps=1'
  say "Configurando la cámara virtual /dev/video11 (se usará sudo)"
  echo "$options" | sudo tee "$MODPROBE_CONF"
fi
if ! grep -qsx v4l2loopback /etc/modules-load.d/*.conf; then
  say "Cargando v4l2loopback en cada arranque (se usará sudo)"
  echo v4l2loopback | sudo tee "$MODULES_CONF"
fi

if [[ ! -e /dev/video11 ]]; then
  if [[ -d /sys/module/v4l2loopback ]]; then
    say "v4l2loopback está cargado sin /dev/video11. Cierra las otras cámaras virtuales y ejecuta:
    sudo modprobe -r v4l2loopback && sudo modprobe v4l2loopback"
  else
    say "Cargando v4l2loopback (se usará sudo)"
    sudo modprobe v4l2loopback
  fi
fi

# --- Programas -------------------------------------------------------------------

mkdir -p "$BIN" "$APPS"
install -m 755 "$SRC/iphone-cam" "$SRC/iphone-cam-gui" "$BIN/"
install -D -m 644 "$SRC/iphone-cam.svg" "$ICON"
gtk-update-icon-cache -q -t "$ICONS" 2>/dev/null || true
sed "s|@BIN@|$BIN|" "$SRC/iphone-cam.desktop" >"$DESKTOP"
update-desktop-database "$APPS" 2>/dev/null || true

say "Listo. Abre «iPhone Cam» desde el menú de aplicaciones."
[[ ":$PATH:" == *":$BIN:"* ]] || echo "Para usar el comando iphone-cam en la terminal, agrega $BIN a tu PATH."
