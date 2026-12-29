{ config, lib, compositionHelpers, ... }:
let
  inherit (compositionHelpers) mkSystem extend check failsEvaluation failedAssertion;
  modules = config.flake.modules.nixos;
  system = mkSystem [ modules.docker modules.postgres ] {
    deployment.postgres = { dataDirectory = "/var/lib/test-postgres"; databases = [ "alpha" ]; };
  };
  # A second module adds its database next to the first one.
  both = extend system { deployment.postgres.databases = [ "beta" ]; };
  container = both.config.virtualisation.oci-containers.containers.postgres;
  units = both.config.systemd.services;
  unit = units.${container.serviceName};
  init = builtins.readFile (lib.removeSuffix ":/docker-entrypoint-initdb.d/databases.sh:ro"
    (lib.findFirst (lib.hasSuffix ":/docker-entrypoint-initdb.d/databases.sh:ro") (throw "PostgreSQL must mount its init script.") container.volumes));
  major = lib.versions.major (lib.removePrefix "postgres:" container.image);
in
{
  flake.lib.compositionTests.postgres = {
    databases-merge-across-modules = check "Every module's database must get its own mounted password and be created."
      (lib.hasInfix "for role in postgres alpha beta;" units.postgres-credentials.script
        && lib.hasInfix "for name in alpha beta;" init
        && lib.all (role: builtins.elem "/run/postgres-credentials/${role}-password:/run/postgres-credentials/${role}-password:ro" container.volumes)
          [ "postgres" "alpha" "beta" ]);
    databases-are-separate = check "No database user may connect to another user's database."
      (lib.hasInfix ''REVOKE ALL ON DATABASE :"name" FROM PUBLIC;'' init);
    network-is-private = check "PostgreSQL must publish no port and join only an internal network."
      (container.ports == [] && container.networks == [ "postgres" ]
        && lib.hasInfix "docker network create --internal postgres" units.postgres-network.script
        && lib.hasInfix "{{.Internal}}' postgres)\" = true" units.postgres-network.script);
    data-survives-the-container = check "The mount must hold the image's versioned data folder, and a missing password next to it must stop the start."
      (builtins.elem "/var/lib/test-postgres/data:/var/lib/postgresql" container.volumes
        && both.config.deployment.postgres.versionFile == "/var/lib/test-postgres/data/${major}/docker/PG_VERSION"
        && builtins.match ".*\\[ -e ${lib.escapeRegex both.config.deployment.postgres.versionFile} ]; then\n[^\n]*>&2\n *exit 1\n.*"
          units.postgres-credentials.script != null);
    waits-for-storage-and-credentials = check "PostgreSQL must wait for its mounted volume, passwords and network."
      (units.postgres-credentials.unitConfig.RequiresMountsFor == [ "/var/lib/test-postgres" ]
        && lib.all (name: builtins.elem name unit.requires && builtins.elem name unit.after)
          [ "postgres-credentials.service" "postgres-network.service" ]);
    keeps-retrying = check "PostgreSQL must wait between restarts, or a few quick failures stop it and everything that needs it."
      (unit.serviceConfig.RestartSec == "5s");
    missing-storage-is-rejected = check "PostgreSQL must require its storage assignment."
      (failsEvaluation (mkSystem [ modules.docker modules.postgres ] {}).config.virtualisation.oci-containers.containers.postgres.volumes);
    requires-docker-backend = check "PostgreSQL must assert its Docker backend."
      (failedAssertion (extend system { virtualisation.oci-containers.backend = "podman"; })
        "PostgreSQL requires Docker and the Docker OCI backend.");
  };
}
