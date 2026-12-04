# Name-type registry. A name type owns:
# - the required final flat schema (`entry.options`);
# - optional endpoint and node declaration schemas;
# - an optional FQDN validator.
# Framework-owned entry metadata is added by endpoint and name aggregation.
{ lib, optionTreeValueWorkaround }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  nullOr = lib.types.nullOr;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  # A null options tree means the source is not declared. An empty attribute
  # set means it is declared without type-specific fields.
  sourceOptions = mkOption {
    description = "Type-specific option declarations for this name source, or null when absent.";
    type = nullOr (attrsOf optionTreeValueWorkaround);
    default = null;
  };

  sourceType = submodule {
    options.options = sourceOptions;
  };

  entryOptions = mkOption {
    description = "Required final flat schema for entries of this name type.";
    type = attrsOf optionTreeValueWorkaround;
  };

  entryType = submodule {
    options.options = entryOptions;
  };

  nameTypeSubmodule = submodule {
    options = {
      description = mkOption {
        description = "A short description of the name type.";
        type = str;
        default = "";
      };

      entry = mkOption {
        description = "Required final flat schema for network.names entries.";
        type = entryType;
      };

      endpoints = mkOption {
        description = "Optional endpoint-name declaration schema.";
        type = sourceType;
        default = { };
      };

      node = mkOption {
        description = "Optional node-name declaration schema.";
        type = sourceType;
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
