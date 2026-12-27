{
  flake.modules.nixos.pocket-id =
    { config, lib, pkgs, ... }:
    let
      cfg = config.deployment.pocket-id;
      containers = config.virtualisation.oci-containers.containers;
      isHostDirectory = lib.hasPrefix "/" cfg.dataVolume;
      alloyIntegrationEnabled = config.services.alloy.enable && !cfg.overrideAlloyIntegration;
      apiKeyFile = "/run/pocket-id/api-key";
      declaredGroup = lib.types.enum (builtins.attrNames cfg.groups);
      # What the setup sends to Pocket ID. `settings` are the bodies of its API requests.
      declared = {
        groups = lib.mapAttrsToList (name: friendlyName: { inherit name friendlyName; }) cfg.groups;
        users = lib.mapAttrsToList (username: user: {
          inherit (user) groups;
          settings = { inherit (user) id email; inherit username; emailVerified = true; isAdmin = user.admin; disabled = false; };
        }) cfg.users;
        clients = lib.mapAttrsToList (_: client: {
          groups = lib.optionals (client.groups != null) client.groups;
          secret = client.secretCredential;
          settings = {
            inherit (client) id name;
            callbackURLs = client.callbackUrls;
            isGroupRestricted = client.groups != null;
            isPublic = false;
            pkceEnabled = true;
            deviceCodeEnabled = false;
          };
        }) cfg.clients;
      };
    in
    {
      options.deployment.pocket-id = {
        overrideAlloyIntegration = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Disable Pocket ID tracing through the local Alloy service.";
        };
        overrideMetricsIntegration = lib.mkOption {
          type = lib.types.bool;
          default = false;
          description = "Disable the Prometheus metrics listener and its host exposure.";
        };
        metricsInterfaces = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "Incoming interfaces permitted to access Pocket ID's published metrics port.";
        };
        metricsPort = lib.mkOption {
          type = lib.types.port;
          default = 9464;
          description = "TCP port used for the Prometheus listener and host publication.";
        };
        domain = lib.mkOption {
          type = lib.types.str;
          description = "Public DNS hostname of Pocket ID, used for its HTTPS URL.";
        };
        trustedProxies = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = throw "Set deployment.pocket-id.trustedProxies explicitly; use [] to trust no proxy.";
          description = "Trusted reverse-proxy addresses or CIDR ranges. An empty list trusts no proxy.";
        };
        dataVolume = lib.mkOption {
          type = lib.types.str;
          description = "Docker volume name or host directory mounted at /app/data.";
        };
        environmentFile = lib.mkOption {
          type = lib.types.strMatching "/.*";
          description = "Absolute runtime path to the Pocket ID environment file. The deployment supplies the file and startup ordering.";
        };
        apiKeyCredential = lib.mkOption {
          type = lib.types.nonEmptyStr;
          description = "Name of the systemd credential holding the static API key, which has every admin right. The setup uses it.";
        };
        groups = lib.mkOption {
          type = lib.types.attrsOf lib.types.nonEmptyStr;
          default = throw "Set deployment.pocket-id.groups explicitly, because the setup deletes every other group.";
          description = "All groups: display names by group name. The setup deletes every other group.";
        };
        users = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule {
            options = {
              id = lib.mkOption {
                type = lib.types.strMatching "[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}";
                description = "User ID, which apps see as the `sub` claim.";
              };
              email = lib.mkOption { type = lib.types.nonEmptyStr; description = "Email address, treated as verified."; };
              admin = lib.mkOption { type = lib.types.bool; default = false; description = "Whether the user administers Pocket ID."; };
              groups = lib.mkOption { type = lib.types.listOf declaredGroup; default = [ ]; description = "All groups the user is in."; };
            };
          });
          default = throw "Set deployment.pocket-id.users explicitly; use {} to declare nobody.";
          description = "Users to create and keep up to date, by username. The setup leaves everyone else alone.";
        };
        clients = lib.mkOption {
          type = lib.types.attrsOf (lib.types.submodule {
            options = {
              id = lib.mkOption { type = lib.types.nonEmptyStr; description = "OIDC client ID."; };
              name = lib.mkOption { type = lib.types.nonEmptyStr; description = "Name people see when they sign in."; };
              callbackUrls = lib.mkOption { type = lib.types.listOf lib.types.nonEmptyStr; description = "Allowed callback URLs."; };
              groups = lib.mkOption {
                type = lib.types.nullOr (lib.types.listOf declaredGroup);
                default = throw "Set groups for every deployment.pocket-id client; use null to let every account in.";
                description = "Groups whose members may sign in; null lets every account in.";
              };
              secretCredential = lib.mkOption {
                type = lib.types.nonEmptyStr;
                description = "Name of the systemd credential holding the client secret, at least 16 characters long.";
              };
            };
          });
          default = throw "Set deployment.pocket-id.clients explicitly, because the setup deletes every other client.";
          description = "All apps that sign in through Pocket ID. The setup deletes every other client.";
        };
        smtp = {
          host = lib.mkOption {
            type = lib.types.str;
            description = "SMTP server hostname.";
          };
          port = lib.mkOption {
            type = lib.types.port;
            description = "SMTP server port.";
          };
          from = lib.mkOption {
            type = lib.types.str;
            description = "Sender email address.";
          };
          user = lib.mkOption {
            type = lib.types.str;
            description = "SMTP authentication username.";
          };
          tls = lib.mkOption {
            type = lib.types.enum [ "none" "starttls" "tls" ];
            description = "SMTP transport security mode.";
          };
        };
      };

      config = lib.mkMerge [
        {
          assertions = [
            {
              assertion = config.virtualisation.docker.enable;
              message = "The Pocket ID container requires Docker.";
            }
            {
              assertion = config.virtualisation.oci-containers.backend == "docker";
              message = "The Pocket ID container requires the Docker OCI backend.";
            }
            {
              assertion = builtins.elem "1411:1411" containers.pocket-id.ports;
              message = "Pocket ID's setup reaches it on localhost:1411. Publish that port as 1411:1411.";
            }
          ];

          virtualisation.oci-containers.containers.pocket-id = {
            image = "ghcr.io/pocket-id/pocket-id:v3.4.0";

            autoStart = true;

            # The cache can be downloaded again, so it stays off the data volume and needs no backup.
            volumes = [ "${cfg.dataVolume}:/app/data" "pocket-id-cache:/app/cache" "${apiKeyFile}:${apiKeyFile}:ro" ];

            environmentFiles = [ cfg.environmentFile ];

            environment = {
              APP_URL = "https://${cfg.domain}";
              TRUST_PROXY =
                if cfg.trustedProxies == [ ] then "false" else lib.concatStringsSep "," cfg.trustedProxies;

              UI_CONFIG_DISABLED = "true";
              ALLOW_USER_SIGNUPS = "disabled";
              ALLOW_INSECURE_CALLBACK_URLS = "false";

              STATIC_API_KEY_FILE = apiKeyFile;
              ENABLED_FEATURES = builtins.toJSON [ "apiKeys" ];

              SMTP_ENABLED = "true";
              SMTP_HOST = cfg.smtp.host;
              SMTP_PORT = toString cfg.smtp.port;
              SMTP_FROM = cfg.smtp.from;
              SMTP_USER = cfg.smtp.user;

              SMTP_TLS = cfg.smtp.tls;
              EMAIL_VERIFICATION = "optional";

              ANALYTICS_DISABLED = "true";
              LOG_JSON = "true";
            };
          };
          systemd.services = {
            ${containers.pocket-id.serviceName} = {
              unitConfig.RequiresMountsFor = lib.optional isHostDirectory cfg.dataVolume;
              serviceConfig.ImportCredential = [ cfg.apiKeyCredential ];
              # Pocket ID runs as this user and doesn't change the owner itself.
              preStart = ''
                install -D -m 0400 -o 65532 -g 65532 "$CREDENTIALS_DIRECTORY/${cfg.apiKeyCredential}" ${apiKeyFile}
              '' + lib.optionalString isHostDirectory ''
                install -d -m 0700 -o 65532 -g 65532 ${lib.escapeShellArg cfg.dataVolume}
              '';
            };
            # Apart from Pocket ID's own service, so a failed setup leaves Pocket ID running.
            pocket-id-setup = {
              description = "Apply the declared groups, users and clients to Pocket ID";
              wantedBy = [ "${containers.pocket-id.serviceName}.service" ];
              after = [ "${containers.pocket-id.serviceName}.service" ];
              path = [ pkgs.curl pkgs.jq ];
              environment.DECLARED = builtins.toFile "pocket-id-declared.json" (builtins.toJSON declared);
              serviceConfig = {
                Type = "oneshot";
                DynamicUser = true;
                ImportCredential = [ cfg.apiKeyCredential ] ++ map (client: client.secretCredential) (builtins.attrValues cfg.clients);
              };
              script = ''
                api_key=$(<"$CREDENTIALS_DIRECTORY/${cfg.apiKeyCredential}")
              '' + builtins.readFile ./pocket-id-setup.sh;
            };
          };
        }
        (lib.mkIf alloyIntegrationEnabled {
          assertions = [
            {
              assertion = builtins.elem "proxy" containers.pocket-id.networks;
              message = "Pocket ID tracing through Alloy requires the proxy network. Attach Pocket ID to proxy or set deployment.pocket-id.overrideAlloyIntegration = true.";
            }
          ];
          virtualisation.oci-containers.containers.pocket-id.environment = {
            OTEL_TRACES_EXPORTER = "otlp";
            OTEL_EXPORTER_OTLP_TRACES_PROTOCOL = "http/protobuf";
            OTEL_EXPORTER_OTLP_TRACES_ENDPOINT = "http://${config.deployment.docker-proxy.gateway}:4318/v1/traces";
          };
        })
        (lib.mkIf (!cfg.overrideMetricsIntegration) {
          assertions = [
            {
              assertion = cfg.metricsInterfaces != [ ];
              message = "Pocket ID metrics require a non-empty deployment.pocket-id.metricsInterfaces list, or set overrideMetricsIntegration = true.";
            }
            {
              assertion = config.networking.nftables.enable;
              message = "Pocket ID metrics interface restrictions require networking.nftables.enable.";
            }
          ];
          networking = {
            firewall.interfaces = lib.genAttrs cfg.metricsInterfaces (_: {
              allowedTCPPorts = [ cfg.metricsPort ];
            });
            nftables = {
              enable = lib.mkDefault true;
              tables.pocket-id-exposure = {
                family = "inet";
                content = ''
                  chain metrics {
                    type filter hook prerouting priority -110; policy accept;
                    # Restrict the host port before Docker's destination NAT.
                    fib daddr type local ct direction original tcp dport ${toString cfg.metricsPort} ${
                      lib.optionalString (cfg.metricsInterfaces != [ ]) (
                        "iifname != { " + lib.concatMapStringsSep ", " builtins.toJSON cfg.metricsInterfaces + " } "
                      )
                    }counter drop
                  }
                '';
              };
            };
          };
          virtualisation.oci-containers.containers.pocket-id = {
            ports = [ "${toString cfg.metricsPort}:${toString cfg.metricsPort}" ];
            environment = {
              OTEL_METRICS_EXPORTER = "prometheus";
              OTEL_EXPORTER_PROMETHEUS_HOST = "0.0.0.0";
              OTEL_EXPORTER_PROMETHEUS_PORT = toString cfg.metricsPort;
            };
          };
          systemd.services.${containers.pocket-id.serviceName} = {
            requires = [ "nftables.service" ];
            after = [ "nftables.service" ];
          };
        })
      ];
    };
}
