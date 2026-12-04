# Built-in DNS name type. `endpoints.options` defines the type-specific fields
# of endpoint and aggregate entries. `node.options` defines the user-facing
# node-name declaration; the framework supplies `aliasOf` and framework
# metadata during aggregation.
{ config, lib, ... }:

let

  mkOption = lib.mkOption;

  bool = lib.types.bool;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  str = lib.types.str;

  helpers = import ../../network/endpointHelpers.nix { inherit lib; };

in
{
  config.extensions.nameTypes.dns = {
    description = "DNS names.";

    validateName = helpers.validateDnsName;

    endpoints.options = {
      canonical = mkOption {
        description = "Whether this entry is a canonical name.";
        type = bool;
      };

      aliases = mkOption {
        description = "Canonical-name aliases, used as navigation only.";
        type = listOf str;
        default = [ ];
      };

      aliasOf = mkOption {
        description = "Canonical FQDN this entry aliases, or null.";
        type = nullOr str;
        default = null;
      };
    };

    node.options = {
      canonical = mkOption {
        description = "Whether the node contributes its canonical FQDN.";
        type = bool;
        default = true;
      };

      aliases = mkOption {
        description = "Additional literal names for this node.";
        type = listOf str;
        default = [ ];
      };
    };
  };
}
