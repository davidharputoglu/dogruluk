#!/bin/sh
# Doğruluk — lanceur Linux (paquet .deb/.rpm ou code source)
# Crée l'environnement Python dédié (/opt/dogruluk/.venv) au premier lancement,
# puis démarre le serveur local.
set -e

APP_DIR="${DOGRULUK_APP_DIR:-/opt/dogruluk}"
VENV="$APP_DIR/.venv"
PY="${DOGRULUK_PYTHON:-python3}"

if [ -z "${VDF_DATA_DIR:-}" ]; then
  if [ "$(id -u)" -eq 0 ]; then
    VDF_DATA_DIR="/var/lib/dogruluk"
  else
    VDF_DATA_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/dogruluk/data"
  fi
fi
export VDF_DATA_DIR
export VDF_EXPORT_DIR="${VDF_EXPORT_DIR:-$VDF_DATA_DIR/exports}"
mkdir -p "$VDF_DATA_DIR" "$VDF_EXPORT_DIR"

if [ ! -x "$VENV/bin/python" ]; then
  echo "Doğruluk : premier lancement, création de l'environnement Python dans $VENV ..." >&2
  "$PY" -m venv "$VENV"
  "$VENV/bin/python" -m pip install --no-cache-dir -q --disable-pip-version-check -r "$APP_DIR/requirements.txt"
fi

cd "$APP_DIR"
exec "$VENV/bin/python" -m uvicorn app.main:app \
  --host "${VDF_HOST:-0.0.0.0}" --port "${VDF_PORT:-8000}"
