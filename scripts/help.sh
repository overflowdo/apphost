#!/usr/bin/env bash
# Übersicht aller Verwaltungsbefehle (Alias: help). Muss zu den shellAliases in
# nixos/configuration.nix und der Alias-Tabelle in Installationsanleitung.md passen.
cat <<'EOF'

  AppHost – Verwaltungsbefehle
  ══════════════════════════════════════════════════════════════

  Docker-Stack
    up             Stack GESTAFFELT starten: erzeugt fehlende Secrets und fährt
                   die USB-/RAM-schweren Dienste nacheinander hoch. Immich,
                   Jellyfin und Grafana werden nur angelegt – sie
                   schlafen, bis sie jemand aufruft (Sablier). Collabora wird
                   gestartet und schläft nach 30 min ein
    up-all         Alle Container auf einmal (docker compose up -d) – Notnagel
    down           Alle Container stoppen
    logs           Live-Logs aller Container
    status         Docker-Daemon-Status + laufende Container

  NixOS-System
    rebuild        Konfiguration bauen und SOFORT aktivieren
    rebuild-boot   Konfiguration bauen, erst beim nächsten Boot aktivieren
    pull           Repo-Updates holen (git pull)
    update         pull + Flake-Inputs aktualisieren + rebuild
    gc             Nix-Store aufräumen (Generationen > 30 Tage)

  Secrets & Zertifikate
    secrets        Alle Passwörter/Tokens (.env + secrets/) + Authelia-TOTP-QR-Code
                   (secrets --totp-neu: TOTP neu erzeugen, z. B. neues Handy)
    regen-secrets  Secrets neu generieren (nach Passwortänderung in .env)
    ntfy           Alle ntfy-Themen mit Zweck, Priorität und Adresse
    ca             Lokales CA-Zertifikat ausgeben (Import in Browser/Handy)
    ca-neu         Server-Zertifikat neu ausstellen (Geräte: nichts zu tun)
                   ca-neu --ca: komplett neue CA – danach überall neu importieren.
                   Gleiches wie die Knöpfe auf https://ca.<domain>/renew/
    backup-db      Datenbank-Dumps nach /var/backups/apphost (täglich 02:30 automatisch),
                   dazu die Kopie des Bichon-Mailarchivs (Bichon steht dafür kurz)

  Backup auf Wechselplatte
    backup-setup   EINMALIG nach der Installation: fragt die PBS-Zugangsdaten
                   ab, legt den Verschlüsselungsschlüssel an (AUSDRUCKEN!) und
                   prüft danach die ganze Kette
    backup-check   Nur prüfen – läuft alles? (jederzeit gefahrlos)
    backup-now     Sofort sichern, statt auf den 10-Minuten-Timer zu warten.
                   Steckt keine Platte, passiert nichts. Gleiches wie der Knopf
                   auf https://backup.<domain>
    backup-status  Wann zuletzt gesichert, auf welche Platte, wie lange es lief
    restore-db     Datenbanken aus den Dumps zurückspielen (--list zeigt sie an),
                   das Mailarchiv mit: restore-db bichon,
                   alles aus dem ZIP-Download mit: restore-db --zip <ordner>

    help           Diese Übersicht

  ══════════════════════════════════════════════════════════════

EOF
