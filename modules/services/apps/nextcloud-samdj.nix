{ config, pkgs, ... }:

{
  services.nextcloud = {
    enable = true;
    package = pkgs.nextcloud35;
    hostName = "nextcloud.samdj.de";
    https = true;

    database.createLocally = true;
    configureRedis = true;

    config = {
      dbtype = "mysql";
    };

    extraApps = {
      inherit (pkgs.nextcloud35Packages.apps) user_oidc;
    };
    extraAppsEnable = true;

    phpExtraExtensions = all: [ all.smbclient ];

    settings = {
      default_phone_region = "DE";
      trusted_proxies = [ "172.30.32.1" ];
      overwriteprotocol = "https";
    };
  };

  # Serve Nextcloud on port 36580 (behind VPS HAProxy TLS termination)
  services.nginx.virtualHosts."nextcloud.samdj.de" = {
    listen = [
      {
        addr = "0.0.0.0";
        port = 36580;
      }
    ];
  };

  environment.persistence."/persist".directories = [
    {
      directory = "/var/lib/nextcloud";
      user = "nextcloud";
      group = "nextcloud";
      mode = "0750";
    }
    {
      directory = "/var/lib/mysql";
      user = "mysql";
      group = "mysql";
      mode = "0700";
    }
  ];
}
