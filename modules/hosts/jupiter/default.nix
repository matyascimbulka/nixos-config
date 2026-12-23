{ inputs, config, ... }:
let
  flakeConfig = config;
in
{
  flake = {
    nixosConfigurations.jupiter = inputs.nixpkgs.lib.nixosSystem {
      modules = [
        inputs.microvm.nixosModules.host
        config.flake.modules.nixos.jupiter
      ];
    };

    modules.nixos.jupiter = { config, lib, ... }: {
      imports = [
        flakeConfig.flake.modules.nixos.jupiter-disko
        flakeConfig.flake.modules.nixos.jupiter-disk-unlock
        flakeConfig.flake.modules.nixos.jupiter-disks-command
        flakeConfig.flake.modules.nixos.jupiter-network
        flakeConfig.flake.modules.nixos.jupiter-vm-network
        flakeConfig.flake.modules.nixos.jupiter-microvms
        flakeConfig.flake.modules.nixos.jupiter-teleport-origin-tls
        flakeConfig.flake.modules.nixos.jupiter-pocket-id-secrets
        flakeConfig.flake.modules.nixos.jupiter-check-vm-network

        flakeConfig.flake.modules.nixos.server-profile
        flakeConfig.flake.modules.nixos.sops
        flakeConfig.flake.modules.nixos.tailscale-server
        flakeConfig.flake.modules.nixos.teleport-node
        flakeConfig.flake.modules.nixos.teleport-enrollment
      ];

      hardware.facter = {
        reportPath = ./facter.json;

        detected.dhcp.enable = false;
      };

      networking = {
        hostName = "jupiter";
        # SSH is for people, so not on the links to the VMs.
        firewall.interfaces = lib.genAttrs [ "wan0" "tailscale0" ] (_: { allowedTCPPorts = config.services.openssh.ports; });
      };

      sops = {
        defaultSopsFile = ./sops.yaml;
        age.keyFile = "/var/lib/sops-nix/key.txt";
        secrets.tailscale-server-oauth = { };
      };

      services = {
        openssh.openFirewall = false;
        tailscale.authKeyFile = config.sops.secrets.tailscale-server-oauth.path;
      };

      deployment = {
        vmAddresses = {
          jupiter = "10.77.0.1";
          dns = "10.77.0.2";
          ingress = "10.77.0.3";
          identity = "10.77.0.4";
          access = "10.77.0.5";
          matrix = "10.77.0.6";
          ai = "10.77.0.7";
          monitoring = "10.77.0.8";
        };
        enableGrafanaMcp = true;
        teleportEnrollmentPublicKeys = {
          dns = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJOEEX6iVT9Sbxc8XlFtawwW5E+jAudg153g9TgkpGZb";
          ingress = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILAg1YxMHN7nZYXHMnOIPeA6LuPCIxCAQPDcFia2OqKW";
          monitoring = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKoIgSE9ZS46l6PilXQNBOq0WLy90/PkgsTKnWJ9yYQH";
          jupiter = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIH0T0TgqxKSeQX6zdguVylcUQEYLkZdPNZsfddyyZB6Y";
        };
        tailscale = {
          interfaces = [ "wan0" ];
          metricsInterfaces = [ "vm-monitoring" ];
        };
        alloy.httpInterfaces = [ "vm-monitoring" ];
        grafanaHookshotPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINTRrCFX2urhwxxa2l5FRR54ZMeagy+IHAH6vkXLUcYM";
      };

      systemd.services.tailscaled-autoconnect = lib.mkIf config.services.tailscale.enable {
        requires = [ "sops-install-secrets.service" ];
        after = [ "sops-install-secrets.service" ];
      };

      system.stateVersion = "26.05";
    };
  };
}
