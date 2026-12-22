#!/usr/bin/env bash
# Doğruluk — installeur Linux interactif (Debian/dérivés, Red Hat/dérivés, autres)
# Éditeur : David HARPUTOGLU — aidé par IA — kasparof57@gmail.com
#
# Le script détecte la distribution et l'architecture, puis propose :
#   - Debian et dérivés (Debian, Ubuntu, Raspberry Pi OS, Mint…) : .deb, AppImage ou code source
#   - Red Hat et dérivés (RHEL, Fedora, CentOS, Rocky, Alma, openSUSE…) : .rpm, AppImage ou code source
#   - Autres distributions : AppImage ou code source
# Architectures : amd64 (x86_64), arm64 (aarch64), armhf (ARMv7 : Raspberry Pi 3)
#
# Usage :
#   curl -L https://raw.githubusercontent.com/davidharputoglu/dogruluk/main/scripts/install.sh | bash
#   sudo bash install.sh                 # menu interactif
#   sudo bash install.sh --method deb    # sans menu : deb | rpm | appimage | source
#   sudo bash install.sh --port 8080     # port personnalisé
#   sudo bash install.sh --remove        # désinstallation (données conservées)
set -euo pipefail

APP="dogruluk"
VERSION="${DOGRULUK_VERSION:-0.1.2}"
TAG="${DOGRULUK_TAG:-v${VERSION}}"
REPO_SLUG="${DOGRULUK_REPO_SLUG:-davidharputoglu/dogruluk}"
RELEASE_URL="${DOGRULUK_RELEASE_URL:-https://github.com/${REPO_SLUG}/releases/download/${TAG}}"
INSTALL_DIR="/opt/${APP}"
DATA_DIR="/var/lib/${APP}"
DEFAULT_PORT="${DOGRULUK_PORT:-8000}"
PORT=""
METHOD=""
ASSUME_YES=0
REMOVE=0
SUDO=""

SCRIPT_DIR=""
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

info() { printf '  %s\n' "$*"; }
ok()   { printf '✔ %s\n' "$*"; }
warn() { printf 'Attention : %s\n' "$*" >&2; }
die()  { printf 'Erreur : %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Doğruluk ${VERSION} — installeur Linux

Options :
  --method <deb|rpm|appimage|source>  Mode d'installation (sinon menu)
  --port <numéro>                     Port du serveur local (défaut : ${DEFAULT_PORT})
  --yes, -y                           Valeurs par défaut, sans question
  --remove, --uninstall               Désinstalle Doğruluk (données conservées)
  -h, --help                          Affiche cette aide

Le mode .deb est réservé à Debian et ses dérivés, .rpm à Red Hat et ses dérivés.
AppImage et code source fonctionnent sur toutes les distributions.
EOF
}

has_tty() { { : </dev/tty; } 2>/dev/null; }

ask() {
  local prompt="$1" default="${2:-}" answer=""
  printf '%s' "$prompt" >&2
  if has_tty; then
    IFS= read -r answer </dev/tty || answer=""
  elif [ -t 0 ]; then
    IFS= read -r answer || answer=""
  fi
  printf '%s' "${answer:-$default}"
}

interactive_allowed() {
  [ "$ASSUME_YES" -eq 0 ] && { has_tty || [ -t 0 ]; }
}

# Vérifie une seule fois les droits admin ; les commandes système utilisent $SUDO.
# Fonctionne aussi quand le script vient de « curl ... | bash » (pas de relance).
require_sudo() {
  if [ "$(id -u)" -eq 0 ]; then return 0; fi
  if ! command -v sudo >/dev/null 2>&1; then
    die "Droits administrateur requis : lancez ce script en root ou installez sudo."
  fi
  info "Droits administrateur requis : sudo peut demander votre mot de passe."
  sudo -v || die "Autorisation sudo impossible (un terminal est nécessaire)."
  SUDO="sudo"
}

detect_os() {
  OS_ID=""
  OS_NAME="Linux inconnu"
  OS_LIKE=""
  if [ -r /etc/os-release ]; then
    OS_ID="$(set +u; . /etc/os-release 2>/dev/null; printf '%s' "${ID:-}")"
    OS_NAME="$(set +u; . /etc/os-release 2>/dev/null; printf '%s' "${PRETTY_NAME:-${NAME:-Linux}}")"
    OS_LIKE="$(set +u; . /etc/os-release 2>/dev/null; printf '%s' "${ID_LIKE:-}")"
  fi
  local probe=" ${OS_ID} ${OS_LIKE} "
  case "$probe" in
    *" debian "*|*" ubuntu "*|*" raspbian "*|*" linuxmint "*|*" kali "*|*" pop "*|*" elementary "*|*" zorin "*|*" deepin "*|*" neon "*|*" trisquel "*|*" devuan "*)
      FAMILY="debian" ;;
    *" rhel "*|*" fedora "*|*" centos "*|*" rocky "*|*" almalinux "*|*" ol "*|*" amzn "*|*" oracle "*|*" scientific "*|*" nobara "*|*" mageia "*|*" opensuse "*|*" suse "*|*" sles "*)
      FAMILY="rpm" ;;
    *)
      if command -v apt-get >/dev/null 2>&1; then FAMILY="debian"
      elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1 || command -v zypper >/dev/null 2>&1; then FAMILY="rpm"
      else FAMILY="other"; fi ;;
  esac
}

detect_arch() {
  ARCH="$(uname -m)"
  ARCH_DEB=""
  ARCH_RPM=""
  ARCH_APPIMAGE=""
  case "$ARCH" in
    x86_64|amd64)
      ARCH_DEB="amd64"; ARCH_RPM="x86_64"; ARCH_APPIMAGE="x86_64" ;;
    aarch64|arm64)
      ARCH_DEB="arm64"; ARCH_RPM="aarch64"; ARCH_APPIMAGE="aarch64" ;;
    armv7l|armv7|armhf)
      ARCH_DEB="armhf"; ARCH_RPM="armv7hl"; ARCH_APPIMAGE="armhf" ;;
  esac
}

choose_method() {
  local options=() labels=()
  case "$FAMILY" in
    debian)
      if [ -n "$ARCH_DEB" ]; then
        options+=("deb"); labels+=(".deb — paquet Debian/Ubuntu (service systemd, recommandé)")
      fi ;;
    rpm)
      if [ -n "$ARCH_RPM" ]; then
        options+=("rpm"); labels+=(".rpm — paquet Red Hat/Fedora/openSUSE (service systemd)")
      fi ;;
  esac
  if [ -n "$ARCH_APPIMAGE" ]; then
    options+=("appimage"); labels+=("AppImage — autonome, Python et dépendances inclus")
  fi
  options+=("source"); labels+=("Code source — Python >= 3.9 et pip requis (environnement dédié)")

  if ! interactive_allowed; then
    METHOD="${options[0]}"
    return 0
  fi

  echo ""
  echo "Distribution détectée : ${OS_NAME} (famille ${FAMILY})"
  echo "Architecture détectée : ${ARCH}$([ -n "$ARCH_DEB" ] && echo " (${ARCH_DEB})")"
  echo ""
  echo "Mode d'installation :"
  local i choice m
  for i in "${!options[@]}"; do
    printf '  %d) %s\n' "$((i + 1))" "${labels[$i]}"
  done
  choice="$(ask "Votre choix [1] : " "1")"
  METHOD=""
  if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 1 ] && [ "$choice" -le "${#options[@]}" ]; then
    METHOD="${options[$((choice - 1))]}"
  else
    for m in "${options[@]}"; do
      if [ "$choice" = "$m" ]; then METHOD="$m"; break; fi
    done
  fi
  [ -n "$METHOD" ] || die "Choix invalide."
}

validate_method() {
  case "$METHOD" in
    deb)
      [ "$FAMILY" = "debian" ] || die "Le paquet .deb est réservé à Debian et ses dérivés (détecté : ${OS_NAME}). Utilisez --method appimage ou --method source."
      [ -n "$ARCH_DEB" ] || die "Aucun paquet .deb disponible pour l'architecture ${ARCH}."
      command -v dpkg >/dev/null 2>&1 || die "dpkg est introuvable sur ce système." ;;
    rpm)
      [ "$FAMILY" = "rpm" ] || die "Le paquet .rpm est réservé à Red Hat/Fedora et dérivés (détecté : ${OS_NAME}). Utilisez --method appimage ou --method source."
      [ -n "$ARCH_RPM" ] || die "Aucun paquet .rpm disponible pour l'architecture ${ARCH}." ;;
    appimage)
      [ -n "$ARCH_APPIMAGE" ] || die "Aucune AppImage disponible pour l'architecture ${ARCH}." ;;
    source) : ;;
    *) die "Méthode inconnue : ${METHOD} (deb, rpm, appimage, source)" ;;
  esac
}

choose_port() {
  if [ -z "$PORT" ]; then
    if interactive_allowed; then
      PORT="$(ask "Port d'écoute du serveur [${DEFAULT_PORT}] : " "$DEFAULT_PORT")"
    else
      PORT="$DEFAULT_PORT"
    fi
  fi
  case "$PORT" in ''|*[!0-9]*) die "Port invalide : ${PORT}" ;; esac
  if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
    die "Port invalide : ${PORT} (attendu : 1 à 65535)."
  fi
}

asset_path() {
  local name="$1"
  if [ -n "$SCRIPT_DIR" ] && [ -f "$SCRIPT_DIR/$name" ]; then
    printf '%s' "$SCRIPT_DIR/$name"; return 0
  fi
  if [ -f "./$name" ]; then
    printf '%s' "./$name"; return 0
  fi
  return 1
}

sha256_file() {
  local file="$1" out=""
  if command -v sha256sum >/dev/null 2>&1; then
    out="$(sha256sum "$file" | awk '{print $1}')"
  elif command -v shasum >/dev/null 2>&1; then
    out="$(shasum -a 256 "$file" | awk '{print $1}')"
  elif command -v openssl >/dev/null 2>&1; then
    out="$(openssl dgst -sha256 "$file" | awk '{print $NF}')"
  else
    die "sha256sum, shasum ou openssl requis pour vérifier l'empreinte SHA-256."
  fi
  printf '%s' "$out" | tr 'A-F' 'a-f'
}

verify_sha256() {
  local name="$1" file="$2" sums="" tmp=0 expected actual
  if ! sums="$(asset_path "SHA256SUMS")"; then
    sums="$(mktemp)"
    tmp=1
    info "Téléchargement de SHA256SUMS ..."
    if command -v curl >/dev/null 2>&1; then
      if ! curl -fsSL --retry 3 --connect-timeout 20 -o "$sums" "${RELEASE_URL}/SHA256SUMS"; then
        rm -f "$sums" "$file"
        die "Fichier SHA256SUMS introuvable : vérification SHA-256 impossible pour ${name}."
      fi
    else
      if ! wget -q -O "$sums" "${RELEASE_URL}/SHA256SUMS"; then
        rm -f "$sums" "$file"
        die "Fichier SHA256SUMS introuvable : vérification SHA-256 impossible pour ${name}."
      fi
    fi
  fi
  expected="$(awk -v name="$name" '{ f=$2; sub(/^\*/, "", f); sub(/^\.\//, "", f) } f == name { print tolower($1); exit }' "$sums")"
  if [ "$tmp" -eq 1 ]; then rm -f "$sums"; fi
  if [ -z "$expected" ]; then
    rm -f "$file"
    die "Empreinte SHA-256 absente de SHA256SUMS pour ${name} : installation refusée."
  fi
  actual="$(sha256_file "$file")"
  if [ "$actual" != "$expected" ]; then
    rm -f "$file"
    die "Empreinte SHA-256 incorrecte pour ${name} (attendu ${expected}, obtenu ${actual}) : installation refusée."
  fi
  info "Empreinte SHA-256 vérifiée : ${name}"
}

fetch_asset() {
  local name="$1" dest="$2" src
  if src="$(asset_path "$name")"; then
    cp "$src" "$dest"
    return 0
  fi
  command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || \
    die "curl ou wget est requis pour télécharger ${name}."
  info "Téléchargement de ${name} ..."
  if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 3 --connect-timeout 20 -o "$dest" "${RELEASE_URL}/${name}" || \
      die "Téléchargement impossible : ${RELEASE_URL}/${name}"
  else
    wget -O "$dest" "${RELEASE_URL}/${name}" || die "Téléchargement impossible : ${RELEASE_URL}/${name}"
  fi
  verify_sha256 "$name" "$dest"
}

stop_old_service() {
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    $SUDO systemctl disable --now dogruluk.service >/dev/null 2>&1 || true
  fi
}

apply_port_override() {
  $SUDO install -d /etc/systemd/system/dogruluk.service.d
  $SUDO tee /etc/systemd/system/dogruluk.service.d/port.conf >/dev/null <<EOF
[Service]
Environment=VDF_PORT=${PORT}
EOF
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    $SUDO systemctl daemon-reload || true
    $SUDO systemctl restart dogruluk.service || true
  fi
}

write_service() {
  $SUDO install -d /etc/systemd/system "$DATA_DIR"
  $SUDO tee /etc/systemd/system/dogruluk.service >/dev/null <<EOF
[Unit]
Description=Doğruluk — vérificateur de devis & factures (David HARPUTOGLU — aidé par IA)
After=network-online.target
Wants=network-online.target
# Limite les redémarrages en boucle : 5 essais max en 5 minutes.
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
Environment=VDF_DATA_DIR=${DATA_DIR}
Environment=VDF_EXPORT_DIR=${DATA_DIR}/exports
Environment=VDF_HOST=0.0.0.0
Environment=VDF_PORT=${PORT}
Environment=VDF_EDITION=public
Environment=VDF_AUTO_UPDATE=${VDF_AUTO_UPDATE:-1}
Environment=VDF_UPDATE_INTERVAL=21600
ExecStart=/usr/bin/dogruluk
WorkingDirectory=${INSTALL_DIR}
Restart=on-failure
RestartSec=30
User=root

[Install]
WantedBy=multi-user.target
EOF
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    $SUDO systemctl daemon-reload
    $SUDO systemctl enable dogruluk.service
    $SUDO systemctl restart dogruluk.service
  else
    warn "systemd n'est pas actif. Démarrez Doğruluk avec : sudo /usr/bin/dogruluk"
  fi
}

write_source_launcher() {
  $SUDO install -d /usr/bin
  $SUDO tee /usr/bin/dogruluk >/dev/null <<EOF
#!/bin/sh
set -e
APP_DIR="${INSTALL_DIR}"
VENV="\$APP_DIR/.venv"
export VDF_DATA_DIR="\${VDF_DATA_DIR:-${DATA_DIR}}"
export VDF_EXPORT_DIR="\${VDF_EXPORT_DIR:-${DATA_DIR}/exports}"
mkdir -p "\$VDF_DATA_DIR" "\$VDF_EXPORT_DIR"
if [ ! -x "\$VENV/bin/python" ]; then
  python3 -m venv "\$VENV"
  "\$VENV/bin/python" -m pip install --no-cache-dir -q --disable-pip-version-check -r "\$APP_DIR/requirements.txt"
fi
cd "\$APP_DIR"
exec "\$VENV/bin/python" -m uvicorn app.main:app --host "\${VDF_HOST:-0.0.0.0}" --port "\${VDF_PORT:-8000}"
EOF
  $SUDO chmod 755 /usr/bin/dogruluk
}

write_appimage_launcher() {
  $SUDO install -d /usr/bin
  $SUDO tee /usr/bin/dogruluk >/dev/null <<EOF
#!/bin/sh
export VDF_DATA_DIR="\${VDF_DATA_DIR:-${DATA_DIR}}"
export VDF_EXPORT_DIR="\${VDF_EXPORT_DIR:-${DATA_DIR}/exports}"
export VDF_HOST="\${VDF_HOST:-0.0.0.0}"
export VDF_PORT="\${VDF_PORT:-${PORT}}"
mkdir -p "\$VDF_DATA_DIR" "\$VDF_EXPORT_DIR"
exec "${INSTALL_DIR}/squashfs-root/AppRun"
EOF
  $SUDO chmod 755 /usr/bin/dogruluk
}

ensure_python() {
  local need=0
  command -v python3 >/dev/null 2>&1 || need=1
  if [ "$need" -eq 0 ] && ! python3 -c 'import venv, ensurepip' >/dev/null 2>&1; then
    need=1
  fi
  if [ "$need" -eq 1 ]; then
    info "Installation de Python 3, venv et pip ..."
    if command -v apt-get >/dev/null 2>&1; then
      $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
      $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y python3 python3-venv python3-pip
    elif command -v dnf >/dev/null 2>&1; then
      $SUDO dnf install -y python3 python3-pip
    elif command -v yum >/dev/null 2>&1; then
      $SUDO yum install -y python3 python3-pip
    elif command -v zypper >/dev/null 2>&1; then
      $SUDO zypper --non-interactive install python3 python3-pip
    elif command -v pacman >/dev/null 2>&1; then
      $SUDO pacman -Sy --noconfirm python python-pip
    elif command -v apk >/dev/null 2>&1; then
      $SUDO apk add --no-cache python3 py3-pip py3-virtualenv
    else
      die "Installez Python >= 3.9 avec venv et pip, puis relancez ce script."
    fi
  fi
  python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' || \
    die "Python >= 3.9 est requis (détecté : $(python3 --version 2>&1))."
}

install_deb() {
  local asset="dogruluk_${VERSION}_${ARCH_DEB}.deb" tmp
  tmp="$(mktemp -d)"
  fetch_asset "$asset" "$tmp/$asset"
  info "Installation du paquet .deb ..."
  if command -v apt-get >/dev/null 2>&1; then
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "$tmp/$asset"
  else
    $SUDO dpkg -i "$tmp/$asset" || die "Installation dpkg impossible. Installez les dépendances : python3, python3-venv, python3-pip."
  fi
  rm -rf "$tmp"
  if [ "$PORT" != "8000" ]; then apply_port_override; fi
}

install_rpm() {
  local asset="dogruluk-${VERSION}-${ARCH_RPM}.rpm" tmp
  tmp="$(mktemp -d)"
  fetch_asset "$asset" "$tmp/$asset"
  info "Installation du paquet .rpm ..."
  if command -v dnf >/dev/null 2>&1; then
    $SUDO dnf install -y "$tmp/$asset"
  elif command -v yum >/dev/null 2>&1; then
    $SUDO yum install -y "$tmp/$asset" || $SUDO yum localinstall -y "$tmp/$asset"
  elif command -v zypper >/dev/null 2>&1; then
    $SUDO zypper --non-interactive --gpg-auto-import-keys install --allow-unsigned-rpm "$tmp/$asset" || \
      $SUDO zypper --non-interactive install "$tmp/$asset"
  elif command -v rpm >/dev/null 2>&1; then
    $SUDO rpm -Uvh "$tmp/$asset"
  else
    die "Gestionnaire de paquets RPM introuvable."
  fi
  rm -rf "$tmp"
  if [ "$PORT" != "8000" ]; then apply_port_override; fi
}

install_appimage() {
  local asset="dogruluk-${VERSION}-${ARCH_APPIMAGE}.AppImage" tmp
  tmp="$(mktemp -d)"
  fetch_asset "$asset" "$tmp/$asset"
  stop_old_service
  $SUDO rm -rf "$INSTALL_DIR"
  $SUDO install -d "$INSTALL_DIR" "$DATA_DIR"
  $SUDO install -m 755 "$tmp/$asset" "$INSTALL_DIR/dogruluk.AppImage"
  info "Extraction de l'AppImage dans ${INSTALL_DIR} ..."
  ( cd "$INSTALL_DIR" && $SUDO ./dogruluk.AppImage --appimage-extract >/dev/null ) || \
    die "Extraction de l'AppImage impossible (archive corrompue ou architecture incompatible ?)."
  rm -rf "$tmp"
  write_appimage_launcher
  write_service
}

install_source() {
  local asset="dogruluk-${VERSION}-source.tar.gz" tmp
  ensure_python
  tmp="$(mktemp -d)"
  fetch_asset "$asset" "$tmp/$asset"
  info "Extraction du code source ..."
  mkdir -p "$tmp/src"
  tar xzf "$tmp/$asset" -C "$tmp/src"
  stop_old_service
  $SUDO rm -rf "$INSTALL_DIR"
  $SUDO install -d "$INSTALL_DIR" "$DATA_DIR"
  $SUDO cp -a "$tmp/src/." "$INSTALL_DIR/"
  rm -rf "$tmp"
  info "Installation des dépendances Python dans ${INSTALL_DIR}/.venv ..."
  $SUDO python3 -m venv "$INSTALL_DIR/.venv"
  $SUDO "$INSTALL_DIR/.venv/bin/python" -m pip install --no-cache-dir -q --disable-pip-version-check -r "$INSTALL_DIR/requirements.txt"
  write_source_launcher
  write_service
}

uninstall() {
  info "Désinstallation de Doğruluk ..."
  stop_old_service
  if command -v dpkg >/dev/null 2>&1 && dpkg -s dogruluk >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then
      $SUDO env DEBIAN_FRONTEND=noninteractive apt-get remove -y dogruluk >/dev/null || true
    else
      $SUDO dpkg -r dogruluk >/dev/null || true
    fi
  elif command -v rpm >/dev/null 2>&1 && rpm -q dogruluk >/dev/null 2>&1; then
    if command -v dnf >/dev/null 2>&1; then
      $SUDO dnf remove -y dogruluk >/dev/null || true
    elif command -v yum >/dev/null 2>&1; then
      $SUDO yum remove -y dogruluk >/dev/null || true
    elif command -v zypper >/dev/null 2>&1; then
      $SUDO zypper --non-interactive remove dogruluk >/dev/null || true
    else
      $SUDO rpm -e dogruluk >/dev/null || true
    fi
  fi
  $SUDO rm -f /etc/systemd/system/dogruluk.service /usr/bin/dogruluk
  $SUDO rm -rf /etc/systemd/system/dogruluk.service.d
  $SUDO rm -rf "$INSTALL_DIR"
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    $SUDO systemctl daemon-reload >/dev/null 2>&1 || true
  fi
  ok "Doğruluk est désinstallé. Vos données sont conservées dans ${DATA_DIR}."
  info "Pour effacer aussi les données : sudo rm -rf ${DATA_DIR}"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --method) METHOD="${2:?Option --method : valeur manquante}"; shift 2 ;;
      --method=*) METHOD="${1#*=}"; shift ;;
      --port) PORT="${2:?Option --port : valeur manquante}"; shift 2 ;;
      --port=*) PORT="${1#*=}"; shift ;;
      --remove|--uninstall) REMOVE=1; shift ;;
      --yes|-y) ASSUME_YES=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Option inconnue : $1 (voir --help)" ;;
    esac
  done

  echo "== Doğruluk v${VERSION} — installeur Linux =="

  require_sudo

  if [ "$REMOVE" -eq 1 ]; then
    uninstall
    exit 0
  fi

  detect_os
  detect_arch

  if [ -z "$METHOD" ]; then
    choose_method
  fi
  validate_method
  choose_port

  case "$METHOD" in
    deb)      install_deb ;;
    rpm)      install_rpm ;;
    appimage) install_appimage ;;
    source)   install_source ;;
  esac

  local ip
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [ -n "$ip" ] || ip="localhost"

  echo ""
  ok "Doğruluk ${VERSION} est installé (mode ${METHOD})."
  echo "  Ouvrez : http://${ip}:${PORT} (ou http://localhost:${PORT})"
  echo "  Données : ${DATA_DIR}"
  if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    echo "  Service : systemctl status dogruluk"
    echo "  Le premier démarrage installe les dépendances Python (1 à 3 minutes)."
  fi
  echo "  Mise à jour automatique silencieuse activée (vérification toutes les 6 h ; VDF_AUTO_UPDATE=0 pour désactiver)."
  echo "  Désinstallation : sudo bash install.sh --remove"
  echo "  Crédit obligatoire : David HARPUTOGLU — aidé par IA"
}

main "$@"
