# Built-in DNS name type. `entry.options` is the required final flat schema.
# `endpoints.options` and `node.options` are optional source schemas; the
# framework supplies framework metadata and alias entries during aggregation.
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

    entry.options = {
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
