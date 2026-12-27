{ deploymentHelpers, lib, ... }:
let
  inherit (deploymentHelpers) host guest check credentialWiring sameMembers vmAddresses tracesReachTempo;
  identity = guest "identity";
  ai = guest "ai";
  matrix = guest "matrix";
  monitoring = guest "monitoring";
  cfg = identity.deployment.pocket-id;
  unit = identity.systemd.services.pocket-id-setup;
  secretsDirectory = "/var/lib/pocket-id-secrets";
  appOf = { matrix = "matrix"; grafana = "monitoring"; ai-gateway = "ai"; };
  # Every VM that receives a credential.
  holders = name: builtins.filter (vm: (guest vm).microvm.credentialFiles ? ${name}) (builtins.attrNames host.microvm.vms);
  pocketId = identity.virtualisation.oci-containers.containers.pocket-id;
  metricsPort = toString identity.deployment.pocket-id.metricsPort;
in
{
  flake.lib.deploymentTests.identity = {
    pocket-id-credential-wiring = credentialWiring {
      vm = "identity"; service = pocketId.serviceName; name = "pocket-id.env";
      source = host.sops.templates."pocket-id.env".path;
      consumedPaths = pocketId.environmentFiles;
    };
    api-key-wiring = lib.all (service: credentialWiring {
      vm = "identity"; inherit service; name = "pocket-id-api-key";
      source = "${secretsDirectory}/pocket-id-api-key";
      consumedPaths = lib.optional
        (lib.hasInfix "$CREDENTIALS_DIRECTORY/pocket-id-api-key" (identity.systemd.services.${service}.preStart + identity.systemd.services.${service}.script))
        "/run/credentials/${service}.service/pocket-id-api-key";
    }) [ pocketId.serviceName "pocket-id-setup" ];
    client-secrets-reach-the-setup = lib.all (client: credentialWiring {
      vm = "identity"; service = "pocket-id-setup"; name = client.secretCredential;
      source = "${secretsDirectory}/${client.secretCredential}";
      consumedPaths = map (declared: "/run/credentials/pocket-id-setup.service/${declared.secret}")
        (builtins.fromJSON (builtins.readFile unit.environment.DECLARED)).clients;
    }) (builtins.attrValues cfg.clients);
    secrets-reach-only-their-users = check "The API key may reach only identity, and a client secret only identity and its app's VM."
      (holders "pocket-id-api-key" == [ "identity" ]
        && lib.all (name: sameMembers (holders cfg.clients.${name}.secretCredential) [ "identity" appOf.${name} ]) (builtins.attrNames cfg.clients));
    secrets-are-generated-before-vms = check "Jupiter must generate Pocket ID's internal secrets once, before the VMs that read them start, and not take them from SOPS."
      (let
        generator = host.systemd.services.pocket-id-secrets;
        names = [ "pocket-id-api-key" ] ++ map (client: client.secretCredential) (builtins.attrValues cfg.clients);
      in generator.serviceConfig.StateDirectory == "pocket-id-secrets" && generator.serviceConfig.StateDirectoryMode == "0700"
        && generator.serviceConfig.UMask == "0077" && lib.hasInfix "! -s" generator.script
        && lib.all (name: lib.hasInfix name generator.script && !(host.sops.secrets ? ${name})) names
        && lib.all (vm: builtins.elem "pocket-id-secrets.service" host.systemd.services."microvm@${vm}".after
          && builtins.elem "pocket-id-secrets.service" host.systemd.services."microvm@${vm}".wants) ([ "identity" ] ++ builtins.attrValues appOf));
    clients-match-their-apps = check "Each client's ID and callback URL must be the ones its app uses."
      (lib.mapAttrs (_: client: { inherit (client) id callbackUrls; }) cfg.clients == {
        matrix = {
          id = matrix.deployment.mas.clientId;
          callbackUrls = [ "https://${matrix.deployment.mas.domain}/upstream/callback/${matrix.deployment.mas.providerId}" ];
        };
        grafana = {
          id = monitoring.services.grafana.settings."auth.generic_oauth".client_id;
          callbackUrls = [ "https://${monitoring.deployment.grafana.domain}/login/generic_oauth" ];
        };
        ai-gateway = {
          id = ai.deployment.ai-gateway.oidc.clientId;
          callbackUrls = [ "https://${ai.deployment.ai-gateway.host}/sso/callback" ];
        };
      });
    access-follows-groups = check "Matrix must be open to every account, Grafana to its two groups, and the AI gateway to its own."
      (lib.mapAttrs (_: client: client.groups) cfg.clients == {
          matrix = null; grafana = [ "grafana-admin" "grafana-editor" ]; ai-gateway = [ "ai-gateway" ];
        }
        && sameMembers (builtins.attrNames cfg.groups) [ "grafana-admin" "grafana-editor" "ai-gateway" ]);
    declares-only-matyas = check "Matyas must be the only declared user, as an admin with the ID the AI gateway expects and the name Matrix expects."
      (builtins.attrNames cfg.users == [ "matyas" ]
        && cfg.users.matyas.id == ai.deployment.ai-gateway.oidc.adminSubject
        && cfg.users.matyas.admin && sameMembers cfg.users.matyas.groups [ "grafana-admin" "ai-gateway" ]
        && matrix.deployment.hookshot.operator == "@matyas:${matrix.deployment.synapse.serverName}");
    environment-template-uses-intended-secrets = check "Pocket ID's environment template must reference its SOPS secrets."
      (let template = host.sops.templates."pocket-id.env"; in
        lib.hasInfix "ENCRYPTION_KEY=${host.sops.placeholder.pocket-id-encryption-key}" template.content
        && lib.hasInfix "SMTP_PASSWORD=${host.sops.placeholder.pocket-id-smtp-password}" template.content
        && template.mode == "0400");
    stays-on-sqlite = check "Pocket ID must use its built-in SQLite, so nothing may set a database connection."
      (!(lib.any (lib.hasPrefix "DB_CONNECTION_STRING") (builtins.attrNames pocketId.environment))
        && !(lib.hasInfix "DB_CONNECTION_STRING" host.sops.templates."pocket-id.env".content));
    data-has-its-own-volume = check "Pocket ID's database must persist outside Docker's image store."
      (builtins.elem "/var/lib/pocket-id:/app/data" pocketId.volumes
        && lib.any (volume: volume.mountPoint == "/var/lib/pocket-id") identity.microvm.volumes);
    publishes-only-app-and-metrics = check "Pocket ID must publish only its application and metrics ports."
      (sameMembers pocketId.ports [ "1411:1411" "${metricsPort}:${metricsPort}" ]);
    trusts-only-ingress = check "Pocket ID must accept proxy headers only from ingress."
      (pocketId.environment.TRUST_PROXY == "${vmAddresses.ingress}/32");
    metrics-remain-enabled = check "Pocket ID must keep its Prometheus metrics."
      (pocketId.environment.OTEL_METRICS_EXPORTER == "prometheus");
    traces-reach-tempo = tracesReachTempo identity pocketId.environment.OTEL_EXPORTER_OTLP_TRACES_ENDPOINT;
  };
}
