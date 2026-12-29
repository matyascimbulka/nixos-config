{ deploymentHelpers, lib, ... }:
let
  inherit (deploymentHelpers) host guest check sameMembers vmAddresses hostAddress tcpPorts udpPorts internalDomain;
  names = builtins.attrNames host.microvm.vms;
  everyVm = test: lib.all test names;
  linkOf = name: host.systemd.network.networks."vm-${name}";
  lines = text: map lib.trim (lib.splitString "\n" text);
  dns = host.services.dnsmasq.settings;
  wan = host.systemd.network.links."10-wan".linkConfig.Name;

  # The whole policy between VMs. A connection missing here must not be possible.
  policy = {
    access = { monitoring = [ 3100 ]; };
    ai = { ingress = [ 443 ]; monitoring = [ 3100 ]; };
    dns = { ingress = [ 443 ]; monitoring = [ 3100 ]; };
    identity = { monitoring = [ 3100 4317 ]; };
    ingress = {
      access = [ 3080 ];
      ai = [ 4000 ];
      identity = [ 1411 ];
      matrix = [ 8008 8080 8090 ];
      monitoring = [ 3000 3100 4317 ];
    };
    matrix = { ingress = [ 443 ]; monitoring = [ 3100 ]; };
    monitoring = {
      access = [ 8081 12345 ];
      ai = [ 8081 12345 ];
      dns = [ 9250 12345 ];
      identity = [ 8081 9464 12345 ];
      ingress = [ 443 8080 8081 9250 12345 ];
      matrix = [ 8081 12345 ];
    };
  };
  policyRules = lib.concatLists (lib.mapAttrsToList (from: lib.mapAttrsToList (to: ports:
    ''iifname "vm-${from}" ip daddr ${vmAddresses.${to}} tcp dport { ${lib.concatMapStringsSep ", " toString ports} } accept'')) policy);
in
{
  flake.lib.deploymentTests.network = {
    table-lists-every-vm-once = check "The address table must hold Jupiter and each VM, with different addresses."
      (sameMembers (builtins.attrNames vmAddresses) ([ "jupiter" ] ++ names)
        && lib.allUnique (builtins.attrValues vmAddresses));
    vms-share-no-network = check "Each VM must have its own routed link to Jupiter, without a bridge."
      (host.systemd.network.netdevs == { }
        && everyVm (name: (linkOf name).matchConfig.Name == "vm-${name}"
          && !((linkOf name).networkConfig ? Bridge)
          && (linkOf name).address == [ "${hostAddress}/32" ]
          && (linkOf name).routes == [{ Destination = "${vmAddresses.${name}}/32"; }]));
    host-does-not-wait-for-vm-links = check "Jupiter must count as online while VMs are off."
      (everyVm (name: (linkOf name).linkConfig.RequiredForOnline == "no"));
    guests-use-their-table-address = check "Each VM must use its address from the table, with Jupiter as router and DNS server."
      (everyVm (name: let lan = (guest name).systemd.network.networks.lan; in
        lan.address == [ "${vmAddresses.${name}}/32" ]
        && lan.routes == [{ Gateway = hostAddress; GatewayOnLink = true; }]
        && lan.dns == [ hostAddress ]));
    names-are-fixed = check "DNS must answer with the table's addresses, and no VM may claim a name over DHCP."
      (host.services.dnsmasq.enable && dns.interface == [ "vm-*" ]
        && sameMembers dns.host-record (map (name: "${name}.${internalDomain},${vmAddresses.${name}}") names)
        && !(lib.any (lib.hasPrefix "dhcp-") (builtins.attrNames (removeAttrs dns [ "dhcp-leasefile" ])))
        && everyVm (name: !(builtins.elem 67 (udpPorts host "vm-${name}"))));
    only-listed-connections-are-forwarded = check "Jupiter must drop forwarded traffic except the listed connections and VM traffic to the internet."
      (host.networking.firewall.filterForward
        && sameMembers (builtins.filter (lib.hasPrefix "iifname") (lines host.networking.firewall.extraForwardRules))
          (policyRules ++ [ ''iifname { ${lib.concatMapStringsSep ", " (name: ''"vm-${name}"'') names} } oifname "${wan}" accept comment "from internal interfaces"'' ])
        && lib.all (line: line == "" || lib.hasPrefix "iifname" line) (lines host.networking.firewall.extraForwardRules));
    vms-reach-only-jupiters-dns = check "VMs may use only Jupiter's DNS, and monitoring also its exporters."
      (host.networking.firewall.allowedTCPPorts == [ ] && host.networking.firewall.allowedUDPPorts == [ ]
        && host.networking.firewall.trustedInterfaces == [ "lo" ]
        && everyVm (name: udpPorts host "vm-${name}" == [ 53 ]
          && sameMembers (tcpPorts host "vm-${name}") ([ 53 ] ++ lib.optionals (name == "monitoring") [ 9250 12345 ])));
    ssh-stays-open-to-people = check "Jupiter must accept SSH from the internet and the tailnet."
      (lib.all (interface: builtins.elem 22 (tcpPorts host interface)) [ wan "tailscale0" ]);
    sources-are-checked = check "Jupiter must drop a packet from a VM's link unless it has that VM's address, before anything else sees it."
      (let table = host.networking.nftables.tables.vm-sources; in
        table.family == "inet" && lib.hasInfix "hook prerouting priority raw" table.content
        && everyVm (name: builtins.elem ''iifname "vm-${name}" ip saddr != ${vmAddresses.${name}} counter drop'' (lines table.content))
        && builtins.elem ''iifname "vm-*" meta nfproto ipv6 counter drop'' (lines table.content));
    works-with-a-replaced-network-card = check "Jupiter must use any physical Ethernet card, but never a virtual link, so it stays reachable after a hardware swap."
      (lib.all (config: config.matchConfig == { Type = "ether"; Kind = "!*"; })
        [ host.systemd.network.links."10-wan" host.systemd.network.networks.wan ]);
    traffic-to-a-stopped-vm-stays-inside = check "Traffic for a VM that is off must fail, not leave through the default route."
      (everyVm (name: builtins.elem { Destination = "${vmAddresses.${name}}/32"; Type = "unreachable"; Metric = 4096; }
        host.systemd.network.networks.wan.routes));
    vms-reach-the-internet = check "VM traffic to the internet must leave with Jupiter's address."
      (host.networking.nat.enable && host.networking.nat.externalInterface == wan
        && sameMembers host.networking.nat.internalInterfaces (map (name: "vm-${name}") names));
  };
}
