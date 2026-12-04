{ ... }:

{
  imports = [
    # Storage & Hardware
    ./disk.nix
    ./hardware.nix

    # Core System, User Management & Impermanence
    ../../modules/core
    ../../modules/core/impermanence.nix

    # Security
    ../../modules/security/sshd.nix
    ../../modules/security/sops.nix
    ../../modules/security/acme.nix
    ./secrets.nix

    # Networking & WireGuard Tunnel to VPS
    ../../modules/services/network/wireguard-samdj.nix

    # Native Services
    ../../modules/services/apps/mail-samdj.nix
    ../../modules/services/apps/nextcloud-samdj.nix
    ../../modules/services/apps/vaultwarden.nix
    ../../modules/services/apps/unifi.nix

    # Containers (Podman)
    ../../modules/services/containers/podman.nix
    ../../modules/services/containers/einkaufsliste.nix

    # Backup & Monitoring
    ./backup.nix
    ../../modules/services/monitoring/node-exporter.nix
  ];

  networking = {
    hostName = "samdj";
    domain = "samdj.de";
    firewall = {
      enable = true;
      allowPing = true;
      logRefusedConnections = false;
      allowedTCPPorts = [ 22 ];
    };
  };

  # State version for NixOS configuration
  system.stateVersion = "24.11";
}
