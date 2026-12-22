#!/bin/sh
# Script avant-désinstallation (.deb et .rpm) : arrête et désactive le service.
if [ -d /run/systemd/system ]; then
  systemctl disable --now dogruluk.service || true
fi
exit 0
