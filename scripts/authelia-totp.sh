#!/usr/bin/env bash
# Richtet TOTP für einen Authelia-Nutzer direkt in der Datenbank ein und zeigt
# den QR-Code im Terminal an – ganz ohne Einmalcode per Mail.
#   Aufruf:  bash scripts/authelia-totp.sh [nutzer] [--force]   (Alias: totp)
#
#   nutzer   Standard: AUTHELIA_ADMIN_USER aus .env (sonst "admin")
#   --force  vorhandenes TOTP ersetzen (das alte Gerät liefert danach falsche Codes)
#
# Den QR-Code mit der Authenticator-App scannen (Aegis, 2FAS, Google/Microsoft
# Authenticator, Bitwarden …). Danach fragt Authelia beim nächsten
# 2FA-geschützten Dienst einfach nach dem 6-stelligen Code.
#
# Die Ausgabe enthält das TOTP-Geheimnis im Klartext: NICHT teilen/pipen,
# Terminal danach leeren (clear).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

user=""
force=()
for arg in "$@"; do
    case "$arg" in
        -f|--force) force=(--force) ;;
        -h|--help)  sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)         echo "Unbekannte Option: $arg" >&2; exit 1 ;;
        *)          user="$arg" ;;
    esac
done

if [[ -z "$user" ]]; then
    user="$(grep -E '^AUTHELIA_ADMIN_USER=' .env 2>/dev/null | head -1 | cut -d= -f2- || true)"
    user="${user#\'}"; user="${user%\'}"; user="${user#\"}"; user="${user%\"}"
    user="${user:-admin}"
fi

if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx authelia; then
    echo "ERROR: Container 'authelia' läuft nicht (oder Docker nicht erreichbar) – erst 'up' ausführen." >&2
    exit 1
fi

# Als UID 1000 (PUID im Compose-File), nicht als root: SQLite legt beim
# Schreiben -wal/-shm-Dateien an. Gehören die root, kann der laufende
# Authelia-Prozess die Datenbank danach nicht mehr beschreiben.
# Die Container-Umgebung (Template-Filter, DOMAIN, Storage-Schlüssel) erbt
# docker exec, die Konfiguration wird also genau wie beim Dienst gelesen –
# Algorithmus, Stellen und Issuer kommen aus dem totp-Block der configuration.yml.
echo "Erzeuge TOTP für Nutzer '${user}' …"
if ! out="$(docker exec -u 1000:1000 authelia \
        authelia storage user totp generate "$user" "${force[@]}" \
        --config /config/configuration.yml 2>&1)"; then
    if [[ "$out" == *"already has a TOTP configuration"* ]]; then
        echo "'${user}' hat bereits ein TOTP-Gerät. Ersetzen mit:  totp ${user} --force" >&2
    else
        printf '%s\n' "$out" >&2
    fi
    exit 1
fi

uri="$(printf '%s' "$out" | grep -oE "otpauth://[^' ]+" | head -1 || true)"
if [[ -z "$uri" ]]; then
    printf '%s\n' "$out" >&2
    echo "ERROR: Keine otpauth-URI in der Ausgabe gefunden." >&2
    exit 1
fi
secret="$(printf '%s' "$uri" | grep -oE '[?&]secret=[A-Z2-7]+' | cut -d= -f2 || true)"

echo
# qrencode gibt es auf dem Host nicht fest installiert – wie die übrigen
# Werkzeuge in diesen Skripten über nix-shell holen.
if command -v qrencode >/dev/null 2>&1; then
    qrencode -t ansiutf8 -m 2 "$uri"
elif command -v nix-shell >/dev/null 2>&1; then
    # URI über stdin, nicht in den --run-String: dort müsste sie für die
    # innere Shell gequotet werden.
    printf '%s' "$uri" | nix-shell -p qrencode --run "qrencode -t ansiutf8 -m 2"
else
    echo "(qrencode nicht verfügbar – Geheimnis unten von Hand eintragen)"
fi
echo
echo "  Nutzer      ${user}"
echo "  Geheimnis   ${secret:-(siehe URI)}   (für manuelle Eingabe in der App)"
echo "  URI         ${uri}"
echo
echo "  -> QR-Code mit der Authenticator-App scannen, fertig."
echo "     Danach Terminal leeren (clear): die Ausgabe enthält das Geheimnis."
