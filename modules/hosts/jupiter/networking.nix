{
  flake.modules.nixos.jupiter-network =
    let
      # Any physical Ethernet card, because a replaced mainboard brings another one. Virtual links always have a kind.
      matchConfig = { Type = "ether"; Kind = "!*"; };
    in
    {
      # Unlocking over SSH needs the card before the disks open. Jupiter has the first, a replacement may need another.
      boot.initrd.availableKernelModules = [ "e1000e" "igb" "igc" "r8169" ];

      systemd.network = {
        links."10-wan" = {
          inherit matchConfig;

          linkConfig = {
            NamePolicy = "";
            Name = "wan0";
          };
        };

        networks.wan = {
          inherit matchConfig;

          address = [
            "188.40.66.246/32"
          ];

          routes = [
            {
              Gateway = "188.40.66.193";
              GatewayOnLink = true;
            }
          ];

          DHCP = "no";
        };
      };
    };
}
