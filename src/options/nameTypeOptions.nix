# Name-type registry. A name type owns the type-specific fields for endpoint
# names and, when supported, the user-facing options for node names. The
# framework owns `managed`, `visibility`, `addresses`, `endpoints`, `nodes`,
# and `cluster` on resolved entries.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  nullOr = lib.types.nullOr;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  # A null options tree means the name type does not support that source.
  # An empty attribute set means it supports the source but has no
  # type-specific fields.
  scopeOptions = mkOption {
    description = "Type-specific option declarations for this name source, or null when unsupported.";
    type = nullOr (attrsOf optionTreeValueWorkaround);
    default = null;
  };

  scopeType = submodule {
    options.options = scopeOptions;
  };

  nameTypeSubmodule = submodule {
    options = {
      description = mkOption {
        description = "A short description of the name type.";
        type = str;
        default = "";
      };

      endpoints = mkOption {
        description = "Endpoint-name support and the type-specific resolved entry schema.";
        type = scopeType;
        default = { };
      };

      node = mkOption {
        description = "Node-name support and the user-facing declaration schema.";
        type = scopeType;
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
