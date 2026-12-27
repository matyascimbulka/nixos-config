{ deploymentHelpers, lib, ... }:
let
  inherit (deploymentHelpers) guest check credentialWiring sameMembers withKey;
  matrix = guest "matrix";
  containers = matrix.virtualisation.oci-containers.containers;
  enrolledMatrix = (withKey "matrix").guest "matrix";
  readMount = container: target: let
    suffix = ":${target}:ro";
    mount = lib.findFirst (lib.hasSuffix suffix) (throw "Missing read-only mount at ${target}.") containers.${container}.volumes;
  in builtins.fromJSON (builtins.readFile (lib.removeSuffix suffix mount));
  masSettings = builtins.fromJSON (builtins.readFile (lib.findFirst (lib.hasSuffix "-mas-base.yaml")
    (throw "Missing MAS settings.") (lib.splitString " " matrix.systemd.services.mas-state.script)));
  synapseSettings = readMount "synapse" "/etc/synapse/homeserver.yaml";
in
{
  flake.lib.deploymentTests.matrix = {
    element-web-serves-client-discovery = check "Element must serve its settings and Matrix client discovery for the same homeserver."
      (let
        element = containers.element-web;
        discovery = readMount "element-web" "/app/.well-known/matrix/client";
        settings = readMount "element-web" "/app/config.json";
      in element.ports == [ "8090:80" ]
        && discovery == { "m.homeserver".base_url = "https://matrix.cimbulka.net"; }
        && settings.default_server_config."m.homeserver" == discovery."m.homeserver"
        && settings.disable_custom_urls);
    one-private-database-server = check "Synapse and MAS must share one unpublished PostgreSQL, each with its own database."
      (sameMembers (builtins.filter (name: lib.hasInfix "postgres:" containers.${name}.image) (builtins.attrNames containers)) [ "postgres" ]
        && sameMembers matrix.deployment.postgres.databases [ "synapse" "mas" ]
        && containers.postgres.autoStart && containers.postgres.ports == [ ]
        && lib.any (volume: volume.mountPoint == matrix.deployment.postgres.dataDirectory) matrix.microvm.volumes);
    synapse-uses-its-database = check "Synapse must publish only its client listener and reach PostgreSQL on the private network."
      (containers ? synapse && (let
        synapse = containers.synapse;
        settings = synapseSettings;
        units = matrix.systemd.services;
        inherit (units.${synapse.serviceName}) requires after;
      in synapse.ports == [ "8008:8008" ]
        && builtins.elem "synapse-state.service" requires && builtins.elem "synapse-state.service" after
        && builtins.elem "postgres-credentials.service" units.synapse-state.requires
        && builtins.elem "postgres-credentials.service" units.synapse-state.after
        && sameMembers synapse.networks [ "proxy" "postgres" ] && builtins.elem "postgres" synapse.dependsOn
        && settings.server_name == "cimbulka.net"
        && settings.public_baseurl == "https://matrix.cimbulka.net/"
        && settings.listeners == [{ port = 8008; type = "http"; tls = false; x_forwarded = true; resources = [{ names = [ "client" ]; }]; }]
        && settings.federation_domain_whitelist == [ ] && settings.trusted_key_servers == [ ]
        && !settings.enable_registration && !settings.allow_guest_access && !settings.password_config.enabled
        && settings.database.name == "psycopg2" && settings.database.args.host == "postgres"
        && settings.database.args.user == "synapse" && settings.database.args.database == "synapse" && !(settings.database.args ? password)
        && builtins.elem "/run/synapse/pgpass:${settings.database.args.passfile}:ro" synapse.volumes
        && builtins.elem "/var/lib/matrix-synapse:/data" synapse.volumes
        && lib.any (volume: volume.mountPoint == "/var/lib/matrix-synapse") matrix.microvm.volumes));
    mas-handles-matrix-authentication = check "Synapse must delegate login to MAS and support QR rendezvous."
      (let
        synapse = containers.synapse;
        settings = synapseSettings;
      in (settings.matrix_authentication_service.enabled or false)
        && !(settings ? oidc_providers)
        && settings.matrix_authentication_service.endpoint == "http://mas:8080"
        && settings.experimental_features.msc4108_enabled
        && builtins.elem "/run/matrix-authentication/synapse-secret:${settings.matrix_authentication_service.secret_path}:ro" synapse.volumes
        && credentialWiring {
          vm = "matrix"; service = containers.mas.serviceName; name = "synapse-oidc-client-secret";
          source = "/var/lib/pocket-id-secrets/synapse-oidc-client-secret";
          consumedPaths = lib.splitString " " matrix.systemd.services.${containers.mas.serviceName}.preStart;
        });
    mas-uses-its-database = check "MAS must start and reach its own database on the private network."
      (containers ? mas && containers.mas.autoStart && containers.mas.ports == [ "8080:8080" ]
        && containers.mas.networks == [ "proxy" "postgres" ] && builtins.elem "postgres" containers.mas.dependsOn
        && masSettings.database.host == "postgres" && masSettings.database.username == "mas" && masSettings.database.database == "mas"
        && lib.hasInfix "/run/postgres-credentials/mas-password" matrix.systemd.services.mas-state.script
        && lib.any (volume: volume.mountPoint == "/var/lib/matrix-authentication") matrix.microvm.volumes);
    mas-keys-come-before-the-database = check "MAS must create its keys before the shared database exists, and check for that database before replacing one."
      (let
        state = matrix.systemd.services.mas-state;
        database = matrix.systemd.services.${containers.postgres.serviceName};
        inherit (matrix.deployment.postgres) versionFile;
      in builtins.match ".*\\[ -e ${lib.escapeRegex versionFile} ]; then\n[^\n]*>&2\n *exit 1\n.*" state.script != null
        && builtins.elem "mas-state.service" database.requires && builtins.elem "mas-state.service" database.after
        && builtins.elem "postgres-credentials.service" state.requires && builtins.elem "postgres-credentials.service" state.after);
    mas-trusts-only-ingress = check "MAS must take client addresses from ingress and nothing else, or its rate limits treat every visitor as one."
      ((masSettings.http.trusted_proxies or [ ]) == [ "${deploymentHelpers.vmAddresses.ingress}/32" ]);
    hookshot-registration-is-private = check "Hookshot must share its runtime registration with Synapse without publishing its appservice listener."
      (containers ? hookshot && (let
        hookshot = containers.hookshot;
        synapse = containers.synapse;
        settings = synapseSettings;
      in hookshot.ports == lib.optional matrix.services.teleport.enable "127.0.0.1:9900:9000"
        && builtins.elem "proxy" hookshot.networks && builtins.elem "synapse" hookshot.dependsOn
        && settings.app_service_config_files == [ "/etc/synapse/appservice-0.json" ]
        && builtins.elem "/run/hookshot/registration.json:/etc/synapse/appservice-0.json:ro" synapse.volumes
        && builtins.elem "hookshot-state.service" matrix.systemd.services.${synapse.serviceName}.requires
        && lib.any (volume: volume.mountPoint == "/var/lib/matrix-hookshot") matrix.microvm.volumes));
    hookshot-teleport-origin-is-loopback-only = check "Only an enrolled Matrix agent may publish the Hookshot webhook listener as a Teleport app."
      (let
        app = enrolledMatrix.services.teleport.settings.app_service or {};
        hookshot = enrolledMatrix.virtualisation.oci-containers.containers.hookshot;
      in (app.enabled or false)
        && lib.any (entry: entry.name == "hookshot-webhook" && entry.uri == "http://127.0.0.1:9900"
          && entry.labels.access == "hookshot-webhook") app.apps
        && hookshot.ports == [ "127.0.0.1:9900:9000" ]);
  };
}
