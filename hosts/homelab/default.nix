{ config, ... }:

{
  imports = [
    # Hardware & Storage
    ./hardware.nix
    ./disk.nix

    # Core & Impermanence
    ../../modules/core
    ../../modules/core/impermanence.nix

    # Security
    ../../modules/security/sshd.nix
    ../../modules/security/firewall.nix
    ../../modules/security/sops.nix
    ./secrets.nix
    ../../modules/security/acme.nix
    ../../modules/security/anubis.nix
    ../../modules/security/crowdsec.nix

    # Networking & Ingress
    ../../modules/services/network/wireguard-vps.nix
    ../../modules/services/network/traefik.nix
    ../../modules/services/network/guacamole.nix
    ../../modules/services/network/dhbw-vpn.nix

    # Centralized Databases & Cache
    ../../modules/services/databases/postgres.nix
    ../../modules/services/databases/valkey.nix

    # Media & Streaming
    ../../modules/services/media/jellyfin.nix
    ../../modules/services/media/arr.nix
    ../../modules/services/media/navidrome.nix
    ../../modules/services/media/tubearchivist.nix
    ../../modules/services/media/audiobookshelf.nix
    ../../modules/services/media/kavita.nix

    # Automation & Apps
    ../../modules/services/automation/home-assistant.nix
    ../../modules/services/automation/n8n.nix
    ../../modules/services/apps/forgejo.nix
    ../../modules/services/apps/adguard.nix
    ../../modules/services/apps/searxng.nix
    ../../modules/services/apps/thelounge.nix
    ../../modules/services/apps/homepage.nix
    ../../modules/services/apps/paperless.nix
    ../../modules/services/apps/ycast.nix
    ../../modules/services/apps/mealie.nix
    ../../modules/services/apps/matrix.nix
    ../../modules/services/apps/lemmy.nix
    ../../modules/services/apps/kiwix.nix

    # Containers (Podman)
    ../../modules/services/containers/podman.nix
    ../../modules/services/containers/immich.nix
    ../../modules/services/containers/authentik.nix
    ../../modules/services/containers/archivebox.nix
    ../../modules/services/containers/misc.nix
    ../../modules/services/containers/calagopus.nix
    ../../modules/services/containers/gitlab-time-analysis.nix
    ../../modules/services/containers/roomfinder-api.nix
    ../../modules/services/containers/nextcloud-archiver.nix
    ../../modules/services/containers/archive-viewer.nix
    ../../modules/services/containers/angi.nix
    ../../modules/services/containers/netronome.nix
    ../../modules/services/containers/internet-tracker.nix
    ../../modules/services/containers/thchat.nix

    # Virtual Machines (MicroVM)
    ../../modules/services/vms/common.nix
    ../../modules/services/vms/calagopus-wings
    ../../modules/services/vms/forgejo-runner

    # Backup
    ./backup.nix

    # Monitoring & Metrics
    ../../modules/services/monitoring
  ];

  networking.hostName = "homelab";
  networking.domain = "dominikstahl.dev";

  # ACME Wildcard Certificate for Homelab Services
  security.acme.certs."dominikstahl.dev" = {
    domain = "dominikstahl.dev";
    extraDomainNames = [
      "*.dominikstahl.dev"
      "*.dns.dominikstahl.dev"
    ];
    dnsProvider = "cloudflare";
    environmentFile = config.sops.templates."acme-cf.env".path;
    group = "certs";
    reloadServices = [
      "traefik.service"
      "adguardhome.service"
    ];
  };

  # Grant Traefik and AdGuard Home read permissions for certificates
  users.users.traefik.extraGroups = [ "certs" ];
  users.users.adguardhome.extraGroups = [ "certs" ];

  services.dhbw-vpn = {
    enable = false;
    portForwards = [
      "2201:db1.inf.dh-karlsruhe.de:22"
      "2202:db2.inf.dh-karlsruhe.de:22"
      "33061:db1.inf.dh-karlsruhe.de:3306"
      "33062:db2.inf.dh-karlsruhe.de:3306"
    ];
  };

  # External NFS media share (containing media/, torrent/, usenet/)
  fileSystems."/data/media" = {
    device = "192.168.179.10:/mnt/user/media";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
      "x-systemd.idle-timeout=600"
      "nfsvers=4.2"
      "rw"
      "soft"
    ];
  };

  # Immich Primary Photo Library (NFS on TrueNAS pool1)
  fileSystems."/mnt/immich-library" = {
    device = "192.168.179.101:/mnt/pool1/Media/Bilder_Immich";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
      "_netdev"
      "nofail"
      "rw"
      "soft"
    ];
  };

  # Immich External Read-Only Photo Library (Bilder)
  fileSystems."/mnt/immich-external" = {
    device = "192.168.179.101:/mnt/pool1/Media/Bilder";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
      "_netdev"
      "nofail"
      "ro"
      "soft"
    ];
  };

  # Immich External Read-Only Photo Library (Manger)
  fileSystems."/mnt/immich-external-manger" = {
    device = "192.168.179.101:/mnt/pool1/Home/Manger/Bilder";
    fsType = "nfs";
    options = [
      "x-systemd.automount"
      "noauto"
      "_netdev"
      "nofail"
      "ro"
      "soft"
    ];
  };

  # Immich External Read-Only Photo Library (Old NAS SMB Share)
  # Powers on daily between 06:30 and 23:59.
  fileSystems."/mnt/immich-external-old-nas" = {
    device = "//192.168.178.21/Bilder";
    fsType = "cifs";
    options = [
      "x-systemd.automount"
      "noauto"
      "x-systemd.mount-timeout=15s"
      "_netdev"
      "nofail"
      "ro"
      "soft"
      "credentials=${config.sops.templates."cifs-old-nas-credentials".path}"
    ];
  };

  # Prevent systemd from permanently failing the mount / automount units when the old NAS
  # is powered off during off-hours (00:00 - 06:30) and scanned by background services.
  systemd.units."mnt-immich\\x2dexternal\\x2dold\\x2dnas.mount" = {
    overrideStrategy = "asDropin";
    text = ''
      [Unit]
      StartLimitIntervalSec=0
    '';
  };

  systemd.units."mnt-immich\\x2dexternal\\x2dold\\x2dnas.automount" = {
    overrideStrategy = "asDropin";
    text = ''
      [Unit]
      StartLimitIntervalSec=0
    '';
  };

  # State version for NixOS configuration
  system.stateVersion = "24.11";
}
