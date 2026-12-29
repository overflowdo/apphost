#!/usr/bin/env bash
# Zeigt alle für dich relevanten Passwörter/Tokens an EINEM Ort – aus .env und
# den generierten Dateien unter secrets/.
#   Aufruf:  bash scripts/show-secrets.sh   (bzw. der Alias: secrets)
#            secrets --totp-neu   TOTP des Admins neu erzeugen (neues Handy;
#                                 das alte Gerät liefert danach falsche Codes)
#
# NICHT teilen/pipen. Passwörter änderst du in .env (danach: regen-secrets +
# betroffene Container neu starten).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

totp_new=0
for arg in "$@"; do
    case "$arg" in
        --totp-neu|--totp-new) totp_new=1 ;;
        -h|--help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unbekannte Option: $arg (siehe secrets --help)" >&2; exit 1 ;;
    esac
done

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
line "OpenCloud"  "SSO über Authelia (Nutzer oben; braucht Gruppe admins oder users)"
line "ntfy"       "admin / $(env_val NTFY_ADMIN_PASSWORD)"
line "Bichon"     "admin / admin@bichon   (Image-Standard; beim 1. Login verlangt Bichon ein neues Passwort)"
line "Grocy"      "SSO über Authelia (kein eigener Login)"
line "Lyftr"      "eigenes Konto (beim 1. Aufruf registrieren), danach LYFTR_REGISTRATION=closed"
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

# QR-Code fürs Terminal. qrencode steht in environment.systemPackages
# (nixos/configuration.nix); der nix-shell-Zweig greift nur, solange nach dem
# Update noch kein rebuild gelaufen ist.
show_qr() {
    if command -v qrencode >/dev/null 2>&1; then
        qrencode -t ansiutf8 -m 2 "$1"
    elif command -v nix-shell >/dev/null 2>&1; then
        # URI über stdin: im --run-String müsste sie für die innere Shell gequotet werden.
        printf '%s' "$1" | nix-shell -p qrencode --run "qrencode -t ansiutf8 -m 2"
    else
        echo "  (qrencode fehlt – Geheimnis unten von Hand in die App eintragen)"
    fi
}

# TOTP direkt in Authelias Datenbank: gibt es für den Admin schon eins, wird
# sein QR-Code angezeigt (zum erneuten Einrichten, z. B. zweites Handy). Gibt
# es keins, wird es angelegt – so klappt die Ersteinrichtung ohne Mail und
# ohne Einmalcode. --totp-neu ersetzt ein vorhandenes.
#
# docker exec als UID 1000 (PUID im Compose-File), nicht als root: SQLite legt
# beim Schreiben -wal/-shm-Dateien an; gehören die root, kann der laufende
# Authelia-Prozess die Datenbank danach nicht mehr beschreiben. Die
# Container-Umgebung (Template-Filter, DOMAIN, Storage-Schlüssel) erbt docker
# exec, Algorithmus/Stellen/Issuer kommen also aus dem totp-Block der
# configuration.yml.
authelia_cli() { docker exec -u 1000:1000 authelia authelia "$@" --config /config/configuration.yml 2>&1; }

admin_user="$(env_val AUTHELIA_ADMIN_USER)"; admin_user="${admin_user:-admin}"
running=""
docker_ok=0
if ! command -v docker >/dev/null 2>&1; then
    line "Status" "(docker nicht verfügbar)"
elif ! running="$(docker ps --format '{{.Names}}' 2>/dev/null)"; then
    # Eigener Zweig, damit ein nicht erreichbarer Daemon (bzw. fehlende
    # Gruppenmitgliedschaft) nicht als "Container läuft nicht" erscheint.
    line "Status" "(Docker-Daemon nicht erreichbar – in der Gruppe 'docker'?)"
elif ! printf '%s\n' "$running" | grep -qx authelia; then
    line "Status" "(Container 'authelia' läuft nicht – erst 'up' ausführen)"
else
    docker_ok=1
fi

if [[ "$docker_ok" -eq 1 ]]; then
    uri=""; state=""
    if [[ "$totp_new" -eq 0 ]]; then
        # Label der URI ist "<issuer>:<nutzer>"
        uri="$(authelia_cli storage user totp export uri \
               | grep -E "^otpauth://totp/[^?]*:${admin_user}\?" | head -1 || true)"
        [[ -n "$uri" ]] && state="vorhanden"
    fi
    if [[ -z "$uri" ]]; then
        force=()
        [[ "$totp_new" -eq 1 ]] && force=(--force)
        out="$(authelia_cli storage user totp generate "$admin_user" "${force[@]}" || true)"
        uri="$(printf '%s' "$out" | grep -oE "otpauth://[^' ]+" | head -1 || true)"
        state="neu angelegt"
        [[ -z "$uri" ]] && printf '  TOTP konnte nicht erzeugt werden:\n%s\n' "$out" | sed 's/^/  /'
    fi
    if [[ -n "$uri" ]]; then
        secret="$(printf '%s' "$uri" | grep -oE '[?&]secret=[A-Z2-7]+' | cut -d= -f2 || true)"
        line "TOTP (${admin_user})" "$state – QR-Code mit der Authenticator-App scannen:"
        show_qr "$uri"
        line "Geheimnis" "${secret:-(siehe URI)}   (für manuelle Eingabe)"
        if [[ "$state" == "vorhanden" ]]; then
            echo "  -> Code passt nicht / Handy verloren: secrets --totp-neu"
        fi
    fi
fi

# Für Passkeys/WebAuthn (oder TOTP über das Portal) verlangt Authelia einen
# EINMALCODE. Der kommt per Mail, wenn AUTHELIA_SMTP_ADDRESS in der .env
# gesetzt ist, sonst über den filesystem-Notifier in /data/notification.txt.
# Die einzige URL in dieser Nachricht ist der Link zum WIDERRUFEN des Codes –
# früher hat dieses Skript genau den als "Registrierungslink" ausgegeben, und
# wer ihn öffnete, machte den Code ungültig. Deshalb hier den Code selbst.
smtp_addr="$(env_val AUTHELIA_SMTP_ADDRESS)"
if [[ -n "$smtp_addr" ]]; then
    line "Einmalcode (Portal)" "per Mail über ${smtp_addr} an $(env_val AUTHELIA_ADMIN_EMAIL)"
    echo "  -> kommt keine Mail an: docker logs authelia 2>&1 | grep -i -E 'smtp|notif'"
elif [[ "$docker_ok" -eq 1 ]]; then
    notify="$(docker exec authelia cat /data/notification.txt 2>/dev/null || true)"
    # Nur die jüngste Nachricht: jede beginnt mit einer "Date:"-Zeile. Darin
    # steht der Code als erste nicht-leere Zeile nach der ersten Trennlinie.
    last="$(printf '%s\n' "$notify" | awk '/^Date: /{buf=""} {buf=buf $0 "\n"} END{printf "%s", buf}')"
    code="$(printf '%s' "$last" | awk '/^----------+$/{n++; next} n==1 && NF {print $1; exit}' || true)"
    if [[ -n "$code" ]]; then
        when="$(printf '%s\n' "$last" | grep -E '^Date:' | head -1 | cut -d' ' -f2-3 || true)"
        line "Einmalcode (Portal)" "$code   (angefordert ${when})"
        echo "  -> nur für 'Register device' im Portal (z. B. Passkey). Kurzlebig, einmalig."
        echo "     Den Link in der Nachricht NICHT öffnen: der widerruft den Code."
    else
        line "Einmalcode (Portal)" "keine offene Anforderung (nur für Passkeys nötig)"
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
echo "  Diese Ausgabe NICHT teilen (enthält das TOTP-Geheimnis). Danach: clear"
echo "  Ändern -> .env, dann: regen-secrets"
hr
