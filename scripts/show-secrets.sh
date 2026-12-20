#!/usr/bin/env bash
# Zeigt alle für dich relevanten Passwörter/Tokens an EINEM Ort – aus .env und
# den generierten Dateien unter secrets/.
#   Aufruf:  bash scripts/show-secrets.sh   (bzw. der Alias: secrets)
#
# NICHT teilen/pipen. Passwörter änderst du in .env (danach: regen-secrets +
# betroffene Container neu starten).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

# || true: grep liefert bei keinem Treffer Exit 1 -> mit `set -o pipefail` würde
# eine Zuweisung `x="$(env_val …)"` das Skript unter `set -e` abbrechen.
#
# install.sh schreibt die Werte einfach gequotet ('…'), damit docker compose,
# `source` und grep alle denselben Wert lesen (vorher wurde $ zu $$ verdoppelt –
# richtig nur für compose). Hier deshalb das äußere Quote-Paar wieder abziehen.
# Bewusst nur das äußere: ein " oder ' innerhalb des Passworts bleibt stehen.
env_val() {
    local v
    v="$(grep -E "^$1=" .env 2>/dev/null | head -1 | cut -d= -f2- || true)"
    case "$v" in
        \'*\') v="${v#\'}"; v="${v%\'}" ;;
        \"*\") v="${v#\"}"; v="${v%\"}" ;;
    esac
    printf '%s' "$v"
}
file_val() { [[ -f "$1" ]] && cat "$1" || echo "(fehlt – ggf. 'up' bzw. regen-secrets ausführen)"; }
line()     { printf '  %-24s %s\n' "$1" "$2"; }
hr()       { printf '%s\n' "══════════════════════════════════════════════════════════════"; }

hr
echo "  AppHost – Secrets & Logins        Quelle: .env + secrets/"
hr
echo
echo "▶ SSO (Authelia) – Login vor fast allen Web-Diensten"
line "Nutzer"   "$(env_val AUTHELIA_ADMIN_USER)"
line "Passwort" "$(env_val AUTHELIA_ADMIN_PASSWORD)"
echo
echo "▶ App-eigene Logins        (Nutzer / Passwort)"
line "Grafana"    "$(env_val GRAFANA_ADMIN_USER) / $(env_val GRAFANA_ADMIN_PASSWORD)  [derzeit NICHT nutzbar: Anmeldung nur über Authelia/OIDC. Erst verwendbar, nachdem GF_AUTH_DISABLE_LOGIN_FORM in compose/monitoring/grafana.yml auf false gesetzt und Grafana neu erzeugt wurde.]"
line "OpenCloud"  "admin / $(env_val OPENCLOUD_ADMIN_PASSWORD)"
line "ntfy"       "admin / $(env_val NTFY_ADMIN_PASSWORD)"
line "Bichon"     "admin / admin@bichon   (Image-Standard; 1. Login ändern: Settings->Profile)"
line "Grocy"      "SSO über Authelia (kein eigener Login)"
echo
echo "▶ Kalender – Radicale (für DAVx5 am Handy)"
# Nutzer: bevorzugt aus .env; fehlt RADICALE_USER dort, aus der htpasswd-Datei
# (Format 'user:$2y$...') lesen; sonst Default 'admin'.
rad_user="$(env_val RADICALE_USER)"
if [[ -z "$rad_user" && -f secrets/radicale_users ]]; then
    rad_user="$(cut -d: -f1 secrets/radicale_users 2>/dev/null | head -1 || true)"
fi
line "Nutzer"   "${rad_user:-admin}"
line "Passwort" "$(file_val secrets/radicale_password.txt)"
echo
echo "▶ Vaultwarden"
line "/admin-Panel" "Token: $(file_val secrets/vaultwarden_admin_token.txt)"
line "Nutzer-Login" "Registrierung AUS -> Konto in /admin einladen; Master-PW wählst du selbst"
echo
echo "▶ Authelia – Zweiter Faktor (TOTP/WebAuthn)"
echo "  Pflicht für: traefik. / prometheus. / alertmanager.<domain> und vault.<domain>/admin"
echo "  Schnellster Weg für TOTP: 'totp' ausführen -> QR-Code im Terminal scannen."
# Beim Registrieren im Portal verlangt Authelia (seit 4.38) einen EINMALCODE,
# keinen Bestätigungslink. Der kommt per Mail, wenn AUTHELIA_SMTP_ADDRESS in
# der .env gesetzt ist, sonst über den filesystem-Notifier in
# /data/notification.txt. Die einzige URL in dieser Nachricht ist der Link zum
# WIDERRUFEN des Codes – früher hat dieses Skript genau den als
# "Registrierungslink" ausgegeben, und wer ihn öffnete, machte den Code
# ungültig. Deshalb hier den Code selbst ausgeben.
smtp_addr="$(env_val AUTHELIA_SMTP_ADDRESS)"
if [[ -n "$smtp_addr" ]]; then
    line "Zustellung" "per Mail über ${smtp_addr} an $(env_val AUTHELIA_ADMIN_EMAIL)"
    echo "  -> kommt keine Mail an: docker logs authelia 2>&1 | grep -i -E 'smtp|notif'"
elif ! command -v docker >/dev/null 2>&1; then
    line "Einmalcode" "(docker nicht verfügbar)"
elif ! running="$(docker ps --format '{{.Names}}' 2>/dev/null)"; then
    # Eigener Zweig, damit ein nicht erreichbarer Daemon (bzw. fehlende
    # Gruppenmitgliedschaft) nicht als "Container läuft nicht" erscheint.
    line "Einmalcode" "(Docker-Daemon nicht erreichbar – in der Gruppe 'docker'?)"
elif ! printf '%s\n' "$running" | grep -qx authelia; then
    line "Einmalcode" "(Container 'authelia' läuft nicht – erst 'up' ausführen)"
else
    notify="$(docker exec authelia cat /data/notification.txt 2>/dev/null || true)"
    # Nur die jüngste Nachricht: jede beginnt mit einer "Date:"-Zeile. Darin
    # steht der Code als erste nicht-leere Zeile nach der ersten Trennlinie.
    last="$(printf '%s\n' "$notify" | awk '/^Date: /{buf=""} {buf=buf $0 "\n"} END{printf "%s", buf}')"
    code="$(printf '%s' "$last" | awk '/^----------+$/{n++; next} n==1 && NF {print $1; exit}' || true)"
    if [[ -n "$code" ]]; then
        subject="$(printf '%s\n' "$last" | grep -E '^Subject:' | head -1 \
                   | cut -d: -f2- | sed 's/^ *//' || true)"
        when="$(printf '%s\n' "$last" | grep -E '^Date:' | head -1 | cut -d' ' -f2-3 || true)"
        line "Letzte Anforderung" "${subject:-(ohne Betreff)}  ${when}"
        line "Einmalcode" "$code"
        echo "  -> im Browser in das Feld 'One-Time Code' eingeben. Kurzlebig, nur einmal"
        echo "     gültig. Den Link in der Nachricht NICHT öffnen: der widerruft den Code."
    else
        line "Einmalcode" "keine offene Anforderung"
        echo "  -> erst einen 2FA-Dienst aufrufen und dort 'Register device' klicken,"
        echo "     danach diesen Befehl erneut ausführen – oder gleich 'totp'."
    fi
fi
echo
echo "▶ Immich – OIDC-Client-Secret (manuell in der Immich-Admin-UI eintragen)"
if [[ -f secrets/oidc-immich.env ]]; then
    grep -E "SECRET" secrets/oidc-immich.env | sed 's/^/  /' || true
else
    echo "  (fehlt)"
fi
echo
hr
echo "  Diese Ausgabe NICHT teilen. Ändern -> .env, dann: regen-secrets"
hr
