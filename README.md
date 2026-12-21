# Self‑hosted Cloud‑ & Homelab‑Stack

Deklarativ provisionierter Server (**NixOS + Docker Compose**) mit zentralem Reverse Proxy (Traefik), Single‑Sign‑On (Authelia), Monitoring und einer Reihe selbst gehosteter Dienste – installiert als gehärtete VM auf einer Proxmox‑Node.

Die vollständige Installations‑ und Betriebsanleitung liegt in **[Installationsanleitung.md](Installationsanleitung.md)**.

## Struktur

| Pfad                                       | Inhalt                                                                                                   |
| ------------------------------------------ | ------------------------------------------------------------------------------------------------------- |
| [`docker-compose.yml`](docker-compose.yml) | Haupt‑Einstiegspunkt: definiert die Docker‑Netzwerke und bindet alle Service‑Stacks per `include` ein.  |
| [`compose/`](compose/)                     | Die einzelnen Service‑Stacks, nach Kategorie gruppiert (siehe unten).                                    |
| [`config/`](config/)                       | Konfigurationsdateien der Dienste (Traefik, Authelia, Prometheus, Grafana, Homepage, …).                |
| [`nixos/`](nixos/)                         | NixOS‑Systemkonfiguration: Flake, `disko`‑Partitionierung, Härtungs‑Module und `install.sh`.            |
| [`scripts/`](scripts/)                     | Betriebs‑ und Secret‑Skripte (Proxmox‑Härtung, Secret‑Generierung, gestaffelter Stack‑Start, Secrets anzeigen). |
| [`renovate.json`](renovate.json)           | Renovate‑Konfiguration für automatische Container‑Image‑Updates.                                         |

## Enthaltene Dienste

| Kategorie        | Dienste                                                                 |
| ---------------- | ---------------------------------------------------------------------- |
| Infrastruktur    | Traefik (Reverse Proxy), Authelia (SSO/OIDC), Sablier (schlafende Dienste) |
| Cloud            | OpenCloud, Collabora Online                                            |
| Medien           | Jellyfin, Immich                                                       |
| Dokumente        | BentoPDF                                                               |
| Monitoring       | Prometheus, Grafana, Loki, Alertmanager, node/cAdvisor‑Exporter       |
| Kommunikation    | ntfy (Push), Bichon (Mail‑Archiv)                                      |
| Tools            | Homepage (Dashboard), Vaultwarden, OpenSpeedTest, Radicale (CalDAV/CardDAV), Grocy, Lyftr (Trainingstagebuch) |

Anmeldung: Fast alle Web‑Dienste liegen hinter Authelia. Grafana, Immich, OpenCloud und Vaultwarden melden per OIDC über Authelia an (Vaultwarden nur mit zweitem Faktor, ohne eigenen Passwort‑Login), Grocy per Reverse‑Proxy‑Header. Radicale (DAVx5) und ntfy (App) haben eigene Logins.

## Kurzüberblick Installation

1. Proxmox‑Node bereitstellen und mit `scripts/proxmox-harden.sh` härten.
2. NixOS‑Minimal‑ISO in Proxmox laden und eine VM anlegen (UEFI/OVMF + TPM, Secure Boot).
3. In der VM das Repository klonen und `nixos/install.sh` ausführen – partitioniert, installiert NixOS, richtet Secure Boot ein, fragt die `.env`‑Werte ab und generiert die restlichen Secrets automatisch.
4. Nach dem Neustart `up` – startet den kompletten Stack gestaffelt hinter Traefik
   (`docker compose up -d` würde alles gleichzeitig hochfahren; beim Erststart
   überlastet das den Host).

Immich, Jellyfin, Grafana, Collabora und Lyftr schlafen, solange sie niemand benutzt, und werden beim ersten Aufruf über Traefik automatisch gestartet (Sablier) – siehe [Kapitel 16](Installationsanleitung.md#16-schlafende-dienste-sablier).

Auf der VM listet `help` alle Verwaltungsbefehle, `secrets` alle Zugangsdaten und `ntfy` alle Push‑Themen ([`config/ntfy/topics.conf`](config/ntfy/topics.conf)).

Hinweise für die Arbeit am Repo (auch für KI‑Assistenten) stehen in [`CLAUDE.md`](CLAUDE.md).

Details, inklusive Betrieb und Wartung (Updates, Backups, AIDE, Renovate), siehe [Installationsanleitung.md](Installationsanleitung.md).
