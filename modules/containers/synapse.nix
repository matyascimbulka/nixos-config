{
  flake.modules.nixos.synapse =
    { config, lib, ... }:
    let
      cfg = config.deployment.synapse;
      containers = config.virtualisation.oci-containers.containers;
      masEnabled = cfg.mas != null;
      stateServices = [ "synapse-state.service" ] ++ map (registration: registration.service) appServices
        ++ lib.optional masEnabled cfg.mas.secretService;
      appServices = lib.imap0 (index: registration: registration // {
        target = "/etc/synapse/appservice-${toString index}.json";
      }) cfg.appServices;
      settings = builtins.toFile "synapse-homeserver.yaml" (builtins.toJSON ({
        server_name = cfg.serverName;
        public_baseurl = "https://${cfg.domain}/";
        listeners = [{
          port = 8008;
          type = "http";
          tls = false;
          x_forwarded = true;
          resources = [{ names = [ "client" ]; }];
        }];
        signing_key_path = "/data/homeserver.signing.key";
        media_store_path = "/data/media_store";
        database = {
          name = "psycopg2";
          args = {
            host = "postgres";
            user = "synapse";
            database = "synapse";
            passfile = "/run/synapse/pgpass";
          };
        };
        federation_domain_whitelist = [ ];
        trusted_key_servers = [ ];
        enable_registration = false;
        allow_guest_access = false;
        password_config.enabled = false;
        url_preview_enabled = false;
        report_stats = false;
        push.include_content = false;
        app_service_config_files = map (registration: registration.target) appServices;
      } // lib.optionalAttrs masEnabled {
        matrix_authentication_service = {
          enabled = true;
          endpoint = cfg.mas.endpoint;
          secret_path = "/run/synapse/mas-secret";
        };
        experimental_features = {
          msc4108_enabled = true;
          msc4388_mode = "authenticated";
        };
      }));
    in
    {
      options.deployment.synapse = {
        serverName = lib.mkOption {
          type = lib.types.str;
          description = "Matrix ID domain. Do not change it after initializing the homeserver.";
        };
        domain = lib.mkOption {
          type = lib.types.str;
          description = "HTTPS hostname of the Synapse client API.";
        };
        dataDirectory = lib.mkOption {
          type = lib.types.strMatching "/.+";
          description = "Persistent host directory for Synapse signing keys and media.";
        };
        appServices = lib.mkOption {
          type = lib.types.listOf (lib.types.submodule {
            options = {
              file = lib.mkOption { type = lib.types.strMatching "/.+"; };
              service = lib.mkOption { type = lib.types.strMatching ".+\\.service"; };
            };
          });
          default = [ ];
          description = "Runtime application service registrations and their generating units.";
        };
        mas = lib.mkOption {
          type = lib.types.nullOr (lib.types.submodule {
            options = {
              endpoint = lib.mkOption { type = lib.types.strMatching "https?://.+"; };
              secretFile = lib.mkOption { type = lib.types.strMatching "/.+"; };
              secretService = lib.mkOption { type = lib.types.strMatching ".+\\.service"; };
            };
          });
          default = null;
          description = "Matrix Authentication Service endpoint and runtime shared-secret delivery.";
        };
      };

      config = {
        assertions = [
          {
            assertion = config.virtualisation.docker.enable && config.virtualisation.oci-containers.backend == "docker";
            message = "Synapse requires Docker and the Docker OCI backend.";
          }
        ];

        virtualisation.oci-containers.containers.synapse = {
          image = "matrixdotorg/synapse:v1.167.1";
          networks = [ "postgres" "proxy" ];
          dependsOn = [ "postgres" ];
          environment.SYNAPSE_CONFIG_PATH = "/etc/synapse/homeserver.yaml";
          volumes = [
            "${settings}:/etc/synapse/homeserver.yaml:ro"
            "${cfg.dataDirectory}:/data"
            "/run/synapse/pgpass:/run/synapse/pgpass:ro"
          ] ++ lib.optional masEnabled "${cfg.mas.secretFile}:/run/synapse/mas-secret:ro"
            ++ map (registration: "${registration.file}:${registration.target}:ro") appServices;
        };

        deployment.postgres.databases = [ "synapse" ];

        systemd.services = {
          # Docker startup ordering does not wait for PostgreSQL initialization.
          ${containers.synapse.serviceName} = {
            serviceConfig.RestartSec = "5s";
            requires = stateServices;
            after = stateServices;
          };
          synapse-state = {
            description = "Initialize Synapse's data directory and database login";
            requires = [ "postgres-credentials.service" ];
            after = [ "postgres-credentials.service" ];
            unitConfig.RequiresMountsFor = [ cfg.dataDirectory ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "synapse";
              RuntimeDirectoryMode = "0700";
              UMask = "0077";
            };
            script = ''
              install -d -m 0700 -o 991 -g 991 ${lib.escapeShellArg cfg.dataDirectory}
              printf 'postgres:5432:synapse:synapse:%s\n' "$(cat /run/postgres-credentials/synapse-password)" > /run/synapse/pgpass
              chown 991:991 /run/synapse/pgpass
            '';
          };
        };
      };
    };
}
