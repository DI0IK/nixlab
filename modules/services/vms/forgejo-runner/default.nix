{
  config,
  pkgs,
  lib,
  ...
}:

let
  runnerConfig = pkgs.writeText "forgejo-runner-config.yaml" ''
    runner:
      capacity: 1
      timeout: 3h
      shutdown_timeout: 3h
      insecure: false
      fetch_timeout: 30s
    container:
      docker_host: "unix:///run/podman/podman.sock"
      valid_volumes:
        - "**"
    server:
      connections:
        forgejo:
          url: https://git.dominikstahl.dev/
          uuid: 42025d3d-66fc-4e13-9974-8a8f1edb5c3c
          token_url: file:///run/secrets/token
          labels:
            - "ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-latest"
            - "native:host"
        codeberg:
          url: https://codeberg.org/
          uuid: 3d3b9023-0662-46a6-bef3-655cd10626a5
          token_url: file:///run/secrets/token-codeberg
          labels:
            - "ubuntu-latest:docker://ghcr.io/catthehacker/ubuntu:act-latest"
            - "native:host"
  '';
in
{
  # Host directories for secrets and VM persistent storage
  systemd.tmpfiles.rules = [
    "d /run/secrets/forgejo-runner 0750 root root -"
    "d /persist/var/lib/microvms/forgejo-runner 0775 microvm kvm -"
    "h /persist/var/lib/microvms/forgejo-runner - - - - +C"
  ];

  # Order virtiofsd startup after host secrets are decrypted by sops-nix
  systemd.services."microvm-virtiofsd@forgejo-runner" = {
    after = [ "sops-nix.service" ];
    wants = [ "sops-nix.service" ];
    preStart = ''
      mkdir -p /run/secrets/forgejo-runner
      rm -f /run/secrets/forgejo-runner/token
      rm -f /run/secrets/forgejo-runner/token-codeberg
      install -m 0400 -o root -g root ${
        config.sops.secrets."forgejo-action-microvm-token".path
      } /run/secrets/forgejo-runner/token
      install -m 0400 -o root -g root ${
        config.sops.secrets."codeberg-action-microvm-token".path
      } /run/secrets/forgejo-runner/token-codeberg
    '';
  };

  systemd.services."microvm@forgejo-runner" = {
    after = [ "sops-nix.service" ];
    wants = [ "sops-nix.service" ];
  };

  # Forgejo Runner MicroVM definition
  microvm.vms.forgejo-runner = {
    autostart = true;
    config =
      { pkgs, ... }:
      {
        system.stateVersion = "24.11";

        microvm = {
          vcpu = 6;
          mem = 16384;
          hypervisor = "qemu";
          interfaces = [
            {
              type = "bridge";
              id = "vm-forgejo";
              bridge = "br-microvm";
              mac = "02:00:00:00:00:30";
            }
          ];
          shares = [
            {
              proto = "virtiofs";
              tag = "ro-store";
              source = "/nix/store";
              mountPoint = "/nix/.ro-store";
            }
            {
              proto = "virtiofs";
              tag = "runner-secrets";
              source = "/run/secrets/forgejo-runner";
              mountPoint = "/run/secrets";
              readOnly = true;
            }
          ];
          writableStoreOverlay = "/nix/.rw-store";
          volumes = [
            {
              image = "/persist/var/lib/microvms/forgejo-runner/disk.img";
              mountPoint = "/";
              size = 102400; # 100 GB sparse persistent disk
              autoCreate = true;
              fsType = "ext4";
            }
          ];
        };

        # Periodic cleanup of old container images, stopped containers, build cache, and Nix store
        systemd.services.podman-cleanup = {
          description = "Clean up old Podman containers, images, build cache, and Nix store";
          after = [ "nix-daemon.service" ];
          serviceConfig = {
            Type = "oneshot";
            ExecStart = pkgs.writeShellScript "podman-cleanup" ''
              # Remove stopped containers
              ${pkgs.podman}/bin/podman container prune -f
              # Remove unused images and build cache older than 7 days
              ${pkgs.podman}/bin/podman system prune -a --volumes -f --filter "until=168h"
              # Repair any stale host ro-store references in the guest Nix DB
              ${pkgs.nix}/bin/nix-store --verify --check-contents --repair
            '';
          };
        };

        systemd.timers.podman-cleanup = {
          description = "Daily cleanup of old Podman data";
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "daily";
            Persistent = true;
          };
        };

        # Age-based cleanup for host-mode build caches not used in 14 days
        systemd.tmpfiles.rules = [
          "e /root/.cache - - - 14d"
          "e /root/.gradle/caches - - - 14d"
          "e /root/.cargo/registry - - - 14d"
          "e /root/.cargo/git - - - 14d"
          "e /root/.npm - - - 14d"
        ];

        # In-guest zram swap: transparently compresses memory pages to avoid OOM on peak builds
        zramSwap = {
          enable = true;
          memoryPercent = 100;
        };

        # Disable predictable interface names so the virtio-net adapter is always eth0
        boot.kernelParams = [ "net.ifnames=0" ];
        networking.usePredictableInterfaceNames = false;

        # Guest Network Configuration: static IP 10.100.0.30, isolated from LAN via host firewall
        networking.hostName = "forgejo-runner";
        networking.interfaces.eth0.ipv4.addresses = [
          {
            address = "10.100.0.30";
            prefixLength = 24;
          }
        ];
        networking.defaultGateway = {
          address = "10.100.0.1";
          interface = "eth0";
        };
        networking.nameservers = [
          "1.1.1.1"
          "9.9.9.9"
        ];

        # Podman container runtime for Docker workflow actions
        virtualisation.podman = {
          enable = true;
          dockerCompat = true;
          dockerSocket.enable = true;
        };

        # Enable Nix flakes and CLI tools for host-mode builds
        nix.settings.experimental-features = [
          "nix-command"
          "flakes"
        ];

        environment.systemPackages = with pkgs; [
          git
          bash
          coreutils
          curl
          jq
          nix
          devenv
          nodejs_22
        ];

        nix.settings = {
          trusted-users = [ "root" ];
          substituters = [
            "https://cache.nixos.org"
            "https://devenv.cachix.org"
          ];
          trusted-public-keys = [
            "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
            "devenv.cachix.org-1:w1cLUi8dv3hnoSPGAuibQv+f9TZLr6cv/Hm9XgU50cw="
          ];
          auto-optimise-store = false;
          min-free = 15 * 1024 * 1024 * 1024; # Trigger Nix GC below 15 GiB free
          max-free = 30 * 1024 * 1024 * 1024; # Free up to 30 GiB when GC runs
        };

        # Forgejo Runner Daemon Service
        systemd.services.forgejo-runner = {
          description = "Forgejo Runner Daemon";
          after = [
            "network-online.target"
            "podman.socket"
            "podman.service"
            "nix-daemon.socket"
            "nix-daemon.service"
          ];
          wants = [
            "network-online.target"
            "podman.socket"
            "podman.service"
            "nix-daemon.socket"
            "nix-daemon.service"
          ];
          wantedBy = [ "multi-user.target" ];
          path = [
            pkgs.git
            pkgs.podman
            pkgs.bash
            pkgs.coreutils
            pkgs.nix
            pkgs.devenv
            pkgs.nodejs_22
          ];
          environment = {
            HOME = "/root";
            NIX_REMOTE = "daemon";
          };
          serviceConfig = {
            Type = "simple";
            WorkingDirectory = "/root";
            StandardOutput = "journal";
            StandardError = "journal";
            ExecStart = "${pkgs.forgejo-runner}/bin/forgejo-runner daemon -c ${runnerConfig}";
            Restart = "always";
            RestartSec = 10;
          };
        };

        # SSH access for administration
        services.openssh = {
          enable = true;
          settings = {
            PermitRootLogin = "prohibit-password";
            PasswordAuthentication = false;
          };
        };
        users.users.root.openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGf6+LjSvCIHUVriHGRqQ1GVMJtW1DkfxCu0gE0SMUc1 dominik@fw13"
          "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAACAQDNrhZ9q3SikMV7b7U/DqiGXAA3RO2lXlFX/Fgi8n2w2XQGhwRDzua1NaMwHNzjp2LFOz8tSlkB50RRp7HwFTjnIjKuIhn9hLSsdGmU5UhpnEeS1czO67E+e4bzzBqBX98xeALgNnzJJb68QGokEbvItVSVQP1zRAzEZqETM95ecbCm10gqMw7C7vHCFa1O+pVU3M31IhPZ/zscpSLFkPsbxTODgLn3sh75i+togN6zLtXfXfyz8ATIK2bibaaKu3s2n1Kvq9p+eUgzviGJcHuip8d+hNbiZhBnwTGiLCTa23ZzhO54G8DlOtUnpbAQlmERhHLaYSDKh2/UrGTmE09dExpRqounV0bZwrGNVBPe90xVku9XCbI5BjdXd0IkUzcHSaZMsehA0hCj7cvKTyrHp8N5SOOBJftK2XLJlMV0PhAUy1PD1R6SchdAWQO6/LJb4HETVLq99SS7AgJ1slw9GFUMC+YSI3q91STiat3Y/rAvmnCbQ0jc38g6YpF927Jhbi7+pMdMy0RDSeJ578WQ1dpzr4D9uGOXycW2Z3D33DseLrzHT8r+ps6TK0vTSJu2EEirMFzA0FcQ7pZfXer9FJx3l8VtxzT/JTzVmjkZ3h0tjKqsF4NndzFxB075tcSXMIEg+9smE5drT52dqqcvhzMobI5yzxLvastFiI7jUQ== openpgp:0x174207B6"
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILdkaglw78zVRC8BA3NZ62CA7WLvx1kUGLOsHOSlEOBJ root@homelab"
        ];

        # Node Exporter for MicroVM system metrics
        services.prometheus.exporters.node = {
          enable = true;
          port = 9100;
          listenAddress = "10.100.0.30";
          enabledCollectors = [
            "systemd"
            "diskstats"
            "cpu"
            "meminfo"
            "netdev"
          ];
        };

        # Grafana Alloy for systemd-journal log scraping to host Loki
        services.alloy = {
          enable = true;
          configPath = pkgs.writeText "config.alloy" ''
            loki.relabel "journal" {
              forward_to = []

              rule {
                source_labels = ["__journal__systemd_unit"]
                target_label  = "unit"
              }

              rule {
                source_labels = ["__journal__systemd_unit"]
                regex         = "(.+)\\.service"
                target_label  = "service_name"
              }

              rule {
                source_labels = ["__journal__systemd_unit"]
                regex         = "podman-(.+)\\.service"
                target_label  = "service_name"
              }

              rule {
                source_labels = ["service_name", "__journal_syslog_identifier", "__journal__comm"]
                regex         = "^;*([^;]+).*"
                target_label  = "service_name"
              }

              rule {
                source_labels = ["service_name"]
                regex         = "(.+)"
                target_label  = "app"
              }
            }

            loki.source.journal "read" {
              forward_to    = [loki.write.host.receiver]
              relabel_rules = loki.relabel.journal.rules
              labels        = {
                job  = "systemd-journal",
                host = "forgejo-runner",
              }
              max_age       = "12h"
              path          = "/var/log/journal"
            }

            loki.write "host" {
              endpoint {
                url = "http://10.100.0.1:3100/loki/api/v1/push"
              }
            }
          '';
        };

        # Firewall inside the MicroVM
        networking.firewall = {
          enable = true;
          interfaces.eth0.allowedTCPPorts = [
            22 # SSH administration
            9100 # Node Exporter (scraped by host Prometheus)
          ];
        };
      };
  };
}
