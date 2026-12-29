{ config, pkgs, lib, ... }:
{
  imports = [
    ./hardware-configuration.nix
    ./modules/security.nix
    ./modules/docker.nix
    ./modules/networking.nix
    ./modules/secureboot.nix
    ./modules/media-disk.nix
    ./modules/media-dirs.nix
    ./modules/local-ca.nix
    ./modules/backup.nix
  ];

  # System
  # Bleibt beim Upgrade auf eine neue NixOS-Version stehen: Der Wert hält fest,
  # mit welcher Version die Daten auf der Platte angelegt wurden, nicht welche
  # Version läuft (die steht in flake.nix).
  system.stateVersion = "26.05";

  nixpkgs.config = {
    allowUnfree = false;
    allowUnfreePredicate = pkg: builtins.elem (lib.getName pkg) [
      "corefonts"
      "vista-fonts"
    ];
  };

  # Bootloader systemd-boot
  boot = {
    loader = {
      systemd-boot = {
        enable       = true;
        editor       = false;          # verhindert Passwort-Bypass
        consoleMode  = "max";
        configurationLimit = 10;
      };
      efi.canTouchEfiVariables = true;
      timeout = 5;
    };

    # Hardened Kernel wurde mit 26.05 deaktiviert, weil er nicht mehr maintained wird. Stattdessen wird der Standard-Kernel mit Hardened-Optionen genutzt. Wenn der hardened Kernel wieder verfügbar ist, ggf wieder aktivieren?
    #kernelPackages = pkgs.linuxPackages_hardened;

    # Kernel-Module für Container-Betrieb
    kernelModules = [
      "br_netfilter"
      "overlay"
      "nf_conntrack"
      "vhost_vsock"   # Kata Containers braucht vsock
      "kvm_amd"       # oder kvm_intel je nach CPU
      "dm_crypt"
      # Diese Module müssen hier stehen, weil security.lockKernelModules = true
      # (modules/security.nix) das Nachladen NACH dem Boot unterbindet: Docker
      # kann seine iptables-/nftables-Regeln sonst nicht anlegen und
      # `docker compose up` scheitert. Das ist die bewusste Kehrseite der
      # Härtung, keine Übergangslösung – wenn ein künftiges Docker-Feature ein
      # weiteres Modul braucht, gehört es HIER hinein (Fehlerbild: "modprobe:
      # operation not permitted" im Journal beim Anlegen eines Netzwerks).
      "nf_nat"
      "iptable_nat"
      "iptable_filter"
      "ip6table_nat"
      "ip6table_filter"
      "xt_nat"
      "xt_MASQUERADE"
      "xt_addrtype"
      "xt_conntrack"
      "xt_multiport"
      "xt_tcpudp"
    ];

    # Ungenutzte/gefährliche Module blacklisten (CIS Benchmark)
    blacklistedKernelModules = [
      # Selten genutzte Netzwerk-Protokolle
      "dccp" "sctp" "rds" "tipc" "n-hdlc" "ax25" "netrom" "x25" "atm"
      "ieee802154" "rose" "econet" "af_802154" "ipx" "appletalk" "psnap"
      # Seltene Dateisysteme
      "cramfs" "freevxfs" "jffs2" "hfs" "hfsplus" "udf"
      # Netzwerk-Dateisysteme
      "cifs" "nfs" "nfsv3" "nfsv4" "gfs2" "ksmbd"
      # Hardware
      "bluetooth" "btusb"
      "usb-storage" "uas" # Auskommentieren falls USB-Storage jemals gebraucht wird
      "firewire-core"
    ];

    # Kernel-Parameter – Härtung auf Boot-Ebene
    kernelParams = [
      # KASLR, SMEP, SMAP
      "randomize_va_space=2"
      "pti=on"                         # Page Table Isolation (Meltdown)
      "vsyscall=none"                  # Keine vsyscall-Page
      "debugfs=off"                    # Keine Debug-Informationen

      # volle Spectre/Meltdown Mitigations
      "spec_store_bypass_disable=on"
      "tsx=off"
      "tsx_async_abort=full,nosmt"
      "mds=full,nosmt"
      "l1tf=full,force"
      "retbleed=auto,nosmt"

      # Kernel Lockdown
      # Kein "module.sig_enforce=1": nixpkgs baut den Kernel ohne
      # CONFIG_MODULE_SIG (Reproduzierbarkeit), der Parameter existiert dort gar
      # nicht und wurde wirkungslos durchgereicht. Aus demselben Grund blockiert
      # lockdown=confidentiality hier auch keine unsignierten Module – sonst
      # wäre Docker nicht startbar. Modul-Nachladen unterbindet stattdessen
      # security.lockKernelModules (modules/security.nix).
      "lockdown=confidentiality"

      # IOMMU (verhindert DMA-Angriffe)
      "iommu=force"
      "amd_iommu=on"  
      "intel_iommu=on"
      "iommu.passthrough=0"

      # Heap-Schutz
      "page_alloc.shuffle=1"
      "page_poison=1"
      "slub_debug=FZP"
      "init_on_alloc=1"
      "init_on_free=1"

      # EFI/PCI
      "efi=disable_early_pci_dma"

      # Auditierung
      "audit=1"
    ];

    # Sysctls
    kernel.sysctl = {
      # Netzwerk-Härtung
      "net.ipv4.conf.all.rp_filter"                   = 1;
      "net.ipv4.conf.default.rp_filter"               = 1;
      "net.ipv4.conf.all.accept_source_route"         = 0;
      "net.ipv4.conf.default.accept_source_route"     = 0;
      "net.ipv6.conf.all.accept_source_route"         = 0;
      "net.ipv4.conf.all.send_redirects"              = 0;
      "net.ipv4.conf.default.send_redirects"          = 0;
      "net.ipv4.conf.all.accept_redirects"            = 0;
      "net.ipv4.conf.default.accept_redirects"        = 0;
      "net.ipv4.conf.all.secure_redirects"            = 0;
      "net.ipv4.conf.default.secure_redirects"        = 0;
      "net.ipv6.conf.all.accept_redirects"            = 0;
      "net.ipv6.conf.default.accept_redirects"        = 0;
      "net.ipv4.conf.all.log_martians"                = 1;
      "net.ipv4.conf.default.log_martians"            = 1;
      "net.ipv4.icmp_echo_ignore_broadcasts"          = 1;
      "net.ipv4.icmp_ignore_bogus_error_responses"    = 1;
      "net.ipv4.tcp_syncookies"                       = 1;
      "net.ipv4.tcp_rfc1337"                          = 1;
      "net.ipv4.tcp_timestamps"                       = 0;   # Verhindert Uptime-Fingerprinting
      "net.ipv4.tcp_fin_timeout"                      = 15;
      "net.ipv4.tcp_keepalive_time"                   = 300;
      "net.ipv4.tcp_keepalive_probes"                 = 5;
      "net.ipv4.tcp_keepalive_intvl"                  = 15;
      "net.ipv4.tcp_max_syn_backlog"                  = 4096;
      "net.ipv4.tcp_syn_retries"                      = 2;
      "net.ipv4.tcp_synack_retries"                   = 2;
      # BPF-JIT ist unten komplett aus (net.core.bpf_jit_enable = 0); harden=2
      # greift also aktuell nicht und steht hier nur als Netz für den Fall, dass
      # der JIT je wieder eingeschaltet wird.
      "net.core.bpf_jit_harden"                       = 2;
      "net.ipv4.conf.all.arp_ignore"                  = 1;
      "net.ipv4.conf.all.arp_announce"                = 2;
      "net.ipv4.neigh.default.gc_thresh3"             = 8192;
      "net.ipv4.neigh.default.gc_thresh2"             = 4096;
      "net.ipv4.neigh.default.gc_thresh1"             = 2048;

      # IPv6 Härtung
      "net.ipv6.conf.all.accept_ra"                   = 0;
      "net.ipv6.conf.default.accept_ra"               = 0;
      "net.ipv6.conf.all.autoconf"                    = 0;
      "net.ipv6.conf.default.autoconf"                = 0;

      # Container-Networking aktivieren
      "net.ipv4.ip_forward"                           = 1;
      "net.bridge.bridge-nf-call-iptables"            = 1;
      "net.bridge.bridge-nf-call-ip6tables"           = 1;

      # Kernel/Memory-Härtung
      "kernel.kptr_restrict"             = 2;      # Keine Kernel-Pointer-Leaks
      "kernel.dmesg_restrict"            = 1;      # dmesg nur für root
      "kernel.unprivileged_bpf_disabled" = 1;      # eBPF nur privilegiert
      "net.core.bpf_jit_enable"          = 0;       # BPF JIT deaktiviert (macht bpf_jit_harden oben gegenstandslos)
      "kernel.perf_event_paranoid"       = 3;      # Keine Perf-Events für normale User
      "kernel.randomize_va_space"        = 2;
      "vm.mmap_rnd_bits"                 = 32;
      "vm.mmap_rnd_compat_bits"          = 16;
      "kernel.yama.ptrace_scope"         = 2;      # Nur PTRACE_TRACEME
      "kernel.sysrq"                     = 0;      # SysRq komplett deaktiviert
      "fs.suid_dumpable"                 = 0;      # Keine Core-Dumps für setuid
      "fs.protected_hardlinks"           = 1;
      "fs.protected_symlinks"            = 1;
      "fs.protected_fifos"               = 2;
      "fs.protected_regular"             = 2;
      "vm.swappiness"                    = 10;
      "kernel.pid_max"                   = 65536;
      # kernel.unprivileged_userns_clone gibt es hier NICHT: das ist ein
      # Debian-Patch-Sysctl, im Mainline-Kernel existiert der Knoten nicht ->
      # systemd-sysctl loggte bei jedem Boot nur einen Fehler. User-Namespaces
      # für Docker regelt security.allowUserNamespaces (modules/security.nix).

      # Puffer für Docker-Netzwerk
      "net.core.rmem_max" = 16777216;
      "net.core.wmem_max" = 16777216;
      "net.ipv4.tcp_rmem" = "4096 87380 16777216";
      "net.ipv4.tcp_wmem" = "4096 65536 16777216";

      # Overcommit für Valkey
      "vm.overcommit_memory" = 1;
    };
  };

  # Locale & Zeitzone
  i18n = {
    defaultLocale  = "de_DE.UTF-8";
    supportedLocales = [ "de_DE.UTF-8/UTF-8" "en_US.UTF-8/UTF-8" ];
  };
  time.timeZone = "Europe/Berlin";

  # Benutzer immutable, kein mutableUsers
  users = {
    mutableUsers = false;

    users = {
      # Haupt-Administratorkonto
      apphost = {
        isNormalUser    = true;
        home            = "/home/apphost";
        createHome      = true;
        extraGroups     = [ "docker" "systemd-journal" "wheel" ];
        shell           = pkgs.bash;
        openssh.authorizedKeys.keys = import ./ssh-key.nix;
        hashedPasswordFile = "/etc/apphost-password-hash";
      };

      # Root-Login vollständig sperren
      root = {
        hashedPassword = "!";
        openssh.authorizedKeys.keys = [];
      };
    };

    # Docker-Gruppe
    groups.docker = {};
  };

  # System-Pakete
  environment.systemPackages = with pkgs; [
    # Basis-Tools
    vim nano curl wget git htop iotop
    lsof netcat-gnu nmap tcpdump
    tmux screen unzip zip
    jq yq rsync rclone

    # Sicherheits-Tools
    apparmor-utils
    audit
    lynis           # Security-Audit
    aide            # File-Integrity-Monitoring

    # Container-Tools
    docker-compose
    skopeo

    # Monitoring/Diagnose
    sysstat
    prometheus-node-exporter

    # Kryptographie
    gnupg
    age
    openssl
    qrencode        # TOTP-QR-Code im Terminal (Alias secrets)

    # Netzwerk
    iptables
    nftables
    iproute2
    bridge-utils
  ];

  # Fonts (Collabora benutzt unfree fonts fürs rendern)
  fonts.fontDir.enable = true;
  fonts.fontconfig.enable = false;
  fonts.packages = with pkgs; [
    corefonts
    vista-fonts
  ];

  # Shell-Aliase
  environment.shellAliases = {
    # Updates aus dem Repo holen (nur apphost/-Pfad, siehe install.sh)
    pull = "cd /opt/monorepo && sudo git pull";

    # NixOS rebuilden
    rebuild      = "sudo nixos-rebuild switch --flake path:/opt/monorepo#apphost";
    rebuild-boot = "sudo nixos-rebuild boot   --flake path:/opt/monorepo#apphost";

    # Updates holen, Flake-Inputs aktualisieren + sofort rebuilden
    update = "pull && cd /opt/monorepo && sudo nix flake update && sudo nixos-rebuild switch --flake path:/opt/monorepo#apphost";

    # Nix-Store aufräumen
    gc = "sudo nix-collect-garbage --delete-older-than 30d && sudo nix store optimise";

    # Docker-Stack – "up" startet GESTAFFELT (schwere USB-/RAM-Dienste
    # nacheinander, mit Health-Wait dazwischen), damit nicht alle gleichzeitig
    # auf die USB-Platte schreiben + RAM spiken. "up-all" = alles auf einmal.
    # Schlafende Dienste (Sablier) legt "up" nur an; "up-all" startet sie mit,
    # Sablier legt sie nach 30 Minuten ohne Anfrage wieder schlafen.
    up     = "cd /opt/monorepo && bash scripts/stack-up.sh";
    # ensure-secrets.sh auch hier: fehlt eine der acht per Bind-Mount
    # eingehängten Secret-Dateien, legt Docker an ihrer Stelle ein Verzeichnis
    # an und der betroffene Container startet stillschweigend kaputt.
    up-all = "cd /opt/monorepo && bash scripts/ensure-secrets.sh && docker compose up -d";
    down   = "cd /opt/monorepo && docker compose down";
    logs = "cd /opt/monorepo && docker compose logs -f";

    # Lokale CA ausgeben (zum Import in Browser/Handy gegen die Zertifikatswarnung).
    # Vom PC direkt ziehen: scp apphost@<VM-IP>:/var/lib/apphost-ca/local-ca.crt .
    ca = "cat /var/lib/apphost-ca/local-ca.crt";
    # Server-Zertifikat neu ausstellen (Geräte müssen nichts neu importieren);
    # "ca-neu --ca" erzeugt eine komplett neue CA. Gleiches wie die Knöpfe auf
    # https://ca.<domain>/renew/. Nötig, weil ein rebuild vorhandene Zertifikate
    # absichtlich stehen lässt.
    ca-neu = "sudo bash /opt/monorepo/scripts/renew-local-ca.sh";

    # Alle Passwörter/Tokens (aus .env + secrets/) an einem Ort anzeigen
    secrets = "cd /opt/monorepo && bash scripts/show-secrets.sh";

    # Alle ntfy-Themen mit Zweck, Priorität und Adresse (aus config/ntfy/topics.conf)
    ntfy = "bash /opt/monorepo/scripts/ntfy-topics.sh";

    # Datenbank-Dumps von Hand ziehen (läuft sonst täglich 02:30 per Timer).
    # Der Proxmox-Snapshot allein ist nur crash-, nicht anwendungskonsistent.
    backup-db = "sudo bash /opt/monorepo/scripts/backup-databases.sh";

    # Nutzdaten (/mnt/media, Volumes, Repo) auf die angesteckte Wechselplatte.
    # Läuft ohnehin von allein, sobald eine Platte steckt – das hier ist der
    # Weg ohne Warten, identisch zum Knopf auf https://backup.<domain>.
    backup-now = "sudo systemctl start apphost-media-backup-forced.service && journalctl -fu apphost-media-backup-forced.service";
    backup-status = "cat /var/lib/apphost-backup/web/status.json 2>/dev/null || echo 'noch kein Backup gelaufen'";

    # Der EINZIGE manuelle Schritt auf der VM-Seite: die Zugangsdaten zum
    # Proxmox Backup Server. Die kommen von der anderen Maschine und können
    # nicht im Repo liegen. Das Skript fragt nur, was fehlt, und prüft danach
    # die komplette Kette – gefahrlos jederzeit wiederholbar.
    backup-setup = "sudo bash /opt/monorepo/scripts/backup-setup.sh";
    backup-check = "sudo bash /opt/monorepo/scripts/backup-setup.sh --check";

    # Datenbanken aus den Dumps zurückspielen. Ohne Argument zeigt es die Hilfe.
    restore-db = "sudo bash /opt/monorepo/scripts/restore-databases.sh";

    # Übersicht aller Verwaltungsbefehle
    help = "bash /opt/monorepo/scripts/help.sh";

    # Schnellstatus
    status = "systemctl status --no-pager docker && docker ps";

    # Secrets neu generieren (nach Passwortänderungen in .env)
    regen-secrets = "cd /opt/monorepo && bash scripts/update-secrets-authelia.sh && bash scripts/update-secrets-ntfy.sh && bash scripts/update-secrets-radicale.sh";
  };

  # SSH – maximale Härtung
  services.openssh = {
    enable = true;
    openFirewall = false;  # Firewall manuell verwaltet (networking.nix)

    settings = {
      # Authentifizierung
      PermitRootLogin              = "no";
      PasswordAuthentication       = false;
      KbdInteractiveAuthentication = false;
      PubkeyAuthentication         = true;

      # Sitzungs-Härtung
      X11Forwarding                = false;
      AllowTcpForwarding           = "no";
      AllowAgentForwarding         = false;
      PermitTunnel                 = "no";
      PermitUserEnvironment        = false;
      MaxAuthTries                 = 3;
      MaxSessions                  = 3;
      LoginGraceTime               = 30;
      ClientAliveInterval          = 300;
      ClientAliveCountMax          = 2;
      TCPKeepAlive                 = false;

      # Nur starke Algorithmen
      Ciphers = [
        "chacha20-poly1305@openssh.com"
        "aes256-gcm@openssh.com"
        "aes128-gcm@openssh.com"
      ];
      KexAlgorithms = [
        "mlkem768x25519-sha256"               # PQ-hybrid. Todo: Only PQ? 
        "sntrup761x25519-sha512@openssh.com"  # PQ-hybrid. Todo: Only PQ? 
        "curve25519-sha256"
        "curve25519-sha256@libssh.org"
        "diffie-hellman-group16-sha512"
        "diffie-hellman-group18-sha512"
      ];
      Macs = [
        "hmac-sha2-512-etm@openssh.com"
        "hmac-sha2-256-etm@openssh.com"
      ];

      # Banner
      Banner = "/etc/ssh/banner.txt";
    };

    hostKeys = [
      { type = "ed25519"; path = "/etc/ssh/ssh_host_ed25519_key"; }
      { type = "rsa"; bits = 4096; path = "/etc/ssh/ssh_host_rsa_key"; }
    ];
  };

  # SSH-Banner (rechtliche Absicherung)
  environment.etc."ssh/banner.txt".text = ''
    ╔══════════════════════════════════════════════════════════════╗
    ║         AUTORISIERTER ZUGRIFF IST AUSSCHLIESSLICH            ║
    ║         FÜR BERECHTIGTE BENUTZER GESTATTET.                  ║
    ║         Alle Aktivitäten werden protokolliert.               ║
    ╚══════════════════════════════════════════════════════════════╝
  '';

  # Automatische Updates: AUS.
  #
  # Vorher stand hier enable = true mit flake = "/opt/monorepo". Das ist ein
  # lokaler Pfad – nixos-upgrade holt von dort nichts, es macht kein `git pull`
  # und aktualisiert auch die Flake-Inputs nicht. Der tägliche 04:30-Lauf hat
  # also nur immer wieder dieselbe, bereits gebaute Generation erzeugt: eine
  # Update-Automatik, die keine Updates einspielt, aber so aussieht.
  #
  # Aktualisiert wird bewusst von Hand über den `update`-Alias (siehe oben):
  #   git pull + nix flake update + nixos-rebuild switch
  # Wer es wirklich automatisch will, braucht einen Timer, der VORHER `git -C
  # /opt/monorepo pull` ausführt – das heißt aber auch: jeder Push ins Repo
  # deployt ungeprüft auf den Host.
  system.autoUpgrade.enable = false;

  # Journal mit persistenten Logs, 4GB Limit
  # settings statt extraConfig: seit NixOS 26.11 gibt es extraConfig hier nicht
  # mehr, der Build bricht damit ab.
  services.journald.settings.Journal = {
    Storage         = "persistent";
    Compress        = true;
    SystemMaxUse    = "4G";
    SystemKeepFree  = "1G";
    MaxRetentionSec = "3months";
    ForwardToSyslog = false;
    Audit           = true;
  };

  # Nix-Daemon Härtung & GC
  nix = {
    gc = {
      automatic = true;
      dates     = "weekly";
      options   = "--delete-older-than 30d";
    };

    settings = {
      auto-optimise-store      = true;
      experimental-features    = [ "nix-command" "flakes" ];
      allowed-users            = [ "@wheel" "apphost" ];
      trusted-users            = [ "root" ];
      sandbox                  = true;
      max-jobs                 = "auto";
      cores                    = 0;
      substituters             = [ "https://cache.nixos.org" ];
      trusted-public-keys      = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
      ];
    };
  };

  # Chrony (Network Time Secure also NTP via TLS)
  services.chrony = {
    enable = true;
    servers = [];  # NTS-Server werden in extraConfig definiert
    extraConfig = ''
      # NTS-authentifizierte Server (erfordern kein UDP 123 – nur TCP 443/4460)
      server time.cloudflare.com iburst nts
      server nts.netnod.se iburst nts
      server ptbtime1.ptb.de iburst nts

      # NTS-Schlüssel zwischen Neustarts zwischenspeichern
      ntsdumpdir /var/lib/chrony

      makestep 1.0 3
      maxdistance 1.5
      leapsecmode slew
      maxslewrate 1000
      authselectmode require
    '';
  };
  services.timesyncd.enable = false; # Chrony ersetzt timesyncd

  # DNS muss vor chrony verfügbar sein (sonst scheitert initstepslew)
  systemd.services.chronyd.after = [
    "network-online.target"
    "nss-lookup.target"
  ];
  systemd.services.chronyd.wants = [ "network-online.target" ];

  # PAM – Login-Limits
  security.pam = {
    loginLimits = [
      { domain = "*"; type = "hard"; item = "core";    value = "0";     }
      { domain = "*"; type = "hard"; item = "nofile";  value = "65536"; }
      { domain = "*"; type = "soft"; item = "nofile";  value = "32768"; }
    ];
  };
}
