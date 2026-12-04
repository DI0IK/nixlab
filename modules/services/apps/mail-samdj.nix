{ config, pkgs, ... }:

{
  # Recursive DNSSEC-validating resolver required by nixos-mailserver
  services.unbound.enable = true;

  # ACME certificate for Postfix/Dovecot STARTTLS via Cloudflare DNS-01
  security.acme.certs."mail.samdj.de" = {
    dnsProvider = "cloudflare";
    webroot = null;
    environmentFile = config.sops.templates."acme-cf.env".path;
  };

  mailserver = {
    enable = true;
    stateVersion = 5;
    fqdn = "mail.samdj.de";
    domains = [ "samdj.de" ];

    # nixpkgs nixos-unstable bumped to 27.05 while simple-nixos-mailserver master is at 26.11
    assertions.nixpkgsRelease = false;

    x509.useACMEHost = "mail.samdj.de";

    dkim = {
      enable = true;
      defaults.selector = "dkim";
    };
    listeners = {
      imap.enable = true;
      imaps.enable = true;
      pop3.enable = false;
      pop3s.enable = true;
      manageSieve.enable = true;
      submission.enable = true;
      submissions.enable = true;
    };

    # Active mailboxes (0-byte per-app accounts replaced by services@samdj.de)
    accounts = {
      "dominik@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-dominik".path;
        aliases = [
          "admin@samdj.de"
          "webmaster@samdj.de"
          "no-reply@samdj.de"
          "openai@samdj.de"
          "stahl.dominik@samdj.de"
        ];
      };
      "anja@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-anja".path;
        aliases = [
          "facebook@samdj.de"
          "instagram@samdj.de"
          "stahl.anja@samdj.de"
        ];
      };
      "sven@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-sven".path;
        aliases = [
          "stahl.sven@samdj.de"
        ];
      };
      "judith@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-judith".path;
        aliases = [
          "hans.muehler@samdj.de"
          "stahl.judith@samdj.de"
        ];
      };
      "manuel@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-manuel".path;
        aliases = [
          "stahl.manuel@samdj.de"
        ];
      };
      "services@samdj.de" = {
        hashedPasswordFile = config.sops.secrets."mail-pass-services".path;
      };
    };

    # Group aliases
    aliases = {
      "stahl@samdj.de" = [
        "anja@samdj.de"
        "dominik@samdj.de"
        "judith@samdj.de"
        "manuel@samdj.de"
        "sven@samdj.de"
      ];
      "geogr@samdj.de" = [
        "dominik@samdj.de"
        "judith@samdj.de"
      ];
      "ich_mag_beeren@samdj.de" = [
        "dominik@samdj.de"
        "judith@samdj.de"
      ];
    };
  };

  # Regex-routed wildcard aliases (<name>.%@samdj.de and jrk.%@samdj.de)
  services.postfix = {
    mapFiles."virtual-regex" = pkgs.writeText "virtual-regex" ''
      /^dominik\..*@samdj\.de$/   dominik@samdj.de
      /^judith\..*@samdj\.de$/    judith@samdj.de
      /^manuel\..*@samdj\.de$/    manuel@samdj.de
      /^sven\..*@samdj\.de$/      sven@samdj.de
      /^anja\..*@samdj\.de$/      anja@samdj.de
      /^jrk\..*@samdj\.de$/       sven@samdj.de
    '';
    settings.main = {
      virtual_alias_maps = [ "pcre:/etc/postfix/virtual-regex" ];
      smtp_bind_address = "172.30.32.4";
    };
  };

  # Webmail (Roundcube) served on :80 over WireGuard for mail.samdj.de
  services.roundcube = {
    enable = true;
    hostName = "mail.samdj.de";
    extraConfig = ''
      $config['imap_host'] = 'tls://127.0.0.1:143';
      $config['smtp_host'] = 'tls://127.0.0.1:587';
    '';
  };

  services.nginx.virtualHosts."mail.samdj.de" = {
    listen = [
      {
        addr = "0.0.0.0";
        port = 80;
      }
    ];
  };

  environment.persistence."/persist".directories = [
    "/var/vmail"
    "/var/dkim"
    "/var/lib/rspamd"
    "/var/lib/postgresql"
  ];
}
