{ config, lib, compositionHelpers, ... }:
let
  inherit (compositionHelpers) mkSystem extend check ports failsEvaluation failedAssertion;
  modules = config.flake.modules.nixos;
  settings.deployment.pocket-id = {
    domain = "id.example.invalid"; trustedProxies = [ "172.30.0.0/24" ];
    dataVolume = "test-pocket-data"; environmentFile = "/run/test-secrets/pocket.env";
    metricsInterfaces = [ "metrics0" ];
    smtp = { host = "smtp.example.invalid"; port = 587; from = "id@example.invalid"; user = "test"; tls = "starttls"; };
    apiKeyCredential = "test-api-key";
    groups.editors = "Editors";
    users.ada = { id = "00000000-0000-4000-8000-000000000001"; email = "ada@example.invalid"; admin = true; groups = [ "editors" ]; };
    clients = {
      wiki = { id = "wiki-id"; name = "Wiki"; callbackUrls = [ "https://wiki.example.invalid/callback" ]; groups = [ "editors" ]; secretCredential = "wiki-secret"; };
      chat = { id = "chat-id"; name = "Chat"; callbackUrls = [ "https://chat.example.invalid/callback" ]; groups = null; secretCredential = "chat-secret"; };
    };
  };
  active = mkSystem [ modules.docker modules.pocket-id ] settings;
  custom = extend active { deployment.pocket-id.metricsPort = 19464; };
  hostData = extend active { deployment.pocket-id.dataVolume = lib.mkForce "/var/lib/test-pocket"; };
  metricsOptOut = mkSystem [ modules.docker modules.pocket-id ] (settings // {
    deployment.pocket-id = (builtins.removeAttrs settings.deployment.pocket-id [ "metricsInterfaces" ]) // { overrideMetricsIntegration = true; };
  });
  # Native OCI containers normally enable Docker themselves; force an invalid fixture.
  noDocker = extend active { virtualisation.docker.enable = lib.mkForce false; };
  podman = extend active { virtualisation.oci-containers.backend = "podman"; };
  noNft = extend active { networking.nftables.enable = false; };
  noMetricsInterfaces = extend active { deployment.pocket-id.metricsInterfaces = lib.mkForce []; };
  missing = name: mkSystem [ modules.docker modules.pocket-id ] (settings // {
    deployment.pocket-id = builtins.removeAttrs settings.deployment.pocket-id [ name ];
  });
  noTrustedProxy = extend active { deployment.pocket-id.trustedProxies = lib.mkForce []; };
  tracing = extend active {
    imports = [ modules.docker-proxy modules.alloy ];
    deployment = {
      docker-proxy = { subnet = "172.30.0.0/24"; gateway = "172.30.0.1"; };
      cadvisor.metricsInterface = "metrics0";
      alloy = { httpInterfaces = [ "metrics0" ]; overrideLokiIntegration = true; tempoEndpoint = "tempo.example.invalid:4317"; };
    };
  };
  traceOptOut = extend tracing { deployment.pocket-id.overrideAlloyIntegration = true; };
  tracingWithoutNetwork = extend tracing { virtualisation.oci-containers.containers.pocket-id.networks = [ "private" ]; };
  setup = configuration: configuration.config.systemd.services.pocket-id-setup;
  declared = configuration: builtins.fromJSON (builtins.readFile (setup configuration).environment.DECLARED);
  container = configuration: configuration.config.virtualisation.oci-containers.containers.pocket-id;
in
{
  flake.lib.compositionTests.pocket-id = {
    uses-deployment-values-and-secret-reference = check "Pocket ID should consume deployment URL, storage, SMTP, and runtime credentials."
      ((container active).environment.APP_URL == "https://id.example.invalid"
        && (container active).environment.SMTP_PORT == "587"
        && (container active).environmentFiles == [ "/run/test-secrets/pocket.env" ]
        && (container active).volumes == [ "test-pocket-data:/app/data" "pocket-id-cache:/app/cache" "/run/pocket-id/api-key:/run/pocket-id/api-key:ro" ]);
    sends-email-without-requiring-verification = check "Pocket ID must send email, and let users without a verified address sign in."
      (let env = (container active).environment; in
        env.SMTP_ENABLED == "true" && env.EMAIL_VERIFICATION == "optional");
    only-api-keys-are-enabled = check "API keys must be the only optional feature turned on."
      (builtins.fromJSON (container active).environment.ENABLED_FEATURES == [ "apiKeys" ]);
    setup-does-not-stop-pocket-id = check "The setup should run after every start of Pocket ID, as its own unprivileged unit, so its failure leaves Pocket ID running."
      (let unit = setup active; in
        unit.wantedBy == [ "docker-pocket-id.service" ] && unit.after == [ "docker-pocket-id.service" ]
        && unit.serviceConfig.Type == "oneshot" && unit.serviceConfig.DynamicUser
        && !(unit.serviceConfig.RemainAfterExit or false)
        && lib.all (dependency: !(builtins.elem "pocket-id-setup.service" active.config.systemd.services.docker-pocket-id.${dependency}))
          [ "requires" "bindsTo" "partOf" ]);
    setup-gets-only-named-credentials = check "The setup should import the API key and each client's secret, and Pocket ID only the API key, from a file."
      (lib.sort builtins.lessThan (setup active).serviceConfig.ImportCredential == [ "chat-secret" "test-api-key" "wiki-secret" ]
        && active.config.systemd.services.docker-pocket-id.serviceConfig.ImportCredential == [ "test-api-key" ]
        && (container active).environment.STATIC_API_KEY_FILE == "/run/pocket-id/api-key"
        && !((container active).environment ? STATIC_API_KEY));
    setup-declares-the-options = check "The setup should receive the declared groups, users and clients, with PKCE required and access limited to the named groups."
      ((declared active).groups == [ { name = "editors"; friendlyName = "Editors"; } ]
        && map (user: { inherit (user) groups; inherit (user.settings) id username isAdmin; }) (declared active).users
          == [ { groups = [ "editors" ]; id = "00000000-0000-4000-8000-000000000001"; username = "ada"; isAdmin = true; } ]
        && map (client: { inherit (client) groups secret; inherit (client.settings) id isGroupRestricted pkceEnabled isPublic; }) (declared active).clients == [
          { groups = [ ]; secret = "chat-secret"; id = "chat-id"; isGroupRestricted = false; pkceEnabled = true; isPublic = false; }
          { groups = [ "editors" ]; secret = "wiki-secret"; id = "wiki-id"; isGroupRestricted = true; pkceEnabled = true; isPublic = false; }
        ]);
    undeclared-groups-are-rejected = check "A user or client should name only declared groups."
      (failsEvaluation (setup (extend active { deployment.pocket-id.users.ada.groups = [ "typo" ]; })).environment.DECLARED
        && failsEvaluation (setup (extend active { deployment.pocket-id.clients.wiki.groups = [ "typo" ]; })).environment.DECLARED);
    client-access-is-explicit = check "A client should state who may use it, even when that is everyone."
      (failsEvaluation (setup (extend active { deployment.pocket-id.clients.open = { id = "open"; name = "Open"; callbackUrls = [ ]; secretCredential = "open-secret"; }; })).environment.DECLARED);
    missing-declarations-are-rejected = lib.all (name: check "Pocket ID should require ${name}, because the setup deletes what isn't declared."
      (failsEvaluation (setup (missing name)).environment.DECLARED)) [ "groups" "clients" "users" ];
    setup-requires-the-published-port = check "The setup should assert that the deployment publishes Pocket ID's port on the machine."
      (let message = "Pocket ID's setup reaches it on localhost:1411. Publish that port as 1411:1411."; in
        failedAssertion active message
        && !(failedAssertion (extend active { virtualisation.oci-containers.containers.pocket-id.ports = [ "1411:1411" ]; }) message));
    owns-a-host-data-directory = check "Pocket ID's unprivileged user must own a host data directory, and a Docker volume needs no preparation."
      (let preStart = configuration: configuration.config.systemd.services.docker-pocket-id.preStart; in
        lib.hasInfix "install -d -m 0700 -o 65532 -g 65532 /var/lib/test-pocket"
          (preStart hostData)
        && !(lib.hasInfix "install -d" (preStart active)));
    empty-trusted-proxies-disables-trust = check "An explicit empty trusted-proxy list should disable proxy trust."
      ((container noTrustedProxy).environment.TRUST_PROXY == "false");
    app-port-is-left-to-the-deployment = check "Pocket ID should publish only its metrics and leave its application port to the deployment."
      ((container active).ports == [ "9464:9464" ]);
    waits-for-a-mounted-data-directory = check "Pocket ID should wait for a host data directory's mount, and need none for a Docker volume."
      (let mounts = configuration: configuration.config.systemd.services.docker-pocket-id.unitConfig.RequiresMountsFor; in
        mounts active == [] && mounts hostData == [ "/var/lib/test-pocket" ]);
    metrics-defaults-on = check "Pocket ID should enable Prometheus on its separate internal metrics port."
      ((container active).environment.OTEL_METRICS_EXPORTER == "prometheus"
        && ports active "metrics0" == [ 9464 ] && active.config.networking.firewall.allowedTCPPorts == []);
    metrics-custom-port-updates-all-contributions = check "Pocket ID metrics port should update listener, publication, firewall, and NFT filtering."
      ((container custom).ports == [ "19464:19464" ]
        && (container custom).environment.OTEL_EXPORTER_PROMETHEUS_PORT == "19464"
        && ports custom "metrics0" == [ 19464 ]
        && lib.hasInfix "19464" custom.config.networking.nftables.tables.pocket-id-exposure.content);
    metrics-restricts-incoming-interface = check "Pocket ID metrics should reject other ingress before Docker NAT."
      (lib.hasInfix ''iifname != { "metrics0" }'' active.config.networking.nftables.tables.pocket-id-exposure.content
        && lib.hasInfix "priority -110" active.config.networking.nftables.tables.pocket-id-exposure.content);
    metrics-opt-out-removes-support = check "Metrics opt-out should remove flags, publication, firewall, NFT, and its startup dependency."
      ((container metricsOptOut).ports == []
        && !((container metricsOptOut).environment ? OTEL_METRICS_EXPORTER)
        && !(metricsOptOut.config.networking.nftables.tables ? pocket-id-exposure)
        && ports metricsOptOut "metrics0" == []
        && !(builtins.elem "nftables.service" metricsOptOut.config.systemd.services.docker-pocket-id.requires));
    metrics-requires-nonempty-interfaces = check "Pocket ID metrics should reject an empty interface selection."
      (failedAssertion noMetricsInterfaces "Pocket ID metrics require a non-empty deployment.pocket-id.metricsInterfaces list, or set overrideMetricsIntegration = true.");
    metrics-requires-nftables = check "Pocket ID metrics should assert its NFT filtering requirement."
      (failedAssertion noNft "Pocket ID metrics interface restrictions require networking.nftables.enable.");
    requires-docker = check "Pocket ID should assert its Docker requirement."
      (failedAssertion noDocker "The Pocket ID container requires Docker.");
    requires-docker-backend = check "Pocket ID should assert its actual OCI backend."
      (failedAssertion podman "The Pocket ID container requires the Docker OCI backend.");
    tracing-defaults-on-with-alloy = check "Pocket ID should send traces through the shared Alloy receiver."
      ((container tracing).environment.OTEL_EXPORTER_OTLP_TRACES_ENDPOINT == "http://172.30.0.1:4318/v1/traces"
        && tracing.config.environment.etc ? "alloy/traces.alloy");
    tracing-opt-out-preserves-metrics = check "Pocket ID tracing opt-out should remove tracing variables and preserve metrics."
      (!((container traceOptOut).environment ? OTEL_TRACES_EXPORTER)
        && (container traceOptOut).environment.OTEL_METRICS_EXPORTER == "prometheus");
    tracing-requires-proxy-network = check "Pocket ID tracing should assert network access to Alloy."
      (failedAssertion tracingWithoutNetwork "Pocket ID tracing through Alloy requires the proxy network. Attach Pocket ID to proxy or set deployment.pocket-id.overrideAlloyIntegration = true.");
    missing-domain-is-rejected = check "Pocket ID should require its deployment domain."
      (failsEvaluation (container (missing "domain")).environment.APP_URL);
    missing-data-volume-is-rejected = check "Pocket ID should require its storage assignment."
      (failsEvaluation (container (missing "dataVolume")).volumes);
    missing-secret-reference-is-rejected = check "Pocket ID should require its runtime credential reference."
      (failsEvaluation (container (missing "environmentFile")).environmentFiles);
    missing-smtp-is-rejected = check "Pocket ID should require deployment SMTP settings."
      (failsEvaluation (container (missing "smtp")).environment.SMTP_HOST);
    missing-trusted-proxies-is-rejected = check "Pocket ID should require explicit trusted-proxy selection, including an explicit empty list."
      (failsEvaluation (container (missing "trustedProxies")).environment.TRUST_PROXY);
  };
}
