#!/usr/bin/env bash
# Erzeugt ANWENDUNGSKONSISTENTE Datenbank-Dumps nach /var/backups/apphost.
#
# Warum das nötig ist: die Sicherung des Stacks sind Proxmox-VM-Snapshots
# (Installationsanleitung, Kapitel "Proxmox-Backups"). Die sind crash-konsistent
# – sie halten den Zustand der Blockgeräte fest, nicht den der Anwendungen. Für
# Postgres (Immich) und die SQLite-Datenbanken (Authelia, Grafana, Vaultwarden,
# Grocy, ntfy, Lyftr) heißt das: der Snapshot kann eine Datei mitten in einer Transaktion
# erwischen, inklusive halb geschriebenem WAL. Beim Zurückspielen ist das im
# besten Fall eine Recovery, im schlechtesten eine korrupte Datei. Der
# Unterschied zwischen "Backup vorhanden" und "Backup wiederherstellbar".
#
# Dieses Skript legt vor dem Snapshot saubere Dumps ab, die dann als normale
# Dateien mitgesichert werden:
#   - Postgres: pg_dump im Container (transaktionskonsistent per Definition)
#   - SQLite:   .backup über die SQLite-Online-Backup-API. Die ist explizit für
#               laufende Datenbanken gedacht und kopiert eine in sich stimmige
#               Momentaufnahme, auch wenn parallel geschrieben wird. Ein simples
#               `cp` wäre genau das nicht.
#   - Bichon:   keine Datenbank, die sich dumpen ließe (eigener Blob-Speicher
#               plus Suchindex). Der Dienst wird für den letzten Abgleich kurz
#               angehalten, die Kopie landet unter /mnt/media/app-kopien/bichon.
#
# Aufruf: sudo bash scripts/backup-databases.sh
# Automatisch: systemd-Timer apphost-db-backup (nixos/modules/backup.nix), 02:30.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

BACKUP_DIR="${BACKUP_DIR:-/var/backups/apphost}"
KEEP_DAYS="${KEEP_DAYS:-14}"
MEDIA_DIR="${MEDIA_DIR:-/mnt/media}"
COPY_ROOT="$MEDIA_DIR/app-kopien"
STAMP="$(date +%Y-%m-%d_%H%M%S)"

# BACKUP_AGE_RECIPIENT aus der .env holen (optional, siehe unten). Bewusst
# gezielt EINE Variable statt die ganze .env zu sourcen – hier laufen sonst
# sämtliche Passwörter des Stacks durch die Umgebung eines root-Prozesses.
if [[ -z "${BACKUP_AGE_RECIPIENT:-}" && -f "$ROOT_DIR/.env" ]]; then
    BACKUP_AGE_RECIPIENT="$( { grep -m1 '^[[:space:]]*BACKUP_AGE_RECIPIENT=' "$ROOT_DIR/.env" || true; } \
                             | cut -d= -f2- | tr -d "\"' \r")"
fi

[[ $EUID -eq 0 ]] || { echo "Bitte als root ausführen (Zugriff auf die Docker-Volumes)." >&2; exit 1; }

mkdir -p "$BACKUP_DIR"
chmod 0700 "$BACKUP_DIR"

fail=0
note() { echo "  $*"; }

# --- Schlafende Container kurz wecken ---------------------------------------
# immich-postgres schläft (Sablier, compose/infrastructure/sablier.yml), wenn
# Immich eine Weile nicht benutzt wurde – nachts also fast immer. Vorher hätte
# das Skript den Dump dann mit "läuft nicht – übersprungen" ausgelassen, und
# zwar Nacht für Nacht, ohne Fehlercode.
#
# Deshalb: existiert der Container, läuft aber nicht, wird er hier gestartet
# und bis "healthy" abgewartet. Wieder schlafen legen muss ihn niemand: Sablier
# gibt jedem von außen gestarteten Container eine Sitzung
# (--provider.auto-warm-externally-started) und stoppt ihn nach deren Ablauf.
# Ein Stop hier wäre sogar falsch – hat in der Zwischenzeit jemand Immich
# aufgerufen, hinge immich-server dann ohne Datenbank da.
wake_container() {
    local name="$1" state health i
    state="$(docker inspect -f '{{.State.Status}}' "$name" 2>/dev/null || echo missing)"
    [[ "$state" == missing ]] && return 1
    if [[ "$state" != running ]]; then
        note "$name schläft – wird für den Dump gestartet"
        docker start "$name" >/dev/null || return 1
    fi
    for i in $(seq 1 60); do
        health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$name" 2>/dev/null || echo none)"
        [[ "$health" == healthy || "$health" == none ]] && return 0
        sleep 3
    done
    echo "  ! $name wurde nach $((i * 3))s nicht healthy" >&2
    return 1
}

# --- Postgres (Immich) ------------------------------------------------------
# pg_dumpall statt pg_dump: so empfiehlt es Immich selbst für sein Image, weil
# damit auch Rollen und Datenbank-übergreifende Objekte mitkommen (relevant für
# die vectorchord-/pgvector-Extensions). Läuft im Container, nutzt die
# Credentials aus dessen Umgebung – kein Passwort auf der Kommandozeile und
# damit nichts in der Prozessliste des Hosts.
if wake_container immich-postgres; then
    out="$BACKUP_DIR/immich-postgres_${STAMP}.sql.gz"
    if docker exec immich-postgres \
         sh -c 'pg_dumpall -U "$POSTGRES_USER" --clean --if-exists' \
         | gzip -9 > "$out"; then
        note "immich-postgres -> $(basename "$out") ($(du -h "$out" | cut -f1))"
    else
        echo "  ! pg_dump für immich-postgres fehlgeschlagen" >&2
        rm -f "$out"
        fail=1
    fi
elif docker inspect immich-postgres >/dev/null 2>&1; then
    # Container da, aber nicht startbar/healthy: das ist ein Fehler, kein
    # "nichts zu tun".
    echo "  ! immich-postgres ließ sich nicht starten – kein Dump" >&2
    fail=1
else
    note "immich-postgres existiert nicht – übersprungen"
fi

# --- SQLite -----------------------------------------------------------------
# "<name>:<docker-volume>:<pfad-im-volume>"
SQLITE_DBS=(
    "authelia:apphost_authelia_data:db.sqlite3"
    "grafana:apphost_grafana_data:grafana.db"
    "vaultwarden:apphost_vaultwarden_data:db.sqlite3"
    # Diese beiden fehlten. Beide halten ihren Zustand in SQLite und wurden von
    # nichts erfasst: nicht von diesem Skript, und /mnt/media sind sie auch
    # nicht. Im crash-konsistenten VM-Snapshot landen sie genau in dem Zustand,
    # gegen den dieses Skript geschrieben wurde.
    #   grocy: kompletter Vorratsbestand (Container-Pfad /config/data/grocy.db)
    #   ntfy:  Nutzerdatenbank inkl. der Alertmanager-ACL
    #          (auth-file in config/ntfy/server.yml -> /var/lib/ntfy/users.db)
    "grocy:apphost_grocy_config:data/grocy.db"
    "ntfy:apphost_ntfy_data:users.db"
    # lyftr: Trainings, Programme, Gewicht, Ernährung (/app/data/lyftr.db).
    # Liest direkt aus dem Volume, klappt also auch, wenn Lyftr schläft.
    "lyftr:apphost_lyftr_data:lyftr.db"
)

for entry in "${SQLITE_DBS[@]}"; do
    IFS=':' read -r name volume relpath <<< "$entry"

    mountpoint="$(docker volume inspect -f '{{.Mountpoint}}' "$volume" 2>/dev/null || true)"
    if [[ -z "$mountpoint" ]]; then
        note "$name: Volume $volume nicht gefunden – übersprungen"
        continue
    fi

    src="$mountpoint/$relpath"
    if [[ ! -f "$src" ]]; then
        note "$name: $relpath (noch) nicht vorhanden – übersprungen"
        continue
    fi

    out="$BACKUP_DIR/${name}_${STAMP}.sqlite"
    # .backup statt cp: konsistente Kopie trotz laufender Schreiber.
    #
    # Bewusst OHNE ?mode=ro: eine Datenbank im WAL-Modus lässt sich nicht
    # zuverlässig read-only öffnen. SQLite braucht dafür die -shm-Datei, und
    # mit mode=ro darf es sie nicht anlegen – existiert sie gerade nicht (kein
    # Schreiber angehängt) und ist das -wal nicht leer, scheitert der Aufruf
    # mit "unable to open database file". Vaultwarden fährt per Default mit
    # ENABLE_DB_WAL=true, ist also genau der Kandidat dafür. Das Skript läuft
    # als root, und die Online-Backup-API nimmt nur einen Shared Lock: die
    # Quelle wird nicht verändert. (?immutable=1 wäre die echte read-only
    # Variante, ist bei laufenden Schreibern aber gerade NICHT sicher.)
    if ! sqlite3 "$src" ".backup '$out'"; then
        echo "  ! sqlite3 .backup für $name fehlgeschlagen" >&2
        rm -f "$out"
        fail=1
        continue
    fi

    # Den erzeugten Dump gegenprüfen – ein unbrauchbares Backup soll hier
    # auffallen und nicht erst beim Restore.
    if ! sqlite3 "$out" "PRAGMA quick_check;" | grep -qx ok; then
        echo "  ! Dump von $name besteht PRAGMA quick_check nicht" >&2
        rm -f "$out"
        fail=1
        continue
    fi

    gzip -9f "$out"
    note "$name -> $(basename "$out").gz ($(du -h "$out.gz" | cut -f1))"
done

# --- Bichon (Mailarchiv) ----------------------------------------------------
# Bichon verteilt seinen Zustand auf mehrere Speicher (memdb, bichon-storage,
# bichon-indices), die zueinander passen müssen. Eine Kopie im laufenden Betrieb
# kann jeden davon an einer anderen Stelle erwischen. Deshalb:
#   1. rsync bei laufendem Dienst – holt die Masse, darf unsauber sein
#   2. Dienst anhalten, zweiter rsync – nur noch die Änderungen, also kurz
#   3. Dienst starten, fertigen Stand per rename an seinen Platz tauschen
# So steht Bichon Sekunden statt der ganzen Kopierdauer. Kopiert wird der ganze
# Datenordner ohne Annahmen über den Aufbau: Version 2.x legt die Mails anders
# ab als 1.x.
#
# Ziel ist die Datenplatte und nicht /var/backups/apphost: das Archiv kann viele
# GB groß werden und würde die Systemplatte füllen. Von dort nehmen es der
# ZIP-Download (compose/tools/backup-download.yml) und die Wechselplatte mit.
# .bichon-abgleich bleibt absichtlich liegen, sonst wäre jeder Lauf eine
# Vollkopie. Auf btrfs teilen sich beide Ordner den Platz (--reflink).
bichon_stopped=false
start_bichon() {
    [[ "$bichon_stopped" == true ]] || return 0
    if docker start bichon >/dev/null; then
        bichon_stopped=false
    else
        echo "  ! bichon ließ sich nicht wieder starten – von Hand: docker start bichon" >&2
        fail=1
    fi
}
# Auch bei Abbruch wieder starten, sonst bliebe das Mailarchiv aus.
trap start_bichon EXIT

sync_bichon() {  # <quelle> <ziel>
    # logs und tmp gehören nicht zum Archiv. exports (ab 2.x) sind fertige
    # Downloads, also Mails, die schon im Archiv stehen; backup-staging ist
    # Arbeitsplatz der Backup-Funktion. Bichon legt alle vier beim Start neu an.
    # --delete-excluded räumt sie aus älteren Kopien.
    rsync -a --delete --delete-excluded --exclude=/logs --exclude=/tmp \
        --exclude=/exports --exclude=/backup-staging "$1/" "$2/"
}

copy_bichon() {
    local src staging="$COPY_ROOT/.bichon-abgleich" new="$COPY_ROOT/.bichon-neu"
    local target="$COPY_ROOT/bichon" old="$COPY_ROOT/.bichon-alt" image owner rc=0 t0
    src="$(docker volume inspect -f '{{.Mountpoint}}' apphost_bichon_data 2>/dev/null || true)"
    if [[ -z "$src" ]]; then
        note "bichon: Volume apphost_bichon_data nicht gefunden – übersprungen"
        return 0
    fi
    # Ohne die Platte landete die Kopie unbemerkt auf der Systemplatte.
    if ! mountpoint -q "$MEDIA_DIR"; then
        echo "  ! bichon: $MEDIA_DIR ist nicht eingehängt – keine Kopie" >&2
        return 1
    fi
    owner="$(stat -c '%u:%g' "$src")"
    image="$(docker inspect -f '{{.Config.Image}}' bichon 2>/dev/null || echo unbekannt)"
    # Besitzer = Container-root (userns-remap), sonst kann backup-download den
    # Ordner trotz DAC_READ_SEARCH nicht lesen.
    mkdir -p "$COPY_ROOT" "$staging" || return 1
    chown "$owner" "$COPY_ROOT" && chmod 0700 "$COPY_ROOT" || return 1

    # 24 = Dateien verschwanden während des Kopierens; bei laufendem Dienst normal.
    sync_bichon "$src" "$staging" || rc=$?
    [[ "$rc" -eq 0 || "$rc" -eq 24 ]] || return 1

    t0=$SECONDS
    if [[ "$(docker inspect -f '{{.State.Running}}' bichon 2>/dev/null)" == true ]]; then
        bichon_stopped=true
        # 120 s statt der üblichen 10: ein SIGKILL mitten im Schreiben wäre
        # genau der unsaubere Zustand, den wir vermeiden wollen.
        docker stop -t 120 bichon >/dev/null || { start_bichon; return 1; }
    fi
    rc=0
    sync_bichon "$src" "$staging" || rc=$?
    start_bichon
    [[ "$rc" -eq 0 ]] || return 1
    t0=$((SECONDS - t0))

    rm -rf "$new" "$old" || return 1
    cp -a --reflink=auto "$staging" "$new" || return 1
    {
        echo "Kopie des Bichon-Mailarchivs vom $(date '+%Y-%m-%d %H:%M')"
        echo "Image: $image"
        echo "Lesbar nur mit Bichon, am besten in derselben Version."
        echo "Zurückspielen: restore-db bichon (Installationsanleitung, Kapitel 15)"
    } > "$new/STAND.txt" || return 1
    chown "$owner" "$new/STAND.txt" || return 1
    if [[ -d "$target" ]]; then mv -T "$target" "$old" || return 1; fi
    mv -T "$new" "$target" || return 1
    rm -rf "$old"
    note "bichon -> $target ($(du -sh "$target" | cut -f1), Dienst ${t0}s angehalten)"
}

if ! copy_bichon; then
    echo "  ! Kopie von bichon fehlgeschlagen – der vorherige Stand bleibt liegen" >&2
    fail=1
fi

# --- Optionale Verschlüsselung ---------------------------------------------
# Auf der Platte reichen 0700/0600 zusammen mit der LUKS-Verschlüsselung des
# Roots. Verlässt ein Backup aber das Haus (Proxmox-Storage auf einem NAS,
# Kopie in die Cloud), braucht es eine eigene: die Vaultwarden-DB enthält
# Kontodaten und Metadaten im Klartext, und die Schlüssel für die verschlüsselten
# Teile (AUTHELIA_STORAGE_ENCRYPTION_KEY, GF_SECURITY_SECRET_KEY) liegen in
# derselben .env auf derselben Platte.
# Setze BACKUP_AGE_RECIPIENT (age-Public-Key, z.B. age1ql3z...) in der .env,
# dann wird jeder Dump zusaetzlich mit age verschlüsselt und das Klartext-
# Original entfernt. Entschlüsseln: age -d -i <key> <datei>.age
if [[ -n "${BACKUP_AGE_RECIPIENT:-}" ]]; then
    for f in "$BACKUP_DIR"/*_"${STAMP}"*; do
        [[ -f "$f" && "$f" != *.age ]] || continue
        if age -r "$BACKUP_AGE_RECIPIENT" -o "$f.age" "$f"; then
            rm -f "$f"
            note "verschlüsselt -> $(basename "$f").age"
        else
            echo "  ! age-Verschlüsselung von $(basename "$f") fehlgeschlagen" >&2
            fail=1
        fi
    done
fi

chmod 0600 "$BACKUP_DIR"/* 2>/dev/null || true

# --- App-Daten für den ZIP-Download ------------------------------------------
# Was man neben Fotos, Cloud, Kalender und Mails braucht, um die eigenen Daten
# wieder einzuspielen: die neuesten Dumps und die Dateien, die daneben liegen
# (Anhänge aus Vaultwarden, Bilder aus Grocy). Der Container backup-download
# sieht nur diesen Ordner, nicht /var/backups/apphost – dort liegen auch die
# Dumps von Authelia, Grafana und ntfy, die nicht in ein ZIP auf dem PC gehören.
# Aus demselben Grund fehlen Vaultwardens rsa_key.pem und config.json
# (Signaturschlüssel, Admin-Token): eine Neuinstallation erzeugt sie neu.
# Steht nach der Verschlüsselung, damit mit BACKUP_AGE_RECIPIENT die .age-Dateien
# im ZIP landen und kein Klartext.
copy_app_data() {
    local target="$COPY_ROOT/app-daten" new="$COPY_ROOT/.app-daten-neu" old="$COPY_ROOT/.app-daten-alt"
    local base owner name dump entry volume sub dest mp
    mountpoint -q "$MEDIA_DIR" || { echo "  ! $MEDIA_DIR ist nicht eingehängt" >&2; return 1; }
    # Container-root auf dem Host (userns-remap), wie in media-backup.sh.
    base="$(grep -m1 '^dockremap:' /etc/subuid 2>/dev/null | cut -d: -f2 || true)"
    owner="${base:-0}:${base:-0}"
    rm -rf "$new" "$old" || return 1
    mkdir -p "$new/datenbanken" || return 1
    for name in immich-postgres vaultwarden grocy lyftr; do
        dump="$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "${name}_*" -printf '%T@ %p\n' | sort -rn | head -1 | cut -d' ' -f2-)"
        [[ -n "$dump" ]] || continue
        cp -p "$dump" "$new/datenbanken/" || return 1
    done
    # "<docker-volume>:<ordner-im-volume>:<ziel>"
    for entry in "apphost_vaultwarden_data:attachments:vaultwarden/attachments" \
                 "apphost_vaultwarden_data:sends:vaultwarden/sends" \
                 "apphost_grocy_config:data/storage:grocy/storage"; do
        IFS=':' read -r volume sub dest <<< "$entry"
        mp="$(docker volume inspect -f '{{.Mountpoint}}' "$volume" 2>/dev/null || true)"
        [[ -n "$mp" && -d "$mp/$sub" ]] || continue
        mkdir -p "$new/$dest" || return 1
        rsync -a "$mp/$sub/" "$new/$dest/" || return 1
    done
    {
        echo "App-Daten vom $(date '+%Y-%m-%d %H:%M')"
        echo "Dumps von Immich, Vaultwarden, Grocy und Lyftr samt Anhängen und Bildern."
        echo "Zurückspielen: restore-db --zip <entpackter Ordner> (Installationsanleitung, Kapitel 15)"
    } > "$new/STAND.txt" || return 1
    chown -R "$owner" "$new" || return 1
    chown "$owner" "$COPY_ROOT" && chmod 0700 "$COPY_ROOT" || return 1
    if [[ -d "$target" ]]; then mv -T "$target" "$old" || return 1; fi
    mv -T "$new" "$target" || return 1
    rm -rf "$old"
    note "App-Daten für den ZIP-Download -> $target ($(du -sh "$target" | cut -f1))"
}

if ! copy_app_data; then
    echo "  ! App-Daten für den ZIP-Download nicht aktualisiert" >&2
    fail=1
fi

# --- Aufräumen --------------------------------------------------------------
deleted="$(find "$BACKUP_DIR" -maxdepth 1 -type f -mtime "+$KEEP_DAYS" -print -delete | wc -l)"
[[ "$deleted" -gt 0 ]] && note "$deleted Dump(s) älter als $KEEP_DAYS Tage entfernt"

# --- Nicht abgedeckt --------------------------------------------------------
# OpenCloud hält seine Metadaten in einem eingebetteten NATS/JetStream-KV-Store,
# nicht in einer Datenbank, die sich von außen konsistent dumpen ließe. Dort
# bleibt es beim crash-konsistenten Snapshot. Wer das sauber will, muss den
# Dienst für den Snapshot kurz stoppen (docker compose stop opencloud).
#
# UND: ein Backup ist erst dann eines, wenn der Restore einmal durchgespielt
# wurde. Für den Immich-Dump gilt das besonders – er setzt voraus, dass
# POSTGRES_USER=immich im Image tatsaechlich Superuser ist. Einmal in eine
# Wegwerf-VM zurückspielen, bevor man sich darauf verlässt.
echo "Dumps liegen in $BACKUP_DIR – sie werden vom Proxmox-Snapshot als normale Dateien mitgesichert."
exit "$fail"
