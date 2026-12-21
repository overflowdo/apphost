#!/usr/bin/env bash
# Listet alle ntfy-Themen mit Zweck, Priorität und Adresse auf (Alias: ntfy).
# Quelle ist config/ntfy/topics.conf – dieselbe Datei, aus der
# update-secrets-ntfy.sh die Zugriffsrechte baut. Die Server-Adresse kommt
# aus DOMAIN und NTFY_SUBDOMAIN in der .env.
#
#   Aufruf:  ntfy          alle Themen
#            ntfy --help   diese Hilfe
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TOPICS_FILE="$ROOT_DIR/config/ntfy/topics.conf"
ENV_FILE="$ROOT_DIR/.env"

case "${1:-}" in
    "") ;;
    -h|--help) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unbekannte Option: $1 (siehe ntfy --help)" >&2; exit 1 ;;
esac

if [[ ! -f "$TOPICS_FILE" ]]; then
    echo "FEHLER: $TOPICS_FILE fehlt." >&2
    exit 1
fi

# Wie in notify-failure.sh: ein Wert, Anführungszeichen und Leerzeichen weg.
read_env() {
    { grep -m1 "^[[:space:]]*$1=" "$ENV_FILE" 2>/dev/null || true; } \
        | cut -d= -f2- | tr -d "\"' \r"
}
DOMAIN="$(read_env DOMAIN)"
NTFY_SUBDOMAIN="$(read_env NTFY_SUBDOMAIN)"
NTFY_SUBDOMAIN="${NTFY_SUBDOMAIN:-ntfy}"
if [[ -n "$DOMAIN" ]]; then
    SERVER="https://${NTFY_SUBDOMAIN}.${DOMAIN}"
else
    SERVER="https://${NTFY_SUBDOMAIN}.<domain>   (DOMAIN fehlt in .env)"
fi

hr() { printf '%s\n' "══════════════════════════════════════════════════════════════"; }

# Themen in der Reihenfolge ihres ersten Auftretens.
mapfile -t topics < <(grep -vE '^[[:space:]]*(#|$)' "$TOPICS_FILE" | cut -d'|' -f1 | awk '!seen[$0]++')

echo
hr
echo "  AppHost – ntfy-Themen          Quelle: config/ntfy/topics.conf"
hr
echo
printf '  %-10s %s\n' "Server" "$SERVER"
printf '  %-10s %s\n' "Login" "admin – Passwort zeigt der Befehl secrets"
echo

for topic in "${topics[@]}"; do
    echo "▶ $topic"
    printf '    %s\n' "${SERVER%% *}/$topic"
    while IFS='|' read -r t prio _user sender purpose; do
        [[ "$t" == "$topic" ]] || continue
        printf '    %-8s %s\n' "$prio" "$sender"
        printf '    %-8s %s\n' "" "$purpose"
    done < <(grep -vE '^[[:space:]]*(#|$)' "$TOPICS_FILE")
    echo
done

echo "  Abonnieren: in der ntfy-App den Server oben eintragen, mit admin"
echo "  anmelden und die Themen hinzufügen. Priorität je Absender – in der"
echo "  App lässt sich pro Thema einstellen, ab welcher Priorität es klingelt."
hr
echo
