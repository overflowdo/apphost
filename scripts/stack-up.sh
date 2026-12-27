#!/usr/bin/env bash
# Startet den AppHost-Stack GESTAFFELT statt alles auf einmal.
#
# Warum: beim gleichzeitigen Erststart schreiben Immich und OpenCloud
# zeitgleich auf die USB-Bulk-Platte und spiken den RAM – das hatte Host + VM
# gecrasht. Dieses Skript bringt die Dienste in Phasen hoch und wartet nach jeder
# Phase, bis die Container "healthy" (bzw. "running", wenn kein Healthcheck
# definiert ist) sind, bevor die nächste – vor allem die nächste USB-schwere –
# Phase startet.
#
# Aufruf:  bash scripts/stack-up.sh   (bzw. der Alias `up`)
# Idempotent: bereits laufende Container bleiben laufen.
set -euo pipefail

COMPOSE_DIR="${COMPOSE_DIR:-/opt/monorepo}"
PHASE_TIMEOUT="${PHASE_TIMEOUT:-180}"   # max. Wartezeit pro Phase (Sekunden)
cd "$COMPOSE_DIR"

dc() { docker compose "$@"; }

# Wartet, bis alle übergebenen SERVICES bereit sind (healthy, oder running falls
# kein Healthcheck). Bricht nach PHASE_TIMEOUT ab und fährt trotzdem fort.
wait_ready() {
    local start now cid health state pending svc
    local -a haenger
    start=$(date +%s)
    while :; do
        pending=0
        haenger=()
        for svc in "$@"; do
            cid=$(dc ps -q "$svc" 2>/dev/null | head -1)
            if [[ -z "$cid" ]]; then pending=1; haenger+=("$svc (kein Container)"); continue; fi
            health=$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$cid" 2>/dev/null || echo none)
            state=$(docker inspect -f '{{.State.Status}}' "$cid" 2>/dev/null || echo missing)
            case "$health" in
                healthy) : ;;
                none)    [[ "$state" == running ]] || { pending=1; haenger+=("$svc ($state)"); } ;;
                *)       pending=1; haenger+=("$svc ($state, health: $health)") ;;
            esac
        done
        [[ "$pending" -eq 0 ]] && return 0
        now=$(date +%s)
        if [[ $((now - start)) -ge "$PHASE_TIMEOUT" ]]; then
            # Nicht nur "Timeout" melden: ohne die Namen sucht man den Grund
            # anschließend im gesamten Stack. Genau das ist passiert, als
            # backup-trigger im Kreisel lief (fehlendes /srv/hook) und die
            # Phase 180 Sekunden lang wortlos wartete.
            echo "    ! Timeout (${PHASE_TIMEOUT}s) – nicht bereit:"
            printf '        %s\n' "${haenger[@]}"
            echo "      Ursache steht im Log:  docker logs ${haenger[0]%% *} --tail 50"
            echo "      Die nächste Phase startet trotzdem."
            return 0
        fi
        sleep 3
    done
}

# "3140/6604 MB benutzt" war missverständlich – die zweite Zahl ist die
# GESAMTGRÖSSE, nicht ein zweiter Verbrauchswert. Jetzt ausgeschrieben.
#
# Die Gesamtgröße ist die, die das GASTSYSTEM sieht. Weicht sie von dem ab, was
# der VM in Proxmox zugeteilt ist, und schwankt sie zwischen den Phasen, dann
# ist das Ballooning: bei "Ballooning Device" mit min < max nimmt der Host der
# VM unter Druck Speicher weg, und `free` zeigt entsprechend weniger total.
# Prüfen auf dem Proxmox-Host:  qm config <vmid> | grep -E 'memory|balloon'
# Feste Größe = min gleich max setzen (bzw. Ballooning abschalten).
ram() {
    LC_ALL=C free -m | awk '/^Mem/{
        printf "    RAM: %s MB von %s MB belegt, %s MB frei\n", $3, $2, $7
    }'
}

phase() {
    local title="$1"; shift
    echo "==> ${title}"
    dc up -d "$@"
    wait_ready "$@"
    ram
}

# Schlafende Dienste (Sablier, compose/infrastructure/sablier.yml) werden nur
# ANGELEGT, nicht gestartet: `create` zieht fehlende Images und erzeugt den
# Container mit aktueller Konfiguration neu, falls sie sich geändert hat (z.B.
# nach einem Renovate-Update). Gestartet wird erst, wenn jemand den Dienst
# aufruft – dann übernimmt Sablier, samt depends_on-Abhängigkeiten.
#
# Ein bereits laufender, unveränderter Container bleibt dabei unangetastet und
# schläft nach Ablauf seiner Sitzung ein.
#
# Nebeneffekt, der hier den eigentlichen Unterschied macht: die schweren
# Dienste (Immich, Jellyfin) belasten beim Start des Stacks weder
# RAM noch USB-Platte.
schlafend() {
    local title="$1"; shift
    echo "==> ${title}"
    dc create "$@"
}

# --- Pre-flight: fehlende Secrets erzeugen (idempotent) ---------------------
# Prüft ALLE per Bind-Mount eingehängten Secret-Dateien. Liegt in einer eigenen
# Datei, weil der Alias `up-all` (docker compose up -d) sie ebenfalls aufruft.
bash scripts/ensure-secrets.sh

# Wer hier fehlt, wird von `up` NIE gestartet – auch wenn er in der
# include-Liste von docker-compose.yml steht. Genau das war mit backup-trigger
# passiert: der Container existierte nicht, das Dashboard zeigte einen roten
# Punkt und Traefik ein 404, weil es ohne Container keinen Router gibt.
# Die CI gleicht diese Liste seitdem gegen den gerenderten Stack ab
# (.github/workflows/ci.yml, Schritt "Startphasen gegen den Stack abgleichen").
# Nicht aufzuführen sind nur Container, die per depends_on mitkommen –
# socket-proxy hängt an Traefik, traefik-init und alloy-init an ihren Diensten.
# Dienste, die schlafen dürfen, stehen in `schlafend`, nicht in `phase` – die
# CI behandelt beide Listen gleich (beides zählt als "von up erreicht").
phase "Phase 1  – Reverse Proxy + SSO + Sablier" traefik authelia sablier
phase "Phase 2  – leichte Dienste (SSD)"      homepage sablier-status ntfy bichon vaultwarden openspeedtest bento-pdf ca-download radicale grocy backup-trigger backup-download
phase "Phase 3  – Monitoring"                 prometheus loki alertmanager node-exporter cadvisor alloy
# Prometheus (prometheus.yml, Alarmregeln) und Alertmanager (config.yml) lesen
# ihre Konfiguration nur beim Start und bei SIGHUP. Ändert ein `git pull` nur
# diese Dateien, sieht `up -d` keinen Unterschied und lässt die Container laufen, mit den alten Regeln: nach dem
# Entfernen von Paperless kamen deshalb weiter Alarme für
# paperless-redis-exporter. SIGHUP lädt neu, ohne Neustart und ohne Lücke in
# den Metriken; ist die Konfiguration fehlerhaft, bleibt die alte aktiv. Das
# klappt nur, weil beide Konfigurationen als ORDNER eingehängt sind (bei einer
# Einzeldatei sähe der Container weiter den alten Inode).
for dienst in prometheus alertmanager; do
    docker kill -s HUP "$dienst" >/dev/null \
        || echo "    ! ${dienst}: Konfiguration nicht neu geladen – läuft der Container? docker logs ${dienst} --tail 50"
done
# collabora schläft (Sablier), wird hier aber bewusst GESTARTET: nur so kann
# collabora-discovery einmal eine echte Discovery-Antwort speichern, ohne die
# OpenCloud den Editor nicht anbietet. Danach schläft es nach 30 min ein.
phase "Phase 4  – OpenCloud + Collabora"      collabora-discovery collabora opencloud
phase "Phase 4b – OpenCloud: Collaboration"   collaboration
phase "Phase 5  – Redis-Exporter"             immich-redis-exporter
schlafend "Schlafende Dienste – nur anlegen, Sablier weckt bei Bedarf" immich-postgres immich-redis immich-server immich-machine-learning apprise jellyfin grafana lyftr lyftr-web

echo
echo "Fertig – Gesamtstatus (schlafende Dienste fehlen hier, solange sie niemand aufruft):"
dc ps
echo
echo "Alle Container inkl. schlafender:  docker compose ps -a"
