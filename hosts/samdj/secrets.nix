{ config, ... }:

{
  sops = {
    defaultSopsFile = ../../secrets/samdj.yaml;
    defaultSopsFormat = "yaml";
    age.sshKeyPaths = [ "/persist/etc/ssh/ssh_host_ed25519_key" ];

    secrets = {
      "system-ssh-key" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "admin-password-hash" = {
        neededForUsers = true;
      };

      "wg-private-key" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "wg-vps-psk" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "borg-repo-passphrase" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "homelab-forgejo-image-pull-access-token" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "gitlab-image-pull-access-token" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };

      "vaultwarden-admin-token" = {
        owner = "vaultwarden";
        group = "vaultwarden";
        mode = "0400";
      };

      "cloudflare-api-token" = {
        owner = "acme";
        group = "acme";
        mode = "0400";
      };

      # Per-mailbox SHA-512 crypt hashes (mkpasswd -m sha-512)
      "mail-pass-dominik" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
      "mail-pass-anja" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
      "mail-pass-sven" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
      "mail-pass-judith" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
      "mail-pass-manuel" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
      "mail-pass-services" = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
    };

    templates."vaultwarden.env" = {
      content = ''
        ADMIN_TOKEN=${config.sops.placeholder."vaultwarden-admin-token"}
      '';
      owner = "vaultwarden";
      group = "vaultwarden";
      mode = "0400";
    };

    templates."acme-cf.env" = {
      content = ''
        CLOUDFLARE_DNS_API_TOKEN=${config.sops.placeholder."cloudflare-api-token"}
        CF_DNS_API_TOKEN=${config.sops.placeholder."cloudflare-api-token"}
      '';
      owner = "acme";
      group = "acme";
      mode = "0400";
    };
  };
}
