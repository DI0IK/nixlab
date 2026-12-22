{ pkgs, ... }:

let
  xseedScript = pkgs.writeScript "xseed.sh" (
    builtins.replaceStrings [ "#!/usr/bin/env bash" ] [ "#!${pkgs.bash}/bin/bash" ] (
      builtins.readFile ./xseed.sh
    )
  );
in
{
  # Shared media group for cross-service library permissions
  users.groups.media = { };

  # Radarr (Movies)
  services.radarr = {
    enable = true;
    group = "media";
  };

  # Sonarr (TV Series)
  services.sonarr = {
    enable = true;
    group = "media";
  };

  # Prowlarr (Indexer Proxy)
  services.prowlarr = {
    enable = true;
  };

  # Bazarr (Subtitles)
  services.bazarr = {
    enable = true;
    group = "media";
  };

  # Lidarr (Music)
  services.lidarr = {
    enable = true;
    group = "media";
  };

  # SABnzbd (Usenet Downloader)
  services.sabnzbd = {
    enable = true;
    group = "media";
    configFile = null;
  };

  # Grant Jellyfin access to the shared media group
  users.users.jellyfin.extraGroups = [ "media" ];

  # Provide bash and curl for the xseed.sh webhook script
  systemd.services.radarr.path = [
    pkgs.bash
    pkgs.curl
  ];
  systemd.services.sonarr.path = [
    pkgs.bash
    pkgs.curl
  ];

  # Link declarative xseed.sh into Radarr and Sonarr config dirs
  # Reads optional per-service .env (e.g., XSEED_APIKEY) from the same directory
  systemd.tmpfiles.rules = [
    "L+ /var/lib/radarr/.config/Radarr/xseed.sh - - - - ${xseedScript}"
    "L+ /var/lib/sonarr/.config/NzbDrone/xseed.sh - - - - ${xseedScript}"
  ];

  # Impermanence persistence for Arr configurations and databases
  environment.persistence."/persist" = {
    directories = [
      "/var/lib/radarr"
      "/var/lib/sonarr"
      "/var/lib/private/prowlarr"
      "/var/lib/bazarr"
      "/var/lib/lidarr"
      "/var/lib/sabnzbd"
    ];
  };
}
