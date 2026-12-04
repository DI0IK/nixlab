{ ... }:

{
  virtualisation.oci-containers.containers.einkaufsliste = {
    image = "ghcr.io/di0ik/einkaufslistev2/backend:main";
    autoStart = true;
    ports = [ "31235:3000" ];
    volumes = [
      "/persist/var/lib/einkaufslisteV2:/app/db"
    ];
  };

  systemd.tmpfiles.rules = [
    "d /persist/var/lib/einkaufslisteV2 0755 root root -"
  ];
}
