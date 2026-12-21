#!/usr/bin/env bash
# Lokales Zertifikat bzw. die ganze lokale CA neu erzeugen.
#
#   renew-local-ca.sh            nur das Server-Zertifikat (apphost.crt/.key)
#                                neu ausstellen – Geräte müssen NICHTS neu
#                                importieren, die CA bleibt dieselbe
#   renew-local-ca.sh --ca       komplett neue CA + Server-Zertifikat. Danach
#                                muss die CA auf ALLEN Geräten neu importiert
#                                werden (https://ca.<domain>)
#   renew-local-ca.sh --from-hook
#                                Aufruf durch apphost-local-ca-renew.service,
#                                wenn auf https://ca.<domain>/renew/ ein Knopf
#                                gedrückt wurde (nixos/modules/local-ca.nix).
#                                Welcher Knopf, steht im NAMEN der Datei, die
#                                der ca-download-Container angelegt hat; ihr
#                                Inhalt wird nie gelesen.
#
# Warum es das braucht: apphost-local-ca.service erzeugt nur, was FEHLT, und
# läuft nur beim Boot bzw. wenn sich seine Definition ändert. Ein
# `nixos-rebuild switch` ohne Änderung am Modul lässt vorhandene Zertifikate
# daher absichtlich stehen.
#
# Danach werden alle Container neu gestartet, die etwas aus /var/lib/apphost-ca
# eingehängt haben. Das ist PFLICHT, nicht Kosmetik: die Dateien sind einzeln
# per Bind-Mount eingehängt, und ein Bind-Mount hängt am Inode. Die neu
# geschriebene Datei ist ein neuer Inode – ohne Neustart sähe Traefik weiter
# das alte Zertifikat und Grafana/Immich/OpenCloud vertrauten der alten CA.
set -euo pipefail

CA_DIR=/var/lib/apphost-ca
WEB_DIR=/var/lib/apphost-ca-web
HOOK_DIR="$WEB_DIR/hook"
STATE="$WEB_DIR/renew.json"

if [ "$(id -u)" -ne 0 ]; then
  exec sudo bash "$0" "$@"
fi

mode=server
case "${1:-}" in
  ""|--server) mode=server ;;
  --ca)        mode=ca ;;
  --from-hook)
    # CA schlägt Server: wurden (theoretisch) beide Knöpfe gedrückt, ist das
    # Server-Zertifikat in der neuen CA ohnehin mit drin.
    if   [ -e "$HOOK_DIR/ca" ];     then mode=ca
    elif [ -e "$HOOK_DIR/server" ]; then mode=server
    else echo "renew-local-ca: keine Anforderung gefunden"; exit 0
    fi
    rm -f "$HOOK_DIR/ca" "$HOOK_DIR/server"
    ;;
  -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
  *) echo "Unbekannte Option: $1 (erlaubt: --ca, --server)" >&2; exit 2 ;;
esac

write_state() {
  [ -d "$WEB_DIR" ] || return 0
  printf '{"state":"%s","mode":"%s","time":%s,"message":"%s"}\n' \
    "$1" "$mode" "$(date +%s)" "${2:-}" > "$STATE.tmp"
  chmod 0644 "$STATE.tmp"
  mv -fT "$STATE.tmp" "$STATE"
}
trap 'write_state error "Fehlgeschlagen – Details: journalctl -u apphost-local-ca-renew -u apphost-local-ca"' ERR

write_state running
echo "renew-local-ca: Modus = $mode"

rm -f "$CA_DIR/apphost.crt" "$CA_DIR/apphost.key"
if [ "$mode" = ca ]; then
  # Die alte CA nicht wegwerfen, sondern beiseitelegen: wer sich verklickt
  # hat, kann sie zurückholen, bevor er alle Geräte neu einrichtet.
  backup="$CA_DIR/old-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup"
  chmod 0700 "$backup"
  for f in ca.key local-ca.crt local-ca.srl; do
    if [ -e "$CA_DIR/$f" ]; then mv "$CA_DIR/$f" "$backup/"; fi
  done
  echo "renew-local-ca: alte CA gesichert nach $backup"
fi

# Der Dienst ist oneshot + RemainAfterExit: restart führt das Skript erneut
# aus, und das erzeugt genau das, was oben entfernt wurde.
systemctl restart apphost-local-ca.service

# Alle laufenden Container, die etwas aus $CA_DIR eingehängt haben. Dynamisch
# statt fester Liste, damit ein später hinzugefügter Dienst nicht vergessen
# wird. Traefik zuletzt: solange es neu startet, ist die Weboberfläche weg.
mapfile -t affected < <(
  docker ps -q | xargs -r docker inspect \
    --format '{{.Name}}{{range .Mounts}} {{.Source}}{{end}}' \
  | awk -v d="$CA_DIR" '{ for (i = 2; i <= NF; i++) if ($i == d || index($i, d "/") == 1) { sub(/^\//, "", $1); print $1; break } }' \
  | sort -u
)
others=() has_traefik=0
for c in "${affected[@]}"; do
  if [ "$c" = traefik ]; then has_traefik=1; else others+=("$c"); fi
done
if [ "${#others[@]}" -gt 0 ]; then
  echo "renew-local-ca: starte neu: ${others[*]}"
  docker restart "${others[@]}" >/dev/null
fi
if [ "$has_traefik" -eq 1 ]; then
  echo "renew-local-ca: starte neu: traefik"
  docker restart traefik >/dev/null
fi

if [ "$mode" = ca ]; then
  write_state ok "Neue CA erzeugt – jetzt auf allen Geräten neu importieren."
  echo "renew-local-ca: fertig. Neue CA auf allen Geräten importieren: https://ca.<domain>"
else
  write_state ok "Server-Zertifikat neu ausgestellt."
  echo "renew-local-ca: fertig."
fi
