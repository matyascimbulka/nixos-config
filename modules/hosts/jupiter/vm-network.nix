{
  # Each VM has its own link to Jupiter, so every packet between VMs passes the rules below.
  flake.modules.nixos.jupiter-vm-network = { config, lib, ... }:
    let
      hostAddress = config.deployment.vmAddresses.jupiter;
      vmAddresses = removeAttrs config.deployment.vmAddresses [ "jupiter" ];
      internalDomain = "jupiter.internal.cimbulka.net";
      links = map (name: "vm-${name}") (builtins.attrNames vmAddresses);
      perVm = toLines: lib.concatMapAttrsStringSep "\n" toLines vmAddresses;
      connectionsOf = name: config.microvm.vms.${name}.config.config.deployment.microvm.connectsTo;
    in
    {
      options.deployment.vmAddresses = lib.mkOption {
        type = lib.types.attrsOf lib.types.str;
        description = "IPv4 addresses of Jupiter and its VMs, by name. Names and addresses only: what a VM runs or connects to stays in its profile.";
      };

      config = {
        systemd.network.networks = lib.mapAttrs' (name: address: lib.nameValuePair "vm-${name}" {
          matchConfig.Name = "vm-${name}";
          address = [ "${hostAddress}/32" ];
          routes = [{ Destination = "${address}/32"; }];
          networkConfig.LinkLocalAddressing = "no";
          linkConfig.RequiredForOnline = "no";
        }) vmAddresses // {
          # A VM that is off has no link, and its traffic would otherwise leave through wan0.
          wan.routes = map (address: { Destination = "${address}/32"; Type = "unreachable"; Metric = 4096; })
            (builtins.attrValues vmAddresses);
        };

        networking = {
          nat = { enable = true; externalInterface = "wan0"; internalInterfaces = links; };

          firewall = {
            interfaces = lib.genAttrs links (_: { allowedUDPPorts = [ 53 ]; allowedTCPPorts = [ 53 ]; });
            filterForward = true;
            extraForwardRules = perVm (name: _: lib.concatMapAttrsStringSep "\n" (to: ports:
              ''iifname "vm-${name}" ip daddr ${vmAddresses.${to}} tcp dport { ${
                lib.concatMapStringsSep ", " toString (lib.sort builtins.lessThan (lib.unique ports))
              } } accept''
            ) (connectionsOf name));
          };

          # The firewall's own reverse path check is loose, so it accepts another VM's address.
          nftables.tables.vm-sources = {
            family = "inet";
            content = ''
              chain prerouting {
                type filter hook prerouting priority raw; policy accept;
                ${perVm (name: address: ''iifname "vm-${name}" ip saddr != ${address} counter drop'')}
                iifname "vm-*" meta nfproto ipv6 counter drop
              }
            '';
          };
        };

        services = {
          resolved.enable = false;

          dnsmasq = {
            enable = true;
            resolveLocalQueries = true;
            settings = {
              interface = [ "vm-*" ];
              bind-dynamic = true;
              domain = internalDomain;
              local = "/${internalDomain}/";
              host-record = lib.mapAttrsToList (name: address: "${name}.${internalDomain},${address}") vmAddresses;
              domain-needed = true;
              no-hosts = true;
              no-resolv = true;
              server = [ "1.1.1.1" "1.0.0.1" ];
            };
          };

          tailscale.extraSetFlags = [ "--accept-dns=false" ];
        };
      };
    };
}
