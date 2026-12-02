# Name-type registry. A name type owns only the type-specific flat fields of a
# resolved name entry. The framework owns `managed`, while the aggregate adds
# `visibility`, `endpoints`, and `addresses`.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  nameTypeSubmodule = submodule {
    options = {
      description = mkOption {
        description = "A short description of the name type.";
        type = str;
        default = "";
      };

      options = mkOption {
        description = ''
          Option declarations for the type-specific fields of one flat name
          entry. They must not declare framework fields such as `managed`,
          `visibility`, `endpoints`, or `addresses`.
        '';
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      validateName = mkOption {
        description = ''
          Optional validator for an FQDN key. It receives the name and must
          return the name or throw a descriptive error.
        '';
        type = raw;
        default = null;
      };
    };
  };

  # Name types are a registry, not a merged namespace. Two definitions of one
  # type are ambiguous because they can contribute different entry schemas.
  nameType = lib.types.mkOptionType {
    name = "nameType";
    description = "name type definition";
    check = _: true;
    merge =
      loc: defs:
      if builtins.length defs != 1 then
        throw "clusterConfig: name type '${lib.last loc}' is registered more than once"
      else
        nameTypeSubmodule.merge loc defs;
  };

  providerOptions =
    nameTypes:
    builtins.listToAttrs (
      map (nameTypeName: {
        name = nameTypeName;
        value = mkOption {
          description = "Filter for '${nameTypeName}' names; null means this service is not a provider of that type.";
          type = lib.types.nullOr raw;
          default = null;
        };
      }) (builtins.attrNames nameTypes)
    );

in
{
  nameTypes = mkOption {
    description = ''
      Name types registered by the framework or by extension modules. The type
      name is the key under network.names and names.provide.
    '';
    type = attrsOf nameType;
    default = { };
  };

  inherit providerOptions;
}
