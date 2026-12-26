{ config, lib, ... }:
let
  jupiter = config.flake.nixosConfigurations.jupiter.config;
  hostAddress = jupiter.deployment.vmAddresses.jupiter;
  vms = removeAttrs jupiter.deployment.vmAddresses [ "jupiter" ];
in
{
  imports = [ ./jupiter-disks.nix ];

  perSystem = { pkgs, system, ... }: {
    checks = lib.optionalAttrs (system == jupiter.nixpkgs.hostPlatform.system) {
      # Jupiter's real network settings and check command, with network namespaces in place of the VMs.
      runtime-vm-network = pkgs.testers.runNixOSTest {
        name = "vm-network";

        nodes.machine = { pkgs, ... }: {
          networking = {
            useDHCP = false;
            useNetworkd = true;
            firewall.enable = false; # Replaced by Jupiter's tables.
            nftables = {
              enable = true;
              inherit (jupiter.networking.nftables) tables;
            };
          };
          systemd.network.networks = lib.mapAttrs' (name: _: lib.nameValuePair "vm-${name}"
            (lib.getAttrs [ "matchConfig" "address" "routes" "networkConfig" "linkConfig" ] jupiter.systemd.network.networks."vm-${name}")) vms
            // {
              wan = {
                matchConfig.Name = "wan0";
                address = [ "198.51.100.1/24" ];
                routes = [{ Gateway = "198.51.100.2"; }] ++ builtins.filter (route: route ? Type) jupiter.systemd.network.networks.wan.routes;
                linkConfig.RequiredForOnline = "no";
              };
            };
          boot.kernel.sysctl = lib.filterAttrs (name: _: lib.hasSuffix ".forwarding" name) jupiter.boot.kernel.sysctl;
          services = {
            resolved.enable = false;
            dnsmasq = { enable = true; inherit (jupiter.services.dnsmasq) settings; };
            nscd.enable = false; # It would answer the namespaces' lookups from the host.
          };
          system.nssModules = lib.mkForce [ ];

          environment = {
            etc = lib.mapAttrs' (name: _: lib.nameValuePair "netns/${name}/resolv.conf" { text = "nameserver ${hostAddress}\n"; }) vms;
            systemPackages = [
              pkgs.busybox
              (lib.findFirst (package: lib.getName package == "check-vm-network")
                (throw "Jupiter has no check-vm-network command.") jupiter.environment.systemPackages)
              # The check command, with ssh replaced by a shell in the VM's namespace.
              (pkgs.writeShellScriptBin "check" ''
                ssh() {
                  case "$*" in
                    ${lib.concatStringsSep "\n    " (lib.mapAttrsToList (name: address: ''*"matyas@${address} "*) ip netns exec ${name} bash ;;'') vms)}
                  esac
                }
                export -f ssh
                SSH_AUTH_SOCK=unused check-vm-network 2>&1
              '')
              (pkgs.writers.writePython3Bin "listen" { } ''
                import signal
                import socket
                import sys

                servers = [
                    socket.create_server(("", int(port)), backlog=999)
                    for port in sys.argv[1:]
                ]
                signal.pause()
              '')
            ];
          };
        };

        testScript = ''
          vms = ${builtins.toJSON vms}
          ports = "22 80 443 1411 3000 3080 3100 3200 4000 4317 8008 8080 8081 8090 9090 9250 9464 12345"

          def connect(name, address):
              machine.succeed(
                  f"ip link add vm-{name} type veth peer name lan0 netns {name}",
                  f"ip link set vm-{name} up",
                  f"ip -n {name} address add {address}/32 dev lan0",
                  f"ip -n {name} link set lan0 up",
                  f"ip -n {name} route add default via ${hostAddress} dev lan0 onlink",
              )
              machine.wait_until_succeeds(f"ip netns exec {name} ping -c 1 -W 1 ${hostAddress}", timeout=30)

          def fails_with(message):
              status, output = machine.execute("check")
              assert status == 1 and message in output, output
              machine.succeed("systemctl reload nftables")

          machine.wait_for_unit("multi-user.target")
          machine.succeed(
              "systemd-run listen 22 9250 12345",
              "ip netns add internet",
              "ip link add wan0 type veth peer name eth0 netns internet",
              "ip link set wan0 up",
              "ip -n internet address add 198.51.100.2/24 dev eth0",
              "ip -n internet link set eth0 up",
              "systemd-run -E PATH ip netns exec internet listen 80",
          )
          machine.wait_until_succeeds("ip route get 198.51.100.2 | grep 'src 198.51.100.1'", timeout=30)
          for name, address in vms.items():
              machine.succeed(f"ip netns add {name}", f"ip -n {name} link set lo up")
              connect(name, address)
              machine.succeed(f"systemd-run -E PATH ip netns exec {name} listen {ports}")
              machine.wait_until_succeeds(f"busybox nc -z -w 1 {address} 12345", timeout=30)

          with subtest("the check command passes and leaves nothing unproven"):
              output = machine.succeed("check")
              print(output)
              assert "unknown" not in output
              for name, address in vms.items():
                  kept = machine.succeed(f"ip netns exec {name} ip -br -4 address show lan0").split()[2:]
                  assert kept == [f"{address}/32"], f"{name} has {kept}"

          with subtest("the check command notices missing rules"):
              machine.succeed("nft add rule inet nixos-fw forward-allow meta l4proto tcp accept")
              fails_with("which isn't allowed")
              machine.succeed("nft add rule inet nixos-fw forward-allow meta l4proto udp accept")
              fails_with("over UDP, which isn't allowed")
              machine.succeed("nft flush chain inet nixos-fw forward-allow")
              fails_with("which is allowed")
              machine.succeed("nft flush chain inet vm-sources prerouting")
              fails_with("Jupiter didn't drop packets")

          with subtest("a VM can't claim a name over DHCP"):
              machine.fail("ip netns exec ai busybox udhcpc -n -q -t 2 -T 1 -i lan0 -x hostname:monitoring")

          with subtest("a VM can't talk IPv6 to Jupiter"):
              # The VM answers this ping itself, so count the drops instead.
              count = "nft list chain inet vm-sources prerouting | sed -n 's/.*ipv6 counter packets \\([0-9]*\\).*/\\1/p'"
              before = int(machine.succeed(count))
              machine.execute("ip netns exec ai ping -6 -c 3 -W 1 ff02::1%lan0")
              assert int(machine.succeed(count)) >= before + 3

          with subtest("traffic for a stopped VM doesn't leave Jupiter, and a restart brings back its link and DNS"):
              route = f"ip route get {vms['ai']} from {vms['ingress']} iif vm-ingress"
              assert "dev vm-ai" in machine.succeed(route)
              machine.succeed("ip link delete vm-ai")
              machine.fail(route, f"ip route get {vms['ai']}")
              connect("ai", vms["ai"])
              machine.succeed("ip netns exec ai getent ahostsv4 id.cimbulka.net | grep -F " + vms["ingress"])

          with subtest("VMs reach the internet with Jupiter's address"):
              machine.wait_until_succeeds("ip netns exec ai busybox nc -z -w 1 198.51.100.2 80", timeout=30)

          with subtest("the internet reaches only Jupiter's SSH"):
              machine.succeed("ip -n internet route add default via 198.51.100.1")
              machine.succeed("ip netns exec internet busybox nc -z -w 1 198.51.100.1 22")
              machine.fail(
                  "ip netns exec internet busybox nc -z -w 1 198.51.100.1 12345",
                  f"ip netns exec internet busybox nc -z -w 1 {vms['ingress']} 443",
              )
        '';
      };
    };
  };
}
