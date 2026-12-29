# Installations- und Betriebsanleitung

## Inhaltsverzeichnis

**Teil 1 – Installation**

1. [Voraussetzungen](#1-voraussetzungen)
2. [Absicherung der Proxmox-Node](#2-absicherung-der-proxmox-node)
3. [NixOS-ISO in Proxmox bereitstellen](#3-nixos-iso-in-proxmox-bereitstellen)
4. [Virtuelle Maschine erstellen](#4-virtuelle-maschine-erstellen)
5. [Initiale NixOS-Konfiguration](#5-initiale-nixos-konfiguration)
6. [Installation](#6-installation)
7. [Secure Boot einrichten](#7-secure-boot-einrichten)
8. [Stack starten](#8-stack-starten)
9. [AIDE initialisieren](#9-aide-initialisieren)

**Teil 2 – Betrieb und Wartung**

10. [Verwaltungs-Aliase](#10-verwaltungs-aliase)
11. [Passwörter ändern](#11-passwörter-ändern)
12. [AIDE Integritätsprüfung](#12-aide-integritätsprüfung)
13. [Container-Sicherheitsbericht](#13-container-sicherheitsbericht)
14. [Automatische Container-Updates mit RenovateBot](#14-automatische-container-updates-mit-renovatebot)
15. [Proxmox-Backups einrichten](#15-proxmox-backups-einrichten)
16. [Schlafende Dienste (Sablier)](#16-schlafende-dienste-sablier)

**Anhang**

- [Quellen](#quellen)

---

# Teil 1 – Installation

## 1. Voraussetzungen

Vor Beginn der Installation müssen folgende Bedingungen erfüllt sein:

- Eine installierte und erreichbare Proxmox-Node [[1]](#quelle-1).
- Netzwerkzugang zur Proxmox-Weboberfläche und per SSH.
- Eine eigene Domain mit der Möglichkeit, DNS-Einträge zu verwalten.
- Zugang zum Router, um statische DHCP-Vergabe einzurichten.
- Ein Cloudflare-Konto für die DNS-01-ACME-Challenge [[7]](#quelle-7) (kostenlos). Details siehe [Cloudflare API-Token erstellen](#cloudflare-api-token-erstellen) in Abschnitt 6.
- Ein SSH-Schlüsselpaar auf dem lokalen Rechner (Admin-Client). Falls noch keines existiert, siehe [Abschnitt 6, SSH-Key für den Admin-Nutzer](#6-installation).

> [!NOTE]
> Domain und Cloudflare API-Token können auf Anfrage von uns bereitgestellt werden. In diesem Fall entfallen die Schritte zur eigenen Domain-Registrierung und Token-Erstellung.

---

## 2. Absicherung der Proxmox-Node

> [!WARNING]
> Dieser Schritt ist durchzuführen, sofern die Proxmox-Node noch nicht gehärtet wurde.

Das Repository enthält das Skript `scripts/proxmox-harden.sh`, das die folgenden Punkte automatisiert:

- SSH-Passwort-Authentifizierung deaktivieren, nur noch Key-Login erlaubt
- Moderne Cipher-Suites und SSH-Session-Härtung
- Alle USB-Inputs deaktivieren (usb-storage, uas, usbhid)
- UEFI- und Secure-Boot-Status prüfen und reporten

### Voraussetzung: SSH-Key hinterlegen

> [!WARNING]
> Das Skript prüft, ob ein SSH Public Key in `/root/.ssh/authorized_keys` hinterlegt ist. Falls nicht, bricht es mit einer Anleitung ab. Ohne Key würde die Passwort-Deaktivierung den Remote-Zugriff dauerhaft sperren.

Falls noch kein Key hinterlegt ist, zunächst vom lokalen Rechner:

```bash
ssh-copy-id root@<PROXMOX-IP>
```

Danach den Key-Login in einem **neuen Terminal** testen (bestehende Session offen lassen!):

```bash
ssh -i <pfad-zum-private-key> root@<PROXMOX-IP>
```

### Skript ausführen

Das Skript kann direkt vom Proxmox-Host aus dem Repository geladen und ausgeführt werden, ein vorheriges Klonen ist nicht nötig:

```bash
curl -fsSL https://raw.githubusercontent.com/<TODO>/main/scripts/proxmox-harden.sh | sudo bash
```

> [!NOTE]
> Wer den Skriptinhalt vor der Ausführung prüfen möchte, kann ihn zunächst herunterladen:
>
> ```bash
> curl -fsSL <URL> -o proxmox-harden.sh
> less proxmox-harden.sh
> sudo bash proxmox-harden.sh
> ```

Das Skript gibt am Ende eine Zusammenfassung mit allen Warnungen aus. Anschließend:

1. SSH-Login in neuem Terminal erneut testen.
2. Neustart durchführen, die USB-Blacklist greift erst nach einem Reboot vollständig:
   ```bash
   reboot
   ```
3. Nach dem Neustart Secure Boot im Proxmox-UI kontrollieren:
   _Host → Summary → Boot Mode_

### Manuelle Maßnahmen (nicht scriptbar)

- **Updates:** Regelmäßig auf Updates prüfen und einspielen (`apt update && apt upgrade`).
- **UEFI-Passwort:** Muss im Mainboard-BIOS gesetzt werden, die Vorgehensweise ist herstellerspezifisch.

---

## 3. NixOS-ISO in Proxmox bereitstellen

1. In der Proxmox-Weboberfläche den gewünschten **Speicher** auswählen (z.B. `local`).
2. Auf **ISO Images → Download from URL** klicken.
3. Folgende URL eingeben:
   ```
   https://channels.nixos.org/nixos-26.11/latest-nixos-minimal-x86_64-linux.iso
   ```
4. Auf **Query URL** klicken, danach auf **Download**.
5. Warten, bis der Download abgeschlossen ist.

---

## 4. Virtuelle Maschine erstellen

### Grundkonfiguration

1. In Proxmox auf **Create VM** klicken und **Advanced Options** aktivieren.
2. **Name:** `apphost`
3. **OS – ISO Image:** Zuvor heruntergeladenes NixOS-Minimal-ISO auswählen.
4. **System:**
   - Machine: `q35`
   - BIOS: `OVMF`
   - EFI Storage: lokalen Speicher wählen (z.B. `local`)
   - **Haken bei „Pre-Enroll keys" entfernen**
   - TPM aktivieren, TPM Storage: `local`

### Datenträger

- Falls der Host eine SSD verwendet: Haken bei **SSD Emulation** setzen.
- **Größe:** Mindestens **50 GB**, empfohlen mehr.

### CPU

- Sockets: `1`
- Kerne: Anzahl der physischen Kerne des Hostsystems (abzüglich reservierter Kerne für andere Systeme).
- Typ: `host` (empfohlen, beste Performance). Alternativ: Standard belassen, das bedeutet schlechtere Performance bei minimalem Sicherheitsgewinn durch Security by Obscurity.
- **Nested Virtualisierung:** Wird in der Standardkonfiguration nicht benötigt und kann deaktiviert bleiben. Nur erforderlich, falls die optionalen Sandbox-Runtimes (Kata/gVisor) genutzt werden sollen. Hintergrund dazu siehe Projektdokumentation.

### Arbeitsspeicher

- **Mindestens 16 GB**, empfohlen **32 GB**.
- Auf den maximal vertretbaren Wert setzen.

### Netzwerk

Standardeinstellungen beibehalten. Auf **Finish** klicken.

### Datenplatte für Fotos, Dokumente und Dateien

Der Stack erwartet **zusätzlich zur Systemplatte** einen zweiten Datenträger, der nach `/mnt/media` gemountet wird. Dort liegen die eigentlichen Nutzdaten: Immich-Fotos, OpenCloud-Dateien und die Radicale-Kalender. `nixos/modules/media-disk.nix` mountet ihn fest über

```
/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1
```

Die Platte muss der VM deshalb **als `scsi1`** durchgereicht werden – entweder als weiterer virtueller Datenträger oder als durchgereichte physische Platte:

```bash
# Beispiel: physische USB-/SATA-Platte an die VM 100 durchreichen
qm set 100 -scsi1 /dev/disk/by-id/<deine-platte>,backup=0
```

Prüfen lässt sich der Name nach dem ersten Boot in der VM mit `ls -l /dev/disk/by-id/`. Weicht er ab, den Pfad in `nixos/modules/media-disk.nix` anpassen und `rebuild` ausführen.

> [!WARNING]
> Der Mount ist mit `nofail` konfiguriert, damit ein fehlender Datenträger den Host nicht am Booten hindert. Die Kehrseite: **fehlt die Platte, fällt es nicht sofort auf.** `apphost-media-dirs` überspringt sich dann stillschweigend, Docker legt `/mnt/media/*` als root-eigene Verzeichnisse auf der Systemplatte an, und Immich, OpenCloud und Radicale laufen in die „nobody"-Falle (Container starten in einer Crash-Schleife, weil ihnen die Ordner nicht gehören).
>
> Dafür gibt es jetzt den Alert `MediaDiskMissing`. Manuell prüfen:
>
> ```bash
> mountpoint /mnt/media && df -h /mnt/media
> ```
>
> Wurden bereits falsche Verzeichnisse auf der Systemplatte angelegt: Stack stoppen (`down`), dann **mit Schutzabfrage** aufräumen. Der Guard ist kein Zierrat – ohne ihn löscht derselbe Befehl bei eingehängter Platte sämtliche Fotos und Dokumente:
>
> ```bash
> down
> if mountpoint -q /mnt/media; then
>   echo "ABBRUCH: Platte ist eingehängt – hier steht nichts zum Aufräumen."
> else
>   sudo rm -rf /mnt/media/*
> fi
> # Platte einhängen (oder Host neu starten), dann:
> # restart statt start: Die Unit gilt nach dem Überspringen als gelaufen.
> sudo systemctl restart apphost-media-dirs
> up
> ```

---

## 5. Initiale NixOS-Konfiguration

### VM starten und IP ermitteln

1. Die VM `apphost` starten.
2. Auf den Reiter **Console** klicken.
3. IP-Adresse ermitteln:
   ```bash
   ip a s
   ```
   Die IP-Adresse ist magenta eingefärbt, es ist die erste Adresse beim Interface `ens18` (bzw. dem Interface, das nicht `lo` ist). Beispielausgabe:
   ```
   1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 ...
       inet 127.0.0.1/8 scope host lo
   2: ens18: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 ...
       link/ether bc:24:11:d1:34:dd brd ff:ff:ff:ff:ff:ff
       inet 192.168.99.145/24 brd 192.168.99.255 scope global dynamic noprefixroute ens18
          valid_lft 72378sec preferred_lft 61578sec
       inet6 fe80::be24:11ff:fed1:34dd/64 scope link
   ```
   In diesem Beispiel lautet die IP-Adresse `192.168.99.145`.
4. Temporäres Passwort setzen:
   ```bash
   passwd
   ```

> [!WARNING]
> Die Konsole verwendet ein **US-Tastaturlayout**: keine Umlaute, Z und Y sind vertauscht. Das Passwort darf einfach sein, es dient nur der initialen Verbindung und wird anschließend geändert.

### DNS und DHCP konfigurieren

1. Einen **Wildcard-A-Eintrag** in der eigenen Domain anlegen:
   - Name: `*`
   - Adresse: ermittelte IP des Servers
   - TTL: 2 Minuten
2. Im Router die IP-Adresse **statisch per DHCP** vergeben.

---

## 6. Installation

### Per SSH verbinden

```bash
ssh nixos@<IP-ADRESSE>
```

Der Prompt sollte lauten:

```
[nixos@nixos:~]$
```

### Repository klonen und Installation starten

1. Repository klonen:
   ```bash
   git clone https://github.com/LucaDev/LFM-Team-Blue.git
   ```
2. Installationsskript ausführen:
   ```bash
   sudo ./LFM-Team-Blue/apphost/nixos/install.sh
   ```

Das Skript partitioniert die Festplatte, installiert NixOS [[3]](#quelle-3), generiert die Secure-Boot-Schlüssel, installiert den Bootloader, fragt die `.env`-Werte ab (Domain, ACME E-Mail, Cloudflare-Token, Authelia-Zugangsdaten), generiert die restlichen Secrets (Ntfy) automatisch und startet das System anschließend neu. Die folgenden Unterabschnitte beschreiben die interaktiven Prompts in der Reihenfolge, in der sie tatsächlich erscheinen.

### Passwort für den Admin-Nutzer setzen

Als erstes fragt das Skript nach einem Passwort für den `apphost`-Nutzer (mit Bestätigung):

```
Passwort:
Passwort bestätigen:
```

> [!NOTE]
> Dieses Passwort ist **nicht** identisch mit dem in [Abschnitt 5](#5-initiale-nixos-konfiguration) per `passwd` gesetzten temporären Passwort des Live-ISO-Nutzers `nixos` – jenes wird mit der Installation obsolet, da die Festplatte komplett neu beschrieben wird. Das hier gesetzte Passwort wird ausschließlich für `sudo` als zweiter Faktor nach dem SSH-Key benötigt.

Direkt danach folgt die Sicherheitsabfrage vor der Partitionierung:

```
Bitte 'ja' eingeben um fortzufahren:
```

> [!WARNING]
> Ab hier werden **alle Daten auf der Zielfestplatte unwiderruflich gelöscht**. Nur mit `ja` bestätigen, wenn die richtige Festplatte ausgewählt ist.

### Optionale Festplattenverschlüsselung

Direkt danach fragt das Skript, ob die Root-Partition zusätzlich mit LUKS2 verschlüsselt werden soll:

```
Festplattenverschlüsselung aktivieren? [J/n]:
```

Standardmäßig ist die Verschlüsselung **an** (Antwort einfach mit Enter bestätigen); direkt im Anschluss wird eine Passphrase für die Formatierung festgelegt. Mit `n`/`nein` wird sie abgeschaltet.

Hintergrund: Ohne Verschlüsselung liegen alle Klartext-Zugangsdaten unverschlüsselt auf der Platte – `.env` (die Quelle des `secrets`-Alias), `secrets/radicale_password.txt` und `secrets/vaultwarden_admin_token.txt`. Wer die Platte oder das Proxmox-Disk-Image in die Hand bekommt, hat damit sämtliche Passwörter des Stacks.

> [!WARNING]
> Eine verschlüsselte Root-Partition muss bei **jedem** Boot mit dieser Passphrase über die Server-Konsole (z.B. die Proxmox-Konsole) entsperrt werden. Automatische Neustarts, etwa nach Kernel-Updates, bleiben dann so lange stehen, bis die Passphrase eingegeben wurde. Wer keinen regelmäßigen Konsolenzugriff hat, sollte die Verschlüsselung deaktiviert lassen.

Die Einstellung lässt sich auch ohne den interaktiven Dialog umschalten, indem `nixos/disk-encryption.nix` vor der Installation manuell auf `true`/`false` gesetzt wird. Ein nachträgliches Umschalten auf einem bereits installierten System ist nicht möglich, da dafür die Festplatte neu partitioniert werden muss.

### SSH-Key für den Admin-Nutzer

Direkt danach fragt das Skript nach einem **SSH Public Key**, der für den Login als `apphost`-Nutzer hinterlegt wird:

```
SSH Public Key:
```

> [!WARNING]
> Passwort-Login ist deaktiviert, der hier hinterlegte SSH-Key ist der einzige Anmeldeweg zum Server. Das zuvor gesetzte Passwort wird ausschließlich für `sudo` als zweiter Faktor benötigt.

Falls auf dem **lokalen Rechner** (nicht auf dem Server!) noch kein SSH-Schlüsselpaar existiert, zunächst dort eines erzeugen:

```bash
ssh-keygen -t ed25519
```

Die Standardpfade (`~/.ssh/id_ed25519` bzw. `~/.ssh/id_ed25519.pub` unter Windows mit dem gleichen Dateinamen in `C:\Users\<Nutzername>\.ssh`) können mit Enter übernommen werden, am besten mit Passphrase für eine weitere Schutzschicht.

Anschließend den Public Key (Endung: .pub) anzeigen und beim Prompt einfügen:

```bash
cat ~/.ssh/id_ed25519.pub

Beispielausgabe:
ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILjUx5YA3RwdM0xfXY7KMZb3N3BrK1tDyJ/qcQQvBWJE luca@Laptop-von-Luca.local
```

Der Key wird automatisch nach `nixos/ssh-key.nix` geschrieben und kann dort jederzeit nachträglich angepasst werden (z.B. um weitere Keys zu ergänzen). Änderungen an dieser Datei werden erst nach einem `rebuild` (siehe Aliase) wirksam.

Nach diesem Prompt partitioniert und formatiert das Skript die Festplatte, installiert NixOS und richtet Secure Boot sowie den Bootloader ein – ohne weitere Eingaben. Erst danach folgt die `.env`-Konfiguration:

### Cloudflare API-Token erstellen

#### Warum Cloudflare?

Für gültige TLS-Zertifikate (Let's Encrypt) wird die **ACME DNS-01-Challenge** [[7]](#quelle-7) verwendet. Bei dieser Methode beweist der Server den Besitz einer Domain, indem er einen temporären TXT-Eintrag in der DNS-Zone anlegt. Let's Encrypt prüft den Eintrag und stellt bei Erfolg das Zertifikat aus.

Der Vorteil: Der Server muss dafür nicht aus dem Internet erreichbar sein. Ports 80/443 können vollständig hinter dem Router verbleiben. Cloudflare dient hier ausschließlich als DNS-Anbieter, der diesen TXT-Eintrag setzen darf. Es fließen **keinerlei sensible Inhalte** an Cloudflare.

> [!NOTE]
> **Andere DNS-Anbieter sind ebenfalls möglich** (z.B. Hetzner DNS, Namecheap, Porkbun). Cloudflare wurde gewählt, weil es registrar-unabhängig ist: Die DNS-Verwaltung kann auf Cloudflare umgezogen werden, unabhängig davon, wo die Domain registriert ist. Alle von Traefik unterstützten Anbieter sind in der Traefik-Dokumentation zu den ACME-DNS-Providern gelistet [[9]](#quelle-9). Bei Verwendung eines anderen Anbieters muss `ACME_DNS_PROVIDER` in der `.env` entsprechend gesetzt und der passende API-Key-Variablenname verwendet werden.

#### Cloudflare API-Token generieren

Die folgenden Schritte orientieren sich an der offiziellen Cloudflare-Dokumentation zum Erstellen von API-Tokens [[8]](#quelle-8).

1. Unter **dash.cloudflare.com** einloggen.
2. Oben rechts auf das Profilbild klicken → **My Profile** → Reiter **API Tokens**.
3. **Create Token** klicken.
4. Die Vorlage **„Edit zone DNS"** auswählen und auf **Use template** klicken.
5. Unter **Zone Resources** einstellen:
   - _Include_ → _Specific zone_ → eigene Domain auswählen
6. Optional: unter **Client IP Address Filtering** die IP des Servers eintragen, um den Token auf diese IP zu beschränken.
7. **Continue to summary** → **Create Token**.
8. Den angezeigten Token **sofort kopieren**. Er wird nur einmal angezeigt.

> [!WARNING]
> Der Token benötigt ausschließlich die Berechtigung `Zone:DNS:Edit` für die jeweilige Zone. Keinen globalen API-Key verwenden, ein scoped Token minimiert den Schaden bei versehentlicher Exposition.

Der Token wird im nächsten Schritt als `CF_DNS_API_TOKEN` in die `.env`-Datei eingetragen.

#### Beispiel

![Beispielbild](docs/Cloudflare%20API%20Key.png)

#### Nachträglicher Wechsel: lokal → echte Domain mit Let's Encrypt

Der Cloudflare-Token ist optional. Ohne ihn läuft der Stack rein lokal: `apphost-local-ca.service` erzeugt eine eigene CA, Traefik liefert deren Zertifikat aus, und die OIDC-Backends vertrauen ihr über gemountete Zertifikatsdateien.

Trägt man später Domain und Token in die `.env` ein, holt Traefik beim nächsten Start echte Zertifikate. Damit dabei auch die **Server-zu-Server**-Aufrufe (OIDC-Token/Userinfo von Grafana und Immich gegen Authelia) weiter funktionieren, bekommt Grafana nicht mehr die lokale CA allein gemountet, sondern `ca-bundle.crt` — die System-CAs **plus** die lokale CA:

| Dienst | Variable | Verhalten |
| --- | --- | --- |
| Immich | `NODE_EXTRA_CA_CERTS` | **ergänzt** den Truststore |
| Grafana | `GF_AUTH_GENERIC_OAUTH_TLS_CLIENT_CA` | **ersetzt** den Truststore → braucht das Bundle |

Ohne das Bundle würde der Token-Call bei Grafana in dem Moment brechen, in dem Traefik ein Let's-Encrypt-Zertifikat ausliefert — Grafana würde dann nur noch der lokalen CA vertrauen. Das Bundle erzeugt `apphost-local-ca.service` bei jedem Boot neu, damit Aktualisierungen der System-CAs mitkommen.

Nach dem Eintragen von Domain und Token also:

```bash
sudo nixos-rebuild switch --flake path:/opt/monorepo#apphost   # Zertifikat + Bundle für die neue Domain
up-all                                                         # Container mit neuen Werten neu erzeugen
```

#### Zertifikat oder CA erneuern

Ohne echte Domain stellt `apphost-local-ca.service` CA und Server-Zertifikat **einmal** aus und lässt sie danach stehen, auch bei `rebuild`. Neu erzeugen geht auf zwei Wegen, beide rufen `scripts/renew-local-ca.sh` auf:

| Weg | Nur Server-Zertifikat | Komplett neue CA |
| --- | --- | --- |
| Browser: `https://ca.<domain>/renew/` (Authelia, zweiter Faktor) | Knopf „Server-Zertifikat neu ausstellen“ | Knopf „Neue CA erzeugen“ |
| Terminal | `ca-neu` | `ca-neu --ca` |

- **Nur Server-Zertifikat:** Geräte müssen nichts tun, die CA bleibt dieselbe. Das ist der Normalfall, z. B. wenn ein Browser das Zertifikat als abgelaufen meldet.
- **Neue CA:** Danach muss die CA auf **allen** Geräten neu importiert werden (Download auf `https://ca.<domain>`). Nur nötig, wenn der CA-Schlüssel kompromittiert ist.

Danach startet das Skript alle Container neu, die etwas aus `/var/lib/apphost-ca` einhängen (Einzeldatei-Mounts hängen am Inode, ohne Neustart sähen sie weiter die alte Datei). Der Knopf legt nur eine Datei an; die eigentliche Arbeit macht `apphost-local-ca-renew.service` auf dem Host (`nixos/modules/local-ca.nix`). Schlägt sie fehl, kommt eine Meldung über ntfy (`apphost-critical`).

### .env konfigurieren

Nach Abschluss der Installation (NixOS, Secure Boot, Bootloader) fragt das Skript noch die restlichen Werte für die `.env`-Datei ab:

```
Domain (z.B. example.com):
ACME E-Mail (Let's Encrypt):
Cloudflare API Token:
Authelia Admin-Nutzer [admin]:
Authelia Admin-E-Mail [<ACME E-Mail>]:
Authelia Admin-Passwort:
Authelia Admin-Passwort (bestätigen):
ntfy Admin-Passwort (leer = zufällig):
OpenCloud Admin-Passwort (leer = zufällig):
Grafana Admin-Passwort (leer = zufällig):
Radicale/Kalender-Passwort (DAVx5 am Handy) (leer = zufällig):
Vaultwarden /admin-Token (leer = zufällig):
```

> [!NOTE]
> **Für die Dienste, in die du dich selbst einloggst** (Authelia, ntfy, OpenCloud, Grafana, Radicale, Vaultwarden), kannst du direkt ein eigenes, merkbares Passwort vergeben – oder **Enter drücken für ein zufälliges** (empfehlenswert für alles, was du nicht am Handy tippst). Rein interne Secrets (DB, JWT, Collabora …) werden immer automatisch generiert. Alle Werte lassen sich jederzeit nachträglich in `/opt/monorepo/.env` ändern, siehe [Abschnitt 11](#11-passwörter-ändern).

Anschließend generiert das Skript die Secrets für Authelia und Ntfy und startet automatisch neu.

### Erneut per SSH verbinden

Alten SSH-Fingerprint entfernen und neu verbinden:

```bash
ssh-keygen -R <IP-ADRESSE>
ssh apphost@<IP-ADRESSE>
```

---

## 7. Secure Boot einrichten

Secure Boot wird über `sbctl` [[5]](#quelle-5) verwaltet, das mittels des NixOS-Moduls `lanzaboote` [[6]](#quelle-6) in die Konfiguration eingebunden ist.

1. Secure-Boot-Schlüssel eintragen:
   ```bash
   sudo sbctl enroll-keys --tpm-eventlog
   ```
2. System neu starten:
   ```bash
   sudo reboot now
   ```
3. Secure-Boot-Status prüfen:
   ```bash
   sudo sbctl status
   ```
   Die Ausgabe sollte wie folgt aussehen:
   ```
   Installed:  [OK] sbctl is installed
   Owner GUID: <...>
   Setup Mode: [OK] Disabled
   Secure Boot:[OK] Enabled
   Vendor Keys: tpm-eventlog
   ```

---

## 8. Stack starten

Das Installationsskript hat die `.env` bereits befüllt und alle Secrets generiert. Nach dem Neustart genügen drei Schritte.

### Stack erstmals starten

```bash
cd /opt/monorepo
up          # bzw. bash scripts/stack-up.sh
```

> [!IMPORTANT]
> Hier stand `cd /opt/monorepo/apphost && docker compose up -d`. Beides war
> falsch: das Verzeichnis `apphost/` stammt aus der Monorepo-Zeit und existiert
> nicht mehr (der Befehl bricht mit „No such file or directory“ ab), und
> `docker compose up -d` startet **alle** Container gleichzeitig. Beim Erststart
> schreiben Immich und OpenCloud dann zusammen auf die USB-Platte und
> haben Host und VM zum Absturz gebracht – genau dagegen ist
> `scripts/stack-up.sh` (Alias `up`) gebaut, das gestaffelt hochfährt.

### OIDC-Clients einrichten

`scripts/update-secrets-authelia.sh` (läuft automatisch im Installationsskript, siehe [Abschnitt 6](#6-installation)) richtet Authelia [[10]](#quelle-10) als zentralen SSO/OIDC-Provider ein. Danach sind noch ein paar Schritte nötig, damit die einzelnen Dienste die neuen Secrets übernehmen bzw. sich gegen Authelia registrieren:

1. **Authelia deployen** (nur nötig, wenn Authelia-Secrets isoliert neu generiert wurden, nicht beim ersten Start):

   ```bash
   docker compose up -d --force-recreate authelia
   ```

   > `--force-recreate`, weil Authelia seine Konfiguration nur beim Start
   > liest und `configuration.yml` als Einzeldatei eingehängt ist: ein
   > einfaches `up -d` sieht keine Änderung und lässt den Container laufen.

   > Hier stand `docker compose up -d authelia authelia-redis`. Einen Container
   > `authelia-redis` gibt es im Stack nicht – Authelia speichert seine Sitzungen
   > in SQLite (`storage.local` in `config/authelia/configuration.yml`). Der Befehl
   > wäre mit einem Fehler abgebrochen, ohne Authelia neu zu starten.

2. **Immich OIDC (manuell):** Der Immich-OIDC-Client kann nicht automatisch konfiguriert werden und muss einmalig in der Immich Admin-UI eingetragen werden (siehe Immich-Dokumentation zu OAuth [[11]](#quelle-11)):

   _Administration → Settings → OAuth_

   | Feld          | Wert                                      |
   | ------------- | ----------------------------------------- |
   | Issuer URL    | `https://${AUTHELIA_SUBDOMAIN}.${DOMAIN}` |
   | Client ID     | `immich`                                  |
   | Client Secret | siehe unten                               |
   | Scope         | `openid email profile`                    |
   | Token Endpoint Auth Method | `client_secret_basic`        |

   ```bash
   # Client Secret anzeigen:
   grep AUTHELIA_OIDC_IMMICH_SECRET secrets/oidc-immich.env
   ```

   > Immich schlägt `client_secret_post` vor. Authelia erwartet für den Client
   > `immich` aber `client_secret_basic` (kein `token_endpoint_auth_method` in
   > `config/authelia/configuration.yml`, also Authelias Standard). Bleibt das
   > Feld auf `client_secret_post`, scheitert der Login nach dem Authelia-Schritt
   > mit `invalid_client`.

3. **Grafana und Vaultwarden neu starten**, damit sie die (neu generierten) OIDC-Secrets übernehmen:

   ```bash
   docker compose up -d grafana vaultwarden
   ```

4. **OpenCloud** meldet über Authelia an, eine eigene Anmeldeseite gibt es nicht mehr. Die vier Clients (Web, Desktop, Android, iOS) sind öffentliche Clients ohne Secret und stehen fest in `config/authelia/configuration.yml`, es ist also nichts einzutragen. Die Rolle kommt aus der Authelia-Gruppe (`config/opencloud/proxy.yaml`): `admins` wird Admin, `users` normaler Nutzer. Wer keine der beiden Gruppen hat, kommt nicht hinein. Konten legt OpenCloud beim ersten Login selbst an. Heißt ein Authelia-Nutzer so wie ein schon bestehendes OpenCloud-Konto (der Standard-Admin heißt bei beiden `admin`), landet er in diesem Konto und behält seine Dateien. Desktop- und Handy-Apps müssen nach der Umstellung einmal neu angemeldet werden.

   ```bash
   docker compose up -d --force-recreate authelia opencloud collaboration
   ```

   **Wie lange die Apps angemeldet bleiben:** 30 Tage, und jede Nutzung verlängert das (`lifespans.custom.opencloud` in `config/authelia/configuration.yml`). Authelias Standard wären 90 Minuten. Probleme dabei stehen unter [Wenn der OpenCloud-Login klemmt](#wenn-der-opencloud-login-klemmt).

> [!NOTE]
> **Passwörter ändern:** Nach Änderungen an Passwörtern in der `.env` müssen die Secrets neu generiert und der Stack neu gestartet werden. Details siehe [Abschnitt 11](#11-passwörter-ändern).

### Wenn der OpenCloud-Login klemmt

**Am Handy geht gar keine Anmeldung mehr, am PC schon (auch der Handy-Browser hängt):** Dann hat Authelia vermutlich die IP des Handys gesperrt. Die Android-App von OpenCloud verwirft ein abgelaufenes Refresh-Token nicht, sondern versucht es mehrmals pro Sekunde erneut, bis Authelias Rate-Limit greift. Die Sperre gilt für das ganze Gerät, nicht nur für die App. Seit die Tokens 30 Tage gelten, sollte das nur noch nach langer Pause vorkommen. Prüfen:

```bash
docker logs authelia --since 2h 2>&1 | grep -E 'Rate Limit|Refresh Token expired' | tail -5
```

Beheben, in dieser Reihenfolge (sonst sperrt die App das Handy sofort wieder):

1. Am Handy die OpenCloud-App beenden erzwingen und unter _Speicher_ ihre Daten löschen.
2. `docker restart authelia` – die Sperre liegt nur im Arbeitsspeicher. Oder etwa 10 Minuten warten.
3. Erst im Handy-Browser anmelden, dann das Konto in der App neu einrichten.

**„Not logged in“ nach erfolgreicher Anmeldung bei Authelia, oder `LDAP Result Code 49` im OpenCloud-Log:** Die internen Dienstkonten von OpenCloud passen nicht mehr zu ihrer Nutzerdatenbank `idm.boltdb`. Die Datenbank beiseitelegen, OpenCloud legt sie beim Start neu an:

```bash
docker stop collaboration opencloud
sudo mv /mnt/media/opencloud/idm/idm.boltdb /mnt/media/opencloud/idm/idm.boltdb.bak-$(date +%F)
docker start opencloud && sleep 60 && docker start collaboration
```

`admin` entsteht mit derselben internen ID neu und behält seine Dateien. **Weitere** Konten entstehen beim nächsten Login ebenfalls neu, sind aber nicht automatisch mit ihren alten Dateien verbunden. Deshalb die `.bak`-Datei aufheben, bis alles geprüft ist.

### Zweiter Faktor für die Admin-Oberflächen

Diese Adressen stehen in `config/authelia/configuration.yml` auf `two_factor` – wer dort hineinkommt, sieht bzw. verändert die komplette Infrastruktur oder verwaltet Konten:

| Adresse | Was dahinter liegt |
| --- | --- |
| `traefik.<domain>` | Reverse-Proxy-Dashboard |
| `prometheus.<domain>` | Metriken und Query-API |
| `alertmanager.<domain>` | Alarme, Silences |
| `vault.<domain>/admin` | Vaultwarden-Adminpanel (Konten, Einladungen, 2FA anderer Nutzer) |
| `bichon.<domain>` | Mail-Archiv – die gesamte Korrespondenz im Volltext, auch die „Passwort zurücksetzen“-Mails aller anderen Dienste |
| `vault.<domain>` (Anmeldung) | Vaultwarden-Tresor – Anmeldung nur noch über Authelia (OIDC), siehe [unten](#vaultwarden-anmeldung-über-authelia) |
| `backup.<domain>/download/dateien.zip` | Alle Nutzdateien als ZIP, siehe [Kapitel 15](#alle-dateien-als-zip-herunterladen) |
| `ca.<domain>/renew/` | Zertifikat bzw. CA neu erzeugen, siehe [unten](#zertifikat-oder-ca-erneuern) |

Alle übrigen Dienste bleiben bei `one_factor`.

Beim **ersten** Aufruf einer dieser Adressen verlangt Authelia deshalb einen zweiten Faktor (TOTP-App oder WebAuthn/Passkey). Dafür gibt es drei Wege.

**1. TOTP direkt im Terminal (am schnellsten, ohne Mail):**

```bash
secrets              # zeigt den TOTP-QR-Code für AUTHELIA_ADMIN_USER (legt ihn beim ersten Mal an)
secrets --totp-neu   # vorhandenes TOTP ersetzen (z. B. neues Handy)
```

`secrets` legt das TOTP-Gerät beim ersten Aufruf direkt in Authelias Datenbank an und zeigt danach bei jedem Aufruf denselben QR-Code im Terminal, dazu das Geheimnis zur manuellen Eingabe. QR-Code mit der Authenticator-App scannen – fertig. Die Ausgabe enthält das Geheimnis im Klartext, also danach `clear`. `qrencode` ist dafür in der NixOS-Konfiguration installiert.

**2. Im Portal mit Einmalcode per Mail:** Dafür in der `.env` den Mailversand eintragen, z. B.

```bash
AUTHELIA_SMTP_ADDRESS=submissions://smtp.example.de:465   # oder submission://…:587 (STARTTLS)
AUTHELIA_SMTP_USERNAME=noreply@example.de
AUTHELIA_SMTP_PASSWORD='…'
```

und danach `regen-secrets` sowie `docker compose up -d --force-recreate authelia`. Die Adresse braucht das Schema (`submissions://` bzw. `submission://`), sonst nimmt Authelia Port 25. Der Code geht an die `email` des Nutzers (beim Admin `AUTHELIA_ADMIN_EMAIL`). Kommt nichts an: `docker logs authelia 2>&1 | grep -i -E 'smtp|notif'`. Authelia startet auch bei falschen SMTP-Daten, damit der Login vor den übrigen Diensten nicht ausfällt.

**3. Im Portal ohne Mail (z. B. für Passkeys):** Ist kein SMTP eingetragen, schreibt Authelia die Nachricht in eine Datei im Container. `secrets` zeigt den Einmalcode daraus an:

```
▶ Authelia – Zweiter Faktor (TOTP/WebAuthn)
  Einmalcode (Portal)      ABCD1234   (angefordert 2026-12-20 12:00:00)
  -> nur für 'Register device' im Portal (z. B. Passkey). Kurzlebig, einmalig.
```

Reihenfolge: geschützte Adresse aufrufen, im Portal **Register device** klicken, `secrets` ausführen und den Code eingeben. Danach den QR-Code im Browser scannen. Den Link in der Nachricht **nicht** öffnen – der widerruft den Code.

> [!NOTE]
> Ohne diesen Schritt bleibt man vor einer Aufforderung stehen, die sich nicht erfüllen lässt. Wer keinen zweiten Faktor möchte, setzt die betroffenen Regeln in `config/authelia/configuration.yml` zurück auf `policy: one_factor` und startet Authelia neu (`docker compose up -d --force-recreate authelia`).

### Vaultwarden: Anmeldung über Authelia

Vaultwarden meldet über Authelia an (OIDC, Client `vaultwarden`, `two_factor`) und lässt **keinen** Login mehr nur mit E-Mail und Master-Passwort zu (`SSO_ONLY`). Damit ist der zweite Faktor für jedes Konto Pflicht, auch für die Apps. Das **Master-Passwort bleibt**: Es entschlüsselt den Tresor im Client, Authelia ersetzt nur die Anmeldung am Server.

**So meldest du dich an:** In der Web-Oberfläche, der Browser-Erweiterung oder der App als Server `https://vault.<domain>` eintragen, dann **„Mit Single Sign-on anmelden“** (bzw. „Enterprise single sign-on“) wählen. Fragt der Client nach einer SSO-Kennung oder Organisation, irgendeinen Wert eintragen (z. B. `apphost`), Vaultwarden prüft ihn nicht. Es öffnet sich Authelia (Passwort, dann TOTP oder Passkey), danach das Master-Passwort. Entsperren eines bereits angemeldeten Clients geht weiter nur mit Master-Passwort, PIN oder Biometrie.

**Bestehende Konten** werden beim ersten SSO-Login über die **E-Mail-Adresse** verknüpft. Sie muss in `secrets/authelia_users.yml` genau dieselbe sein wie die des Vaultwarden-Kontos (für den Admin: `AUTHELIA_ADMIN_EMAIL` in der `.env`). Passt sie nicht, legt Vaultwarden einen **neuen, leeren** Tresor an, statt den alten zu öffnen. Dann den leeren Tresor im `/admin`-Panel löschen, die Adresse angleichen und erneut anmelden.

**Neue Konten:** Wer einen Authelia-Nutzer hat, legt sich beim ersten SSO-Login selbst einen Tresor an. Neue Nutzer entstehen also nur über `secrets/authelia_users.yml`, nicht mehr über das `/admin`-Panel.

**Bereits angemeldete Apps** bleiben angemeldet, bis ihre Sitzung abläuft (7 Tage ohne Nutzung). Spätestens dann führt die nächste Anmeldung über Authelia. Wer sofort umstellen will: im `/admin`-Panel unter _Users_ → _Deauthorize sessions_.

**Notzugang:** Das `/admin`-Panel (Token aus `secrets/vaultwarden_admin_token.txt`) hängt nicht an SSO. Fällt Authelia aus, lässt sich `SSO_ONLY` in `compose/tools/vaultwarden.yml` vorübergehend auf `"false"` setzen und `docker compose up -d vaultwarden` ausführen. Dann geht der Login mit E-Mail und Master-Passwort wieder.

### Kalender (Radicale) & Vorratsverwaltung (Grocy)

**Radicale (CalDAV/CardDAV)** läuft mit eigener Basic-Auth – bewusst **nicht** hinter Authelia, weil DAVx5 kein Browser-SSO macht. Zugangsdaten anzeigen:

```bash
secrets                             # zeigt Nutzer + Passwort
cat secrets/radicale_password.txt   # nur das Passwort (für DAVx5)
```

Standard-Nutzer ist `admin`. Am Handy per **DAVx5** einbinden (Basis-URL `https://cal.${DOMAIN}`, Nutzer `admin`, Passwort s. o.); die Kalender/Kontakte erscheinen dann in der nativen Samsung-Kalender-App (inkl. Widget). Passwort neu setzen: `RADICALE_USER` in `.env`, dann `regen-secrets`.

**Vorhandenen Samsung-Kalender übernehmen:**

1. Am Handy [Fossify Calendar](https://f-droid.org/packages/org.fossify.calendar/) aus F-Droid installieren und den Kalenderzugriff erlauben. In den Einstellungen **CalDAV-Synchronisierung** einschalten und den bisherigen Samsung-Kalender auswählen (gemeint sind damit alle Kalender, die schon auf dem Handy liegen). Danach **Termine als ics-Datei exportieren** und dabei **Auch vergangene Termine exportieren** anhaken.
2. Im Browser `https://cal.${DOMAIN}` öffnen, anmelden, auf das Hochladen-Symbol klicken und die `.ics`-Datei wählen. Daraus entsteht ein neuer Kalender.
3. In DAVx5 die Kalenderliste aktualisieren und den neuen Kalender zum Synchronisieren anhaken.
4. In der Samsung-Kalender-App den neuen Kalender beim Anlegen von Terminen als Standard wählen, sonst landen neue Termine weiter im alten. Den alten erst nur ausblenden und erst löschen, wenn alles da ist (besonders Serientermine und Geburtstage prüfen).

**Wenn die Übernahme scheitert:**

- **„Recurrence must include FREQ rule“ beim Export:** Der Fehler kommt von der App [Calendar Import-Export](https://github.com/SufficientlySecure/calendar-import-export/issues/76), vermutlich wegen eines Serientermins mit unvollständiger Wiederholungsregel. Stattdessen mit Fossify Calendar exportieren (Schritt 1).
- **Radicale lehnt das Hochladen ab (400 Bad Request):** Den Grund nennt `docker logs radicale --since 5m`. Steht dort `'20240101' is not a valid DATE-TIME` (oder ein anderes Datum), enthält die Datei ein reines Datum, das nicht als solches gekennzeichnet ist (`VALUE=DATE` fehlt). Dieses PowerShell-Skript ergänzt die Kennzeichnung überall und schreibt eine zweite Datei mit `-neu`, das Original bleibt unverändert. Pfad in der ersten Zeile anpassen, dann die neue Datei hochladen:

  ```powershell
  $f = "$HOME\Downloads\termine.ics"
  $t = [IO.File]::ReadAllText($f)
  $t = $t -replace '(?m)^(EXDATE|RDATE|RECURRENCE-ID|DTSTART|DTEND)(?:;TZID=[^:;\r\n]+)?:(\d{8}(?:,\d{8})*)(?=\r?$)', '$1;VALUE=DATE:$2'
  [IO.File]::WriteAllText($f.Replace('.ics','-neu.ics'), $t)
  ```

  Nachteil: Einzelne gelöschte Termine einer Serie **mit Uhrzeit** können wieder auftauchen, weil die Ausnahme danach nur noch ein Datum ohne Uhrzeit ist. Nach dem Hochladen also die Serientermine durchsehen.

**Grocy (Vorratsverwaltung)** ist bewusst reduziert auf **Bestand** (inkl. Standorten Kühlschrank/Regal/Keller), **Verbrauchen/Kaufen**, **Einkaufsliste** und **Barcode-Scanner**. Nicht benötigte Module (Rezepte, Speiseplan, Hausarbeiten, Aufgaben, Batterien, Geräte, Kalender) sind **declarativ** über `config/grocy/config.php` abgeschaltet – die Datei wird read-only nach `/config/data/config.php` gemountet und von Grocy als Override vor `config-dist.php` geladen. Module (de)aktivieren = `FEATURE_FLAG_*` dort anpassen, dann:

```bash
docker compose up -d --force-recreate grocy
```

Produkte gruppieren (z. B. verschiedene Tomatensoßen) – kein Flag nötig, eingebaut:

- **Produktgruppen** (Stammdaten) – reine Kategorie/Sortierung.
- **Eltern-/Kind-Produkte** – „egal welche Sorte zählt als ein Bestand" mit kumuliertem Mindestbestand.

**Barcode-Scanner (Kamera):** Der Scanner im Browser braucht die Kamera. Die übliche `security-headers`-Middleware sperrt sie (`Permissions-Policy: camera=()`), deshalb läuft Grocy über eine eigene Kette `grocy-chain` mit `grocy-headers` (identisch, nur `camera=(self)`, `config/traefik/dynamic/middlewares.yml`). Der Browser fragt dann beim ersten Scan nach der Kamera. Wer an `security-headers` etwas ändert, ändert `grocy-headers` mit.

**Login:** Grocy nutzt echtes Single-Sign-on über Authelia (Reverse-Proxy-Auth, `config/grocy/config.php`) – **kein zweiter Login**. Der Authelia-Login (dein custom Passwort) ist die einzige Anmeldung; der übermittelte Nutzername (i. d. R. `admin`) wird auf den gleichnamigen Grocy-Nutzer abgebildet. Damit das sicher ist, entfernt die `authelia-chain` client-gesetzte `Remote-User`-Header, bevor Authelia den authentifizierten Wert setzt (`config/traefik/dynamic/middlewares.yml`).


### Trainingstagebuch (Lyftr)

[Lyftr](https://github.com/Cawlumm/lyftr) protokolliert Krafttraining Satz für Satz mit Gewicht und Wiederholungen (Bibliothek mit über 800 Übungen), zeigt pro Übung Bestwerte und den Gewichtsverlauf und hat einen **Gym Mode** mit Pausentimer nach jedem Satz. Dazu kommen Ernährung und Körpergewicht. Erreichbar unter `https://lyftr.${DOMAIN}` (Subdomain über `LYFTR_SUBDOMAIN`). Lyftr ist noch **Beta**; das Image ist auf eine feste Version gepinnt.

**Erste Anmeldung:**

1. `https://lyftr.${DOMAIN}` aufrufen, bei Authelia anmelden.
2. In Lyftr **Create account** wählen und ein Konto anlegen (E-Mail und Passwort sind nur für Lyftr; sie werden auch in der Android-App gebraucht). Das erste Konto übernimmt die Instanz (`REGISTRATION=first-user`), jedes weitere wird abgewiesen.
3. Danach Registrierung ganz schließen: in der `.env` `LYFTR_REGISTRATION=closed` setzen und `up` ausführen.

Das `JWT_SECRET`, mit dem Lyftr Anmeldungen signiert, erzeugt `up` beim ersten Start automatisch in `secrets/lyftr.env` (`scripts/update-secrets-lyftr.sh`).

**Zwei Anmeldungen, und warum:** Die Oberfläche steht hinter Authelia, die API (`/api/`) nicht. Die Android-App schickt nur ein Lyftr-Token und kann kein Browser-SSO – hinter Authelia käme sie nie durch (dasselbe Muster wie bei Vaultwarden). Die API schützt sich mit dem eigenen Lyftr-Login und einem Limit pro Client-IP auf den Anmelde-Routen; Traefik reicht ihr dafür die echte Client-Adresse durch (`TRUSTED_PROXIES` = Traefik). Nur das **Anlegen von Konten** (`/api/v1/auth/register`) bleibt hinter Authelia, damit niemand von außen ein Konto registrieren kann.

**Android-App:** APK von der [Release-Seite](https://github.com/Cawlumm/lyftr/releases) installieren und als Server `https://lyftr.${DOMAIN}` eintragen. Mit der lokalen CA statt Let's Encrypt muss das CA-Zertifikat auf dem Handy installiert sein (Download unter `https://ca.${DOMAIN}`). Eine iOS-App gibt es noch nicht; im Browser auf dem iPhone funktioniert die Web-App.

**Schlafen:** Lyftr schläft wie Immich und Jellyfin, solange es niemand benutzt (Gruppe `lyftr`, 30 Minuten, siehe [Kapitel 16](#16-schlafende-dienste-sablier)). Die Go-API ist in wenigen Sekunden wach. Im Gym Mode speichert jeder Satz sofort, das hält Lyftr während des Trainings wach.

**Daten und Backup:** Alles liegt in einer SQLite-Datei (`lyftr.db` im Volume `apphost_lyftr_data`). `backup-db` sichert sie jede Nacht mit, das Volume selbst geht ins Medien-Backup. Zurückspielen: `restore-db lyftr`. Zusätzlich kann man in Lyftr unter **Settings > Import & export** alles als JSON oder die Trainings als CSV exportieren.

Passwort vergessen (es gibt keinen Reset per Mail):

```bash
docker compose exec lyftr ./lyftr-api reset-password du@example.com
```

Lange Importe brechen nicht mehr am Proxy ab: Traefik hat keinen Schreib-Timeout mehr (`writeTimeout: "0s"` in `config/traefik/traefik.template.yml`, siehe [Timeouts am Reverse Proxy](#timeouts-am-reverse-proxy)). Gegen langsame Clients schützen weiter `readTimeout` (30 s) und `idleTimeout` (120 s).

---

## 9. AIDE initialisieren

AIDE (Advanced Intrusion Detection Environment) [[12]](#quelle-12) überwacht die Integrität des Dateisystems und erkennt unbefugte Änderungen.

Die Referenzdatenbank wird **automatisch** angelegt: Der systemd-Service `aide-check` legt beim ersten Lauf die Baseline an und prüft ab dem zweiten Lauf gegen sie. Wer nicht bis zum nächsten Timer warten will, stößt ihn direkt an:

```bash
sudo systemctl start aide-check
journalctl -u aide-check -n 50 --no-pager
```

Die laufende Überwachung im Betrieb ist in [Abschnitt 12](#12-aide-integritätsprüfung) beschrieben.

---

# Teil 2 – Betrieb und Wartung

Für häufige Verwaltungsaufgaben sind Shell-Aliase definiert, die nach dem Login als `apphost` direkt verfügbar sind.

## 10. Verwaltungs-Aliase

### NixOS-System aktualisieren

| Alias          | Beschreibung                                                                                                                                                   |
| -------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `pull`         | Holt Repo-Updates (`git pull` in `/opt/monorepo`).                                                                                                            |
| `update`       | `pull`, danach Flake-Inputs aktualisieren **und** sofort rebuilden. Bleibt in der NixOS-Version aus `flake.nix`, siehe [Versionswechsel](#von-nixos-2605-auf-2611-wechseln). |
| `rebuild`      | System neu bauen und **sofort** aktivieren, ohne Flake-Inputs zu aktualisieren. Nützlich nach Änderungen an Konfigurationsdateien.                             |
| `rebuild-boot` | System neu bauen, Aktivierung erst **beim nächsten Neustart**. Sinnvoll, wenn Kernel-Updates ein Reboot erfordern, ohne den laufenden Betrieb zu unterbrechen. |
| `gc`           | Nix-Store aufräumen: löscht Generationen älter als 30 Tage und optimiert den Store (Deduplizierung via Hard-Links).                                            |

> [!WARNING]
> `update` und `rebuild` aktivieren die neue Konfiguration sofort (_switch_). Falls etwas schiefgeht, kann beim nächsten Reboot über das Boot-Menü eine ältere Generation ausgewählt werden (max. 10 Generationen werden vorgehalten).

### Von NixOS 26.05 auf 26.11 wechseln

NixOS 26.05 bekommt nur bis zum 31.12.2026 Sicherheitsupdates ([Ankündigung](https://nixos.org/blog/announcements/2026/nixos-2611/)). Welche Version läuft, steht in `flake.nix`. `update` bleibt innerhalb dieser Version, und RenovateBot meldet den Wechsel nicht.

Geprüft am 29.12.2026: Das komplette System baut mit 26.11, und eine einfache Test-VM mit denselben Versionen startet mit eingeschaltetem Secure Boot. Nicht geprüft ist der Start auf der echten VM mit ihrer verschlüsselten Platte.

| | 26.05 | 26.11 |
| --- | --- | --- |
| Kernel | 6.18.38 | 6.18.71 |
| systemd | 260.2 | 262.2 |
| Docker | 29.6.1 | 29.10.2 |
| fail2ban | 1.1.0 | 1.1.1 |
| OpenSSH | 10.3p1 | 10.6p2 |

Die linke Spalte ist der Stand aus dem Repo. Lief auf dem Server zwischendurch `update`, ist er dort neuer.

Während des Upgrades nur die Befehle aus diesem Abschnitt benutzen, **nicht `update`**: Der Alias holt ungeprüfte neuere Stände und aktiviert sie sofort.

#### 1. Vorbereiten (alles läuft weiter)

Bereitlegen: die **LUKS-Passphrase** und den Zugang zur Proxmox-Konsole der VM. Die Platte wird bei jedem Start mit der Passphrase entsperrt. Das TPM ist daran nicht beteiligt.

In der VM:

```bash
nixos-version                     # 26.05…
sudo nixos-rebuild list-generations | head -5   # Nummer der aktuellen Generation notieren
sudo sbctl status                 # Secure Boot: Enabled
df -h / /boot                     # / mindestens 15 GB frei, /boot mindestens 100 MB
cd /opt/monorepo && sudo git status --short
```

Zeigt `git status` die Zeile ` M flake.lock`, stammt sie von einem früheren `update` und würde `pull` blockieren. Dann erst sichern und verwerfen:

```bash
cp flake.lock ~/flake.lock-26.05 && sudo git restore flake.lock
```

Danach das neue System holen und nur bauen. Am laufenden Server ändert das noch nichts:

```bash
pull
cd /tmp && sudo nixos-rebuild build --flake path:/opt/monorepo#apphost
```

#### 2. Sichern

Ein Proxmox-**Snapshot** geht bei dieser VM nicht: Die durchgereichte USB-Platte an `scsi1` unterstützt keine Snapshots. Es braucht ein **Backup** (vzdump), und die USB-Platte muss davon ausgenommen sein, sonst sichert Proxmox die vollen 4 TB mit.

Auf dem Proxmox-Host:

```bash
qm config 100 | tee /root/vm100-vor-26.11.txt | grep scsi1
```

Fehlt in der Zeile `backup=0`, ergänzen und die Notiz neu schreiben (wirkt sofort, ohne Neustart):

```bash
qm set 100 -scsi1 "$(qm config 100 | sed -n 's/^scsi1: //p'),backup=0"
qm config 100 | tee /root/vm100-vor-26.11.txt | grep scsi1
```

In der VM Dumps ziehen und den Stack anhalten, damit im Backup keine Datenbank mitten im Schreiben steckt:

```bash
backup-db && down
```

Auf dem Host sichern. `<storage>` ist der Speicher aus [Kapitel 15](#15-proxmox-backups-einrichten):

```bash
vzdump 100 --storage <storage> --mode snapshot --compress zstd --protected 1 --notes-template 'vor NixOS 26.11'
```

In der Ausgabe müssen `include disk 'scsi0'`, `'efidisk0'` (Secure-Boot-Schlüssel der VM) und `'tpmstate0'` stehen, dazu `exclude disk 'scsi1'` und am Ende `Backup job finished successfully`. Erst dann weitermachen. `--mode snapshot` meint hier nur, dass die VM weiterläuft.

`/mnt/media` fasst das Upgrade nicht an. Ist das letzte Backup laut `backup-status` alt, vorher trotzdem die Wechselplatte anstecken und `backup-now` ausführen.

#### 3. Einspielen

```bash
rebuild-boot
sudo rm /tmp/result               # Verweis vom Probebau, würde sonst Speicher belegen
sudo reboot
```

`rebuild-boot` statt `rebuild`: Kernel, systemd und Docker wechseln so in einem sauberen Neustart und nicht im laufenden Betrieb. In der Proxmox-Konsole die Passphrase eingeben.

#### 4. Prüfen, dann den Stack starten

```bash
nixos-version                             # 26.11…
sudo sbctl status                         # Secure Boot: Enabled
systemctl --failed                        # leer
mountpoint /mnt/media
sudo fail2ban-client status sshd          # Jail läuft
sudo nft list chain inet filter input | head -4   # policy drop
sudo journalctl --disk-usage
```

Passt alles, `up` ausführen und eine Anmeldung über Authelia testen. Den Stack erst jetzt zu starten hält den Rückweg über das VM-Backup sauber.

#### Rückweg

| Was klemmt | Was hilft |
| --- | --- |
| 26.11 startet, aber etwas funktioniert nicht | Alte Generation, siehe unten |
| 26.11 startet nicht oder nimmt die Passphrase nicht an | VM in Proxmox neu starten, im Boot-Menü (5 Sekunden, Pfeiltaste drücken) die notierte 26.05-Generation wählen, Passphrase eingeben, dann alte Generation festschreiben |
| Firmware meldet „Access Denied“ oder „Security Violation“ | Beim Start `Esc`, _Device Manager → Secure Boot Configuration_, Haken bei _Attempt Secure Boot_ entfernen. Die Passphrase gilt weiter. Nach der Reparatur wieder einschalten |
| Auch die alte Generation startet nicht oder die Platte lässt sich gar nicht entsperren | VM-Backup zurückspielen, siehe unten |

**Alte Generation festschreiben** (in der VM, nachdem sie über das Boot-Menü gestartet ist):

```bash
sudo nix-env -p /nix/var/nix/profiles/system --switch-generation <nummer>
sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot
cd /opt/monorepo && sudo git checkout fa4d724 -- flake.nix flake.lock nixos/configuration.nix
up
```

`<nummer>` ist die notierte 26.05-Generation. Der `git checkout` sorgt dafür, dass ein späteres `rebuild` nicht wieder 26.11 baut. Vor dem nächsten `pull`: `sudo git restore --staged --worktree flake.nix flake.lock nixos/configuration.nix`.

**VM-Backup zurückspielen** (auf dem Proxmox-Host). Das ersetzt die Systemplatte samt Datenbanken durch den Stand des Backups, `/mnt/media` bleibt unberührt:

```bash
qm stop 100
pvesm list <storage> --vmid 100           # Namen des Backups ablesen
qmrestore <backup> 100 --force
qm set 100 -scsi1 "$(sed -n 's/^scsi1: //p' /root/vm100-vor-26.11.txt)"
qm start 100
```

Die `qm set`-Zeile ist nötig, weil Proxmox Platten mit `backup=0` beim Zurückspielen aus der Konfiguration nimmt. Ohne sie fehlt `/mnt/media`. Das Repo steht danach ebenfalls wieder auf dem alten Stand.

**Fristen:** Die wöchentliche Aufräumaktion löscht Generationen, die älter als 30 Tage sind. Bis dahin sollte klar sein, dass 26.11 läuft. Das geschützte VM-Backup danach in Proxmox von Hand löschen.

### Docker-Stack verwalten

| Alias           | Beschreibung                                                        |
| --------------- | ------------------------------------------------------------------- |
| `up`            | Stack **gestaffelt** starten: erzeugt fehlende Secrets und fährt die USB-/RAM-schweren Dienste nacheinander hoch (`scripts/stack-up.sh`). Schlafende Dienste (Immich, Jellyfin, Grafana, Lyftr) werden nur angelegt, siehe [Kapitel 16](#16-schlafende-dienste-sablier) |
| `up-all`        | Alle Container **auf einmal** starten – erzeugt vorher ebenfalls fehlende Secrets (`scripts/ensure-secrets.sh`), dann `docker compose up -d`. Notnagel |
| `down`          | Alle Container stoppen                                              |
| `logs`          | Log-Stream aller Container (`docker compose logs -f`)               |
| `status`        | Docker-Daemon-Status und laufende Container (`docker ps`)           |
| `secrets`       | Alle Passwörter/Tokens (aus `.env` + `secrets/`) an einem Ort anzeigen – inklusive Authelia-TOTP-QR-Code (`secrets --totp-neu` erzeugt ihn neu) |
| `regen-secrets` | Alle Secrets neu generieren (nach Passwortänderungen in der `.env`) |
| `ntfy`          | Alle ntfy-Themen mit Zweck, Priorität und Adresse auflisten (aus `config/ntfy/topics.conf`), siehe [unten](#push-benachrichtigungen-ntfy) |
| `ca`            | Lokales CA-Zertifikat ausgeben (zum Import in Browser/Handy)         |
| `ca-neu`        | Server-Zertifikat neu ausstellen; `ca-neu --ca` = komplett neue CA  |
| `backup-db`     | Anwendungskonsistente Datenbank-Dumps nach `/var/backups/apphost` ziehen und das Bichon-Mailarchiv kopieren (läuft sonst täglich 02:30) |
| `help`          | Übersicht aller Verwaltungsbefehle                                  |

### Backup auf die Wechselplatte

| Alias           | Beschreibung                                                        |
| --------------- | ------------------------------------------------------------------- |
| `backup-setup`  | **Einmalig** nach der Installation: fragt die PBS-Zugangsdaten ab, legt den Verschlüsselungsschlüssel an (**ausdrucken!**) und prüft anschließend die ganze Kette |
| `backup-check`  | Nur prüfen – läuft alles? Jederzeit gefahrlos aufrufbar             |
| `backup-now`    | Sofort sichern, statt auf den 10-Minuten-Timer zu warten. Steckt keine Platte, passiert nichts. Gleichbedeutend mit dem Knopf auf `https://backup.<domain>` |
| `backup-status` | Wann zuletzt gesichert, auf welche Platte, wie lange es lief        |
| `restore-db`    | Datenbanken aus den Dumps zurückspielen (`--list` zeigt die vorhandenen an), das Mailarchiv mit `restore-db bichon`, alles aus dem ZIP-Download mit `restore-db --zip <ordner>` |

Einzelheiten zur Einrichtung stehen in [`proxmox/README.md`](proxmox/README.md).

Nach dem Mergen eines RenovateBot-PRs genügt `up`, um die aktualisierten Images zu ziehen und die Container neu zu starten.

> [!NOTE]
> `up` ist bewusst gestaffelt (nicht `docker compose up -d`), damit Immich und OpenCloud nicht gleichzeitig auf die USB-Platte schreiben und den Host überlasten. Für einen schnellen „alles auf einmal"-Start gibt es `up-all`.

### Push-Benachrichtigungen (ntfy)

Alle Meldungen des Hosts gehen an ntfy auf `https://ntfy.<domain>` (Login `admin`, Passwort zeigt `secrets`). `ntfy` im Terminal listet alle Themen mit Zweck, Priorität und Adresse auf. Die Liste steht an genau einer Stelle, in `config/ntfy/topics.conf`; daraus baut `scripts/update-secrets-ntfy.sh` auch die Schreibrechte, und die CI prüft, dass jedes benutzte Thema dort steht.

| Thema | Priorität | Absender |
| --- | --- | --- |
| `apphost-critical` | high | Alertmanager (`severity: critical`), `scripts/notify-failure.sh` (fehlgeschlagene systemd-Dienste) |
| `apphost-warnings` | default | Alertmanager (`severity: warning`), gebündelt |
| `apphost-info` | low | `scripts/media-backup.sh` („Backup fertig“, Platte kann ab) |
| `apphost-immich` | default | Immich über Apprise: Einladung in ein geteiltes Album, neue Fotos darin |

Am Handy: ntfy-App installieren, Server `https://ntfy.<domain>` mit Nutzer `admin` hinzufügen und die Themen abonnieren. Tipp: `apphost-info` in der App auf „stumm“ oder niedrige Priorität stellen, `apphost-critical` laut lassen. Mit lokaler CA muss das CA-Zertifikat auf dem Handy installiert sein. Ein neues Thema: Zeile in `topics.conf`, Absender anpassen (Alertmanager-Receiver oder Skript), dann `regen-secrets` und `docker compose up -d --force-recreate ntfy alertmanager`.

**Meldungen aus Immich:** Immich spricht nicht direkt mit ntfy, sondern über den kleinen Dienst `apprise` (`compose/media/immich.yml`), der mit Immich schläft und aufwacht. Gemeldet werden nur Einladungen in geteilte Alben und neue Fotos in geteilten Alben; Fehler oder neue Uploads meldet Immich darüber nicht. Einmalig einrichten:

1. Thema und Zugangsdaten erzeugen, betroffene Container neu anlegen:

   ```bash
   cd /opt/monorepo && bash scripts/update-secrets-ntfy.sh
   docker compose up -d --force-recreate ntfy alertmanager apprise
   ```

2. In der ntfy-App das Thema `apphost-immich` abonnieren.
3. In Immich unter _Kontoeinstellungen → Benachrichtigungen → Apprise_ einschalten, als Ziel den Tag des Administrators wählen und `alben` eintippen. Das macht jeder Nutzer für sich. Die Tag-Liste bleibt leer, weil Apprise seine Konfiguration nicht herausgibt (sie enthält das ntfy-Passwort).

Der Link in der Meldung zeigt auf `my.immich.app`, solange in Immich unter _Administration → Einstellungen → Server_ keine externe Domain (`https://photos.<domain>`) eingetragen ist.

Alle Nutzer teilen sich das eine Thema: Wer es abonniert hat, sieht auch die Meldungen der anderen. Testen ohne Immich:

```bash
docker start apprise && sleep 15
docker exec apprise curl -sS -d 'tag=alben&title=Test&body=Hallo' http://localhost:8000/notify/immich
```

**Viele „Container läuft nicht“-Meldungen gleichzeitig?** Dann laufen die Container meist, nur cAdvisor sieht ihre Namen nicht. Der Alarm `NoContainerMetrics` steht dafür und unterdrückt die einzelnen `ContainerDown_*`-Meldungen. Prüfen mit `docker ps` und `docker logs cadvisor 2>&1 | grep 'docker container factory'`; dort muss `successfully` stehen.

Änderungen an `config/prometheus/` und `config/alertmanager/` lädt `up` automatisch neu, von Hand geht es mit `docker kill -s HUP prometheus` bzw. `docker kill -s HUP alertmanager`.

### Welche Alarme es gibt

Die Regeln stehen in `config/prometheus/rules/alerts.yml`, jeweils mit Begründung im Kommentar.

| Alarm | Stufe | Meldet |
| --- | --- | --- |
| `HostHighCPULoad`, `HostHighLoad` | warning | CPU über 85 % bzw. Load über 8, 5 min lang |
| `HostOutOfMemory` | critical | weniger als 10 % RAM auf dem Host verfügbar |
| `HostDiskSpaceLow` / `…Critical`, `MediaDiskSpaceLow` / `…Critical` | warning / critical | weniger als 15 % bzw. 5 % frei auf `/` und `/mnt/media` |
| `MediaDiskMissing` | critical | `/mnt/media` ist nicht gemountet ([was dann](#wenn-mntmedia-nicht-gemountet-ist)) |
| `TargetDown`, `TargetDownWhileAwake` | critical | Prometheus erreicht einen Dienst nicht (bei schlafenden Diensten nur, wenn sie wach sind) |
| `ContainerDown_<name>` | critical | ein Container mit Dauerbetrieb läuft nicht |
| `NoContainerMetrics` | critical | cAdvisor sieht keine Container mehr, unterdrückt alle `ContainerDown_*` |
| `ContainerHighMemory` | warning | über 80 % des RAM-Limits, ohne den inaktiven Datei-Cache |
| `ContainerMemoryThrashing` | warning | RAM-Limit so knapp, dass 30 min lang ständig Dateien neu gelesen werden |
| `ContainerRestarting` | warning | mindestens zwei Neustarts in 30 min (Aufwecken durch Sablier und `up` zählen nicht) |
| `ContainerUnhealthy` | warning | der Healthcheck schlägt seit 10 min fehl |
| `OOMKill` | warning | der Kernel hat einen Prozess wegen Speichermangel beendet |
| `TraefikHighErrorRate` | warning | mehr als 5 % der Antworten eines Routers sind 5xx, bei mindestens 5 Fehlern in 5 min, 5 min lang ([was dann](#wenn-traefikhigherrorrate-meldet)) |
| `CertificateExpiringSoon` / `…Critical` | warning / critical | Zertifikat läuft in weniger als 21 bzw. 7 Tagen ab |
| `BackupOverdue` / `BackupCritical` | warning / critical | letztes Backup (Wechselplatte oder vollständiger ZIP-Download) älter als 21 bzw. 35 Tage |
| `BackupRotationStalled`, `BackupMetricMissing` | warning | eine Wechselplatte ist seit 70 Tagen nicht dran, bzw. es gibt keinen Backup-Zeitstempel |

`OOMKill` nennt den Container nicht (dafür bräuchte cAdvisor zusätzliche Rechte). Welcher es war, zeigt `sudo journalctl -k --since '-1h' | grep -i oom`.

### Wenn `/mnt/media` nicht gemountet ist

`up` bricht dann mit „/mnt/media ist nicht gemountet“ ab, und `MediaDiskMissing` meldet. Zuerst in der VM nachsehen:

```bash
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS
ls -l /dev/disk/by-id/ | grep drive-scsi
systemctl status mnt-media.mount --no-pager -l
sudo dmesg | grep -iE 'btrfs|I/O error|sd[a-z]' | tail -30
```

| Befund | Ursache | Abhilfe |
| --- | --- | --- |
| 3,6-TB-Platte ist da, `dump-super` (unten) meldet `[match]`, aber sie ist nicht eingehängt | Der Mount ist gescheitert, der Grund steht im Status | `down`, dann `sudo systemctl restart mnt-media.mount` |
| `dmesg` oder `dump-super` zeigt I/O-Fehler | Die USB-Platte war am Proxmox-Host kurz weg. QEMU hält noch das alte, tote Gerät offen | VM am Host ganz aus- und wieder einschalten: `qm shutdown 100 && qm start 100`. Ein `reboot` in der VM reicht nicht, weil QEMU dabei weiterläuft |
| `drive-scsi1` fehlt | Die Platte ist der VM nicht durchgereicht | Am Host `qm config 100` und `ls -l /dev/disk/by-id/ \| grep usb-` vergleichen, siehe [Datenplatte](#datenplatte-für-fotos-dokumente-und-dateien) |

Eine leere `FSTYPE`-Spalte in `lsblk` heißt nicht, dass das Dateisystem weg ist: Am 29.12.2026 fehlte die Angabe, obwohl das Dateisystem lesbar war. Verlässlich ist der Blick in den Dateisystem-Kopf (liest nur):

```bash
sudo btrfs inspect-internal dump-super -a /dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1 | grep -E 'superblock|magic|label'
```

Steht dort auch nach dem Aus- und Einschalten kein `[match]`, nichts formatieren und kein `btrfs check --repair` laufen lassen, sondern erst Kabel, Netzteil und `dmesg` am Host prüfen.

Ist die Platte wieder eingehängt:

```bash
mountpoint /mnt/media && sudo systemctl restart apphost-media-dirs && up
```

Eingehängt wird über den festen Namen `/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi1`, nicht über `/dev/sdb`: `sda` und `sdb` können bei jedem Boot vertauscht sein, dann zeigt `/dev/sdb` auf die Systemplatte. Wer den Pfad in `nixos/modules/media-disk.nix` ändert, führt vor `rebuild` ein `down` aus, sonst lässt sich die Platte unter den laufenden Containern nicht neu einhängen.

### Wenn `TraefikHighErrorRate` meldet

Einzelne Fehler und ein kurzer Schub (Neustart, Aufwecken durch Sablier) lösen den Alarm nicht aus. Meldet er, scheitern seit mindestens fünf Minuten immer wieder Anfragen. Welche das sind, steht im Access-Log von Traefik:

```bash
# Alle 5xx-Antworten eines Routers von heute (Uhrzeiten in UTC, Name aus der Meldung):
sudo cat /var/log/traefik/access.log | jq -rR --arg r 'opencloud@docker' \
  'fromjson? | select(.RouterName == $r and .DownstreamStatus >= 500)
   | [.StartUTC[0:19], .DownstreamStatus, .RequestMethod, (.RequestPath | split("?")[0]), "\(.Duration / 1e6 | round) ms"] | @tsv'
```

`502` heißt meist, dass Traefik den Container nicht erreicht hat oder die Verbindung abbrach, `504`, dass er nicht rechtzeitig geantwortet hat. `500` und `503` kommen in der Regel vom Dienst selbst; dann hilft `docker logs --since 1h <container>`. Das Log wird täglich rotiert, der Vortag liegt in `access.log.1`.

Bis zum 23.12.2026 meldete der Alarm fälschlich jeden einzelnen 5xx-Fehler. Beispiele für beide Fälle rechnet die CI in `config/prometheus/tests/traefik.test.yml` durch; wer die Regel ändert, passt sie dort an.

### Wenn das RAM-Limit eines Containers zu knapp ist

Zum Limit zählen auch die Dateien, die ein Container liest, sogar sein eigenes Programm. Ist das Limit dafür zu klein, wirft der Kernel ständig Daten aus dem Speicher, die gleich wieder von der Platte geholt werden. Das bremst und erzeugt Plattenlast, der Container stürzt aber **nicht** ab, und auch der Prozentwert kann unauffällig aussehen (Alloy lag bei 71 %, las dabei aber gut 3 TB erneut ein).

Zu erkennen ist es daran, wie oft ein Container an sein Limit stößt:

```bash
# Alle Container, die in den letzten 10 Minuten ans Limit gestoßen sind:
docker exec prometheus promtool query instant http://localhost:9090 \
  'sort_desc(increase(container_memory_events_max_total{name!=""}[10m]) > 0)'
```

Eine leere Ausgabe oder kleine Werte sind in Ordnung. Tausende heißen: Limit in der Compose-Datei erhöhen, `up` ausführen und nach zehn Minuten noch einmal messen. Ob der Prozess selbst viel braucht oder nur Dateien liest, zeigt `container_memory_rss{name="<container>"}` (nur Prozessspeicher).

So angepasst am 23.12.2026, die Messwerte stehen als Kommentar am jeweiligen Limit:

| Container | Limit vorher → jetzt | Grund |
| --- | --- | --- |
| `alloy` | 128 → 512 MB | Programm (ca. 460 MB) und Journal passten nicht hinein |
| `sablier` | 64 → 192 MB | schon das Programm ist ca. 80 MB groß |
| `grafana` | 512 → 768 MB | echter Bedarf, Spitze lag bei 90 % |

### Timeouts am Reverse Proxy

`config/traefik/traefik.template.yml` setzt für `websecure`:

| Timeout | Wert | Warum |
| --- | --- | --- |
| `readTimeout` | 30 s, bei OpenCloud, Immich und Jellyfin 0 (aus) | Schutz gegen langsame Clients (Slowloris) beim Senden. Zählt für die **ganze** Anfrage samt Inhalt, deshalb brachen Uploads über 30 s mit „502 Bad Gateway“ ab |
| `writeTimeout` | 0 (aus) | Zählt für die **ganze** Antwort. Mit 30 s brach jeder längere Download ab (ZIP auf `backup.<domain>`, große Dateien aus OpenCloud oder Immich) |
| `idleTimeout` | 120 s | Leerlauf zwischen Keep-Alive-Anfragen |

Die Ausnahme für die drei Dienste steht als Label an ihrem Router (ab Traefik 3.8.0). Braucht ein weiterer Dienst lange Uploads, bekommt er dieselbe Zeile und wird danach mit `up` neu erzeugt:

```yaml
- "traefik.http.routers.<router>.respondingtimeouts.readtimeout=0s"
```

### TLS-Einstellungen am Reverse Proxy

`config/traefik/dynamic/tls.yml` kennt zwei Profile. Aktiv ist **`strict`** (nur TLS 1.3), eingetragen am Entrypoint `websecure` in `config/traefik/traefik.template.yml`. **`intermediate`** (zusätzlich TLS 1.2) liegt für ältere Clients bereit und wird derzeit nirgends benutzt.

Beide bieten den Post-Quantum-Schlüsselaustausch `X25519MLKEM768` an: `strict` über Traefiks Voreinstellung, `intermediate` ausdrücklich in `curvePreferences`. Fehlt er dort, warnt Traefik beim Start vor „harvest now, decrypt later“. Wer `curvePreferences` ändert, lässt die klassischen Kurven stehen, weil TLS 1.2 kein ML-KEM kennt.

---

## 11. Passwörter ändern

Bei Änderungen von Ntfy-, Authelia- oder anderen Secrets in der `.env` müssen diese neu generiert und der betroffene Dienst neu gestartet werden:

```bash
vim /opt/monorepo/.env   # Passwort anpassen
regen-secrets            # alle Secrets neu generieren
up                       # Stack neu starten
```

> [!IMPORTANT]
> Werte, die eines von `$ ` `` ` `` `"` `\` oder ein Leerzeichen enthalten, gehören in
> **einfache** Anführungszeichen: `GRAFANA_ADMIN_PASSWORD='Som$merRegen'`. Die
> `.env` wird von drei Parsern gelesen (`docker compose`, `source`, `grep`), und
> nur so lesen alle drei denselben Wert. Ein Apostroph (`'`) im Wert selbst geht
> nicht – dafür kennt Compose keine Fluchtsequenz. Details im Kopf von
> `.env.example`.

---

## 12. AIDE Integritätsprüfung

Nach der initialen Einrichtung ([Abschnitt 9](#9-aide-initialisieren)) läuft AIDE im Betrieb automatisch:

- Eine **tägliche** automatische Prüfung erfolgt über einen systemd-Service.
- Überwacht werden `/boot`, `/etc`, `/root`, `/home/apphost/.ssh` sowie aus dem Repo `config/`, `compose/`, `scripts/`, `nixos/`, `docker-compose.yml`, `flake.nix` und `flake.lock` (jeweils unter `/opt/monorepo`).
- **Nicht** überwacht werden `/bin`, `/sbin`, `/lib*`, `/usr/bin` und `/usr/sbin`: die gibt es auf NixOS nicht bzw. nur als einzelne Symlinks – AIDE meldete sie schlicht als fehlend. Alles Ausführbare liegt im `/nix/store` und ist dort ohnehin hash-adressiert und read-only.
- Ebenfalls bewusst außen vor: `.env`, `secrets/` und `data/` unter `/opt/monorepo` – die ändern sich legitim. Deshalb stehen die Repo-Pfade einzeln statt pauschal als `/opt/monorepo`.
- Ausgenommen ist auch `/root/.cache/trivy`: Dort legt der wöchentliche Sicherheitsscan ([Abschnitt 13](#13-container-sicherheitsbericht)) seine Schwachstellen-Datenbank ab. Ohne die Ausnahme meldete AIDE nach jedem Scan, der sie aktualisiert, geänderte Dateien (exit 4). Der Rest von `/root` wird weiter überwacht.

Eine manuelle Prüfung ist jederzeit möglich:

```bash
aide --check
```

> [!NOTE]
> Nach einem `nixos-rebuild` zieht der Dienst die Referenzdatenbank **automatisch** neu: `/etc` besteht auf NixOS fast vollständig aus Symlinks in den Nix-Store und wird bei jedem Rebuild neu verlinkt – ohne das wäre der tägliche Report danach reines Rauschen. Dafür merkt sich der Dienst die aktive System-Generation. Zwischen zwei Rebuilds ist jede gemeldete Abweichung also eine echte.
>
> Von Hand erzwingen lässt sich die Neu-Baseline so:
>
> ```bash
> sudo rm /var/lib/aide/aide.db && sudo systemctl start aide-check
> ```

---

## 13. Container-Sicherheitsbericht

Ein automatischer Container-Sicherheitsbericht wird jeden **Montag um 02:00 Uhr** mit dem Security-Scanner **Trivy** [[13]](#quelle-13) erstellt und unter `/var/log/docker-security-scan.log` abgelegt. Trivy prüft alle laufenden Images auf HIGH/CRITICAL-Schwachstellen.

```bash
less /var/log/docker-security-scan.log
```

Am Ende des Logs steht die Zahl der Funde. Funde allein lösen keine Push-Nachricht aus. Konnte Trivy ein Image nicht prüfen (z. B. ohne Internet, weil die Schwachstellen-Datenbank nicht geladen werden kann), steht es im Log als `NICHT GEPRUEFT` samt Fehlertext, die letzte Zeile nennt die Anzahl (`3 von 40 Images nicht geprueft`), und der Dienst schlägt fehl. Dann kommt eine Push-Nachricht an `apphost-critical`. Den Scan von Hand wiederholen:

```bash
sudo systemctl start docker-security-scan
```

---

## 14. Automatische Container-Updates mit RenovateBot

Alle Container-Image-Updates erfolgen automatisiert über RenovateBot [[14]](#quelle-14) direkt im GitHub-Repository. Es ist keine manuelle Versionspflege erforderlich.

### Wie es funktioniert

RenovateBot überwacht kontinuierlich das Repository und erkennt neue Versionen von Container-Images in den `docker-compose`-Dateien. Sobald ein Update verfügbar ist, öffnet RenovateBot automatisch einen Pull Request mit der aktualisierten Image-Version. Dieser PR kann geprüft, getestet und anschließend gemergt werden. Die Änderung landet dann beim nächsten `docker compose up -d` (Alias `up`) auf dem Server.

### Vorteile

- **Keine veralteten Images:** Updates werden zuverlässig erkannt, ohne dass jemand manuell auf neue Releases achten muss.
- **Nachvollziehbarkeit:** Jede Aktualisierung ist als einzelner Commit im Git-Verlauf dokumentiert (wann, was und warum geändert wurde).
- **Kontrollierter Rollout:** Updates werden als Pull Request vorgeschlagen, nicht sofort eingespielt. Änderungen können vor dem Merge begutachtet oder in einer Testumgebung validiert werden.
- **Sicherheitsrelevanz:** Gepatchte Images mit Sicherheitsfixes werden zeitnah erkannt. In Kombination mit dem wöchentlichen Container-Sicherheitsscan entsteht eine kontinuierliche Angriffsflächen-Reduktion.

> [!NOTE]
> Automerge ist **teilweise aktiv** (`renovate.json`), nicht abgeschaltet:
>
> | Was | Verhalten |
> | --- | --- |
> | Digest-Pins unpinned Images (`pinDigest`, `digest`) | automatisch gemergt, gesammelt in einem PR |
> | Patch-Updates zustandsloser Dienste (node-exporter, cAdvisor, redis_exporter, Alloy, nginx-unprivileged, openspeedtest, BentoPDF, homepage, socket-proxy) | automatisch gemergt nach 3 Tagen Reifezeit |
> | Alles mit Datenbank oder Migration (Immich, OpenCloud, Authelia, Vaultwarden, Grafana, …) | bleibt manuell |
>
> Die Trennlinie ist der Zustand: Dienste ohne eigene Daten lassen sich mit einem Tag zurück zurückrollen, alles andere nicht.

### OpenCloud 7.5 auf 9.3 und Collabora 25.04 auf 26.04

Beide Updates kommen zusammen, eingespielt werden sie nacheinander: erst OpenCloud, dann Collabora. So ist bei einem Fehler klar, woran es liegt. Durchgespielt wurde das am 29.12.2026 in einer Testumgebung mit wenigen Dateien, samt Rückweg.

Was sich ändert:

- **OpenCloud** legt einen neuen, leeren Suchindex an. Bis er gefüllt ist, findet die Suche nichts. Dateien, Versionen, Papierkorb und Freigaben bleiben. Vorschaubilder entstehen beim Ansehen neu.
- **Collabora** kommt als Image ohne Shell. Der Signaturschlüssel (Proof Key) wird deshalb vom Einmal-Container `collabora-proof-key` erzeugt und liegt im Volume `apphost_collabora_proof_key`.

**Vorher:**

1. Wechselplatte anstecken und `backup-now` ausführen. Das Proxmox-Backup der VM reicht nicht, es enthält `/mnt/media` nicht. Auch der ZIP-Download reicht nicht, darin fehlen Freigaben und Versionen.
2. Platz für eine zweite Kopie der Cloud-Dateien prüfen. „Avail“ muss größer sein als die zweite Zahl:

   ```bash
   df -h /mnt/media
   sudo du -sh /mnt/media/opencloud
   ```

**1. Images laden und Kopie anlegen.** Ab `stop` ist OpenCloud nicht erreichbar, das Kopieren dauert je nach Datenmenge eine Weile. Die Kopie muss bei gestopptem Dienst entstehen, und zwar mit `cp -a`: OpenCloud speichert Freigaben, Versionen und IDs in erweiterten Dateiattributen, die andere Wege verlieren.

```bash
cd /opt/monorepo && git pull
docker compose pull opencloud collaboration collabora collabora-proof-key
docker compose stop collaboration opencloud
sudo cp -a /mnt/media/opencloud /mnt/media/opencloud-vor-9.3 && echo "Kopie fertig"
```

Erst weitermachen, wenn „Kopie fertig“ dasteht.

**2. OpenCloud:**

```bash
docker compose up -d --no-deps opencloud
docker compose ps opencloud          # warten auf "healthy"
docker compose up -d --no-deps collaboration
docker exec opencloud opencloud search index --all-spaces
```

Testen: anmelden, Dateien ansehen, etwas suchen und nach etwa einer Minute ein Dokument öffnen, ändern und speichern. So lange braucht der Editor, um sich bei OpenCloud anzumelden.

**3. Collabora:**

```bash
docker compose up -d collabora
docker compose ps collabora          # warten auf "healthy"
```

Nach etwa einer Minute wieder ein Dokument öffnen, ändern und speichern. Danach je eine Datei mit Desktop- und Handy-App abgleichen.

**Zurück:** Collabora hat keine eigenen Daten, dort genügt die alte Compose-Datei:

```bash
git checkout 15cff63 -- compose/cloud/collabora.yml
docker compose up -d collabora
```

Bei OpenCloud gehört die Kopie dazu, weil 9.3 die Daten schon verändert haben kann. **Alles, was seit dem Update hochgeladen oder geändert wurde, liegt danach nur noch in `opencloud-9.3-verworfen`.**

```bash
docker compose stop collaboration opencloud
sudo mv /mnt/media/opencloud /mnt/media/opencloud-9.3-verworfen
sudo cp -a /mnt/media/opencloud-vor-9.3 /mnt/media/opencloud
git checkout 15cff63 -- compose/cloud/opencloud.yml
docker compose up -d --no-deps opencloud collaboration
```

Vor dem nächsten `git pull` die alten Dateien wieder verwerfen: `git restore --staged --worktree compose/cloud`.

**Aufräumen** nach ein bis zwei Wochen ohne Probleme. Damit ist der Rückweg weg:

```bash
sudo rm -r /mnt/media/opencloud-vor-9.3
sudo rm -rf /mnt/media/opencloud/search/bleve /mnt/media/opencloud/thumbnails/files
```

### Homepage 1.13 auf 2.10

Das Dashboard hat keine eigenen Daten, und an `config/homepage/` ändert sich nichts. Getestet am 29.12.2026 mit dem Original-Image, dieser Konfiguration und nachgestellten Diensten: Kacheln, Statuspunkte (auch orange für schlafende Dienste), Backup-Werte und die Anzeige von CPU und Speicher sehen aus wie vorher.

Neu in Version 2 sind eine eigene Anmeldung und eine Schnittstelle für KI-Assistenten (MCP). Beide sind ab Werk aus und bleiben es: Die Anmeldung übernimmt weiter Authelia.

**Einspielen** (auf dem Host, nach dem Merge):

```bash
cd /opt/monorepo && git pull
docker compose pull homepage
docker compose up -d homepage
docker compose ps homepage          # warten auf "healthy"
```

**Danach testen:** Dashboard öffnen und neu laden. Icons sind da, ein schlafender Dienst hat einen orangen Punkt, und die Kachel „Archivierung“ zeigt Alter, Platte, Dauer und Füllstand.

**Zurück** genügt die alte Compose-Datei:

```bash
git checkout b18aea4 -- compose/tools/homepage.yml
docker compose up -d homepage
```

Vor dem nächsten `git pull` die alte Datei wieder verwerfen: `git restore --staged --worktree compose/tools/homepage.yml`.

### Immich: Valkey 8 auf 9

Valkey (`immich-redis`) hält für Immich nur Zwischenstände und die Warteschlange der Hintergrundaufgaben, keine Fotos, Alben oder Konten. Immich 4 gibt selbst Version 9 vor. Einspielen erst, wenn Immich nach einem anderen Umbau (z. B. einem Postgres-Wechsel) wieder sauber läuft, sonst ist bei einem Fehler unklar, woran es liegt.

```bash
cd /opt/monorepo && git pull
docker compose up -d immich-redis immich-server immich-machine-learning
docker exec immich-redis redis-cli info server | grep valkey_version   # 9.x
```

**Zurück auf 8** heißt: Image zurücksetzen und das Volume `apphost_immich_redis` leeren, weil Valkey 8 die von Version 9 gespeicherten Daten nicht lesen kann. Verloren gehen dabei nur wartende Hintergrundaufgaben; sie lassen sich in Immich unter _Verwaltung → Aufgaben_ neu starten.

### Immich: von 2.7.5 auf 4.0.1

Der Sprung überspringt Version 3. Immich unterstützt **kein Downgrade**: Zurück geht es nur über das Backup.

**Vorher:**

1. Immich-App auf allen Handys und Tablets aktualisieren. Apps der Version 2 funktionieren mit einem 4er-Server nicht mehr.
2. CPU-Typ der VM prüfen. Die Bilderkennung (`immich-ml`) braucht seit Version 3 mindestens `x86-64-v2`. Auf dem Host muss diese Zeile `ok` ausgeben:

   ```bash
   grep -qw sse4_2 /proc/cpuinfo && grep -qw popcnt /proc/cpuinfo && echo ok
   ```

   Kommt nichts, in Proxmox unter _VM → Hardware → Processors_ den Typ auf `host` oder `x86-64-v2-AES` stellen und die VM neu starten.
3. `backup-db` ausführen und in Proxmox ein manuelles Backup der VM machen.

**Einspielen** (auf dem Host, nach dem Merge):

```bash
cd /opt/monorepo && git pull
docker compose pull immich-server immich-machine-learning
docker compose up -d immich-server immich-machine-learning
docker logs -f immich-server      # warten auf "Immich Server is listening"
```

**Danach testen:** Anmeldung über Authelia (Browser und App), alte Fotos und Alben, ein neuer Upload aus der App, die Suche, die Karte und ein geteilter Link. Geteilte Links erlauben Uploads seit Version 4 nur noch, wenn man es einschaltet. Die Bilderkennung lädt beim ersten Bild neue Modelle herunter, die Suche nach Inhalten braucht deshalb anfangs länger.

Bleibt die Karte leer oder scheitert die Anmeldung, zuerst in die Browser-Konsole schauen: Seit Version 4 sendet Immich eigene Sicherheits-Header (CSP). Zum Eingrenzen lassen sie sich mit `IMMICH_HELMET_FILE: "false"` am `immich-server` abschalten.

### Immich: Postgres-Hauptversion wechseln

Immichs Datenbank läuft seit dem 29.12.2026 auf Postgres 19 (vorher 14). Kleinere Updates desselben Images (`19-…`) sind ein normales `docker compose up -d`. Bei einer neuen **Hauptversion** passt das Image nicht mehr zu den Daten im Volume, der Container startet dann nicht. Immich stellt dafür ein `-upgrade`-Image bereit, das die Daten beim Start kopiert und umwandelt. So lief es von 14 auf 19, die nächste Version geht genauso (Zahlen und Image-Tags anpassen):

1. Platz prüfen: `docker exec immich-postgres du -sh /var/lib/postgresql/data` muss noch einmal frei sein (`df -h /var/lib/docker`). Dann `backup-db`.
2. `docker compose stop immich-server immich-machine-learning`
3. In `compose/media/immich.yml` beim `immich-postgres` das `-upgrade`-Image eintragen (damals `ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade`), dann:

   ```bash
   docker compose up -d immich-postgres
   docker logs -f immich-postgres      # warten auf "Major upgrade 14 -> 19 complete"
   ```

   Immich solange nicht öffnen und den Container nicht neu starten.
4. Dasselbe Image ohne `-upgrade` eintragen (es ist nur für die Umwandlung da) und starten:

   ```bash
   docker compose up -d immich-server immich-machine-learning
   docker exec immich-postgres psql -U immich -d immich -c 'select version()'
   backup-db
   ```

**Zurück auf 14** geht, solange `14.bak` noch im Volume liegt. Was seit der Umstellung an Alben, Personen usw. dazukam, geht dabei verloren:

```bash
docker compose stop immich-server immich-machine-learning immich-postgres
docker compose run --rm --no-deps --entrypoint bash immich-postgres -c \
  'cd /var/lib/postgresql/data && test -s 14.bak/PG_VERSION && rm -rf 19 && mv 14.bak/* . && rmdir 14.bak'
```

Danach in `compose/media/immich.yml` wieder `ghcr.io/immich-app/postgres:14-vectorchord0.4.3-pgvectors0.2.0@sha256:bcf63357191b76a916ae5eb93464d65c07511da41e3bf7a8416db519b40b1c23` eintragen und `docker compose up -d immich-server immich-machine-learning` ausführen.

**Aufräumen**, wenn nach ein paar Tagen alles läuft. Danach gibt es den Rückweg nicht mehr:

```bash
docker start immich-postgres
docker exec immich-postgres rm -rf /var/lib/postgresql/data/14.bak
```

### Bichon: von 1.x auf 2.x

Version 2 legt die Mails in einem neuen Format ab und wandelt alte Daten **nicht von selbst** um. Mit einem Datenordner aus 1.x startet sie zwar, zeigt aber nur eine Wartungsseite (Fehler 503, der Container gilt als `unhealthy`). Ein Verschlüsselungspasswort ist nicht nötig: Ohne `BICHON_ENCRYPT_PASSWORD` benutzt Version 2 denselben eingebauten Standardwert wie 1.x.

**Vorher** sichern und die Kopie beiseitelegen, denn die nächste Nacht überschreibt sie:

```bash
backup-db
sudo cp -a --reflink=auto /mnt/media/app-kopien/bichon /mnt/media/app-kopien/bichon-1.x
```

**Weg A: Das Archiv ist leer.** Mailspeicher und Suchindex aus 1.x löschen, Bichon legt sie neu an. Benutzer, Passwörter und Einstellungen liegen in `memdb` und bleiben erhalten. Diesen Weg nur nehmen, wenn wirklich keine Mails im Archiv sind:

```bash
cd /opt/monorepo && git pull
docker compose pull bichon
docker compose stop bichon
V="$(docker volume inspect -f '{{.Mountpoint}}' apphost_bichon_data)"
sudo rm -rf "${V:?}/bichon-storage" "${V:?}/bichon-indices"
docker compose up -d bichon
docker ps --filter name=bichon      # nach etwa 30 Sekunden "healthy"
```

**Weg B: Es sind Mails im Archiv**, oder es wurde eine Kopie aus 1.x zurückgespielt. Umwandeln braucht vorübergehend noch einmal so viel Platz, wie das Archiv groß ist:

```bash
cd /opt/monorepo && git pull
docker compose pull bichon && docker compose up -d bichon   # zeigt die Wartungsseite
docker exec -it bichon bichon-admin
#   "Migrate v1.x Storage to v2.x" wählen, Ordner /data, nächste Frage leer lassen,
#   1000 bestätigen, "Rebuild the search indexes now?" mit n beantworten
docker compose restart bichon
docker exec bichon bichon-admin reindex --yes --writer-memory-mb 128
docker compose restart bichon
```

Den Suchindex im ersten Schritt gleich mit aufzubauen, scheitert in 2.4.9 an einer Sperre, die das Programm selbst noch hält („blob store is locked“). Deshalb der eigene Schritt danach. Die alten Daten bleiben beide Male liegen. Ist nach ein paar Tagen alles in Ordnung, lassen sie sich löschen:

```bash
docker exec bichon sh -c 'cd /data && rm -rf bichon-indices.old-* bichon-storage/keyspaces bichon-storage/*.jnl bichon-storage/version bichon-storage/lock'
```

**Zurück auf 1.6.2:** In `compose/communication/bichon.yml` wieder das alte Image eintragen (`rustmailer/bichon:1.6.2@sha256:1f15a8e3d64589f2a0d6e486004eb54f345741de6e7d3589d961a07c22ca8e00`), `docker compose up -d bichon`, dann `restore-db --file /mnt/media/app-kopien/bichon-1.x bichon`.

---

## 15. Proxmox-Backups einrichten

Damit die komplette `apphost`-VM im Notfall wiederhergestellt werden kann, sollten regelmäßige Backups auf Ebene von Proxmox eingerichtet werden [[2]](#quelle-2). Proxmox bringt dafür ein eigenes Werkzeug mit, das sich vollständig über die Weboberfläche steuern lässt. Es sichert die Systemplatte der VM samt Konfiguration und TPM.

> [!CAUTION]
> **Das VM-Backup soll `/mnt/media` nicht enthalten.** Die 4-TB-Datenplatte ist
> per `qm set 100 -scsi1 /dev/disk/by-id/…` als physisches Gerät durchgereicht.
> vzdump nimmt auch solche Platten mit, und zwar in voller Größe, solange an
> `scsi1` nicht `backup=0` steht. Prüfen am Host:
> `qm config 100 | grep scsi1`. Fehlt der Zusatz, in Proxmox unter
> _VM → Hardware → Hard Disk (scsi1) → Edit → Advanced_ den Haken bei _Backup_
> entfernen. Ohne eine zweite Vorkehrung
> lägen damit **Immich-Fotos, OpenCloud-Dateien und
> Radicale-Kalender auf genau einem Datenträger ohne jede Kopie**.
>
> Nach dem Zurückspielen eines VM-Backups fehlt `scsi1` in der Konfiguration und
> muss mit demselben `qm set` wieder angehängt werden.
>
> Dafür gibt es das kalte Backup auf Wechselplatten: zwei USB-Platten im
> Wechsel, die nur zum Sichern angesteckt und danach wieder abgezogen werden.
> Einrichtung und Ablauf: **[`proxmox/README.md`](proxmox/README.md)**.
> Ob es läuft, sagt die Kachel „Archivierung" auf dem Dashboard – und wenn
> nicht, die Alarme `BackupOverdue` / `BackupRotationStalled` per ntfy.

### Alle Dateien als ZIP herunterladen

Auf `https://backup.<domain>` gibt es unter **Dateien herunterladen** einen
Link, der alle Nutzdateien als ein ZIP direkt auf das aktuelle Gerät lädt:
Fotos (Immich), Cloud-Dateien (OpenCloud), Kalender
und Kontakte (Radicale), das Mailarchiv (Bichon) und die App-Daten von Immich,
Vaultwarden, Grocy und Lyftr. Jellyfin ist nicht dabei und für den Dienst gar nicht
sichtbar. Bereiche lassen sich einzeln abwählen, die Seite zeigt die Größe
vorher an.

- **Speicherort wählen** (Chrome und Edge): Der Knopf öffnet den Speichern-Dialog,
  dort lässt sich zum Beispiel eine am PC angesteckte externe Festplatte wählen.
  Die Seite zeigt den Fortschritt und prüft die Datei danach selbst. Sie muss so
  lange offen bleiben. Vorher einmal mit dem zweiten Faktor anmelden, dafür wird
  der Knopf zu **Mit zweitem Faktor anmelden**. Firefox und Safari können das
  nicht, dort gilt der normale Link und der Download-Ordner des Browsers.
- Mit FAT32 formatierte Platten fassen keine Datei über 4 GB. Eine externe
  Festplatte vorher mit NTFS oder exFAT formatieren.
- Das ZIP wird beim Herunterladen gebaut und ist **nicht komprimiert**: es ist
  ungefähr so groß wie die angezeigte Summe. Platz auf dem Zielgerät vorher
  prüfen.
- Für den Download verlangt Authelia den **zweiten Faktor**, auch wenn die
  Backup-Seite selbst nur ein Passwort braucht.
- Vorschaubilder und umkodierte Videos fehlen absichtlich. Dateien, die nicht
  gelesen werden konnten, stehen im ZIP in `_NICHT_ENTHALTEN.txt`.
- Das **Mailarchiv** ist die Kopie der letzten Nacht, ihr Stand steht auf der
  Seite. Es enthält den Datenordner von Bichon, keine einzelnen `.eml`-Dateien,
  und lässt sich nur mit Bichon lesen, am besten in derselben Version (steht im
  ZIP in `STAND.txt`). Einzeln zurückspielen siehe
  [Mailarchiv](#mailarchiv-bichon-sichern-und-zurückspielen).
- Die **App-Daten** sind die Datenbank-Dumps der letzten Nacht (Immich: Alben,
  Personen, Konten) samt Anhängen aus Vaultwarden und Bildern aus Grocy.
- Das ZIP ist **nicht verschlüsselt**, der PC sollte es also sein. Die Einträge im
  Vaultwarden-Tresor sind weiter mit dem Master-Passwort verschlüsselt, lesbar
  sind dort nur Randdaten wie die E-Mail-Adresse. Bichon speichert auch die
  Zugangsdaten der Mailkonten und ist hier ohne eigenes
  `BICHON_ENCRYPT_PASSWORD` eingerichtet: Wer das ZIP hat, kommt
  wahrscheinlich auch an diese Passwörter.
- **Prüfsumme:** Nach dem Download über den normalen Link erscheint auf der Seite **ZIP prüfen**. Datei
  auswählen, der Browser vergleicht sie mit der Prüfsumme des Servers, ohne sie
  hochzuladen. Alternativ die angezeigte SHA-256 von Hand vergleichen: in der
  PowerShell mit `Get-FileHash <datei>`, unter Linux mit `sha256sum <datei>`. Der
  Server merkt sich nur das zuletzt heruntergeladene ZIP.
- **Nicht enthalten** sind Zugangsdaten und Schlüssel des Servers (`.env`,
  `secrets/`, Authelia, Zertifikate) und die Filme aus Jellyfin. Fürs Einspielen der
  Daten braucht es sie nicht, für ein 1:1-Abbild des Servers bleibt das Backup oben.
- Ein **vollständiger** Download zählt als Backup: „Letztes Backup“ springt binnen
  10 Minuten auf heute, `BackupOverdue` und `BackupCritical` beginnen neu zu zählen.
  Vollständig heißt: alle Bereiche gewählt, alles lesbar, bis zum Ende übertragen und
  Mailarchiv und App-Daten höchstens 48 Stunden alt. Sonst nennt die Seite den Grund.
  Ob die Datei auf dem PC heil ist, sieht der Server nicht, das ZIP also danach
  prüfen (nächster Punkt). `BackupRotationStalled` erinnert weiter an jede einzelne Platte.

#### Daten aus dem ZIP wieder einspielen

Geht auf demselben Server und auf einem neu installierten. Dort vorher `up`
ausführen und Immich, Grocy und Lyftr **einmal im Browser öffnen**, damit sie ihre
Ordner anlegen. Immich, Vaultwarden und Bichon brauchen mindestens die Version, aus der
das ZIP stammt.

1. ZIP auf den Server kopieren und auf der Datenplatte entpacken (Platz für die
   doppelte Größe einplanen):

   ```bash
   sudo mkdir -m 700 /mnt/media/einspielen
   sudo unzip apphost-dateien-<datum>.zip -d /mnt/media/einspielen
   ```

2. Einspielen. Der Befehl fragt vor jedem Dienst nach:

   ```bash
   restore-db --dry-run --zip /mnt/media/einspielen   # Probelauf
   restore-db --zip /mnt/media/einspielen             # alles
   restore-db --zip /mnt/media/einspielen immich      # nur ein Dienst
   ```

3. In Immich unter _Administration → Jobs_ die Vorschaubilder und Videos für
   fehlende Dateien neu erzeugen lassen.
4. **Cloud-Dateien** lädt man über die OpenCloud-Oberfläche oder die Desktop-App
   wieder hoch, sie liegen im ZIP als normale Ordner. Freigaben sind nicht dabei.
5. Alles geprüft? Dann `/mnt/media/einspielen` löschen.

Für Vaultwarden muss die E-Mail-Adresse in Authelia dieselbe sein wie vorher,
darüber findet die Anmeldung den Tresor.

Dienst: `compose/tools/backup-download.yml`, Code:
`config/backup-download/server.py`.

### Datenbank-Dumps (läuft automatisch)

Ein VM-Snapshot ist **crash-konsistent**: Er hält den Zustand der Blockgeräte fest, nicht den der Anwendungen. Für die Postgres-Datenbank von Immich und die SQLite-Datenbanken von Authelia, Grafana, Vaultwarden, Grocy, ntfy und Lyftr heißt das, dass der Snapshot eine Datei mitten in einer Transaktion erwischen kann – beim Zurückspielen ist das im besten Fall eine Recovery, im schlechtesten eine korrupte Datei.

Deshalb legt der systemd-Timer `apphost-db-backup` täglich um **02:30** saubere Dumps unter `/var/backups/apphost` ab (`pg_dumpall` für Postgres, die SQLite-Online-Backup-API für den Rest). Die liegen dort als normale Dateien und werden vom Proxmox-Snapshot einfach mitgesichert. Aufbewahrt werden 14 Tage. Jeder SQLite-Dump wird direkt nach dem Schreiben mit `PRAGMA quick_check` gegengeprüft – ein unbrauchbares Backup soll dort auffallen und nicht erst beim Restore.

Schlägt der Lauf fehl, geht eine Push-Nachricht an ntfy (Topic `apphost-critical`, dieselbe Kette wie die kritischen Alerts). Dafür sorgt eine `OnFailure=`-Unit, die auch an `aide-check` und `docker-security-scan` hängt – systemd-Dienste tauchen sonst in keinem Alert auf, weil Prometheus sie nicht scrapt. Testen:

```bash
sudo systemctl start apphost-notify-failure@apphost-db-backup.service
```

```bash
backup-db                                   # von Hand anstoßen
systemctl status apphost-db-backup          # letzter Lauf
ls -lh /var/backups/apphost                 # vorhandene Dumps
```

> [!NOTE]
> **Backups, die den Host verlassen**, brauchen eine eigene Verschlüsselung: die Dumps enthalten Nutzerdaten im Klartext, und die Schlüssel für die verschlüsselten Teile (Authelia-TOTP-Secrets, Grafana-Datasource-Secrets) liegen in derselben `.env` auf derselben Platte. Dafür `BACKUP_AGE_RECIPIENT` in der `.env` auf einen age-Public-Key setzen – dann wird jeder Dump zusätzlich mit `age` verschlüsselt und das Klartext-Original entfernt.
>
> ```bash
> age-keygen -o ~/apphost-backup.key          # Schlüsselpaar (Public Key wird ausgegeben)
> age -d -i ~/apphost-backup.key datei.age    # entschlüsseln
> ```

> [!WARNING]
> **OpenCloud ist nicht abgedeckt.** Es hält seine Metadaten in einem eingebetteten NATS/JetStream-KV-Store, nicht in einer Datenbank, die sich von außen konsistent dumpen ließe – dort bleibt es beim crash-konsistenten Snapshot. Wer das sauber will, stoppt den Dienst für den Snapshot kurz (`docker compose stop opencloud`).
>
> Und: Ein Backup ist erst dann eines, wenn der Restore einmal durchgespielt wurde. Für den Immich-Dump gilt das besonders, weil er voraussetzt, dass `POSTGRES_USER=immich` im Image tatsächlich Superuser ist. Einmal in eine Wegwerf-VM zurückspielen, bevor man sich darauf verlässt.

Wiederherstellen (Beispiele):

```bash
# Postgres (Immich) – pg_dumpall-Dump geht gegen die Wartungs-DB. Einfacher:
# restore-db immich. Von Hand sind die zwei Fehler zur Rolle "immich"
# ("cannot be dropped", "already exists") normal.
gunzip -c /var/backups/apphost/immich-postgres_<stamp>.sql.gz \
  | docker exec -i immich-postgres psql -U immich -d postgres

# SQLite (hier Vaultwarden) – Container vorher stoppen
docker compose stop vaultwarden
gunzip -c /var/backups/apphost/vaultwarden_<stamp>.sqlite.gz \
  > "$(docker volume inspect -f '{{.Mountpoint}}' apphost_vaultwarden_data)/db.sqlite3"
docker compose start vaultwarden
```


### Mailarchiv (Bichon) sichern und zurückspielen

Bichon hat keine Datenbank, die sich dumpen ließe: Mails, Suchindex und Konten
liegen in mehreren Speichern, die zueinander passen müssen. Derselbe nächtliche
Lauf (`backup-db`, 02:30) kopiert deshalb erst bei laufendem Dienst vor, hält
Bichon für den letzten Abgleich an (normalerweise wenige Sekunden) und legt die
fertige Kopie unter `/mnt/media/app-kopien/bichon` ab. Von dort kommt sie auf die
Wechselplatte und in den ZIP-Download. Es gibt genau einen Stand, ältere liegen
auf den Wechselplatten.

```bash
restore-db --dry-run bichon                          # Probelauf
restore-db bichon                                    # letzte Kopie einspielen
restore-db --file "/pfad/Mailarchiv (Bichon)" bichon # aus dem entpackten ZIP
```

Der bisherige Stand bleibt als `/mnt/media/app-kopien/bichon.vor-restore-<zeit>`
liegen. Ist alles in Ordnung, diesen Ordner von Hand löschen.

> [!IMPORTANT]
> Eine Kopie aus Bichon 1.x (auch aus einem älteren ZIP) läuft in 2.x erst nach
> einer Umwandlung. `restore-db` weist beim Einspielen darauf hin, die Schritte
> stehen in Kapitel 14 unter [Bichon: von 1.x auf 2.x](#bichon-von-1x-auf-2x),
> Weg B. Umgekehrt lehnt `restore-db` eine Kopie aus 2.x ab, wenn 1.x installiert ist.

Nicht in der Kopie sind `logs`, `tmp`, `exports` (fertige Export-Downloads, die Mails
selbst stehen im Archiv) und `backup-staging`. Bichon legt diese Ordner neu an.

### Backup-Speicher festlegen

1. In Proxmox auf **Datacenter → Storage** gehen.
2. Sicherstellen, dass ein Storage existiert, der den Content-Typ **„VZDump backup file"** erlaubt (z.B. `local` oder ein per NFS/CIFS eingebundener Netzwerkspeicher).

> [!WARNING]
> Backups sollten möglichst auf einem externen oder Netzwerk-Speicher liegen und der bekannten 3-2-1 Regel folgen. Liegt das Backup nur auf derselben Festplatte wie die VM, ist es bei einem Hardware-Ausfall der Node ebenfalls verloren.

### Geplantes Backup anlegen

1. Auf **Datacenter → Backup → Add** klicken.
2. Folgende Einstellungen wählen:
   - **VM:** `apphost`
   - **Storage:** den zuvor festgelegten Backup-Speicher
   - **Schedule:** z.B. täglich um `03:00`
   - **Mode:** `Snapshot` (die VM läuft während des Backups weiter). Alternativen sind `Suspend` oder `Stop` für noch sauberere Backups.
   - **Compression:** `ZSTD` (guter Kompromiss aus Kompression und Geschwindigkeit)
3. **Retention** festlegen, damit der Speicher nicht vollläuft, z.B. die letzten 7 täglichen und 4 wöchentlichen Backups behalten.

### Manuelles Backup

Ein Backup lässt sich auch jederzeit von Hand auslösen:

_VM `apphost` → Backup → Backup now_

### Wiederherstellung

1. _VM `apphost` → Backup_ öffnen.
2. Das gewünschte Backup auswählen und auf **Restore** klicken.

> [!WARNING]
> Ein Restore überschreibt die bestehende VM! Im Zweifel das Backup zunächst als neue VM mit anderer ID wiederherstellen. Es empfiehlt sich, eine Wiederherstellung gelegentlich zu testen, denn ein Backup ist nur dann etwas wert, wenn der Restore im Ernstfall auch funktioniert.

## 16. Schlafende Dienste (Sablier)

Die Hardware reicht nicht, um alle Dienste dauerhaft laufen zu lassen. Deshalb **schlafen** die großen, selten genutzten Dienste, solange sie niemand verwendet, und werden beim ersten Aufruf automatisch gestartet. Das übernimmt [Sablier](https://sablierapp.dev) zusammen mit einem Plugin im Reverse Proxy (Traefik).

### Was schläft

| Gruppe      | Container                                                     | wach nach letzter Anfrage | Speicherlimit (zusammen) |
| ----------- | ------------------------------------------------------------- | ------------------------- | ------------------------ |
| `immich`    | immich-server, immich-ml, immich-postgres, immich-redis, apprise | 30 min                 | ca. 8,5 GB               |
| `jellyfin`  | jellyfin                                                      | 30 min                    | 4 GB                     |
| `grafana`   | grafana                                                       | 15 min                    | 768 MB                   |
| `collabora` | collabora (Office-Editor in OpenCloud)                        | 15 min, solange kein Dokument offen ist | 2 GB       |
| `lyftr`     | lyftr, lyftr-web (Trainingstagebuch)                          | 30 min                    | 320 MB                   |

Alles andere läuft weiter wie bisher: Traefik, Authelia, Vaultwarden, ntfy, Radicale, Homepage, Monitoring, OpenCloud (samt collaboration), Backup-Trigger. Vaultwarden, ntfy, Radicale und OpenCloud haben Clients, die ständig im Hintergrund synchronisieren – sie kämen nie zum Schlafen.

Bei **OpenCloud** kommt mehr dazu als die Sync-Clients (der Desktop-Client fragt standardmäßig alle 30 Sekunden nach Änderungen, die Handy-Apps ähnlich oft): OpenCloud bringt den Nachrichtenbus (NATS) mit, über den sich `collaboration` registriert – schliefe OpenCloud, verlöre `collaboration` die Verbindung und damit „Mit Collabora öffnen“. Der Start dauert bis zu 90 s (Healthcheck `start_period`), länger als Apps eine festgehaltene Anfrage abwarten (25 s), und Logins laufen über Authelia-OIDC: eine Weiterleitung auf eine Warteseite mitten im Login bricht ihn ab. Der Gewinn wäre dagegen klein, weil der eigentlich teure Teil, Collabora (bis 2 GB), schon schläft.

#### Sonderfall Collabora

Der collaboration-Dienst von OpenCloud fragt **alle 30 Sekunden** `https://office.<domain>/hosting/discovery` ab. Liefe das durch Sablier, schliefe Collabora nie ein; liefe es ins Leere, böte OpenCloud „Mit Collabora öffnen“ nicht mehr an, und nichts würde Collabora wecken. Deshalb gibt es den kleinen Dienst **`collabora-discovery`** (nginx, ca. 10 MB): Traefik leitet genau diesen Pfad dorthin, nginx holt die Antwort direkt bei Collabora und liefert die zuletzt gespeicherte aus, solange Collabora schläft. Geweckt wird Collabora erst, wenn jemand ein Dokument öffnet (der Editor-Iframe auf `office.<domain>`); solange ein Dokument offen ist, bleibt es wach.

Damit der Cache einmal gefüllt wird, **startet** `up` Collabora (statt es nur anzulegen); nach 30 Minuten schläft es ein.

**Einmal testen nach dem Einspielen:**

```bash
up
curl -skI https://office.<domain>/hosting/discovery | grep -i x-discovery-cache   # HIT/MISS/EXPIRED
docker stop collabora
curl -skI https://office.<domain>/hosting/discovery | grep -i x-discovery-cache   # muss STALE zeigen
```

Dass Collabora im Schlaf nicht erreichbar ist, protokolliert `collabora-discovery` absichtlich nicht (es wäre alle 30 Sekunden eine Fehlerzeile). Steht im Log dagegen **„Discovery fehlgeschlagen“**, ging die Anfrage wirklich schief, meist weil der Cache leer ist: `docker start collabora` und etwa eine Minute warten, die nächste Abfrage füllt ihn.

Danach in OpenCloud ein Dokument öffnen: Schläft Collabora, bleibt der Editor-Bereich beim ersten Mal einige Sekunden (auf schwacher Hardware bis zu 90) weiß, dann erscheint der Editor. Eine Warteseite wie bei den anderen Diensten gibt es hier absichtlich nicht: OpenCloud übergibt das Zugriffstoken für das Dokument per POST, und beim Neuladen der Warteseite ginge es verloren.

**Der Editor bleibt leer oder meldet einen Fehler:**

```bash
docker logs collabora --since 15m 2>&1 | grep -iE 'ssl|CheckFileInfo' | tail -20
docker logs collaboration --since 15m 2>&1 | grep -iE 'error|proof' | tail -20
```

- **`unable to get local issuer certificate`** (collabora): Collabora vertraut der lokalen CA nicht. Es holt die Dokumente per HTTPS bei `wopi.<domain>` und braucht dafür `/var/lib/apphost-ca/ca-bundle.crt` (`SSL_CERT_FILE` in `compose/cloud/collabora.yml`). `docker compose up -d --force-recreate collabora` hängt die Datei neu ein.
- **`GetFile: … 127.0.0.1:9158: connect: connection refused`** (collaboration): Der Datendienst von OpenCloud nennt eine Adresse, die nur im eigenen Container gilt. `STORAGE_USERS_DATA_SERVER_URL` und `STORAGE_USERS_HTTP_ADDR` in `compose/cloud/opencloud.yml` müssen gesetzt sein; `docker compose up -d opencloud` übernimmt sie.
- **`ProofKeys verification failed`** (collaboration): collaboration kennt noch einen früheren Signaturschlüssel von Collabora. Er wird nach einer Minute neu geholt; sonst `docker restart collaboration`. Der Schlüssel liegt im Volume `apphost_collabora_proof_key` und bleibt auch bei Updates gleich. Neu ausstellen:

  ```bash
  docker compose rm -sf collabora collabora-proof-key
  docker volume rm apphost_collabora_proof_key
  docker compose up -d collabora
  ```

- **„Failed to establish socket connection“, danach weiß, nach kurzem Warten geht es wieder:** Traefik hat die Verbindung des Editors abgewiesen. Status 429 in der folgenden Ausgabe heißt, dass eine der Grenzen `rate-limit-collabora` oder `in-flight-collabora` (`config/traefik/dynamic/middlewares.yml`) zu niedrig ist:

  ```bash
  sudo tail -20000 /var/log/traefik/access.log | jq -rR 'fromjson? | select(.RequestHost // "" | startswith("office.")) | [.DownstreamStatus, (.RequestPath | .[0:20])] | @tsv' | sort | uniq -c | sort -rn | head
  ```

- **Nichts davon:** `docker logs collabora-discovery` ansehen und prüfen, ob der Browser `https://office.<domain>` ohne Zertifikatswarnung öffnet. In einem eingebetteten Fenster zeigt er die Warnung nicht zum Wegklicken an.

Das Collabora-Image enthält seit 26.04 keine Shell: `docker exec -it collabora sh` geht nicht mehr. Logs kommen wie gewohnt aus `docker logs collabora`, Dateien aus dem Container mit `docker cp`.

Zurück zum Dauerbetrieb: die drei Sablier-Labels an `collabora` entfernen (siehe „Einen Dienst dauerhaft wach halten“).

### Wie es abläuft

1. **Einschlafen:** Gibt es für eine Gruppe die oben genannte Zeit keine Anfrage über Traefik, stoppt Sablier alle Container der Gruppe. Ihr RAM ist frei.
2. **Aufwecken:** Ruft jemand z. B. `https://photos.<domain>` auf, fragt Traefik bei Sablier nach. Sablier startet die Gruppe (zuerst die `depends_on`-Abhängigkeiten, z. B. Postgres vor Immich) und wartet, bis die Container `healthy` sind.
   - **Browser** sehen in der Zeit eine Warteseite, die sich selbst neu lädt (außer bei Collabora, siehe oben).
   - **Apps** (Immich-/Jellyfin-App) und Anfragen aus einer schon offenen Seite werden bis zu 25 s festgehalten. Dauert der Start länger, bekommen sie einen 504 und versuchen es von selbst erneut – der Start läuft im Hintergrund weiter.
3. **Wach bleiben:** Jede Anfrage verlängert die Zeit. Ein laufender Film hält Jellyfin wach, weil der Player alle paar Sekunden den Fortschritt meldet.

Erst durch Authelia bzw. das Rate-Limit, dann Sablier: Anfragen, die ohnehin abgewiesen würden, wecken nichts auf.

### Was sich im Betrieb ändert

- **`up`** legt die schlafenden Dienste nur an (`docker compose create`), startet sie aber nicht. Der Stack fährt damit deutlich schneller und mit viel weniger RAM hoch. `up-all` startet sie mit – Sablier legt sie nach 30 Minuten ohne Anfrage wieder schlafen. Das gilt auch für jeden anderen Start von außen (Neustart des Hosts, `docker start …`).
- **Erster Aufruf dauert länger:** Jellyfin braucht typischerweise 20–60 s, Immich (fünf Container, Postgres) eher 30–90 s.
- **Hintergrundaufgaben laufen nur im Wachzustand:** Immichs nächtliche Jobs (Thumbnails, Gesichter, Smart Search) sowie Jellyfins geplante Bibliotheks-Scans laufen nur, wenn der Dienst gerade wach ist.
- **Homepage:** Der Statuspunkt der schlafenden Dienste ist **orange**, solange sie schlafen (oder gerade aufwachen), grün, wenn sie wach sind, und rot nur, wenn ein wacher Dienst einen Fehler meldet. Die Abfrage läuft über den kleinen Dienst **`sablier-status`** (nginx, ca. 10 MB, `config/sablier-status/nginx.conf`): Er fragt den Container direkt, nicht über Traefik, und weckt deshalb nichts. Ist der Container nicht erreichbar, antwortet er mit dem Code 555, den `config/homepage/custom.css` orange färbt (Tooltip „HTTP-Status 555“). Ein Container, der beim Start immer wieder abstürzt, sieht dort genauso aus wie ein schlafender; dafür gibt es den Alert `TargetDownWhileAwake`. Ein Klick auf die Kachel weckt den Dienst.
- **Monitoring:** Für schlafende Container gibt es keinen `ContainerDown`-Alert (er wäre im Schlaf immer an). Stattdessen meldet `TargetDownWhileAwake`, wenn Immich oder Grafana **wach** sind, aber nicht antworten. Beim Aufwachen können kurz 504-Antworten auftauchen; `TraefikHighErrorRate` meldet sie erst, wenn sie fünf Minuten lang anhalten.
- **Datenbank-Backup:** `backup-db` (02:30) weckt `immich-postgres` für den Dump selbst auf; Sablier legt es danach wieder schlafen. Die SQLite-Dumps (Grafana, Lyftr) lesen direkt aus dem Volume und funktionieren auch im Schlaf.
- **Restore:** `restore-db` startet `immich-postgres` selbst, wenn es schläft.

### Nützliche Befehle

```bash
docker compose ps -a                     # alle Container, auch schlafende ("exited")
docker logs sablier --tail 50            # wer wurde wann geweckt / schlafen gelegt
docker start jellyfin                    # von Hand wecken (schläft nach 30 min wieder ein)
```

### Einen Dienst dauerhaft wach halten

Am Dienst die drei Labels `sablier.enable`, `sablier.group` und `traefik.docker.allownonrunning` entfernen, am Router die Middleware `sablier-<gruppe>@file` streichen, die Middleware in `config/traefik/dynamic/sablier.yml` löschen, den Dienst in `scripts/stack-up.sh` von `schlafend` in eine `phase` verschieben, in `config/prometheus/rules/alerts.yml` wieder eine `ContainerDown_<name>`-Regel anlegen und den `siteMonitor` der Homepage-Kachel wieder direkt auf den Container zeigen lassen (die `location` in `config/sablier-status/nginx.conf` streichen). Danach `up`. Die CI (Job „Dienst-Konfigurationen“) meldet, falls eine der Stellen vergessen wurde.

### Einen weiteren Dienst schlafen legen

1. Am Container (in `compose/…`):
   ```yaml
   labels:
     - "sablier.enable=true"
     - "sablier.group=<gruppe>"
     - "traefik.docker.allownonrunning=true"
     - "traefik.http.routers.<router>.middlewares=<bisherige Kette>,sablier-<gruppe>@file"
   ```
   Abhängigkeiten (Datenbank, Redis), die nur dieser Dienst nutzt, bekommen ebenfalls `sablier.enable=true` und dieselbe Gruppe, aber keine Traefik-Labels.
2. In `config/traefik/dynamic/sablier.yml` eine Middleware `sablier-<gruppe>` nach dem Muster der vorhandenen anlegen.
3. In `scripts/stack-up.sh` den Dienst aus seiner `phase` in die `schlafend`-Zeile verschieben.
4. In `config/prometheus/rules/alerts.yml` seine `ContainerDown_<name>`-Regel entfernen; hat er einen Prometheus-Scrape-Job, diesen in `TargetDown` ausnehmen und in `TargetDownWhileAwake` aufnehmen.
5. In `config/sablier-status/nginx.conf` eine `location = /<dienst>` mit dem Healthcheck-Pfad des Containers anlegen und in `config/homepage/services.yaml` den `siteMonitor` der Kachel auf `http://sablier-status:8080/<dienst>` umstellen (sonst ist der Punkt im Schlaf rot).
6. `up` – das erzeugt die geänderten Container neu.

Ein Dienst braucht einen Docker-Healthcheck, sonst lässt Sablier Anfragen durch, bevor er wirklich bereit ist.

### Sicherheit

Sablier muss Container starten und stoppen und hat dafür einen **eigenen** Socket-Proxy (`sablier-socket-proxy`) mit `POST=1`. Der Proxy filtert nur nach HTTP-Methode und Pfad, d. h. wer ihn erreicht, könnte auch Container anlegen – faktisch root auf dem Host. Deshalb hängen Proxy und Sablier allein im internen Netz `sablier-socket`; die Sablier-API erreicht nur Traefik (Netz `sablier-network`). Der bisherige `socket-proxy` bleibt unverändert lesend (`POST=0`). Sablier nimmt außerdem nur Anfragen für Container mit `sablier.enable=true` an (`--provider.reject-unlabeled-requests`).

### Wenn ein Dienst nicht mehr aufwacht

- **Traefik zeigt einen Fehler 500 „Sablier is unreachable“:** `docker ps --filter name=sablier` – laufen `sablier` und `sablier-socket-proxy`? Sonst `up`.
- **Fehler bei allen schlafenden Diensten direkt nach einem Traefik-Neustart:** Traefik lädt das Plugin beim Start von `plugins.traefik.io`. War die Seite nicht erreichbar, steht im Log `docker logs traefik | grep -i plugin` ein Fehler. Netz prüfen, dann `docker restart traefik`.
- **Warteseite hängt:** `docker logs sablier --tail 50` und `docker logs <dienst>` – meist wird der Container nicht `healthy`. Nach fünf Minuten bricht Sablier den Start ab.
- **Plugin-Version:** Sablier-Plugin `v1.6.0` (in `config/traefik/traefik.template.yml`) passt zu Traefik 3.8. Bei künftigen Traefik-Sprüngen die Plugin-Version mitprüfen – Renovate erkennt diese Zeile nicht.

---

# Anhang

## Quellen

Im Fließtext wird mit `[[n]]` auf die folgenden externen Quellen verwiesen. Die Nummerierung folgt der Reihenfolge der ersten Erwähnung im Dokument. Dieselben Quellen sind zusätzlich als BibTeX-Einträge in `Doku/Definitionen/literatur.bib` hinterlegt (Schlüssel jeweils in Klammern), damit sie bei Bedarf auch aus der LaTeX-Dokumentation zitiert werden können.

1. <a id="quelle-1"></a>Proxmox Server Solutions GmbH: _Proxmox VE Documentation_. https://pve.proxmox.com/pve-docs/ (`proxmoxve_docs`)
2. <a id="quelle-2"></a>Proxmox Server Solutions GmbH: _Backup and Restore (vzdump)_. https://pve.proxmox.com/pve-docs/chapter-vzdump.html (`proxmox_vzdump`)
3. <a id="quelle-3"></a>NixOS Foundation: _NixOS Manual_. https://nixos.org/manual/nixos/stable/ (`nixos_manual`)
4. <a id="quelle-4"></a>NixOS Foundation: _Release Channels_. https://channels.nixos.org/ (`nixos_channels`)
5. <a id="quelle-5"></a>Foxboron: _sbctl – Secure Boot Key Manager_. https://github.com/Foxboron/sbctl (`sbctl_github`)
6. <a id="quelle-6"></a>nix-community: _lanzaboote – Secure Boot for NixOS_. https://github.com/nix-community/lanzaboote (`lanzaboote_github`)
7. <a id="quelle-7"></a>Let's Encrypt (ISRG): _DNS-01 Challenge_. https://letsencrypt.org/docs/challenge-types/#dns-01-challenge (`letsencrypt_dns01`)
8. <a id="quelle-8"></a>Cloudflare: _Create an API Token_. https://developers.cloudflare.com/fundamentals/api/get-started/create-token/ (`cloudflare_api_token`)
9. <a id="quelle-9"></a>Traefik Labs: _ACME – Supported DNS Providers_. https://doc.traefik.io/traefik/https/acme/#providers (`traefik_acme_providers`)
10. <a id="quelle-10"></a>Authelia: _Documentation_. https://www.authelia.com/overview/prologue/introduction/ (`authelia_docs`)
11. <a id="quelle-11"></a>Immich: _OAuth/OIDC Configuration_. https://immich.app/docs/administration/oauth (`immich_oauth`)
12. <a id="quelle-12"></a>AIDE Project: _Advanced Intrusion Detection Environment_. https://aide.github.io/ (`aide_project`)
13. <a id="quelle-13"></a>Aqua Security: _Trivy Documentation_. https://trivy.dev/ (`trivy_docs`)
14. <a id="quelle-14"></a>Mend.io: _RenovateBot Documentation_. https://docs.renovatebot.com/ (`renovatebot_docs`)
