#!/bin/sh
# Script post-installation (.deb et .rpm) : active et démarre le service systemd.
set -e
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload || true
  systemctl enable dogruluk.service || true
  systemctl restart dogruluk.service || true
fi
exit 0
