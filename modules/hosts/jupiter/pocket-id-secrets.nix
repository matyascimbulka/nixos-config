{
  # Pocket ID's static API key and its apps' client secrets. Jupiter creates them once and gives
  # `identity` all of them, and each app's VM only its own.
  flake.modules.nixos.jupiter-pocket-id-secrets = { config, lib, pkgs, ... }:
    let
      inherit (config.microvm.vms.identity.config.config.deployment.pocket-id) apiKeyCredential clients;
      names = [ apiKeyCredential ] ++ lib.mapAttrsToList (_: client: client.secretCredential) clients;
    in
    {
      systemd.services.pocket-id-secrets = {
        description = "Create Pocket ID's API key and client secrets";
        path = [ pkgs.openssl ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          StateDirectory = "pocket-id-secrets";
          StateDirectoryMode = "0700";
          UMask = "0077";
        };
        script = ''
          cd "$STATE_DIRECTORY"
          for name in ${lib.escapeShellArgs names}; do
            if [ ! -s "$name" ]; then
              secret=$(openssl rand -hex 32)
              printf '%s' "$secret" > "$name.tmp"
              mv "$name.tmp" "$name"
            fi
          done
        '';
      };
    };
}
