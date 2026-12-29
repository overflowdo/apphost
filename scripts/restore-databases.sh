#!/usr/bin/env bash
# Spielt die Dumps aus scripts/backup-databases.sh wieder ein.
#
# Warum es dieses Skript gibt: backup-databases.sh endet mit dem Satz "ein
# Backup ist erst dann eines, wenn der Restore einmal durchgespielt wurde" –
# und genau dafür gab es nichts. Der Weg war undokumentiert und musste im
# Ernstfall improvisiert werden: Container stoppen, Volume-Mountpoint suchen,
# Datei mit den richtigen (unter userns-remap verschobenen!) Besitzrechten
# zurücklegen, WAL/SHM wegräumen. Wer das unter Zeitdruck zum ersten Mal macht,
# macht es falsch.
#
#   Auflisten:   sudo bash scripts/restore-databases.sh --list
#   Probelauf:   sudo bash scripts/restore-databases.sh --dry-run authelia
#   Einspielen:  sudo bash scripts/restore-databases.sh authelia
#                sudo bash scripts/restore-databases.sh --file /pfad/dump authelia
#   Alles:       sudo bash scripts/restore-databases.sh --all
#
# Ohne --file wird der NEUESTE Dump des jeweiligen Dienstes genommen.
# age-verschlüsselte Dumps (.age) brauchen den privaten Schlüssel:
#   sudo BACKUP_AGE_IDENTITY=/root/apphost-backup.key bash scripts/restore-databases.sh …
#
# Kommen die Dumps von der Wechselplatte statt aus /var/backups/apphost, vorher
# aus PBS herausholen (siehe proxmox/README.md) und mit --file darauf zeigen.
#
# Bichon ist keine einzelne Datei, sondern ein Ordner (/mnt/media/app-kopien/
# bichon). --file zeigt dort auf einen Ordner, z. B. den entpackten aus dem ZIP
# von backup.<domain>.
#
# Alles aus dem entpackten ZIP von backup.<domain> (ohne Cloud, siehe
# Installationsanleitung, Kapitel 15):
#   sudo bash scripts/restore-databases.sh --zip /pfad/entpackt [dienst …]
#
# ACHTUNG: Der Restore ÜBERSCHREIBT die laufende Datenbank. Das Skript stoppt
# den betroffenen Container, legt eine Sicherheitskopie des aktuellen Standes
# daneben und startet ihn danach wieder.
set -uo pipefail

BACKUP_DIR="${BACKUP_DIR:-/var/backups/apphost}"
COPY_ROOT="${MEDIA_DIR:-/mnt/media}/app-kopien"
AGE_IDENTITY="${BACKUP_AGE_IDENTITY:-}"
DRY_RUN=false
ASSUME_YES=false
LIST_ONLY=false
EXPLICIT_FILE=""
ZIP_DIR=""

# "<name>:<container>:<docker-volume>:<pfad-im-volume>" – dieselbe Liste wie in
# backup-databases.sh, ergänzt um den Container-Namen (den braucht nur der
# Restore, weil er ihn stoppen muss).
SQLITE_DBS=(
    "authelia:authelia:apphost_authelia_data:db.sqlite3"
    "grafana:grafana:apphost_grafana_data:grafana.db"
    "vaultwarden:vaultwarden:apphost_vaultwarden_data:db.sqlite3"
    "grocy:grocy:apphost_grocy_config:data/grocy.db"
    "ntfy:ntfy:apphost_ntfy_data:users.db"
    "lyftr:lyftr:apphost_lyftr_data:lyftr.db"
)
PG_NAME="immich-postgres"
# Diese Container schreiben in die Immich-Datenbank und müssen während des
# Restores aus sein, sonst laufen sie mitten in den psql-Lauf hinein.
PG_DEPENDENTS=(immich-server immich-ml)

# Was der ZIP-Download enthält (config/backup-download/server.py). OpenCloud
# fehlt: dessen Dateien lädt man über die Oberfläche hoch, ein Kopieren an den
# Metadaten vorbei kennt der Dienst nicht.
ZIP_TARGETS=(vaultwarden grocy lyftr radicale immich bichon)

KNOWN=(authelia grafana vaultwarden grocy ntfy lyftr immich bichon)

TARGETS=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --list)    LIST_ONLY=true; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        --yes|-y)  ASSUME_YES=true; shift ;;
        --all)     TARGETS=("${KNOWN[@]}"); shift ;;
        --file)    EXPLICIT_FILE="${2:?--file braucht einen Pfad}"; shift 2 ;;
        --zip)     ZIP_DIR="${2:?--zip braucht den entpackten Ordner}"; shift 2 ;;
        -h|--help) sed -n '2,35p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*)        echo "Unbekannte Option: $1" >&2; exit 1 ;;
        *)         TARGETS+=("$1"); shift ;;
    esac
done

[[ $EUID -eq 0 ]] || { echo "Bitte als root ausführen (Zugriff auf die Docker-Volumes)." >&2; exit 1; }
if [[ -n "$ZIP_DIR" ]]; then
    [[ -z "$EXPLICIT_FILE" ]] || { echo "--zip und --file schließen sich aus." >&2; exit 1; }
    ZIP_APPS="$ZIP_DIR/App-Daten (Immich, Vaultwarden, Grocy, Lyftr)"
    [[ -d "$ZIP_DIR" ]] || { echo "Ordner nicht gefunden: $ZIP_DIR" >&2; exit 1; }
    # Die Dump-Suche unten nimmt damit die Dateien aus dem ZIP. Fehlt der Ordner
    # (Bereich beim Download abgewählt), meldet jeder Dienst "Kein Dump" – der
    # Rest läuft weiter.
    BACKUP_DIR="$ZIP_APPS/datenbanken"
    [[ ${#TARGETS[@]} -gt 0 ]] || TARGETS=("${ZIP_TARGETS[@]}")
fi
[[ -n "$ZIP_DIR" || -d "$BACKUP_DIR" ]] || { echo "Kein Backup-Verzeichnis: $BACKUP_DIR" >&2; exit 1; }

if [[ "$LIST_ONLY" == true ]]; then
    echo "Dumps in $BACKUP_DIR (neueste zuerst):"
    # find statt ls: ls parst sich schlecht, sobald ein Dateiname etwas
    # Ungewöhnliches enthält (SC2012).
    find "$BACKUP_DIR" -maxdepth 1 -type f -printf '%T@ %f\n' 2>/dev/null \
        | sort -rn | cut -d' ' -f2- | sed 's/^/  /' | grep . || echo "  (leer)"
    [[ -f "$COPY_ROOT/bichon/STAND.txt" ]] && sed -n '1s/^/  /p' "$COPY_ROOT/bichon/STAND.txt"
    exit 0
fi

if [[ ${#TARGETS[@]} -eq 0 ]]; then
    echo "Kein Dienst angegeben. Bekannt: ${KNOWN[*]}" >&2
    echo "Hilfe: bash scripts/restore-databases.sh --help" >&2
    exit 1
fi
if [[ -n "$EXPLICIT_FILE" && ${#TARGETS[@]} -ne 1 ]]; then
    echo "--file gilt für genau EINEN Dienst." >&2
    exit 1
fi

run()  { if [[ "$DRY_RUN" == true ]]; then echo "    [dry-run] $*"; else "$@"; fi; }
note() { echo "    $*"; }

confirm() {
    [[ "$DRY_RUN" == true || "$ASSUME_YES" == true ]] && return 0
    local answer
    read -rp "  $1 [ja/NEIN]: " answer
    [[ "$answer" == "ja" ]]
}

# Namensschema aus backup-databases.sh: <name>_<YYYY-MM-DD_HHMMSS>.<endung>[.age]
latest_dump() {
    find "$BACKUP_DIR" -maxdepth 1 -type f -name "$1_*" -printf '%T@ %p\n' 2>/dev/null \
        | sort -rn | head -1 | cut -d' ' -f2-
}

# Entpackt nach stdout: erst age (falls .age), dann gzip (falls .gz). Die
# Klartext-Zwischenstufe landet nie als eigene Datei auf der Platte.
decode_dump() {
    local f="$1"
    if [[ "$f" == *.age ]]; then
        [[ -n "$AGE_IDENTITY" ]] || {
            echo "  ! $f ist age-verschlüsselt – BACKUP_AGE_IDENTITY=<keyfile> setzen." >&2; return 1; }
        [[ -f "$AGE_IDENTITY" ]] || { echo "  ! Schlüsseldatei $AGE_IDENTITY fehlt." >&2; return 1; }
        age -d -i "$AGE_IDENTITY" "$f"
    else
        cat "$f"
    fi | if [[ "${f%.age}" == *.gz ]]; then gzip -dc; else cat; fi
}

container_running() { docker ps --format '{{.Names}}' | grep -qx "$1"; }

fail=0

restore_sqlite() {
    local name="$1" entry n container="" volume relpath dump mountpoint target
    for entry in "${SQLITE_DBS[@]}"; do
        IFS=':' read -r n container volume relpath <<< "$entry"
        [[ "$n" == "$name" ]] && break
        container=""
    done
    [[ -n "$container" ]] || { echo "  ! Unbekannter Dienst: $name" >&2; fail=1; return; }

    dump="${EXPLICIT_FILE:-$(latest_dump "$name")}"
    [[ -n "$dump" && -f "$dump" ]] || { echo "  ! Kein Dump für $name in $BACKUP_DIR" >&2; fail=1; return; }

    mountpoint="$(docker volume inspect -f '{{.Mountpoint}}' "$volume" 2>/dev/null || true)"
    [[ -n "$mountpoint" ]] || { echo "  ! Volume $volume nicht gefunden" >&2; fail=1; return; }
    target="$mountpoint/$relpath"

    echo "==> $name"
    note "Dump: $dump"
    note "Ziel: $target"
    confirm "Aktuelle Datenbank von '$name' überschreiben?" || { note "übersprungen."; return; }

    # Erst daneben entpacken und PRÜFEN, dann tauschen. Bei einem kaputten Dump
    # bleibt der laufende Stand damit unangetastet.
    local staged="$target.restore-$$"
    if ! decode_dump "$dump" > "$staged" 2>/dev/null; then
        rm -f "$staged"; echo "  ! Entpacken fehlgeschlagen" >&2; fail=1; return
    fi
    if ! sqlite3 "$staged" "PRAGMA quick_check;" | grep -qx ok; then
        rm -f "$staged"; echo "  ! Dump besteht PRAGMA quick_check nicht – Abbruch" >&2; fail=1; return
    fi

    local was_running=false
    if container_running "$container"; then
        note "stoppe $container …"
        run docker stop "$container" >/dev/null
        was_running=true
    fi

    # Besitzer und Rechte der ALTEN Datei übernehmen. Unter userns-remap gehören
    # die Dateien einer hohen Host-UID (Basis+N); eine als root zurückgelegte
    # Datei erschiene im Container als "nobody" und der Dienst startet nicht mehr.
    if [[ -f "$target" ]]; then
        local owner mode keep
        owner="$(stat -c '%u:%g' "$target")"
        mode="$(stat -c '%a' "$target")"
        keep="$target.vor-restore-$(date +%Y%m%d-%H%M%S)"
        note "Sicherheitskopie des aktuellen Standes: $keep"
        run cp -a "$target" "$keep"
        run chown "$owner" "$staged"
        run chmod "$mode" "$staged"
    else
        # Frische Installation, der Dienst hat noch keine Datenbank angelegt.
        run chown "$(stat -c '%u:%g' "$(dirname "$target")")" "$staged"
    fi

    # WAL/SHM gehören zur ersetzten Datei und würden sich sonst beim Öffnen über
    # den frisch eingespielten Stand legen.
    run rm -f "$target-wal" "$target-shm"
    run mv -f "$staged" "$target"
    [[ "$DRY_RUN" == true ]] && rm -f "$staged"
    note "eingespielt."

    if [[ "$was_running" == true ]]; then
        note "starte $container …"
        run docker start "$container" >/dev/null
    fi
}

restore_postgres() {
    local dump dep stopped=()
    dump="${EXPLICIT_FILE:-$(latest_dump "$PG_NAME")}"
    [[ -n "$dump" && -f "$dump" ]] || { echo "  ! Kein Dump für immich in $BACKUP_DIR" >&2; fail=1; return; }

    echo "==> immich (Postgres)"
    note "Dump: $dump"
    confirm "Immich-Datenbank überschreiben (pg_dumpall --clean)?" || { note "übersprungen."; return; }
    # Schläft meistens (Sablier). Vorher brach der Restore hier ab.
    if ! container_running "$PG_NAME"; then
        note "starte $PG_NAME …"
        run docker start "$PG_NAME" >/dev/null || { echo "  ! $PG_NAME startet nicht" >&2; fail=1; return; }
    fi
    if [[ "$DRY_RUN" != true ]]; then
        local ready=false
        for _ in $(seq 1 60); do
            # -h 127.0.0.1: beim allerersten Start läuft kurz ein Hilfsserver nur
            # auf dem Socket, der gleich wieder beendet wird.
            if docker exec "$PG_NAME" sh -c 'pg_isready -q -h 127.0.0.1 -U "$POSTGRES_USER"'; then ready=true; break; fi
            sleep 2
        done
        [[ "$ready" == true ]] || { echo "  ! $PG_NAME wird nicht bereit" >&2; fail=1; return; }
    fi

    for dep in "${PG_DEPENDENTS[@]}"; do
        if container_running "$dep"; then
            note "stoppe $dep …"
            run docker stop "$dep" >/dev/null
            stopped+=("$dep")
        fi
    done

    # Der Dump stammt aus pg_dumpall --clean --if-exists und wird gegen die
    # Wartungsdatenbank "postgres" gefahren – er legt Rollen und die Datenbank
    # immich selbst wieder an. ON_ERROR_STOP=1, damit ein Fehler nicht
    # stillschweigend eine halb wiederhergestellte Datenbank hinterlässt.
    #
    # Der Dump will auch die Rolle löschen und neu anlegen, mit der wir gerade
    # angemeldet sind. Das lehnt Postgres ab ("current user cannot be dropped"),
    # und wegen ON_ERROR_STOP endete der Restore dort: Die alte Datenbank war
    # schon gelöscht, die neue noch nicht angelegt. Beide Zeilen deshalb
    # auslassen; das ALTER ROLE danach setzt Rechte und Passwort trotzdem.
    if [[ "$DRY_RUN" == true ]]; then
        note "[dry-run] decode_dump | docker exec -i $PG_NAME psql -v ON_ERROR_STOP=1 …"
    elif decode_dump "$dump" \
           | sed -e '/^DROP ROLE IF EXISTS immich;$/d' -e '/^CREATE ROLE immich;$/d' \
           | docker exec -i "$PG_NAME" sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres' >/dev/null; then
        note "eingespielt."
        # Der Dump bringt auch das ALTE Datenbank-Passwort mit. Auf einem neu
        # installierten Server steht in der .env ein anderes, und Immich käme
        # nicht mehr an seine Datenbank. Deshalb das aktuelle wieder setzen.
        # Per Umgebung im Container, nicht als Argument (ps).
        if ! docker exec -i "$PG_NAME" sh -c 'psql -q -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d postgres' <<'SQL'
\set pw `printf %s "$POSTGRES_PASSWORD"`
\set rolle `printf %s "$POSTGRES_USER"`
ALTER ROLE :"rolle" PASSWORD :'pw';
SQL
        then
            echo "  ! Datenbank-Passwort nicht gesetzt – Immich kann sich evtl. nicht anmelden" >&2
            fail=1
        fi
    else
        echo "  ! psql-Restore fehlgeschlagen – Datenbank kann unvollständig sein." >&2
        fail=1
    fi

    for dep in "${stopped[@]}"; do
        note "starte $dep …"
        run docker start "$dep" >/dev/null
    done
}

# Dateien aus dem ZIP zurücklegen. Ohne --delete: was inzwischen dazugekommen
# ist, bleibt. Besitzer vom Zielordner, denn aus einem ZIP entpackte Dateien
# gehören dem, der entpackt hat (userns-remap, siehe media-dirs.nix).
restore_files() {  # <quelle> <ziel> <bezeichnung>
    local src="$1" dst="$2" label="$3" owner
    [[ -d "$src" ]] || { note "$label: nicht im ZIP – übersprungen"; return; }
    # Im Probelauf wurde ein fehlender Ordner oben nur angekündigt.
    [[ -d "$dst" || "$DRY_RUN" != true ]] || { note "[dry-run] $label: Dateien nach $dst"; return; }
    [[ -d "$dst" ]] || { echo "  ! $label: Ziel $dst fehlt – Dienst erst einmal starten" >&2; fail=1; return; }
    confirm "Dateien aus dem ZIP zurücklegen ($label)? Gleichnamige werden überschrieben." || { note "$label: übersprungen."; return; }
    owner="$(stat -c '%u:%g' "$dst")"
    if run rsync -rt --chown="$owner" "$src/" "$dst/"; then note "$label: Dateien zurückgelegt"
    else echo "  ! $label: Kopieren fehlgeschlagen" >&2; fail=1; fi
}

restore_zip_files() {  # <dienst>
    local mp sub media="${COPY_ROOT%/app-kopien}"
    case "$1" in
        vaultwarden)
            mp="$(docker volume inspect -f '{{.Mountpoint}}' apphost_vaultwarden_data 2>/dev/null)" || return
            for sub in attachments sends; do
                [[ -d "$ZIP_APPS/vaultwarden/$sub" ]] || continue
                [[ -d "$mp/$sub" ]] || run install -d -o "$(stat -c %u "$mp")" -g "$(stat -c %g "$mp")" "$mp/$sub"
                restore_files "$ZIP_APPS/vaultwarden/$sub" "$mp/$sub" "vaultwarden/$sub"
            done ;;
        grocy)
            mp="$(docker volume inspect -f '{{.Mountpoint}}' apphost_grocy_config 2>/dev/null)" || return
            restore_files "$ZIP_APPS/grocy/storage" "$mp/data/storage" "grocy/storage" ;;
        immich)
            restore_files "$ZIP_DIR/Fotos (Immich)" "$media/immich" "Fotos" ;;
        radicale)
            echo "==> radicale (Kalender und Kontakte)"
            restore_files "$ZIP_DIR/Kalender und Kontakte (Radicale)" "$media/radicale" "Kalender" ;;
    esac
}

restore_bichon() {
    local src mountpoint owner keep was_running=false image layout
    src="${EXPLICIT_FILE:-$COPY_ROOT/bichon}"
    [[ -z "$ZIP_DIR" ]] || src="$ZIP_DIR/Mailarchiv (Bichon)"
    # memdb gibt es in 1.x und 2.x. Fehlt es, ist es der falsche Ordner – und
    # das rsync --delete unten würde das Archiv damit leeren.
    [[ -d "$src/memdb" ]] || { echo "  ! $src ist keine Bichon-Kopie" >&2; fail=1; return; }
    mountpoint="$(docker volume inspect -f '{{.Mountpoint}}' apphost_bichon_data 2>/dev/null || true)"
    [[ -n "$mountpoint" ]] || { echo "  ! Volume apphost_bichon_data nicht gefunden" >&2; fail=1; return; }

    echo "==> bichon (Mailarchiv)"
    note "Kopie: $src"
    [[ -f "$src/STAND.txt" ]] && sed -n '1,2s/^/    /p' "$src/STAND.txt"
    image="$(docker inspect -f '{{.Config.Image}}' bichon 2>/dev/null || echo unbekannt)"
    note "Installiert: $image"
    # Version 2 schreibt STORAGE_VERSION=2 in den Datenordner. Fehlt die Datei,
    # stammt die Kopie aus 1.x: Bichon 2.x zeigt damit nur eine Wartungsseite
    # (503), bis die Daten umgewandelt sind. Vorher sagen, nicht hinterher suchen.
    layout="$(cat "$src/STORAGE_VERSION" 2>/dev/null || echo 1)"
    if [[ "$layout" == 1 && "$image" != *bichon:1.* ]]; then
        note "ACHTUNG: Kopie aus Bichon 1.x. Nach dem Einspielen umwandeln, siehe"
        note "Installationsanleitung, Kapitel 14, Abschnitt Bichon: von 1.x auf 2.x."
    elif [[ "$layout" != 1 && "$image" == *bichon:1.* ]]; then
        echo "  ! Kopie aus Bichon 2.x, installiert ist 1.x – das kann sie nicht lesen" >&2
        fail=1; return
    fi
    confirm "Aktuelles Mailarchiv überschreiben?" || { note "übersprungen."; return; }

    if container_running bichon; then
        note "stoppe bichon …"
        run docker stop -t 120 bichon >/dev/null || { fail=1; return; }
        was_running=true
    fi
    # Besitzer des Volumes übernehmen: aus einem ZIP entpackte Dateien gehören
    # sonst dem falschen Nutzer (userns-remap).
    owner="$(stat -c '%u:%g' "$mountpoint")"
    keep="$COPY_ROOT/bichon.vor-restore-$(date +%Y%m%d-%H%M%S)"
    note "Sicherheitskopie des aktuellen Standes: $keep"
    if run mkdir -p "$COPY_ROOT" && run cp -a "$mountpoint" "$keep"; then
        if run rsync -a --delete --exclude=/STAND.txt "$src/" "$mountpoint/" \
           && run chown -R "$owner" "$mountpoint"; then
            note "eingespielt."
        else
            echo "  ! Einspielen fehlgeschlagen – alter Stand liegt in $keep" >&2; fail=1
        fi
    else
        echo "  ! Sicherheitskopie fehlgeschlagen – nichts verändert" >&2; fail=1
    fi
    if [[ "$was_running" == true ]]; then
        note "starte bichon …"
        run docker start bichon >/dev/null || fail=1
    fi
}

[[ "$DRY_RUN" == true ]] && { echo "(Probelauf – es wird nichts verändert)"; echo; }

for t in "${TARGETS[@]}"; do
    # Dateien zuerst: Immich soll nie Einträge ohne die Fotos dazu haben.
    [[ -n "$ZIP_DIR" ]] && restore_zip_files "$t"
    case "$t" in
        radicale) [[ -n "$ZIP_DIR" ]] || { echo "  ! radicale gibt es nur mit --zip" >&2; fail=1; } ;;
        immich|immich-postgres)                       restore_postgres ;;
        authelia|grafana|vaultwarden|grocy|ntfy|lyftr)           restore_sqlite "$t" ;;
        bichon)                                       restore_bichon ;;
        *) echo "  ! Unbekannter Dienst: $t (bekannt: ${KNOWN[*]})" >&2; fail=1 ;;
    esac
    echo
done

if [[ "$fail" -eq 0 ]]; then
    echo "Fertig. Den betroffenen Dienst im Browser gegenprüfen, bevor du dich darauf verlässt."
else
    echo "Mit Fehlern beendet – siehe Meldungen oben." >&2
fi
exit "$fail"
