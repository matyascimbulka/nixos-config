{
  flake.modules.nixos.postgres =
    { config, lib, pkgs, ... }:
    let
      cfg = config.deployment.postgres;
      inherit (config.virtualisation.oci-containers.containers) postgres;
      version = "18.7";
      credentials = "/run/postgres-credentials";
      roles = [ "postgres" ] ++ cfg.databases;
      # shortcut: PostgreSQL runs this only on an empty data folder. Create databases on every start once one is added to a running server.
      databaseInit = builtins.toFile "postgres-databases.sh" ''
        (
          for name in ${toString cfg.databases}; do
            DATABASE_PASSWORD="$(cat "${credentials}/$name-password")"
            export DATABASE_PASSWORD
            psql --username postgres --dbname postgres --no-password --set ON_ERROR_STOP=1 --set name="$name" <<'SQL'
        \getenv password DATABASE_PASSWORD
        CREATE USER :"name" WITH PASSWORD :'password';
        CREATE DATABASE :"name" OWNER :"name";
        -- PostgreSQL lets every user connect to every database by default.
        REVOKE ALL ON DATABASE :"name" FROM PUBLIC;
        SQL
          done
        )
      '';
    in
    {
      options.deployment.postgres = {
        dataDirectory = lib.mkOption {
          type = lib.types.strMatching "/.+";
          description = "Persistent host directory for PostgreSQL data and its generated passwords.";
        };
        databases = lib.mkOption {
          type = lib.types.listOf (lib.types.strMatching "[a-z][a-z0-9_]*");
          default = [ ];
          description = ''
            Databases created on the first start, each owned by a user of the same name.
            The password is in ${credentials}/<name>-password once postgres-credentials.service has run.
          '';
        };
        versionFile = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${cfg.dataDirectory}/data/${lib.versions.major version}/docker/PG_VERSION";
          description = "Host path of a file that exists once PostgreSQL has initialized its data directory.";
        };
      };

      config = {
        assertions = [{
          assertion = config.virtualisation.docker.enable && config.virtualisation.oci-containers.backend == "docker";
          message = "PostgreSQL requires Docker and the Docker OCI backend.";
        }];

        virtualisation.oci-containers.containers.postgres = {
          image = "postgres:${version}-bookworm";
          networks = [ "postgres" ];
          environment = {
            POSTGRES_PASSWORD_FILE = "${credentials}/postgres-password";
            POSTGRES_INITDB_ARGS = "--encoding=UTF8 --locale=C --auth-local=peer --auth-host=scram-sha-256";
          };
          volumes = [
            "${cfg.dataDirectory}/data:/var/lib/postgresql"
            "${databaseInit}:/docker-entrypoint-initdb.d/databases.sh:ro"
          ] ++ map (role: "${credentials}/${role}-password:${credentials}/${role}-password:ro") roles;
        };

        systemd.services = {
          ${postgres.serviceName} = {
            requires = [ "postgres-network.service" "postgres-credentials.service" ];
            after = [ "postgres-network.service" "postgres-credentials.service" ];
            serviceConfig.RestartSec = "5s";
          };
          postgres-network = {
            description = "Create the private PostgreSQL Docker network";
            requires = [ "docker.service" ];
            after = [ "docker.service" ];
            path = [ pkgs.docker ];
            serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
            script = ''
              if ! docker network inspect postgres >/dev/null 2>&1; then
                docker network create --internal postgres
              fi
              test "$(docker network inspect -f '{{.Internal}}' postgres)" = true
            '';
          };
          postgres-credentials = {
            description = "Initialize the PostgreSQL data directory and passwords";
            unitConfig.RequiresMountsFor = [ cfg.dataDirectory ];
            path = [ pkgs.openssl ];
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              RuntimeDirectory = "postgres-credentials";
              RuntimeDirectoryMode = "0700";
              UMask = "0077";
            };
            script = ''
              state=${lib.escapeShellArg cfg.dataDirectory}
              install -d -m 0700 "$state/credentials"
              install -d -m 0700 -o 999 -g 999 "$state/data"

              for role in ${toString roles}; do
                password="$state/credentials/$role-password"
                if [ ! -s "$password" ]; then
                  if [ -e ${lib.escapeShellArg cfg.versionFile} ]; then
                    echo "Missing $role password for existing databases; restore it from backup. If you just added this database, see docs/agents/matrix.md." >&2
                    exit 1
                  fi
                  temp=$(mktemp "$state/credentials/$role.XXXXXXXX")
                  openssl rand -hex 32 > "$temp"
                  mv "$temp" "$password"
                fi
                install -m 0400 -o 999 -g 999 "$password" "${credentials}/$role-password"
              done
            '';
          };
        };
      };
    };
}
