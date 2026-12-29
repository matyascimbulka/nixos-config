{ config, ... }:
let
  inherit (config.flake.modules) nixos;
in
{
  # Sign-in for every other service. Apart from access, so its updates don't cut Teleport sessions.
  flake.modules.nixos.identity-vm = { config, ... }: {
    imports = [ nixos.microvm-docker-profile nixos.pocket-id ];

    networking.hostName = "identity";

    deployment.pocket-id = {
      domain = "id.cimbulka.net";
      metricsInterfaces = [ config.deployment.microvm.interfaceName ];
      dataVolume = "/var/lib/pocket-id";
      smtp = {
        host = "smtp.purelymail.com";
        port = 587;
        from = "id@cimbulka.net";
        user = "id@cimbulka.net";
        tls = "starttls";
      };
      groups = {
        grafana-admin = "Grafana administrators";
        grafana-editor = "Grafana editors";
        ai-gateway = "AI gateway";
      };
      users.matyas = {
        id = "dda157c1-bf90-4c98-842c-f3bc3578f032"; # The AI gateway's adminSubject.
        email = "matyas.cimbulka@gmail.com";
        admin = true;
        groups = [ "grafana-admin" "ai-gateway" ];
      };
      # IDs and callback URLs repeat what each app's VM is configured with.
      clients = {
        matrix = {
          id = "9ffb1fd9-45a4-4477-91a9-f9de91112023";
          name = "Matrix";
          callbackUrls = [ "https://mas.cimbulka.net/upstream/callback/01M82BRDFNG4EK61TR5Y0W3NHQ" ];
          groups = null;
        };
        grafana = {
          id = "2e3eef0c-40ca-451b-a466-8ebdd62d8e61";
          name = "Grafana";
          callbackUrls = [ "https://grafana.cimbulka.net/login/generic_oauth" ];
          groups = [ "grafana-admin" "grafana-editor" ]; # Anyone who can sign in sees the servers' logs.
        };
        ai-gateway = {
          id = "be072be0-88db-48b2-862d-f2572d0768d8";
          name = "AI gateway";
          callbackUrls = [ "https://ai.cimbulka.net/sso/callback" ];
          groups = [ "ai-gateway" ];
        };
      };
    };
    virtualisation.oci-containers.containers.pocket-id.ports = [ "1411:1411" ];

    microvm = {
      vcpu = 1;
      mem = 1024;
      interfaces = [{ type = "tap"; id = "vm-identity"; mac = "02:00:00:00:00:05"; }];
      volumes = [{ image = "identity-pocket-id.img"; mountPoint = config.deployment.pocket-id.dataVolume; size = 1024; }];
    };
  };
}
