{ config, ... }:

{
  services.borgbackup.jobs.samdj = {
    paths = [
      "/persist/var/lib"
      "/persist/var/vmail"
      "/persist/var/dkim"
      "/persist/etc"
    ];

    exclude = [
      "sh:**/cache"
      "sh:**/cache/**"
      "sh:**/.cache"
      "sh:**/.cache/**"
      "sh:**/tmp"
      "sh:**/tmp/**"
      "sh:**/*.db-wal"
      "sh:**/*.db-shm"
      "pp:/persist/var/lib/containers"
      "pp:/persist/var/lib/mysql"
      "pp:/persist/var/lib/redis-nextcloud"
      "sh:**/log"
      "sh:**/log/**"
      "sh:**/*.log"
      "pp:/persist/var/log"
    ];

    repo = "ssh://u599352-sub3@u599352-sub3.your-storagebox.de:23/./samdj";
    encryption = {
      mode = "repokey-blake2";
      passCommand = "cat ${config.sops.secrets."borg-repo-passphrase".path}";
    };

    environment = {
      BORG_RSH = "ssh -p 23 -i ${
        config.sops.secrets."system-ssh-key".path
      } -o StrictHostKeyChecking=accept-new";
    };

    compression = "auto,zstd";
    startAt = "*-*-* 04:30:00";
    failOnWarnings = false;

    prune.keep = {
      within = "1d";
      daily = 7;
      weekly = 4;
      monthly = 6;
    };
  };
}
