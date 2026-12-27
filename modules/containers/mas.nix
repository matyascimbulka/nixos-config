{
  flake.modules.nixos.mas =
    { config, lib, pkgs, ... }:
    let
      cfg = config.deployment.mas;
      inherit (config.virtualisation.oci-containers) containers;
      runtime = "/run/matrix-authentication";
      settings = builtins.toFile "mas-base.yaml" (builtins.toJSON {
        http = {
          public_base = "https://${cfg.domain}/";
          trusted_proxies = cfg.trustedProxies;
          listeners = [{
            name = "web";
            binds = [{ host = "0.0.0.0"; port = 8080; }];
            resources = map (name: { inherit name; }) [ "discovery" "human" "oauth" "compat" "graphql" "assets" ];
          }];
        };
        database = { host = "postgres"; username = "mas"; database = "mas"; ssl_mode = "disable"; };
        matrix = {
          homeserver = cfg.serverName;
          endpoint = "http://synapse:8008";
          secret_file = "${runtime}/matrix-secret";
        };
        passwords.enabled = false;
        secrets = {
          encryption_file = "${runtime}/encryption";
          keys = [{ key_file = "${runtime}/signing.pem"; }];
        };
        upstream_oauth2.providers = [{
          id = cfg.providerId;
          human_name = "Pocket ID";
          issuer = cfg.issuer;
          client_id = cfg.clientId;
          client_secret_file = "${runtime}/oidc-secret";
          token_endpoint_auth_method = "client_secret_basic";
          scope = "openid profile email";
          claims_imports.localpart = { action = "require"; template = "{{ user.preferred_username }}"; };
        }];
      });
    in
    {
      options.deployment.mas = {
        domain = lib.mkOption { type = lib.types.str; };
        serverName = lib.mkOption { type = lib.types.str; };
        trustedProxies = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "CIDR ranges of reverse proxies whose X-Forwarded-For header MAS trusts.";
        };
        dataDirectory = lib.mkOption { type = lib.types.strMatching "/.+"; };
        providerId = lib.mkOption { type = lib.types.strMatching "[0-9A-HJKMNP-TV-Z]{26}"; };
        issuer = lib.mkOption { type = lib.types.strMatching "https://.+"; };
        clientId = lib.mkOption { type = lib.types.nonEmptyStr; };
        clientSecretFile = lib.mkOption { type = lib.types.strMatching "/.+"; };
      };

      config = {
        assertions = [{
          assertion = config.virtualisation.docker.enable && config.virtualisation.oci-containers.backend == "docker";
          message = "MAS requires Docker and the Docker OCI backend.";
        }];

        virtualisation.oci-containers.containers.mas = {
          image = "ghcr.io/element-hq/matrix-authentication-service:1.31.1";
          networks = [ "proxy" "postgres" ];
          dependsOn = [ "postgres" ];
          volumes = [ "${runtime}/app:${runtime}:ro" ];
          cmd = [ "--config" "${runtime}/config.yaml" "server" ];
        };

        deployment.postgres.databases = [ "mas" ];

        systemd.services = {
          ${containers.mas.serviceName} = {
            requires = [ "mas-state.service" ];
            after = [ "mas-state.service" ];
            serviceConfig.RestartSec = "5s";
            preStart = ''
              install -m 0400 -o 65532 -g 65532 ${lib.escapeShellArg cfg.clientSecretFile} ${runtime}/app/oidc-secret
            '';
          };
          # Otherwise a first start could create the databases before MAS's keys, and mas-state would then refuse to create them.
          ${containers.postgres.serviceName} = {
            requires = [ "mas-state.service" ];
            after = [ "mas-state.service" ];
          };
          mas-state = {
            requires = [ "postgres-credentials.service" ];
            after = [ "postgres-credentials.service" ];
            unitConfig.RequiresMountsFor = [ cfg.dataDirectory ];
            path = [ pkgs.openssl pkgs.jq ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "matrix-authentication";
              RuntimeDirectoryMode = "0700";
              UMask = "0077";
            };
            script = ''
              state=${lib.escapeShellArg cfg.dataDirectory}
              install -d -m 0700 "$state/secrets"
              install -d -m 0700 -o 65532 -g 65532 ${runtime}/app
              for key in matrix-secret encryption signing.pem; do
                file="$state/secrets/$key"
                if [ ! -s "$file" ]; then
                  if [ -e ${lib.escapeShellArg config.deployment.postgres.versionFile} ]; then
                    echo "Missing MAS $key for existing database; restore it from backup." >&2
                    exit 1
                  fi
                  temp=$(mktemp "$state/secrets/$key.XXXXXXXX")
                  if [ "$key" = signing.pem ]; then
                    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 > "$temp"
                  else
                    openssl rand -hex 32 > "$temp"
                  fi
                  mv "$temp" "$file"
                fi
                if [ "$key" = encryption ]; then
                  # MAS decodes the whole file as hex, including any trailing newline.
                  temp=$(mktemp "${runtime}/encryption.XXXXXXXX")
                  printf '%s' "$(<"$file")" > "$temp"
                  install -m 0400 -o 65532 -g 65532 "$temp" "${runtime}/app/$key"
                  rm "$temp"
                else
                  install -m 0400 -o 65532 -g 65532 "$file" "${runtime}/app/$key"
                fi
              done
              install -m 0400 -o 991 -g 991 "$state/secrets/matrix-secret" ${runtime}/synapse-secret
              jq --rawfile password /run/postgres-credentials/mas-password \
                '.database.password = ($password | rtrimstr("\n"))' ${settings} > ${runtime}/app/config.yaml
              chown 65532:65532 ${runtime}/app/config.yaml
            '';
          };
        };
      };
    };
}
