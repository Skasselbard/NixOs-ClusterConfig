{ lib, ... }:
let

  str = lib.types.str;
  attrsOf = lib.types.attrsOf;
  listOf = lib.types.listOf;
  submodule = lib.types.submodule;

  mkOption = lib.mkOption;

in
{
  config.extensions.clusterServices.dns = {
    defaultModule = import ./staticDns.nix;

    options.records = mkOption {
      description = "Additional static DNS records written to /etc/hosts.";
      type = attrsOf (
        submodule {
          options = {
            addresses = mkOption {
              description = "Addresses for this record.";
              type = listOf str;
            };
            aliases = mkOption {
              description = "Additional literal names for this record.";
              type = listOf str;
              default = [ ];
            };
          };
        }
      );
      default = { };
      example = {
        "example.com" = {
          addresses = [ "127.0.0.1" ];
        };
      };
    };

    names.provide.dns = { entry, ... }:
      lib.any (
        address:
        (address.addressType or null) == "ipv4" || (address.addressType or null) == "ipv6"
      ) (entry.addresses or [ ]);
  };
}
