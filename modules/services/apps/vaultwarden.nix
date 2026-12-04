{ config, ... }:

{
  services.vaultwarden = {
    enable = true;
    dbBackend = "sqlite";
    environmentFile = config.sops.templates."vaultwarden.env".path;
    config = {
      DOMAIN = "https://bitwarden.samdj.de";
      ROCKET_ADDRESS = "0.0.0.0";
      ROCKET_PORT = 36680;
      SIGNUPS_ALLOWED = false;
      INVITATIONS_ALLOWED = true;
    };
  };

  environment.persistence."/persist".directories = [
    {
      directory = "/var/lib/bitwarden_rs";
      user = "vaultwarden";
      group = "vaultwarden";
      mode = "0700";
    }
  ];
}
