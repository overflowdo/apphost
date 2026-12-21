# Erzeugt DEKLARATIV eine lokale CA + ein Server-Zertifikat für die lokale Domain
# (Standard: apphost.lan + *.apphost.lan) nach /var/lib/apphost-ca – automatisch
# beim Boot bzw. bei `nixos-rebuild switch`, sofern noch nicht vorhanden.
#
# Warum: im rein lokalen Betrieb (kein Let's Encrypt) liefert Traefik sonst nur ein
# generisches self-signed Zertifikat, dem die OIDC-Backends (Grafana/Immich/
# Paperless) beim Server-zu-Server-Token-Call NICHT vertrauen. Mit einer eigenen CA:
#   - Traefik liefert ein von dieser CA signiertes Zertifikat aus
#     (config/traefik/dynamic/tls.yml -> defaultCertificate, Mount /certs-local).
#   - Die OIDC-Backends bekommen die CA gemountet und vertrauen ihr.
#     ACHTUNG beim Mechanismus: NODE_EXTRA_CA_CERTS (Immich) ERGÄNZT den
#     Truststore, REQUESTS_CA_BUNDLE (Paperless) und GF_..._TLS_CLIENT_CA
#     (Grafana) ERSETZEN ihn. Für die beiden erzeugt dieses Modul deshalb
#     zusätzlich ca-bundle.crt = System-CAs + lokale CA; sonst bricht deren
#     Token-Call, sobald Traefik ein Let's-Encrypt-Zertifikat ausliefert.
#   - Importiert man local-ca.crt in Browser/Handy, sind auch dort alle
#     Zertifikatswarnungen weg (Alias `ca` gibt die Datei aus).
#
# Kein Pi-hole nötig: reine lokale Krypto. Idempotent – bestehende Schlüssel bleiben.
{ config, lib, pkgs, ... }:
let
  # Fallback-Domain. Die tatsächliche Domain kommt zur Laufzeit aus
  # /opt/monorepo/.env (DOMAIN=...) – dieselbe Quelle, aus der auch Traefik und
  # die Compose-Router ihre Hostnamen ziehen. Sonst passt das Default-Zertifikat
  # bei abweichender Domain nicht (sniStrict: false kaschiert das nur).
  fallbackDomain = "apphost.lan";
  envFile   = "/opt/monorepo/.env";
  caDir     = "/var/lib/apphost-ca";
  # userns-remap: der Traefik-Container läuft als root (UID 0) -> Host-UID = Basis.
  remapBase = (import ../lib/userns.nix).remapBase;
  # Knopf auf https://ca.<domain>/renew/ (compose/infrastructure/ca-download.yml).
  # Eigenes Verzeichnis, NICHT unter caDir: der Container bekommt hier
  # Schreibrecht, und neben ca.key soll er nie etwas anlegen dürfen.
  # nginx-Unprivileged läuft als UID 101 -> Host remapBase + 101.
  webDir     = "/var/lib/apphost-ca-web";
  triggerUid = toString (remapBase + 101);
in {
  systemd.tmpfiles.rules = [
    "d ${webDir}          0755 root root -"
    "d ${webDir}/hook      0770 ${triggerUid} ${triggerUid} -"
    "d ${webDir}/hook/.tmp 0770 ${triggerUid} ${triggerUid} -"
  ];

  systemd.services.apphost-local-ca = {
    description = "Generate local CA + server certificate for the local domain";
    wantedBy = [ "multi-user.target" ];
    before   = [ "docker.service" ];
    # Der Dienst ist oneshot + RemainAfterExit, wird also nur neu gestartet, wenn
    # sich seine Definition ändert. Aktualisieren sich NUR die System-CAs, bliebe
    # ca-bundle.crt (siehe Schritt 3) bis zum nächsten Reboot auf dem alten
    # Stand. Der Trigger auf das System-CA-Bundle nagelt das fest: ändert es
    # sich, läuft der Dienst beim nächsten `nixos-rebuild switch` erneut.
    restartTriggers = lib.optional
      (config.environment.etc ? "ssl/certs/ca-certificates.crt")
      config.environment.etc."ssl/certs/ca-certificates.crt".source;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.openssl pkgs.coreutils pkgs.gnused pkgs.gnugrep pkgs.gawk ];
    script = ''
      set -euo pipefail

      # Domain aus der .env lesen (dieselbe, die Compose/Traefik verwenden).
      # "|| true": fehlt die .env (Erstinstallation), greift der Fallback unten,
      # statt dass der Dienst wegen set -e/pipefail abbricht.
      DOMAIN="$( { sed -n "s/^[[:space:]]*DOMAIN[[:space:]]*=[[:space:]]*//p" ${envFile} 2>/dev/null \
                   || true; } | head -1 | tr -d "\"' \r")"
      DOMAIN="''${DOMAIN:-${fallbackDomain}}"
      echo "local-ca: Domain = $DOMAIN"

      mkdir -p ${caDir}
      cd ${caDir}

      # Passt ein vorhandenes Server-Zertifikat nicht mehr zur Domain (z.B. weil
      # DOMAIN in der .env geändert wurde), wird es neu ausgestellt. Die CA selbst
      # bleibt bestehen – sonst müsste sie auf allen Geräten neu importiert werden.
      if [ -f apphost.crt ] \
         && ! openssl x509 -in apphost.crt -noout -text | grep -q "DNS:$DOMAIN\b"; then
        echo "local-ca: Zertifikat passt nicht zu $DOMAIN -> wird neu ausgestellt"
        rm -f apphost.crt apphost.key
      fi

      # 1. CA (Schlüssel + selbstsigniertes Root-Zertifikat, 10 Jahre).
      #    basicConstraints CA:TRUE + keyUsage keyCertSign sind PFLICHT, sonst
      #    lehnen Browser die CA ab (auch wenn Go/Grafana sie via CertPool
      #    akzeptiert -> "nicht sicher" trotz Import). Explizit via -addext, weil
      #    der Default je nach openssl.cnf diese Extensions NICHT setzt.
      if [ ! -f ca.key ] || [ ! -f local-ca.crt ]; then
        openssl genrsa -out ca.key 4096
        openssl req -x509 -new -nodes -key ca.key -sha256 -days 3650 \
          -subj "/O=AppHost/CN=AppHost Local CA" \
          -addext "basicConstraints=critical,CA:TRUE" \
          -addext "keyUsage=critical,keyCertSign,cRLSign" \
          -addext "subjectKeyIdentifier=hash" \
          -out local-ca.crt
      fi

      # 2. Server-Zertifikat für $DOMAIN + *.$DOMAIN (825 Tage, von der CA signiert)
      if [ ! -f apphost.key ] || [ ! -f apphost.crt ]; then
        openssl genrsa -out apphost.key 2048
        openssl req -new -key apphost.key -subj "/CN=$DOMAIN" -out apphost.csr
        {
          printf 'basicConstraints=CA:FALSE\n'
          printf 'keyUsage=critical,digitalSignature,keyEncipherment\n'
          printf 'extendedKeyUsage=serverAuth\n'
          printf 'subjectAltName=DNS:%s,DNS:*.%s\n' "$DOMAIN" "$DOMAIN"
          printf 'subjectKeyIdentifier=hash\n'
          printf 'authorityKeyIdentifier=keyid,issuer\n'
        } > san.ext
        openssl x509 -req -in apphost.csr -CA local-ca.crt -CAkey ca.key \
          -CAcreateserial -days 825 -sha256 -extfile san.ext -out apphost.crt
        rm -f apphost.csr san.ext
      fi

      # 3. Kombiniertes Bundle: System-CAs + lokale CA.
      #    Grund: Optionen wie REQUESTS_CA_BUNDLE (Paperless) oder
      #    GF_AUTH_GENERIC_OAUTH_TLS_CLIENT_CA (Grafana) ERSETZEN den
      #    Truststore, sie ergänzen ihn nicht. Zeigen sie nur auf local-ca.crt,
      #    funktioniert der OIDC-Token-Call zwar im rein lokalen Betrieb, bricht
      #    aber in dem Moment, in dem Traefik ein Let's-Encrypt-Zertifikat
      #    ausliefert (echte Domain + Cloudflare-Token – der Weg, den
      #    install.sh ausdrücklich offenhält). Mit diesem Bundle gilt beides.
      #    Wird bei jedem Lauf neu geschrieben, damit Aktualisierungen der
      #    System-CAs mitkommen.
      #    VORHER AUFRÄUMEN: Startet ein Container mit
      #    "- /var/lib/apphost-ca/ca-bundle.crt:/certs/ca-bundle.crt:ro", bevor
      #    diese Datei existiert, legt Docker an der Stelle ein VERZEICHNIS an.
      #    Danach ist `mv -f datei verzeichnis` kein Fehler mehr – mv schiebt die
      #    Datei stillschweigend HINEIN. Das Bundle landete also in
      #    ca-bundle.crt/ca-bundle.crt.tmp, während Grafana, Paperless und
      #    collaboration weiterhin ein Verzeichnis als Truststore gemountet
      #    bekamen: TLS-Prüfung dauerhaft kaputt, ohne dass irgendetwas abstürzt.
      #    Deshalb hier wegräumen (Inhalt kann nur unser eigener Rest sein) und
      #    unten mit -T schreiben, damit derselbe Fehler künftig laut scheitert
      #    statt sich zu verstecken.
      if [ -d ca-bundle.crt ]; then
        echo "local-ca: ca-bundle.crt ist ein Verzeichnis (von Docker angelegt) – wird entfernt"
        rm -rf ca-bundle.crt
      fi
      if [ -f /etc/ssl/certs/ca-certificates.crt ]; then
        cat /etc/ssl/certs/ca-certificates.crt local-ca.crt > ca-bundle.crt.tmp
        mv -fT ca-bundle.crt.tmp ca-bundle.crt
      else
        cp -fT local-ca.crt ca-bundle.crt
      fi

      # 4. Rechte:
      #    - local-ca.crt ist öffentlich -> 0644, jeder Container darf es lesen.
      #    - apphost.key/.crt liest der Traefik-Container (userns-root = ${toString remapBase}).
      #    - ca.key ist der Vertrauensanker -> nur root, nie gemountet.
      chmod 0644 local-ca.crt apphost.crt ca-bundle.crt
      chown ${toString remapBase}:${toString remapBase} apphost.key apphost.crt
      chmod 0640 apphost.key
      chmod 0600 ca.key

      # 5. Status für https://ca.<domain>/renew/: was gerade gilt (Ablaufdaten,
      #    Fingerabdruck). Nur öffentliche Angaben – nichts aus ca.key.
      if [ -d ${webDir} ]; then
        ca_fp="$(openssl x509 -in local-ca.crt -noout -fingerprint -sha256 | cut -d= -f2)"
        ca_end="$(date -d "$(openssl x509 -in local-ca.crt -noout -enddate | cut -d= -f2)" +%s)"
        ca_start="$(date -d "$(openssl x509 -in local-ca.crt -noout -startdate | cut -d= -f2)" +%s)"
        srv_end="$(date -d "$(openssl x509 -in apphost.crt -noout -enddate | cut -d= -f2)" +%s)"
        srv_start="$(date -d "$(openssl x509 -in apphost.crt -noout -startdate | cut -d= -f2)" +%s)"
        srv_san="$(openssl x509 -in apphost.crt -noout -ext subjectAltName \
                   | awk 'NR > 1' | tr -d ' ' | sed 's/DNS://g')"
        printf '{"domain":"%s","ca_fingerprint":"%s","ca_not_before":%s,"ca_not_after":%s,"server_names":"%s","server_not_before":%s,"server_not_after":%s,"generated":%s}\n' \
          "$DOMAIN" "$ca_fp" "$ca_start" "$ca_end" "$srv_san" "$srv_start" "$srv_end" "$(date +%s)" \
          > ${webDir}/status.json.tmp
        chmod 0644 ${webDir}/status.json.tmp
        mv -fT ${webDir}/status.json.tmp ${webDir}/status.json
      fi
    '';
  };

  # Der Knopf auf https://ca.<domain>/renew/. Der ca-download-Container legt
  # hook/server bzw. hook/ca an, diese Unit sieht das und startet die
  # Erneuerung. Der INHALT der Datei wird nie gelesen. Schlimmster Fall bei
  # einem übernommenen Container: Zertifikate werden öfter als nötig erneuert.
  # Geschützt ist /renew/ per Authelia mit zweitem Faktor
  # (config/authelia/configuration.yml), denn "neue CA" heißt: jedes Gerät
  # muss sie neu importieren.
  systemd.paths.apphost-local-ca-renew-trigger = {
    description = "Watch for the renew buttons on ca.<domain>/renew/";
    wantedBy = [ "paths.target" ];
    pathConfig = {
      PathExists = [ "${webDir}/hook/server" "${webDir}/hook/ca" ];
      Unit = "apphost-local-ca-renew.service";
    };
  };

  # Dieselbe Logik wie der Alias `ca-neu` – eine Implementierung für beide Wege.
  systemd.services.apphost-local-ca-renew = {
    description = "Renew local server certificate or CA (button on ca.<domain>/renew/)";
    after = [ "docker.service" ];
    path  = [ pkgs.docker pkgs.systemd pkgs.coreutils pkgs.gawk pkgs.findutils pkgs.bash ];
    onFailure = [ "apphost-notify-failure@%n.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.bash}/bin/bash /opt/monorepo/scripts/renew-local-ca.sh --from-hook";
    };
    unitConfig.ConditionPathExists = "/opt/monorepo/scripts/renew-local-ca.sh";
  };
}
