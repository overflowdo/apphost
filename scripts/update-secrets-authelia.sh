#!/usr/bin/env bash
# Generates (or preserves) Authelia secrets:
#   secrets/authelia.env         – Authelia-interne Secrets + gehashte OIDC-Client-Secrets
#   secrets/authelia_oidc_jwks.pem  – RSA-4096-Key für OIDC-Token-Signierung
#   secrets/authelia_users.yml   – User-Datenbank mit gehashtem Admin-Passwort
#   secrets/oidc-grafana.env     – Grafana OIDC client secret
#   secrets/oidc-immich.env      – Immich OIDC client secret (manuell in UI eintragen)
#   secrets/oidc-paperless.env   – Paperless OIDC client secret + SOCIALACCOUNT_PROVIDERS
#   secrets/oidc-vaultwarden.env – Vaultwarden SSO client secret (SSO_CLIENT_SECRET)
#
# Idempotent: bestehende Secrets werden beibehalten. Nur fehlende Werte werden neu erzeugt.
# Ausführen nach: Ersteinrichtung oder wenn ein Secret manuell gelöscht wurde.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ENV_FILE="$ROOT_DIR/.env"
OUTPUT_ENV="$ROOT_DIR/secrets/authelia.env"
OUTPUT_JWKS="$ROOT_DIR/secrets/authelia_oidc_jwks.pem"
OUTPUT_USERS="$ROOT_DIR/secrets/authelia_users.yml"
SECRETS_DIR="$ROOT_DIR/secrets"

if [[ ! -f "$ENV_FILE" ]]; then
    echo "ERROR: $ENV_FILE not found. Copy .env.example to .env first." >&2
    exit 1
fi

set -a
# shellcheck source=/dev/null
source "$ENV_FILE"
set +a

# Pflicht-Variablen aus .env
AUTHELIA_ADMIN_USER="${AUTHELIA_ADMIN_USER:-admin}"
AUTHELIA_ADMIN_EMAIL="${AUTHELIA_ADMIN_EMAIL:-}"
AUTHELIA_ADMIN_PASSWORD="${AUTHELIA_ADMIN_PASSWORD:-}"
AUTHELIA_SUBDOMAIN="${AUTHELIA_SUBDOMAIN:-auth}"
DOMAIN="${DOMAIN:-}"

if [[ -z "$AUTHELIA_ADMIN_PASSWORD" ]]; then
    echo "ERROR: AUTHELIA_ADMIN_PASSWORD is not set in $ENV_FILE" >&2
    exit 1
fi
if [[ -z "$DOMAIN" ]]; then
    echo "ERROR: DOMAIN is not set in $ENV_FILE" >&2
    exit 1
fi
if [[ -z "$AUTHELIA_ADMIN_EMAIL" ]]; then
    echo "ERROR: AUTHELIA_ADMIN_EMAIL is not set in $ENV_FILE" >&2
    exit 1
fi

# Optional: Mailversand für Authelia (Einmalcodes beim Registrieren des
# zweiten Faktors). Leer = kein SMTP, Authelia nutzt den filesystem-Notifier.
AUTHELIA_SMTP_ADDRESS="${AUTHELIA_SMTP_ADDRESS:-}"
AUTHELIA_SMTP_USERNAME="${AUTHELIA_SMTP_USERNAME:-}"
AUTHELIA_SMTP_PASSWORD="${AUTHELIA_SMTP_PASSWORD:-}"
AUTHELIA_SMTP_SENDER="${AUTHELIA_SMTP_SENDER:-}"
SMTP_BLOCK=""
if [[ -n "$AUTHELIA_SMTP_ADDRESS" ]]; then
    # Authelia will das Schema in der Adresse sehen. Ein nackter Hostname
    # ("mail.example.de:587") wird sonst als smtp:// auf Port 25 gelesen –
    # der ist bei vielen Providern und Heimanschlüssen zu.
    case "$AUTHELIA_SMTP_ADDRESS" in
        smtp://*|submission://*|submissions://*) ;;
        *)
            echo "ERROR: AUTHELIA_SMTP_ADDRESS muss mit submissions:// (Port 465)," >&2
            echo "       submission:// (Port 587, STARTTLS) oder smtp:// beginnen." >&2
            echo "       Beispiel: AUTHELIA_SMTP_ADDRESS=submissions://smtp.example.de:465" >&2
            exit 1
            ;;
    esac
    # Absender: die meisten Provider lassen nur die eigene Adresse zu. Ist der
    # Login eine Mailadresse, nehmen wir die, sonst die Admin-Adresse.
    if [[ -z "$AUTHELIA_SMTP_SENDER" ]]; then
        if [[ "$AUTHELIA_SMTP_USERNAME" == *@* ]]; then
            AUTHELIA_SMTP_SENDER="AppHost <${AUTHELIA_SMTP_USERNAME}>"
        else
            AUTHELIA_SMTP_SENDER="AppHost <${AUTHELIA_ADMIN_EMAIL}>"
        fi
    fi
    # Die Werte landen einfach gequotet in einer env_file. Ein ' darin lässt
    # sich dort nicht maskieren und würde den Wert still abschneiden.
    for v in "$AUTHELIA_SMTP_ADDRESS" "$AUTHELIA_SMTP_USERNAME" "$AUTHELIA_SMTP_PASSWORD" "$AUTHELIA_SMTP_SENDER"; do
        if [[ "$v" == *"'"* ]]; then
            echo "ERROR: Ein AUTHELIA_SMTP_*-Wert in $ENV_FILE enthält ein einfaches Anführungszeichen (')." >&2
            echo "       Das kann secrets/authelia.env nicht abbilden – bitte ein anderes Passwort wählen." >&2
            exit 1
        fi
    done
    SMTP_BLOCK="
# SMTP-Notifier (aus AUTHELIA_SMTP_* in .env). Die Variablen liest Authelia
# direkt als Config-Keys; config/authelia/configuration.yml schaltet anhand von
# AUTHELIA_NOTIFIER_SMTP_ADDRESS vom filesystem-Notifier auf SMTP um.
AUTHELIA_NOTIFIER_SMTP_ADDRESS='${AUTHELIA_SMTP_ADDRESS}'
AUTHELIA_NOTIFIER_SMTP_SENDER='${AUTHELIA_SMTP_SENDER}'
AUTHELIA_NOTIFIER_SMTP_IDENTIFIER='${AUTHELIA_SUBDOMAIN}.${DOMAIN}'"
    if [[ -n "$AUTHELIA_SMTP_USERNAME" ]]; then
        SMTP_BLOCK+="
AUTHELIA_NOTIFIER_SMTP_USERNAME='${AUTHELIA_SMTP_USERNAME}'
AUTHELIA_NOTIFIER_SMTP_PASSWORD='${AUTHELIA_SMTP_PASSWORD}'"
    fi
    echo "SMTP-Versand aktiv: ${AUTHELIA_SMTP_ADDRESS} (Absender: ${AUTHELIA_SMTP_SENDER})"
else
    echo "Kein AUTHELIA_SMTP_ADDRESS gesetzt – Authelia schreibt Einmalcodes nach /data/notification.txt (Alias: secrets)."
fi

_openssl() { nix-shell -p openssl --run "openssl $*"; }

gen_secret() {
    # 64 zufällige Hex-Zeichen (256 Bit Entropie)
    _openssl rand -hex 32
}

gen_client_secret() {
    # 32 zufällige Hex-Zeichen (128 Bit – ausreichend für OIDC)
    _openssl rand -hex 16
}

argon2_hash() {
    local password="$1"
    local salt
    salt=$(_openssl rand -hex 16)
    # -v 13  = Argon2 version 1.3 (argon2 CLI uses 13, not the 0x13=19 internal byte)
    # -m 16  = 2^16 KiB = 65536 KiB memory cost (matches Authelia config memory: 65536)
    printf '%s' "$password" | nix-shell -p libargon2 --run \
        "argon2 '$salt' -id -v 13 -m 16 -t 3 -p 4 -l 32 -e"
}

# Read a value from an env file where values are wrapped in single quotes.
# Returns empty string if the file or key doesn't exist.
read_secret() {
    local file="$1" key="$2"
    [[ -f "$file" ]] || return 0
    grep "^${key}='" "$file" 2>/dev/null | sed "s/^${key}='\(.*\)'$/\1/" || true
}

# 1. OIDC-JWKS-Key (RSA 4096). Nur erzeugen wenn noch nicht vorhanden
mkdir -p "$SECRETS_DIR"
if [[ ! -f "$OUTPUT_JWKS" ]]; then
    echo "Generating RSA-4096 OIDC signing key..."
    _openssl genrsa -out "$OUTPUT_JWKS" 4096 2>/dev/null
    chmod 640 "$OUTPUT_JWKS"
    echo "  -> $OUTPUT_JWKS"
else
    echo "Keeping existing OIDC signing key."
fi

# 2. Interne Authelia-Secrets. bestehende Werte beibehalten
echo "Loading/generating internal Authelia secrets..."
JWT_SECRET=$(read_secret "$OUTPUT_ENV" "AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET")
JWT_SECRET="${JWT_SECRET:-$(gen_secret)}"

SESSION_SECRET=$(read_secret "$OUTPUT_ENV" "AUTHELIA_SESSION_SECRET")
SESSION_SECRET="${SESSION_SECRET:-$(gen_secret)}"

STORAGE_KEY=$(read_secret "$OUTPUT_ENV" "AUTHELIA_STORAGE_ENCRYPTION_KEY")
STORAGE_KEY="${STORAGE_KEY:-$(gen_secret)}"

HMAC_SECRET=$(read_secret "$OUTPUT_ENV" "AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET")
HMAC_SECRET="${HMAC_SECRET:-$(gen_secret)}"

# 3. OIDC-Client-Secrets. Bestehende Werte beibehalten, nur neue hashen
echo "Loading/generating OIDC client secrets..."

GRAFANA_SECRET=$(read_secret "$SECRETS_DIR/oidc-grafana.env" "GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET")
GRAFANA_SECRET_HASH=$(read_secret "$OUTPUT_ENV" "OIDC_GRAFANA_SECRET_HASH")
if [[ -z "$GRAFANA_SECRET" ]] || [[ -z "$GRAFANA_SECRET_HASH" ]]; then
    GRAFANA_SECRET=$(gen_client_secret)
    echo "  Hashing Grafana secret..."
    GRAFANA_SECRET_HASH=$(argon2_hash "$GRAFANA_SECRET")
fi

IMMICH_SECRET=$(read_secret "$SECRETS_DIR/oidc-immich.env" "AUTHELIA_OIDC_IMMICH_SECRET")
IMMICH_SECRET_HASH=$(read_secret "$OUTPUT_ENV" "OIDC_IMMICH_SECRET_HASH")
if [[ -z "$IMMICH_SECRET" ]] || [[ -z "$IMMICH_SECRET_HASH" ]]; then
    IMMICH_SECRET=$(gen_client_secret)
    echo "  Hashing Immich secret..."
    IMMICH_SECRET_HASH=$(argon2_hash "$IMMICH_SECRET")
fi

PAPERLESS_SECRET=$(read_secret "$SECRETS_DIR/oidc-paperless.env" "AUTHELIA_OIDC_PAPERLESS_SECRET")
PAPERLESS_SECRET_HASH=$(read_secret "$OUTPUT_ENV" "OIDC_PAPERLESS_SECRET_HASH")
if [[ -z "$PAPERLESS_SECRET" ]] || [[ -z "$PAPERLESS_SECRET_HASH" ]]; then
    PAPERLESS_SECRET=$(gen_client_secret)
    echo "  Hashing Paperless secret..."
    PAPERLESS_SECRET_HASH=$(argon2_hash "$PAPERLESS_SECRET")
fi

VAULTWARDEN_SECRET=$(read_secret "$SECRETS_DIR/oidc-vaultwarden.env" "SSO_CLIENT_SECRET")
VAULTWARDEN_SECRET_HASH=$(read_secret "$OUTPUT_ENV" "OIDC_VAULTWARDEN_SECRET_HASH")
if [[ -z "$VAULTWARDEN_SECRET" ]] || [[ -z "$VAULTWARDEN_SECRET_HASH" ]]; then
    VAULTWARDEN_SECRET=$(gen_client_secret)
    echo "  Hashing Vaultwarden secret..."
    VAULTWARDEN_SECRET_HASH=$(argon2_hash "$VAULTWARDEN_SECRET")
fi

# 4. Admin-Passwort hashen (für users_database.yml) immer neu hashen
echo "Hashing admin password..."
ADMIN_HASH=$(argon2_hash "$AUTHELIA_ADMIN_PASSWORD")

# 5. secrets/authelia.env schreiben (nur Authelia-interne Secrets + Hashes)
cat > "$OUTPUT_ENV" <<EOF
# Generated by scripts/update-secrets-authelia.sh. Do not edit manually!
# Used exclusively by the Authelia container.

# Authelia internal secrets
AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET='${JWT_SECRET}'
AUTHELIA_SESSION_SECRET='${SESSION_SECRET}'
AUTHELIA_STORAGE_ENCRYPTION_KEY='${STORAGE_KEY}'
AUTHELIA_IDENTITY_PROVIDERS_OIDC_HMAC_SECRET='${HMAC_SECRET}'

# OIDC client secret hashes (used by Authelia configuration.yml template).
# Kein AUTHELIA_-Präfix: template-only, sonst versucht Authelia sie als Config-Key
# zu mappen ("configuration environment variable not expected"-Warnung).
OIDC_GRAFANA_SECRET_HASH='${GRAFANA_SECRET_HASH}'
OIDC_IMMICH_SECRET_HASH='${IMMICH_SECRET_HASH}'
OIDC_PAPERLESS_SECRET_HASH='${PAPERLESS_SECRET_HASH}'
OIDC_VAULTWARDEN_SECRET_HASH='${VAULTWARDEN_SECRET_HASH}'
${SMTP_BLOCK}
EOF
chmod 600 "$OUTPUT_ENV"
echo "  -> $OUTPUT_ENV"

# 5b. Per-service OIDC secret files (only the secret each service needs)
cat > "$SECRETS_DIR/oidc-grafana.env" <<EOF
# Generated by scripts/update-secrets-authelia.sh. Do not edit manually.
# Loaded by Grafana container only.
GF_AUTH_GENERIC_OAUTH_CLIENT_SECRET='${GRAFANA_SECRET}'
EOF
chmod 600 "$SECRETS_DIR/oidc-grafana.env"
echo "  -> $SECRETS_DIR/oidc-grafana.env"

cat > "$SECRETS_DIR/oidc-immich.env" <<EOF
# Generated by scripts/update-secrets-authelia.sh. Do not edit manually!
# Not loaded by any container. Configure manually in Immich Admin-UI.
# Administration -> Settings -> OAuth -> Client Secret
AUTHELIA_OIDC_IMMICH_SECRET='${IMMICH_SECRET}'
EOF
chmod 600 "$SECRETS_DIR/oidc-immich.env"
echo "  -> $SECRETS_DIR/oidc-immich.env"

cat > "$SECRETS_DIR/oidc-paperless.env" <<EOF
# Generated by scripts/update-secrets-authelia.sh. Do not edit manually!
# Loaded by Paperless-NGX container only.
AUTHELIA_OIDC_PAPERLESS_SECRET='${PAPERLESS_SECRET}'
PAPERLESS_SOCIALACCOUNT_PROVIDERS='{"openid_connect": {"OAUTH_PKCE_ENABLED": true, "APPS": [{"provider_id": "authelia", "name": "Authelia", "client_id": "paperless", "secret": "${PAPERLESS_SECRET}", "settings": {"server_url": "https://${AUTHELIA_SUBDOMAIN}.${DOMAIN}/.well-known/openid-configuration"}}]}}'
EOF
chmod 600 "$SECRETS_DIR/oidc-paperless.env"
echo "  -> $SECRETS_DIR/oidc-paperless.env"

cat > "$SECRETS_DIR/oidc-vaultwarden.env" <<EOF
# Generated by scripts/update-secrets-authelia.sh. Do not edit manually!
# Loaded by Vaultwarden container only.
SSO_CLIENT_SECRET='${VAULTWARDEN_SECRET}'
EOF
chmod 600 "$SECRETS_DIR/oidc-vaultwarden.env"
echo "  -> $SECRETS_DIR/oidc-vaultwarden.env"

# 6. secrets/authelia_users.yml schreiben.
#
# WICHTIG: existiert die Datei bereits, wird NUR der Admin-Eintrag ersetzt und
# alles andere unverändert übernommen. Vorher hat dieses Skript die Datei
# gelöscht und mit genau einem Nutzer neu geschrieben – wer von Hand weitere
# Nutzer angelegt hatte, verlor sie beim nächsten `regen-secrets` (und
# scripts/ensure-secrets.sh ruft dieses Skript automatisch auf, sobald eine der
# erzeugten Dateien fehlt). Der Hinweis im Kopf der erzeugten Datei war
# außerdem in beide Richtungen falsch: eigene Einträge überlebten nicht, und
# eine Admin-UI zum Anlegen von Nutzern hat das file-Backend von Authelia nicht.
ADMIN_BLOCK="$(cat <<EOF
  ${AUTHELIA_ADMIN_USER}:
    disabled: false
    displayname: "${AUTHELIA_ADMIN_USER}"
    password: '${ADMIN_HASH}'
    email: ${AUTHELIA_ADMIN_EMAIL}
    groups:
      - admins
      - users
EOF
)"

if [[ -f "$OUTPUT_USERS" ]] && grep -q "^users:" "$OUTPUT_USERS"; then
    echo "  users.yml existiert – nur den Eintrag '${AUTHELIA_ADMIN_USER}' aktualisieren."
    # awk statt python3: python3 gibt es weder auf dem Live-ISO noch auf dem
    # installierten Host (steht nicht in environment.systemPackages). Der Rest
    # dieser Datei wrappt jedes externe Werkzeug in nix-shell -p – awk ist
    # dagegen überall da und braucht keinen Wrapper.
    #
    # Der Block wird über eine Datei übergeben, nicht über awk -v: der
    # argon2-Hash enthält '$' und die Zeilen enthalten Anfuehrungszeichen.
    BLOCK_FILE="$(mktemp)"
    trap 'rm -f "$BLOCK_FILE"' EXIT
    printf '%s\n' "$ADMIN_BLOCK" > "$BLOCK_FILE"

    TMP_USERS="$(mktemp)"
    # Ersetzt den Block des Admin-Nutzers und lässt alle anderen unangetastet.
    # Erkannt wird er an einer Zeile "  <user>:" mit genau zwei Leerzeichen
    # Einrückung – so schreibt dieses Skript sie. Weicht die Einrückung ab
    # (von Hand anders formatiert), greift der END-Zweig und hängt den Block
    # hinten an; das fällt beim Start von Authelia sofort auf (doppelter Key).
    awk -v user="$AUTHELIA_ADMIN_USER" -v blockfile="$BLOCK_FILE" '
        function emit(   line) {
            while ((getline line < blockfile) > 0) print line
            close(blockfile)
        }
        # Start des gesuchten Nutzerblocks
        $0 == "  " user ":" { emit(); skip = 1; found = 1; next }
        # Ende: nächster Schluessel auf gleicher oder höherer Ebene
        skip && /^[ ]{2}[^ ]/ { skip = 0 }
        skip && /^[^ ]/       { skip = 0 }
        skip { next }
        { print }
        END { if (!found) emit() }
    ' "$OUTPUT_USERS" > "$TMP_USERS"

    # Nur übernehmen, wenn dabei etwas Sinnvolles herauskam.
    if [[ -s "$TMP_USERS" ]] && grep -q "^users:" "$TMP_USERS"; then
        cat "$TMP_USERS" > "$OUTPUT_USERS"
    else
        rm -f "$TMP_USERS"
        echo "ERROR: Aktualisierung von $OUTPUT_USERS fehlgeschlagen – Datei unverändert." >&2
        exit 1
    fi
    rm -f "$TMP_USERS"
else
    # Erstanlage. Erst löschen: bei regen-secrets läuft dieses Skript als
    # apphost (nicht root); gehört eine alte Datei der remapped Container-UID,
    # kann apphost sie nicht überschreiben (EACCES), wohl aber im
    # apphost-eigenen secrets/-Ordner löschen und neu anlegen.
    rm -f "$OUTPUT_USERS"
    cat > "$OUTPUT_USERS" <<EOF
# Authelia user database (file-backend).
#
# Der Eintrag '${AUTHELIA_ADMIN_USER}' wird von
# scripts/update-secrets-authelia.sh bei jedem Lauf überschrieben (Passwort aus
# der .env). ALLE ANDEREN Einträge bleiben erhalten – weitere Nutzer können
# hier also von Hand ergänzt werden (Einrückung: genau zwei Leerzeichen).
# Passwort-Hashes erzeugt:
#   docker exec authelia authelia crypto hash generate argon2 --password '<pw>'
# Eine Admin-UI zum Anlegen von Nutzern gibt es beim file-Backend nicht.
users:
${ADMIN_BLOCK}
EOF
fi
chmod 0644 "$OUTPUT_USERS"
echo "  -> $OUTPUT_USERS (0644, host-owned)"

SUBUID_FILE="/etc/subuid"
[[ "$ROOT_DIR" == /mnt/* ]] && SUBUID_FILE="/mnt/etc/subuid"
REMAP_BASE="$(awk -F: '$1=="dockremap"{print $2}' "$SUBUID_FILE" 2>/dev/null || true)"

if [[ -n "$REMAP_BASE" ]]; then
    REMAP_UID="$((REMAP_BASE + 1000))"
    # oidc_jwks.pem ist ein privater Signaturschlüssel -> bleibt 0640 und wird IM
    # Authelia-Container gelesen (userns-remap: Container-UID 1000 = Host
    # REMAP_BASE+1000). Er muss der remapped UID gehören, sonst erscheint er im
    # Container als "nobody" ohne Leserecht und Authelia bricht ab. Chown geht nur
    # als root -> passiert bei der Erstinstallation. Bei regen-secrets als apphost
    # bleibt der bestehende Schlüssel unverändert (wird oben ohnehin behalten),
    # daher hier nur unter root chownen statt hart zu scheitern.
    if [[ "$(id -u)" -eq 0 ]]; then
        chown "$REMAP_UID:$REMAP_UID" "$OUTPUT_JWKS"
        echo "  -> $OUTPUT_JWKS -> $REMAP_UID:$REMAP_UID (userns-remap, im Container gelesen)"
    fi
    # authelia.env dagegen wird per env_file von "docker compose" auf dem HOST
    # gelesen -> muss dem Deploy-Nutzer gehören (Owner des Repo-Verzeichnisses),
    # nicht der Container-UID. Sonst kann docker compose die env_file nicht lesen.
    chown --reference="$ROOT_DIR" "$OUTPUT_ENV"
    echo "  -> $OUTPUT_ENV an Repo-Owner angeglichen (env_file, host-seitig gelesen)"
else
    echo "WARNING: dockremap nicht in /etc/subuid gefunden. Ownership nicht gesetzt" >&2
fi

echo ""
echo "Done!"
echo ""
