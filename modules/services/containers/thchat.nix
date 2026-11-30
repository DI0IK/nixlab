{ ... }:

{
  virtualisation.oci-containers.containers = {
    thchat = {
      image = "git.dominikstahl.dev/dominik/thchat:latest";
      autoStart = true;
      ports = [
        "127.0.0.1:6664:6664"
      ];
      volumes = [
        "/persist/var/lib/thchat:/app/data:U"
      ];
      extraOptions = [
        "--pull=always"
      ];
    };
  };

  # Declarative directory creation for persistent database and uploads
  systemd.tmpfiles.rules = [
    "d /persist/var/lib/thchat 0755 root root -"
  ];

  # Impermanence persistence for thchat data
  environment.persistence."/persist" = {
    directories = [
      "/var/lib/thchat"
    ];
  };

  # Wait for Forgejo registry login before starting container
  systemd.services."podman-thchat" = {
    after = [ "podman-registry-login.service" ];
    wants = [ "podman-registry-login.service" ];
  };
}
