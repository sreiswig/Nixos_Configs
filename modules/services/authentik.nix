{ config, lib, ... }:

let
  cfg = config.services.my-authentik;
in
{
  options.services.my-authentik = {
    enable = lib.mkEnableOption "Authentik Identity Provider";

    domain = lib.mkOption {
      type = lib.types.str;
      default = "auth.tail93ec7d.ts.net";
      description = "Domain for Authentik";
    };

    # String, not types.path. A path literal would be copied into the
    # world-readable Nix store. This must stay a host path.
    environmentFile = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/authentik/authentik.env";
      description = "Host path to the Authentik env file (AUTHENTIK_SECRET_KEY, database password). Not a Nix path.";
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = !(lib.hasPrefix builtins.storeDir cfg.environmentFile);
          message = "services.my-authentik.environmentFile must be a host path outside the Nix store";
        }
      ];
    }
    (lib.mkIf cfg.enable {
      services.authentik = {
        enable = true;
        inherit (cfg) environmentFile;
        settings = {
          email = {
            host = "smtp.example.com";
            port = 587;
            username = "authentik@example.com";
            use_tls = true;
            from = "authentik@example.com";
          };
          disable_startup_analytics = true;
          avatars = "gravatar";
        };
        nginx.enable = false; # We use Caddy
        nginx.enablePxh = false;
      };

      services.redis.servers.authentik = {
        enable = true;
        port = 6379;
      };

      services.postgresql = {
        enable = true;
        ensureDatabases = [ "authentik" ];
        ensureUsers = [
          {
            name = "authentik";
            ensureDBOwnership = true;
          }
        ];
      };

      # Open firewall for Caddy to talk to Authentik (if needed locally)
      # Authentik listens on localhost:9000 by default in the NixOS module
    })
  ];
}
