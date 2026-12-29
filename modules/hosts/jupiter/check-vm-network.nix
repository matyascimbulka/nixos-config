{
  # Proves the rules in vm-network.nix from inside the running VMs. Run it with `ssh -A`,
  # because it logs in to each VM with the caller's SSH key.
  flake.modules.nixos.jupiter-check-vm-network = { config, lib, pkgs, ... }:
    let
      inherit (config.deployment) vmAddresses;
      internalDomain = lib.head (lib.toList config.services.dnsmasq.settings.domain);
      machines = lib.mapAttrs (_: vm: vm.config.config) config.microvm.vms;
      vms = builtins.attrNames machines;
      endpoints = name: map (port: "${vmAddresses.${name}}:${toString port}");
      hostInterfaces = config.networking.firewall.interfaces;

      # Docker publishes ports past the VM's own firewall, except those bound to loopback.
      publishedPorts = machine: lib.concatMap
        (container: lib.concatMap (port: lib.optional (builtins.match "[0-9]+:[0-9]+" port != null)
          (lib.toInt (lib.head (lib.splitString ":" port)))) container.ports)
        (builtins.attrValues machine.virtualisation.oci-containers.containers);
      udpPorts = interfaces: lib.unique (lib.concatMap (interface: interface.allowedUDPPorts) (builtins.attrValues interfaces));
      openPorts = machine:
        let inherit (machine.networking.firewall) allowedTCPPorts interfaces;
        in lib.unique (allowedTCPPorts ++ interfaces.${machine.deployment.microvm.interfaceName}.allowedTCPPorts ++ publishedPorts machine);
      hostPorts = lib.unique (lib.concatMap (interface: interface.allowedTCPPorts) (builtins.attrValues hostInterfaces));

      # Everything that listens, and the part of it each VM may use.
      vmEndpoints = lib.concatMap (name: endpoints name (openPorts machines.${name})) vms;
      allowed = name: endpoints "jupiter" hostInterfaces."vm-${name}".allowedTCPPorts
        ++ lib.concatLists (lib.mapAttrsToList endpoints machines.${name}.deployment.microvm.connectsTo);
      udpEndpoints = endpoints "jupiter" (udpPorts hostInterfaces)
        ++ lib.concatMap (name: endpoints name (udpPorts machines.${name}.networking.firewall.interfaces)) vms;
      allowedUdp = name: endpoints "jupiter" hostInterfaces."vm-${name}".allowedUDPPorts;

      bashMap = toValue: lib.concatMapStringsSep " " (name: "[${name}]=${lib.escapeShellArg (toString (toValue name))}") vms;
    in
    {
      environment.systemPackages = [ (pkgs.writeShellApplication {
        name = "check-vm-network";
        runtimeInputs = [ pkgs.conntrack-tools pkgs.iproute2 pkgs.nftables pkgs.openssh ];
        text = ''
          host=${vmAddresses.jupiter}
          declare -A address=(${bashMap (name: vmAddresses.${name})})
          declare -A allowed=(${bashMap allowed})
          declare -A allowed_udp=(${bashMap allowedUdp})
          vm_endpoints=(${toString vmEndpoints})
          host_endpoints=(${toString (endpoints "jupiter" hostPorts)})
          udp_endpoints=(${toString udpEndpoints})
          # SSH must be closed to VMs on Jupiter's other addresses too, such as the Tailscale one.
          for other in $(ip -o -4 address show scope global | awk '{ sub("/.*", "", $4); print $4 }' | sort -u); do
            if [ "$other" != "$host" ]; then host_endpoints+=("$other:22"); fi
          done
          failed=0
          unproven=0

          ok() { echo "  ok      $1"; }
          fail() { echo "  FAILED  $1"; failed=1; }
          has() { [[ " $1 " == *" $2 "* ]]; }

          # Prints the endpoints that accept a TCP connection.
          reachable() {
            local endpoint
            for endpoint in "$@"; do
              (timeout 5 bash -c "</dev/tcp/''${endpoint%:*}/''${endpoint#*:}" 2>/dev/null && echo "$endpoint") &
            done
            wait
          }

          # Runs as root in a VM: lookups, connections, a UDP packet to every endpoint,
          # then a ping from its own and from another VM's address.
          # shellcheck disable=SC2329 # Sent over SSH.
          probe() {
            local gateway=$1 foreign=$2 domain=$3 name endpoint
            shift 3
            while [ "$1" != -- ]; do
              name=$1; shift
              echo "name $name $(getent ahostsv4 "$name.$domain" | awk 'NR == 1 { print $1 }')"
            done
            shift
            reachable "$@" | sed 's/^/open /'
            for endpoint in "''${udp_targets[@]}"; do (echo >"/dev/udp/''${endpoint%:*}/''${endpoint#*:}") 2>/dev/null || true; done
            ping -c 1 -W 2 "$gateway" >/dev/null && echo "ping own"
            # shellcheck disable=SC2064 # Expands now, because the variable is gone when the trap runs.
            trap "ip address del $foreign/32 dev lan0" EXIT
            ip address add "$foreign/32" dev lan0
            if ping -c 1 -W 2 -I "$foreign" "$gateway" >/dev/null; then echo "ping borrowed"; fi
            echo finished
          }

          dropped() {
            sudo nft list chain inet vm-sources prerouting |
              sed -n "s/.*iifname \"vm-$1\" ip saddr.* packets \([0-9]*\) .*/\1/p"
          }

          # UDP has no answer to wait for, but Jupiter tracks only the packets its rules let through.
          passed_udp() {
            sudo conntrack -L -p udp --orig-src "$1" 2>/dev/null |
              sed -n 's/^[^=]*src=[^ ]* dst=\([^ ]*\) sport=[^ ]* dport=\([0-9]*\) .*/\1:\2/p' | tr '\n' ' '
          }

          if [ -z "''${SSH_AUTH_SOCK:-}" ]; then
            echo "Connect to Jupiter with ssh -A, so that this command can log in to the VMs." >&2
            exit 2
          fi

          # What answers Jupiter itself, so that a closed port can't be mistaken for a blocked one.
          alive=" $(reachable "''${vm_endpoints[@]}" | tr '\n' ' ')"
          for endpoint in "''${host_endpoints[@]}"; do
            if [ -n "$(ss -ltnH "sport = :''${endpoint#*:}")" ]; then alive+="$endpoint "; fi
          done

          echo "jupiter"
          if [ -z "$(ss -lunH 'sport = :67')" ]; then ok "no DHCP server that could hand out names"; else fail "a DHCP server is running"; fi

          for vm in "''${!address[@]}"; do
            echo "$vm"
            # Only monitoring connects to dns, so borrowing its address at worst fails one scrape.
            borrowed=''${address[dns]}
            if [ "$vm" = dns ]; then borrowed=''${address[identity]}; fi
            before=$(dropped "$vm")
            targets=()
            for endpoint in "''${vm_endpoints[@]}" "''${host_endpoints[@]}"; do
              if [ "''${endpoint%:*}" != "''${address[$vm]}" ]; then targets+=("$endpoint"); fi
            done
            udp_targets=("''${targets[@]}")
            for endpoint in "''${udp_endpoints[@]}"; do
              if [ "''${endpoint%:*}" != "''${address[$vm]}" ]; then udp_targets+=("$endpoint"); fi
            done
            result=$({
              declare -f reachable probe
              declare -p udp_targets
              echo "probe $host $borrowed ${internalDomain} ''${!address[*]} -- ''${targets[*]}"
            } | ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new "matyas@''${address[$vm]}" sudo bash) || true
            if ! grep -qx finished <<<"$result"; then
              fail "could not run the checks in this VM"
              continue
            fi

            wrong=0
            for name in "''${!address[@]}"; do
              if ! grep -qx "name $name ''${address[$name]}" <<<"$result"; then fail "$name has the wrong address"; wrong=1; fi
            done
            if [ $wrong = 0 ]; then ok "every VM name has its fixed address"; fi

            blocked=0
            for endpoint in "''${targets[@]}"; do
              open=0
              if grep -qxF "open $endpoint" <<<"$result"; then open=1; fi
              if has "''${allowed[$vm]}" "$endpoint"; then
                if [ $open = 1 ]; then ok "can use $endpoint"; else fail "can't use $endpoint, which is allowed"; fi
              elif [ $open = 1 ]; then
                fail "can use $endpoint, which isn't allowed"
              elif has "$alive" "$endpoint"; then
                blocked=$((blocked + 1))
              else
                echo "  unknown $endpoint isn't running, so blocking it proves nothing"
                unproven=$((unproven + 1))
              fi
            done
            if [ $blocked -gt 0 ]; then ok "can't use $blocked other ports that are running"; else fail "no running port to test blocking with"; fi

            passed=$(passed_udp "''${address[$vm]}") || { fail "could not read which UDP packets passed"; continue; }
            wrong=0
            for endpoint in "''${udp_targets[@]}"; do
              if has "''${allowed_udp[$vm]}" "$endpoint"; then
                if ! has "$passed" "$endpoint"; then fail "can't use $endpoint over UDP, which is allowed"; wrong=1; fi
              elif has "$passed" "$endpoint"; then
                fail "can use $endpoint over UDP, which isn't allowed"; wrong=1
              fi
            done
            if [ $wrong = 0 ]; then ok "can use only ''${allowed_udp[$vm]} over UDP"; fi

            if grep -qx "ping own" <<<"$result"; then ok "reaches Jupiter from its own address"; else fail "can't reach Jupiter from its own address"; fi
            if ! grep -qx "ping borrowed" <<<"$result" && [ "$(dropped "$vm")" -gt "$before" ]; then
              ok "can't use the address $borrowed of another VM"
            else
              fail "Jupiter didn't drop packets from $borrowed, another VM's address"
            fi
          done

          if [ $failed = 1 ]; then echo "Some checks failed."; exit 1; fi
          if [ $unproven -gt 0 ]; then echo "Nothing failed, but $unproven checks prove nothing until those services run."; exit 1; fi
          echo "All checks passed."
        '';
      }) ];
    };
}
