# Address-type registry. A type owns the resolved payload schema and validation;
# the framework owns provider/input/tags/intents.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  # An address type owns the resolved payload schema and its validation. The
  # provider only returns the type-defined payload; the framework adds the
  # common metadata fields.
  addressTypeSubmodule = submodule {
    options = {
      description = mkOption {
        description = "A short description of the address type.";
        type = str;
        default = "";
      };

      placements = mkOption {
        description = ''
          Where this address type may be declared: inside a network membership
          ("network") and/or under a standalone address-type root ("standalone").
        '';
        type = lib.types.listOf (lib.types.enum [ "network" "standalone" ]);
        default = [ "network" "standalone" ];
      };

      declarationOptions = mkOption {
        description = ''
          Optional options that providers of this type can reuse on address
          leaves when the user declares the payload literally.
        '';
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      networkLinkedFields = mkOption {
        description = ''
          Declaration/resolved fields supplied by a network type in network
          placements instead of by the address declaration.
        '';
        type = lib.types.listOf str;
        default = [ ];
      };

      resolvedOptions = mkOption {
        description = "Options contributed to a resolved address payload.";
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      validate = mkOption {
        description = ''
          Validator for one resolved payload. It receives
          { providerName, name, payload } and returns the normalized payload.
        '';
        type = raw;
        default = null;
      };
    };
  };

  # Address types are a registry, not a merged namespace. Registering the same
  # type name twice is ambiguous and must fail instead of silently combining
  # two independent payload schemas.
  addressType = lib.types.mkOptionType {
    name = "addressType";
    description = "address type definition";
    check = _: true;
    merge =
      loc: defs:
      if builtins.length defs != 1 then
        throw "clusterConfig: address type '${lib.last loc}' is registered more than once"
      else
        addressTypeSubmodule.merge loc defs;
  };

in
{
  addressTypes = mkOption {
    description = ''
      Address types registered by the framework or by extension modules. The
      type name is the key under network.addresses.
    '';
    type = attrsOf addressType;
    default = { };
  };
}
