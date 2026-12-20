#!/usr/bin/env bash
# Erzeugt secrets/lyftr.env mit JWT_SECRET für Lyftr (compose/tools/lyftr.yml).
# Lyftr signiert damit jede Anmeldung und startet in Produktion nicht ohne.
#
# Idempotent: eine vorhandene Datei bleibt unangetastet. Ein neuer Wert meldet
# alle Geräte ab (Web und Android-App) – Daten gehen dabei nicht verloren.
# Neu erzeugen: rm secrets/lyftr.env && bash scripts/update-secrets-lyftr.sh,
# danach `up`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SECRETS_DIR="$ROOT_DIR/secrets"
OUT="$SECRETS_DIR/lyftr.env"

mkdir -p "$SECRETS_DIR"

if [[ -s "$OUT" ]]; then
    echo "secrets/lyftr.env existiert bereits – behalte sie."
    exit 0
fi

# Ohne openssl (z. B. Live-ISO) reicht /dev/urandom.
SECRET="$(openssl rand -hex 32 2>/dev/null || od -An -tx1 -N32 /dev/urandom | tr -d ' \n')"
[[ ${#SECRET} -ge 64 ]] || { echo "ERROR: konnte kein JWT_SECRET erzeugen." >&2; exit 1; }

umask 077
printf 'JWT_SECRET=%s\n' "$SECRET" > "$OUT"
echo "  -> $OUT (JWT_SECRET, 64 Hex-Zeichen)"
