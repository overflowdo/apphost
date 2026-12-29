# Hinweise für die Arbeit an diesem Repo

Selbst gehosteter Homelab-Stack: NixOS-VM auf Proxmox, Docker Compose hinter
Traefik, Single-Sign-on über Authelia. Auf dem Host liegt das Repo unter
`/opt/monorepo`, Nutzer `apphost`. Ausführliche Doku: `Installationsanleitung.md`.

## Sprache und Stil

- Doku, Kommentare, Skriptausgaben und Commit-Texte auf **Deutsch**.
  Commits im Format `typ(bereich): Beschreibung`, z. B.
  `fix(grocy): Kamera für den Barcode-Scanner freigeben`.
- Kommentare erklären das **Warum** (welcher Fehler, welcher Fallstrick) –
  diesen Stil beibehalten, nicht kürzen.
- Wer einen Dienst, ein Skript oder einen Alias ändert, passt die Doku im
  selben PR an (`Installationsanleitung.md`, ggf. `README.md`).

## Was zusammen geändert werden muss

| Wenn du … | … dann auch |
| --- | --- |
| einen Alias in `nixos/configuration.nix` (`environment.shellAliases`) anlegst | `scripts/help.sh` und die Alias-Tabelle in Kapitel 10 der Installationsanleitung |
| eine Alarmregel hinzufügst/umbenennst/entfernst | die Tabelle „Welche Alarme es gibt“ in Kapitel 10 der Installationsanleitung |
| einen Dienst mit Dauerbetrieb hinzufügst/entfernst | `ContainerDown_*`-Regel in `config/prometheus/rules/alerts.yml` (die CI gleicht ab) |
| eine per Bind-Mount eingehängte Secret-Datei hinzufügst | `scripts/ensure-secrets.sh` und die `touch`-Listen in `.github/workflows/ci.yml` (zwei Stellen) |
| ein ntfy-Thema hinzufügst/umbenennst | `config/ntfy/topics.conf` (zentrale Liste, ACL kommt daraus; die CI gleicht ab) und den Absender |
| an `security-headers` in `config/traefik/dynamic/middlewares.yml` drehst | `grocy-headers` daneben (Kopie, nur `camera=(self)`) |
| einen Dienst entfernst | Kommentare, die ihn als aktuell nennen, Homepage-Kachel, Backup-Skripte, Doku |

## Fallstricke im Betrieb

- **Authelia liest `configuration.yml` nur beim Start.** Nach jeder Änderung
  `docker compose up -d --force-recreate authelia`. Ein `up -d` ohne
  `--force-recreate` sieht keine Änderung an der Compose-Definition und lässt
  den alten Container laufen.
- **Einzeldatei-Mounts hängen am Inode.** Viele Configs und Secrets sind als
  einzelne Datei eingehängt (`- ../../config/x.yml:/pfad/x.yml:ro`). `git pull`,
  Editoren und die Skripte schreiben eine neue Datei (neuer Inode) – der
  laufende Container sieht weiter die alte. Deshalb nach Änderungen den
  betroffenen Container neu erzeugen (`--force-recreate`).
  `scripts/renew-local-ca.sh` startet aus genau diesem Grund alle Container
  neu, die etwas aus `/var/lib/apphost-ca` einhängen.
- **Fehlt das Ziel eines Bind-Mounts, legt Docker ein Verzeichnis an.** Der
  Container startet scheinbar normal und liest Unsinn. Deshalb läuft
  `scripts/ensure-secrets.sh` vor `up` und `up-all`.
- **userns-remap ist an.** Docker-Volumes liegen unter
  `/var/lib/docker/<basis>.<basis>/volumes`, nicht unter
  `/var/lib/docker/volumes`; Container-UIDs sind auf hohe Host-UIDs gemappt
  (darum sind manche Secret-Dateien 0644).
- **Bichon hat keine Datenbank zum Dumpen**, sondern mehrere Speicher, die
  zueinander passen müssen. `backup-databases.sh` hält den Dienst dafür kurz an
  und legt die Kopie unter `/mnt/media/app-kopien/bichon` ab. ZIP-Download und
  Restore benutzen diese Kopie, nie das laufende Volume. Ein neuer Dienst
  mit eigenen Daten gehört auch in `copy_app_data` dort und in `ZIP_TARGETS` von
  `restore-databases.sh`.
- **RAM-Limits zählen gelesene Dateien mit**, auch das Programm selbst. Ein zu
  kleines Limit führt oft nicht zum OOM-Kill, sondern zu ständigem Neu-Einlesen.
  Erkennbar an `container_memory_events_max_total`, nicht am Prozentwert; der
  Alarm dazu ist `ContainerMemoryThrashing`. Messwerte als Kommentar ans Limit.
- **cAdvisor nicht unter v0.56.0** und nur von `ghcr.io`: v0.54/v0.55 liefern
  hier keine Container-Namen, dann feuern alle `ContainerDown_*`-Alarme.
- **Alarme nur auf Metriken, die es hier gibt.** `container_restart_count` und
  `traefik_service_server_up` fehlen, `container_oom_events_total` bleibt 0;
  solche Regeln bestehen die CI, lösen aber nie aus.
- **Collabora ohne Sablier-Warteseite lassen.** OpenCloud öffnet den Editor per
  POST mit dem Zugriffstoken; die Warteseite (`dynamic`) lädt per GET neu und
  verliert es. `sablier-collabora` hat deshalb nur `blocking`. Collabora holt
  Dokumente selbst bei `wopi.<domain>` und braucht dafür die lokale CA
  (`SSL_CERT_FILE`).
- **Collabora ist seit 26.04 ein Image ohne Shell** (kein bash, curl,
  coolconfig). `docker exec collabora sh` und ein eigener `entrypoint` gehen
  nicht; Optionen kommen über `extra_params`, der Healthcheck ist
  `coolwsd --probe --use-env-vars`. Den Proof Key erzeugt der Einmal-Container
  `collabora-proof-key` in ein Volume.
- **OpenCloud speichert Metadaten in erweiterten Dateiattributen** (`user.oc.*`)
  unter `/mnt/media/opencloud`. Kopien nur mit `cp -a` (oder `rsync -aX`), sonst
  sind Freigaben, Versionen und IDs verloren.
- **`.env` wird von drei Parsern gelesen** (`docker compose`, `source`, `grep`).
  Werte mit Sonderzeichen in einfachen Anführungszeichen, nie `$$`.
- **Zertifikate:** Ohne echte Domain gibt es eine lokale CA
  (`nixos/modules/local-ca.nix`). Ein `rebuild` lässt bestehende Zertifikate
  absichtlich stehen; neu ausstellen mit `ca-neu` bzw. `ca.<domain>/renew/`.

## OIDC über Authelia

Clients stehen in `config/authelia/configuration.yml`, Secrets erzeugt
`scripts/update-secrets-authelia.sh`. Die `token_endpoint_auth_method` muss auf
beiden Seiten übereinstimmen, sonst `invalid_client` beim Token-Abruf:

| Client | Methode | Hinweis |
| --- | --- | --- |
| Grafana | `client_secret_post` | Grafana braucht `GF_AUTH_GENERIC_OAUTH_AUTH_STYLE=InParams`, AutoDetect schickt Basic |
| Immich | `client_secret_basic` (Authelias Standard) | in der Immich-Admin-UI „Token Endpoint Auth Method“ auf `client_secret_basic` stellen, Immich schlägt `client_secret_post` vor |
| Vaultwarden | `client_secret_basic` | einziger Client mit `two_factor`; Vaultwarden läuft mit `SSO_ONLY` |
| OpenCloud (Web, Desktop, Android, iOS) | `none` (öffentlich, PKCE) | JWT-Access-Tokens mit `requested_audience_mode: implicit`, damit `cloud.<domain>` als `aud` drinsteht |

- **OpenCloud und `idm.boltdb`:** Der eingebaute IdP von OpenCloud ist
  abgeschaltet (`OC_EXCLUDE_RUN_SERVICES: idp`). Er meldete sich mit einem
  Dienstkonto am internen Nutzerverzeichnis (IDM) an; dessen Passwort steht in
  `idm.boltdb` unter `/mnt/media/opencloud/idm/`, nicht in der `.env`.
  Passten beide nicht mehr zusammen, endete jeder Login mit
  „Unexpected HTTP response: 500“ (LDAP Result Code 49 für `uid=idp`). Das IDM
  läuft weiter (Autoprovisioning der Konten). Nicht wieder einschalten und
  Passwörter für interne OpenCloud-Dienste nicht nachträglich in der `.env`
  ändern, ohne `idm.boltdb` mitzuziehen. Zurücksetzen: „Wenn der
  OpenCloud-Login klemmt“ in der Installationsanleitung.
- **Refresh-Tokens der OpenCloud-Clients gelten 30 Tage**
  (`lifespan: opencloud`, Authelias Standard sind 90 Minuten). Ein neuer
  OpenCloud-Client braucht die Zeile auch: Die Android-App wiederholt ein
  abgelaufenes Token im Sekundentakt, bis Authelia die IP des Geräts per
  Rate-Limit sperrt, dann auch für den Browser.
- Ein Authelia-Nutzer mit demselben Namen wie ein bestehendes OpenCloud-Konto
  landet in diesem Konto. Vaultwarden verknüpft über die **E-Mail-Adresse**.

## Pull Requests

- **PRs nacheinander mergen, nicht parallel.** Fast jede Funktion berührt
  `config/authelia/configuration.yml` (Access-Control-Regeln, OIDC-Clients),
  dazu oft `Installationsanleitung.md`, `scripts/update-secrets-authelia.sh`,
  `scripts/ensure-secrets.sh` und `.github/workflows/ci.yml`. Parallel offene
  PRs laufen dort in Merge-Konflikte. Vor dem Merge den aktuellen `main`
  hereinholen und die CI abwarten.
- CI (`.github/workflows/ci.yml`): `docker compose config`, shellcheck,
  yamllint, Nix-Parse, promtool (samt Regel-Tests in
  `config/prometheus/tests/`), amtool, ContainerDown-Abgleich,
  ntfy-Themen-Abgleich. Lokal mindestens `bash -n` und `shellcheck -e SC1091`
  auf geänderte Skripte.
- `config/authelia/configuration.yml` ist ein Go-Template (`{{ env "…" }}`),
  kein reines YAML – yamllint lässt es aus.

## Benachrichtigungen (ntfy)

Themen, Prioritäten und Absender stehen in `config/ntfy/topics.conf`; der
Alias `ntfy` listet sie auf. Prometheus → Alertmanager → ntfy sieht nur, was
Prometheus scrapt; systemd-Dienste melden Fehler über
`OnFailure=apphost-notify-failure@%n.service` (`scripts/notify-failure.sh`).
Zugangsdaten nie per `curl -u` (in `ps` sichtbar), sondern per `curl -K -`.

## Nützliche Aliase auf dem Host

`help` (Übersicht), `up` (gestaffelter Start), `rebuild`, `secrets`,
`regen-secrets`, `ntfy`, `ca-neu`, `backup-now`, `backup-status`, `restore-db`.
