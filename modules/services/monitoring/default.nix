{
  config,
  pkgs,
  ...
}:

{
  # ==========================================
  # 1. METRICS (Prometheus & Exporter)
  # ==========================================
  services.prometheus = {
    enable = true;
    port = 9090;
    listenAddress = "127.0.0.1";

    retentionTime = "1y";
    extraFlags = [
      "--storage.tsdb.retention.size=25GB"
    ];

    exporters = {
      node = {
        enable = true;
        port = 9100;
        listenAddress = "127.0.0.1";
        enabledCollectors = [
          "systemd"
          "diskstats"
          "cpu"
          "meminfo"
          "netdev"
        ];
        extraFlags = [
          "--collector.filesystem.mount-points-exclude=^/mnt/immich-external-old-nas$"
        ];
      };
      redis = {
        enable = true;
        port = 9121;
        listenAddress = "127.0.0.1";
      };
      postgres = {
        enable = true;
        port = 9187;
        listenAddress = "127.0.0.1";
      };
    };

    globalConfig = {
      scrape_interval = "15s";
      evaluation_interval = "15s";
    };

    scrapeConfigs = [
      {
        job_name = "local-node";
        static_configs = [
          {
            targets = [
              "127.0.0.1:${toString config.services.prometheus.exporters.node.port}"
            ];
          }
        ];
      }
      {
        job_name = "local-redis";
        static_configs = [
          {
            targets = [
              "127.0.0.1:${toString config.services.prometheus.exporters.redis.port}"
            ];
          }
        ];
      }
      {
        job_name = "local-postgres";
        static_configs = [
          {
            targets = [
              "127.0.0.1:${toString config.services.prometheus.exporters.postgres.port}"
            ];
          }
        ];
      }
      {
        job_name = "local-traefik";
        metrics_path = "/metrics";
        static_configs = [
          {
            targets = [ "127.0.0.1:9101" ];
          }
        ];
      }
      {
        job_name = "calagopus-wings-node";
        static_configs = [
          {
            targets = [ "10.100.0.2:9100" ];
          }
        ];
      }
      {
        job_name = "mc-router-inspector";
        scrape_interval = "15s";
        static_configs = [
          {
            targets = [ "10.100.0.2:9105" ];
          }
        ];
      }
      {
        job_name = "forgejo-runner-node";
        static_configs = [
          {
            targets = [ "10.100.0.30:9100" ];
          }
        ];
      }
      {
        job_name = "local-tempo";
        static_configs = [
          {
            targets = [ "127.0.0.1:3200" ];
          }
        ];
      }
      {
        job_name = "nextcloud-archiver";
        scrape_interval = "15s";
        metrics_path = "/metrics";
        static_configs = [
          {
            targets = [ "127.0.0.1:8085" ];
            labels = {
              app = "nextcloud-archiver";
            };
          }
        ];
      }
      {
        job_name = "crowdsec";
        static_configs = [
          {
            targets = [ "127.0.0.1:6060" ];
          }
        ];
      }
    ];
  };

  # ==========================================
  # 2. LOGS (Loki & Grafana Alloy)
  # ==========================================
  services.loki = {
    enable = true;
    configuration = {
      auth_enabled = false;
      server.http_listen_port = 3100;

      # Explicitly run as a single monolithic process
      target = "all";

      common = {
        path_prefix = "/var/lib/loki";
        replication_factor = 1;
        ring = {
          instance_addr = "127.0.0.1";
          kvstore.store = "inmemory";
        };
        storage.filesystem = {
          chunks_directory = "/var/lib/loki/chunks";
          rules_directory = "/var/lib/loki/rules";
        };
      };

      ingester = {
        lifecycler = {
          address = "127.0.0.1";
          ring = {
            kvstore.store = "inmemory";
            replication_factor = 1;
          };
          num_tokens = 512;
        };
      };

      limits_config = {
        volume_enabled = true;
      };

      schema_config = {
        configs = [
          {
            from = "2020-10-24";
            store = "tsdb";
            object_store = "filesystem";
            schema = "v13";
            index = {
              prefix = "index_";
              period = "24h";
            };
          }
        ];
      };
    };
  };

  # Grafana Alloy replaces end-of-life Promtail for systemd-journal log scraping
  services.alloy = {
    enable = true;
    configPath = pkgs.writeText "config.alloy" ''
      loki.relabel "journal" {
        // forward_to is strictly required by Alloy component validation
        forward_to = []

        // 1. Raw systemd unit
        rule {
          source_labels = ["__journal__systemd_unit"]
          target_label  = "unit"
        }

        // 2. Base service_name: strip .service suffix
        rule {
          source_labels = ["__journal__systemd_unit"]
          regex         = "(.+)\\.service"
          target_label  = "service_name"
        }

        // 3. Container override: extract container name for podman units
        rule {
          source_labels = ["__journal__systemd_unit"]
          regex         = "podman-(.+)\\.service"
          target_label  = "service_name"
        }

        // 4. Fallback service_name: syslog identifier or process name
        // (.* at the end allows matching when subsequent source_labels are present)
        rule {
          source_labels = ["service_name", "__journal_syslog_identifier", "__journal__comm"]
          regex         = "^;*([^;]+).*"
          target_label  = "service_name"
        }

        // 5. Explicitly map 'app' for dashboards requiring the app label
        rule {
          source_labels = ["service_name"]
          regex         = "(.+)"
          target_label  = "app"
        }
      }

      loki.source.journal "read" {
        forward_to    = [loki.write.local.receiver]
        relabel_rules = loki.relabel.journal.rules
        labels        = {
          job  = "systemd-journal",
          host = "${config.networking.hostName}",
        }
        max_age       = "12h"
        path          = "/var/log/journal"
      }

      loki.write "local" {
        endpoint {
          url = "http://127.0.0.1:3100/loki/api/v1/push"
        }
      }
    '';
  };

  # ==========================================
  # 3. TRACES (Tempo & OpenTelemetry)
  # ==========================================
  services.tempo = {
    enable = true;
    settings = {
      server = {
        http_listen_port = 3200;
        grpc_listen_port = 9096;
      };

      distributor = {
        receivers = {
          otlp = {
            protocols = {
              grpc = {
                endpoint = "0.0.0.0:4317";
              };
              http = {
                endpoint = "0.0.0.0:4318";
              };
            };
          };
        };
      };

      live_store = {
        shutdown_marker_dir = "/var/lib/tempo/shutdown-marker";
        wal = {
          path = "/var/lib/tempo/live-wal";
        };
      };

      block_builder = {
        wal = {
          path = "/var/lib/tempo/block-builder";
        };
      };

      backend_scheduler = {
        local_work_path = "/var/lib/tempo/work";
        provider = {
          compaction = {
            compaction = {
              block_retention = "720h"; # 30 days
            };
          };
        };
      };

      storage = {
        trace = {
          backend = "local";
          wal = {
            path = "/var/lib/tempo/wal";
          };
          local = {
            path = "/var/lib/tempo/blocks";
          };
        };
      };
    };
  };

  # ==========================================
  # 4. VISUALIZATION (Grafana)
  # ==========================================
  services.grafana = {
    enable = true;
    settings = {
      server = {
        http_addr = "127.0.0.1";
        http_port = 3005;
        domain = "grafana.${config.networking.domain}";
        root_url = "https://grafana.${config.networking.domain}/";
      };

      users = {
        allow_sign_up = false;
      };

      auth = {
        disable_login_form = true;
      };

      "auth.basic" = {
        enabled = false;
      };

      security = {
        secret_key = "$__file{${config.sops.secrets."grafana-secret-key".path}}";
      };

      "auth.generic_oauth" = {
        enabled = true;
        allow_sign_up = true;
        auto_login = true;
        name = "Authentik";
        icon = "signin";
        client_id = "nAD3LK27pHMU6QcWctCfY5lgR7vH3QmL2zdyE6ng";
        client_secret = "$__file{${config.sops.secrets."grafana-oauth-client-secret".path}}";
        scopes = "openid profile email offline_access";
        auth_url = "https://sso.${config.networking.domain}/application/o/authorize/";
        token_url = "https://sso.${config.networking.domain}/application/o/token/";
        api_url = "https://sso.${config.networking.domain}/application/o/userinfo/";
        use_pkce = true;
        use_refresh_token = false;

        # Role mapping based on Authentik groups:
        # - "Grafana Admins" -> GrafanaAdmin
        # - "Grafana" -> Editor
        # - fallback -> Viewer
        role_attribute_path = "contains(groups, 'Grafana Admins') && 'GrafanaAdmin' || contains(groups, 'Grafana Viewer') && 'Viewer' || 'Editor'";
        allow_assign_grafana_admin = true;
      };
    };

    provision = {
      enable = true;

      # Declarative Dashboards
      dashboards.settings.providers = [
        {
          name = "homelab";
          type = "file";
          options.path = ./dashboards;
        }
      ];

      # Declarative Data Sources
      datasources.settings.datasources = [
        {
          name = "Prometheus";
          type = "prometheus";
          uid = "prometheus";
          url = "http://127.0.0.1:9090";
          isDefault = true;
        }
        {
          name = "Loki";
          type = "loki";
          uid = "loki";
          url = "http://127.0.0.1:3100";
          jsonData = {
            derivedFields = [
              {
                datasourceUid = "tempo";
                matcherRegex = "(?:trace_id|traceId|traceID)=(\\w+)";
                name = "TraceID";
                url = "$${__value.raw}";
              }
            ];
          };
        }
        {
          name = "Tempo";
          type = "tempo";
          uid = "tempo";
          url = "http://127.0.0.1:3200";
          jsonData = {
            nodeGraph.enabled = true;
            search.hide = false;
            lgtm.enabled = true;
            tracesToLogsV2 = {
              datasourceUid = "loki";
              tags = [
                "service.name"
                "job"
              ];
            };
            tracesToMetrics = {
              datasourceUid = "prometheus";
              tags = [
                {
                  key = "service.name";
                  value = "service";
                }
                { key = "job"; }
              ];
            };
          };
        }
      ];
    };
  };

  # ==========================================
  # 5. IMPERMANENCE PERSISTENCE
  # ==========================================
  environment.persistence."/persist" = {
    directories = [
      "/var/lib/prometheus2"
      "/var/lib/loki"
      "/var/lib/private/alloy"
      "/var/lib/private/tempo"
      "/var/lib/grafana"
    ];
  };
}
