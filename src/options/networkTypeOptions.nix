# Network-type registry. A network type owns its declaration/resolved payload,
# allowed concrete address types, membership options, validation and derived
# address fields. The framework owns memberships, addresses, names and routes.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  listOf = lib.types.listOf;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  networkTypeSubmodule = submodule {
    options = {
      description = mkOption {
        description = "A short description of the network type.";
        type = str;
        default = "";
      };

      addressTypes = mkOption {
        description = "Address types a network instance of this type may contain.";
        type = listOf str;
        default = [ ];
      };

      declarationOptions = mkOption {
        description = "Options contributed to a network declaration.";
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      resolvedOptions = mkOption {
        description = "Options contributed to a resolved network view.";
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      membershipOptions = mkOption {
        description = ''
          Options contributed to a node membership block, in addition to address
          providers (for example subnet route overrides).
        '';
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      validate = mkOption {
        description = ''
          Validator for one network declaration payload. Receives
          { name, payload } and returns the normalized payload.
        '';
        type = raw;
        default = null;
      };

      validateAddress = mkOption {
        description = ''
          Validator for one resolved member/cluster address in a network.
          Receives { network, address } and returns the address unchanged or throws.
        '';
        type = raw;
        default = null;
      };

      deriveAddress = mkOption {
        description = ''
          Derive network-linked address fields. Receives { network, address }
          and returns an attrset of fields listed in the address type's
          networkLinkedFields.
        '';
        type = raw;
        default = null;
      };
    };
  };

  networkType = lib.types.mkOptionType {
    name = "networkType";
    description = "network type definition";
    check = _: true;
    merge =
      loc: defs:
      if builtins.length defs != 1 then
        throw "clusterConfig: network type '${lib.last loc}' is registered more than once"
      else
        networkTypeSubmodule.merge loc defs;
  };

in
{
  networkTypes = mkOption {
    description = ''
      Network types registered by the framework or by extension modules. The
      type name is the key under network.networks.
    '';
    type = attrsOf networkType;
    default = { };
  };
}
