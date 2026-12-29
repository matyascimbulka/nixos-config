{ config, lib, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  # The way in from the tailnet and Cloudflare. It owns every route to the application VMs.
  flake.modules.nixos.ingress-vm = { config, ... }:
    let
      lanInterface = config.deployment.microvm.interfaceName;
      matrixHost = "Host(`matrix.cimbulka.net`)";
      backends = {
        pocket-id = { vm = "identity"; port = 1411; };
        teleport-control-plane = { vm = "access"; port = 3080; scheme = "https"; };
        grafana = { vm = "monitoring"; port = 3000; };
        ai-gateway = { vm = "ai"; port = 4000; };
        element-web = { vm = "matrix"; port = 8090; };
        synapse = { vm = "matrix"; port = 8008; };
        mas = { vm = "matrix"; port = 8080; };
      };
      # For routes the internet may reach through the tunnel. All others are only for the tailnet and the VMs.
      public.entryPoints = [ "websecure" "tunnel" ];
      url = { vm, port, scheme ? "http" }: "${scheme}://${vm}.jupiter.internal.cimbulka.net:${toString port}";
    in
    {
      imports = [ nixos.microvm-docker-profile nixos.tailscale-microvm nixos.cloudflare-tunnel nixos.traefik ];

      networking.hostName = "ingress";

      deployment = {
        microvm.connectsTo = lib.zipAttrs (map (backend: { ${backend.vm} = backend.port; }) (builtins.attrValues backends));
        cloudflare-tunnel.enable = true;
        tailscale = {
          interfaces = [ lanInterface ];
          metricsInterfaces = [ lanInterface ];
        };
        traefik = {
          portsByInterface = {
            ${lanInterface} = [ 80 443 8080 ];
            tailscale0 = [ 80 443 8080 ];
            lo = [ 8443 ]; # The tunnel connector runs on this VM.
          };
          dnsServer = config.deployment.microvm.gateway;
          acmeEmail = "matyas.cimbulka@gmail.com";
          acmeDirectory = "/var/lib/traefik-acme";

          dynamicConfig.http = {
            routers = lib.mapAttrs (name: router: { entryPoints = [ "websecure" ]; service = name; } // router) {
              pocket-id.rule = "Host(`id.cimbulka.net`)";
              # Pocket ID reads an encoded slash as a slash, which would get past the path checks.
              pocket-id-public = {
                entryPoints = [ "tunnel" ];
                rule = "Host(`id.cimbulka.net`) && !PathPrefix(`/api/admin`) && !PathPrefix(`/api/signup/setup`) && !PathRegexp(`(?i)%2f`)";
                service = "pocket-id";
              };
              teleport-control-plane = public // { rule = "Host(`teleport.cimbulka.net`)"; };
              grafana = public // { rule = "Host(`grafana.cimbulka.net`)"; };
              ai-gateway = {
                rule = "Host(`ai.cimbulka.net`)";
                observability = { accessLogs = false; tracing = false; }; # Keep OIDC callbacks out of ingress telemetry.
              };
              element-web = public // { rule = "Host(`element.cimbulka.net`)"; };
              matrix-client-discovery = public // {
                rule = "Host(`cimbulka.net`) && Path(`/.well-known/matrix/client`)";
                service = "element-web";
                middlewares = [ "matrix-client-discovery" ];
              };
              synapse = public // { rule = "${matrixHost} && (PathPrefix(`/_matrix/client/`) || PathPrefix(`/_matrix/media/`) || PathPrefix(`/_synapse/client/rendezvous/`))"; };
              mas = public // { rule = "Host(`mas.cimbulka.net`)"; };
              # MAS answers the login calls of older clients in Synapse's place.
              mas-compat = public // {
                rule = "${matrixHost} && PathRegexp(`^/_matrix/client/(r0|v3|unstable)/(login|logout|logout/all|refresh)$`)";
                service = "mas";
                priority = 1000;
              };
            };
            services = lib.recursiveUpdate
              (lib.mapAttrs (_: backend: { loadBalancer.servers = [{ url = url backend; }]; }) backends)
              { teleport-control-plane.loadBalancer.serversTransport = "teleport-control-plane"; };
            serversTransports.teleport-control-plane = {
              serverName = "teleport.cimbulka.net";
              rootCAs = [ "/etc/traefik/teleport-origin.pem" ];
              disableHTTP2 = true;
            };
            middlewares.matrix-client-discovery.headers.customResponseHeaders = {
              Content-Type = "application/json";
              Access-Control-Allow-Origin = "*";
            };
          };
        };
      };

      # Tailscale's DNS settings would send lookups to the DNS VM, which ingress can't reach directly.
      services.tailscale.extraSetFlags = [ "--accept-dns=false" ];
      systemd.network.networks.lan.networkConfig.DNSDefaultRoute = true;

      microvm = {
        vcpu = 2;
        mem = 1024;
        interfaces = [{ type = "tap"; id = "vm-ingress"; mac = "02:00:00:00:00:02"; }];
        volumes = [
          { image = "ingress-tailscale.img"; mountPoint = "/var/lib/tailscale"; size = 128; }
          { image = "ingress-traefik-acme.img"; mountPoint = config.deployment.traefik.acmeDirectory; size = 128; }
        ];
      };
    };
}
