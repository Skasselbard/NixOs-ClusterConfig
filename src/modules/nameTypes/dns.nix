# Built-in DNS name type. `canonical`, `aliases`, and `aliasOf` are the only
# type-specific fields; framework metadata is added by endpoint and name
# aggregation.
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

    options = {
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
  };
}
