{ pkgs, lib, ... }:

{
  services.thelounge = {
    enable = true;
    # Node.js 24 triggers `write ECANCELED Canceled because of SSL destruction`
    # and a fatal `p-cancelable` crash in `got` v11 during changelog fetch.
    package = pkgs.thelounge.override {
      nodejs-slim = pkgs.nodejs-slim_22;
    };
    port = 9001;
    extraConfig = {
      reverseProxy = true;
      host = "127.0.0.1";
    };
  };

  systemd.services.thelounge = {
    preStart = lib.mkAfter ''
      if [ -d /var/lib/thelounge/logs ]; then
        chmod o= /var/lib/thelounge/logs
      fi
      if [ -f /var/lib/thelounge/vapid.json ]; then
        chmod o= /var/lib/thelounge/vapid.json
      fi
    '';
    serviceConfig = {
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };

  # Impermanence persistence for The Lounge user profiles, logs, and sessions
  environment.persistence."/persist" = {
    directories = [
      "/var/lib/thelounge"
    ];
  };
}
