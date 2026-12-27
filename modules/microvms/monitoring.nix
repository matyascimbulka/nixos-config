{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  flake.modules.nixos.monitoring-vm = { config, lib, ... }:
    let
      dockerVms = [ "ingress" "identity" "access" "matrix" "ai" ];
      # Metrics ports scraped on the other VMs, by Prometheus job.
      exporters = {
        system = { port = 12345; vms = [ "dns" ] ++ dockerVms; };
        tailscale = { port = 9250; vms = [ "dns" "ingress" ]; };
        pocket-id = { port = 9464; vms = [ "identity" ]; };
        docker = { port = 8081; vms = dockerVms; };
        traefik = { port = 8080; vms = [ "ingress" ]; };
      };
      targets = job: lib.genAttrs exporters.${job}.vms
        (name: "${name}.jupiter.internal.cimbulka.net:${toString exporters.${job}.port}");
      jupiterAddress = config.deployment.microvm.gateway;
      lanInterface = config.deployment.microvm.interfaceName;
      mcp = config.deployment.grafana.mcp;
      mcpEnabled = mcp.enable && config.services.grafana.enable;
    in
    {
      imports = [ nixos.microvm-profile nixos.prometheus nixos.loki nixos.tempo nixos.grafana ];

      deployment = {
        microvm.connectsTo = lib.mkMerge ([
          { ingress = lib.mkIf config.services.grafana.enable [ 443 ]; } # Grafana signs users in through Pocket ID's public name.
        ] ++ map ({ port, vms }: lib.genAttrs vms (_: [ port ])) (builtins.attrValues exporters));
        grafana = {
          domain = "grafana.cimbulka.net";
          interfaces = [ lanInterface ];
        };
        loki.interfaces = [ lanInterface ];
        prometheus = {
          interfaces = [ lanInterface ];
          systemTargets = { jupiter = "${jupiterAddress}:${toString exporters.system.port}"; } // targets "system";
        };
        tempo = {
          apiInterfaces = [ lanInterface ];
          otlpInterfaces = [ lanInterface ];
        };
      };

      assertions = lib.optional mcpEnabled {
        assertion = config.services.teleport.enable;
        message = "The monitoring VM's Grafana MCP deployment requires an enrolled Teleport agent.";
      };

      services = {
        teleport.settings.app_service = lib.mkIf mcpEnabled {
          enabled = true;
          apps = [{
            name = "grafana-mcp";
            uri = "mcp+http://127.0.0.1:${toString mcp.port}/mcp";
            labels.access = "grafana-mcp";
          }];
        };
        grafana.settings."auth.generic_oauth" = {
          client_id = "2e3eef0c-40ca-451b-a466-8ebdd62d8e61";
          auth_url = "https://id.cimbulka.net/authorize";
          token_url = "https://id.cimbulka.net/api/oidc/token";
          api_url = "https://id.cimbulka.net/api/oidc/userinfo";
          jwk_set_url = "https://id.cimbulka.net/.well-known/jwks.json";
          role_attribute_path = "contains(groups || `[]`, 'grafana-admin') && 'Admin' || contains(groups || `[]`, 'grafana-editor') && 'Editor' || 'Viewer'";
        };
        prometheus.scrapeConfigs = [
          {
            job_name = "tailscale";
            metrics_path = "/metrics";
            static_configs = [
              {
                targets = [ "${jupiterAddress}:${toString exporters.tailscale.port}" ] ++ builtins.attrValues (targets "tailscale");
              }
            ];
          }
          {
            job_name = "pocket-id";
            metrics_path = "/metrics";
            static_configs = [
              { targets = builtins.attrValues (targets "pocket-id"); }
            ];
          }
          {
            job_name = "docker";
            static_configs = [ { targets = builtins.attrValues (targets "docker"); } ];
          }
          {
            job_name = "traefik";
            static_configs = [ { targets = builtins.attrValues (targets "traefik"); } ];
          }
        ];
      };

      networking.hostName = "monitoring";

      microvm = {
        vcpu = 2;
        mem = 4096;

        interfaces = [
          {
            type = "tap";
            id = "vm-monitoring";
            mac = "02:00:00:00:00:03";
          }
        ];

        volumes = [
          {
            image = "monitoring-grafana.img";
            mountPoint = "/var/lib/grafana";
            size = 1024;
          }
          {
            image = "monitoring-prometheus.img";
            mountPoint = "/var/lib/prometheus2";
            size = 30720;
          }
          {
            image = "monitoring-loki.img";
            mountPoint = "/var/lib/loki";
            size = 30720;
          }
          {
            image = "monitoring-tempo.img";
            mountPoint = "/var/lib/tempo";
            size = 30720;
          }
        ];
      };
    };
}
