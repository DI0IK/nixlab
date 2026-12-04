{ config, ... }:

{
  networking.wg-quick.interfaces.wg0 = {
    autostart = true;
    address = [
      "172.30.32.4/24"
      "fd86:ea04:1115::4/64"
    ];
    mtu = 1350;
    privateKeyFile = config.sops.secrets."wg-private-key".path;

    peers = [
      {
        # Cloud Ingress VPS
        publicKey = "xp2zUi4Dx1wSQwZq3mKL7RwOIKFc9G12LyzinAj/8C4=";
        presharedKeyFile = config.sops.secrets."wg-vps-psk".path;
        # Update endpoint to the new merged VPS IP/domain at cutover
        endpoint = "vps.dominikstahl.dev:51820";
        allowedIPs = [
          "172.30.32.0/24"
          "fd86:ea04:1115::/64"
        ];
        persistentKeepalive = 25;
      }
    ];
  };

  # Expose service ports only on the WireGuard tunnel (reachable from VPS HAProxy/DNAT)
  networking.firewall.interfaces."wg0".allowedTCPPorts = [
    25 # Mail SMTP
    80 # Mail webmail / HTTP
    110 # Mail POP3
    143 # Mail IMAP
    465 # Mail SMTPS
    587 # Mail Submission
    993 # Mail IMAPS
    995 # Mail POP3S
    4190 # Mail ManageSieve
    9100 # Prometheus node-exporter
    31235 # Einkaufsliste v2
    36580 # Nextcloud
    36680 # Vaultwarden
  ];
}
