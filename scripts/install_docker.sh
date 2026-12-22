#!/usr/bin/env bash
# Doğruluk — installeur personnalisé Docker / Podman / Portainer / NAS
# Éditeur : David HARPUTOGLU — aidé par IA — kasparof57@gmail.com
#
# Fonctionne avec :
#   - Docker (docker compose v2 ou docker-compose v1)
#   - Podman (podman-compose ou podman compose)
#   - Portainer (pile "Stacks → Add stack" : mode --portainer)
#   - NAS (Synology, QNAP, TrueNAS, unRAID…) via Docker Compose ou import hors-ligne
# L'image est multi-architecture : amd64, arm/v7 (Raspberry Pi 3), arm64.
#
# Usage :
#   bash install_docker.sh                       # interactif, image ghcr.io
#   bash install_docker.sh --port 8080           # port personnalisé
#   bash install_docker.sh --domain toto.com     # nom de domaine local
#   bash install_docker.sh --offline dogruluk-0.1.1_linux-armv7.tar.gz
#   bash install_docker.sh --runtime podman
#   bash install_docker.sh --portainer           # génère une pile pour Portainer
#   bash install_docker.sh --remove              # arrête et supprime le conteneur
set -euo pipefail

APP="dogruluk"
VERSION="${DOGRULUK_VERSION:-0.1.1}"
IMAGE="${DOGRULUK_IMAGE:-ghcr.io/davidharputoglu/dogruluk:${VERSION}}"
CONTAINER_NAME="dogruluk"
DEFAULT_PORT="8000"
PORT=""
DOMAIN="${DOGRULUK_DOMAIN:-}"
APP_NAME="Doğruluk"
TOLERANCE="0.01"
EDITION="public"
RUNTIME="auto"
OFFLINE=""
STACK_ONLY=0
REMOVE=0
ASSUME_YES=0
INSTALL_DIR=""

info() { printf '  %s\n' "$*"; }
ok()   { printf '✔ %s\n' "$*"; }
warn() { printf 'Attention : %s\n' "$*" >&2; }
die()  { printf 'Erreur : %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Doğruluk ${VERSION} — installeur Docker / Podman / Portainer

Options :
  --runtime <docker|podman|auto>   Moteur à utiliser (défaut : auto)
  --image <image:tag>              Image Docker (défaut : ${IMAGE})
  --port <numéro>                  Port publié sur l'hôte (défaut : ${DEFAULT_PORT})
  --domain <domaine>               Nom de domaine local facultatif (ex. toto.com)
  --name <conteneur>               Nom du conteneur (défaut : ${CONTAINER_NAME})
  --app-name <nom>                 Nom affiché dans l'application (défaut : ${APP_NAME})
  --tolerance <montant>            Tolérance d'arrondi (défaut : ${TOLERANCE})
  --edition <public|prive>         Édition (défaut : ${EDITION})
  --offline <fichier.tar.gz>       Importer une image hors-ligne (archives de la release)
  --portainer, --stack             Générer la pile pour Portainer (sans démarrer)
  --dir <dossier>                  Dossier du fichier compose
  --remove, --uninstall            Arrêter et supprimer le conteneur (données conservées)
  --yes, -y                        Valeurs par défaut, sans question
  -h, --help                       Affiche cette aide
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

default_install_dir() {
  if [ -n "$INSTALL_DIR" ]; then return; fi
  if [ "$(id -u)" -eq 0 ]; then
    INSTALL_DIR="/opt/${APP}"
  else
    INSTALL_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/${APP}/docker"
  fi
}

detect_runtime() {
  case "$RUNTIME" in
    docker|podman) : ;;
    auto)
      if command -v docker >/dev/null 2>&1; then RUNTIME="docker"
      elif command -v podman >/dev/null 2>&1; then RUNTIME="podman"
      else die "Ni Docker ni Podman n'est installé. Pour Portainer, utilisez --portainer pour générer la pile."
      fi ;;
    *) die "Moteur inconnu : ${RUNTIME} (docker ou podman)" ;;
  esac
}

detect_compose() {
  COMPOSE=()
  if [ "$RUNTIME" = "docker" ]; then
    if docker compose version >/dev/null 2>&1; then
      COMPOSE=(docker compose)
    elif command -v docker-compose >/dev/null 2>&1; then
      COMPOSE=(docker-compose)
    else
      die "Le plugin 'docker compose' (ou docker-compose) est introuvable."
    fi
  else
    if command -v podman-compose >/dev/null 2>&1; then
      COMPOSE=(podman-compose)
    elif podman compose version >/dev/null 2>&1; then
      COMPOSE=(podman compose)
    else
      die "podman-compose est introuvable (installez-le : pipx install podman-compose ou le paquet de votre distribution)."
    fi
  fi
}

check_engine() {
  if [ "$RUNTIME" = "docker" ]; then
    docker info >/dev/null 2>&1 || \
      die "Docker n'est pas accessible. Démarrez Docker, ou ajoutez votre utilisateur au groupe docker : sudo usermod -aG docker \$USER (puis reconnectez-vous)."
  else
    podman info >/dev/null 2>&1 || die "Podman n'est pas accessible pour cet utilisateur."
  fi
}

choose_values() {
  if [ -z "$PORT" ]; then
    if interactive_allowed; then
      PORT="$(ask "Port sur l'hôte [${DEFAULT_PORT}] : " "$DEFAULT_PORT")"
    else
      PORT="$DEFAULT_PORT"
    fi
  fi
  case "$PORT" in ''|*[!0-9]*) die "Port invalide : ${PORT}" ;; esac
  if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
    die "Port invalide : ${PORT} (attendu : 1 à 65535)."
  fi
  if interactive_allowed; then
    DOMAIN="$(ask "Nom de domaine local (ex. toto.com, vide = aucun) [${DOMAIN}] : " "$DOMAIN")"
  fi
  DOMAIN="${DOMAIN#http://}"; DOMAIN="${DOMAIN#https://}"; DOMAIN="${DOMAIN%%/*}"; DOMAIN="${DOMAIN%.}"
  if [ -n "$DOMAIN" ]; then
    case "$DOMAIN" in
      *[!A-Za-z0-9.-]*|.*|*.) die "Nom de domaine invalide : ${DOMAIN} (exemple : toto.com)" ;;
    esac
    if [ "${#DOMAIN}" -gt 253 ]; then
      die "Nom de domaine trop long : ${DOMAIN}"
    fi
  fi
  if interactive_allowed; then
    APP_NAME="$(ask "Nom affiché de l'application [${APP_NAME}] : " "$APP_NAME")"
    TOLERANCE="$(ask "Tolérance d'arrondi en devise [${TOLERANCE}] : " "$TOLERANCE")"
  fi
}

write_compose() {
  mkdir -p "$INSTALL_DIR"
  local f="${INSTALL_DIR}/docker-compose.yml"
  cat > "$f" <<EOF
# Doğruluk ${VERSION} — fichier généré par scripts/install_docker.sh
# Compatible Docker Compose, Podman Compose et Portainer (Stacks → Add stack).
services:
  ${APP}:
    image: ${IMAGE}
    container_name: ${CONTAINER_NAME}
    environment:
      VDF_EDITION: "${EDITION}"
      VDF_APP_NAME: "${APP_NAME}"
      VDF_DOMAIN: "${DOMAIN}"
      VDF_TOLERANCE: "${TOLERANCE}"
      VDF_HOST: 0.0.0.0
      VDF_PORT: 8000
      VDF_DATA_DIR: /data
      VDF_EXPORT_DIR: /exports
    ports:
      - "${PORT}:8000"
    volumes:
      - dogruluk_data:/data
      - dogruluk_exports:/exports
    restart: unless-stopped

volumes:
  dogruluk_data:
  dogruluk_exports:
EOF
  printf '%s' "$f"
}

prepare_image() {
  if [ -n "$OFFLINE" ]; then
    [ -f "$OFFLINE" ] || die "Archive introuvable : ${OFFLINE}"
    info "Chargement de l'image hors-ligne depuis ${OFFLINE} ..."
    case "$OFFLINE" in
      *.gz) gzip -dc "$OFFLINE" | "$RUNTIME" load ;;
      *) "$RUNTIME" load -i "$OFFLINE" ;;
    esac
  else
    info "Téléchargement de l'image ${IMAGE} (multi-arch : amd64 / armv7 / arm64) ..."
    "$RUNTIME" pull "$IMAGE"
  fi

  local img_arch host_arch
  img_arch="$("$RUNTIME" image inspect "$IMAGE" --format '{{.Architecture}}' 2>/dev/null || true)"
  case "$(uname -m)" in
    x86_64|amd64) host_arch="amd64" ;;
    aarch64|arm64) host_arch="arm64" ;;
    armv7l|armv7|armhf) host_arch="arm" ;;
    *) host_arch="$(uname -m)" ;;
  esac
  if [ -n "$img_arch" ] && [ "$img_arch" != "$host_arch" ]; then
    warn "L'image chargée est prévue pour '${img_arch}' mais cette machine est '${host_arch}'. Choisissez l'archive .tar.gz de votre architecture (amd64, armv7, arm64)."
  fi
}

show_url() {
  local ip url
  ip="$(hostname -I 2>/dev/null | awk '{print $1}' || true)"
  [ -n "$ip" ] || ip="localhost"
  echo ""
  if [ -n "$DOMAIN" ]; then
    url="http://${DOMAIN}"
    [ "$PORT" = "80" ] || url="${url}:${PORT}"
    ok "Doğruluk est démarré : ${url} (ou http://${ip}:${PORT})"
    info "Domaine local : faites pointer ${DOMAIN} vers ${ip} dans votre DNS local (routeur, Pi-hole) ou fichier hosts."
  else
    ok "Doğruluk est démarré : http://${ip}:${PORT} (ou http://localhost:${PORT})"
  fi
  info "Fichier compose : ${INSTALL_DIR}/docker-compose.yml"
  info "Données : volumes Docker dogruluk_data et dogruluk_exports (conservés aux mises à jour)."
  info "Arrêt : ${COMPOSE[*]} -f \"${INSTALL_DIR}/docker-compose.yml\" down"
  info "Suppression : bash install_docker.sh --remove"
  info "Portainer : collez le fichier compose dans Stacks → Add stack (ou --portainer)."
}

remove_stack() {
  default_install_dir
  local f="${INSTALL_DIR}/docker-compose.yml"
  [ -f "$f" ] || die "Aucune installation trouvée dans ${INSTALL_DIR}."
  detect_runtime
  detect_compose
  check_engine
  "${COMPOSE[@]}" -f "$f" down
  ok "Conteneur Doğruluk supprimé. Les volumes dogruluk_data et dogruluk_exports sont conservés."
  info "Pour effacer aussi les données : ${COMPOSE[*]} -f \"$f\" down -v"
}

main() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --runtime) RUNTIME="${2:?Option --runtime : valeur manquante}"; shift 2 ;;
      --runtime=*) RUNTIME="${1#*=}"; shift ;;
      --image) IMAGE="${2:?Option --image : valeur manquante}"; shift 2 ;;
      --image=*) IMAGE="${1#*=}"; shift ;;
      --port) PORT="${2:?Option --port : valeur manquante}"; shift 2 ;;
      --port=*) PORT="${1#*=}"; shift ;;
      --domain) DOMAIN="${2:?Option --domain : valeur manquante}"; shift 2 ;;
      --domain=*) DOMAIN="${1#*=}"; shift ;;
      --name) CONTAINER_NAME="${2:?Option --name : valeur manquante}"; shift 2 ;;
      --name=*) CONTAINER_NAME="${1#*=}"; shift ;;
      --app-name) APP_NAME="${2:?Option --app-name : valeur manquante}"; shift 2 ;;
      --app-name=*) APP_NAME="${1#*=}"; shift ;;
      --tolerance) TOLERANCE="${2:?Option --tolerance : valeur manquante}"; shift 2 ;;
      --tolerance=*) TOLERANCE="${1#*=}"; shift ;;
      --edition) EDITION="${2:?Option --edition : valeur manquante}"; shift 2 ;;
      --edition=*) EDITION="${1#*=}"; shift ;;
      --offline) OFFLINE="${2:?Option --offline : valeur manquante}"; shift 2 ;;
      --offline=*) OFFLINE="${1#*=}"; shift ;;
      --portainer|--stack) STACK_ONLY=1; shift ;;
      --dir) INSTALL_DIR="${2:?Option --dir : valeur manquante}"; shift 2 ;;
      --dir=*) INSTALL_DIR="${1#*=}"; shift ;;
      --remove|--uninstall) REMOVE=1; shift ;;
      --yes|-y) ASSUME_YES=1; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Option inconnue : $1 (voir --help)" ;;
    esac
  done

  echo "== Doğruluk v${VERSION} — installeur Docker / Podman / Portainer =="

  if [ "$REMOVE" -eq 1 ]; then
    remove_stack
    exit 0
  fi

  default_install_dir
  choose_values

  if [ "$STACK_ONLY" -eq 1 ]; then
    local f
    f="$(write_compose)"
    ok "Pile Portainer générée : ${f}"
    echo ""
    echo "Étapes dans Portainer :"
    echo "  1. Stacks → Add stack → Web editor (ou Upload)"
    echo "  2. Collez le contenu de ${f}"
    echo "  3. Cliquez sur Deploy the stack"
    echo ""
    echo "L'image ${IMAGE} est multi-arch : amd64, arm/v7 (Raspberry Pi 3), arm64."
    echo "Port publié : ${PORT}. Données : volumes dogruluk_data et dogruluk_exports."
    if [ -n "$DOMAIN" ]; then
      echo "Domaine local : ${DOMAIN} (pointez ce nom vers l'IP du serveur dans votre DNS local ou fichier hosts)."
    fi
    exit 0
  fi

  detect_runtime
  detect_compose
  check_engine
  prepare_image

  local f
  f="$(write_compose)"
  info "Démarrage du conteneur ..."
  "${COMPOSE[@]}" -f "$f" up -d
  show_url
}

main "$@"
