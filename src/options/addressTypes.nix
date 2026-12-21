# Common address fields owned by the framework, independent of address type.
# Type-specific payload options are contributed by extensions.addressTypes.
{ lib }:

let

  mkOption = lib.mkOption;

  enum = lib.types.enum;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  str = lib.types.str;
  submodule = lib.types.submodule;

  visibilityValues = [
    "loopback"
    "node"
    "cluster"
    "site"
    "public"
  ];

  # Tags behave like a set: several modules may contribute tags for the same
  # address without creating duplicates.
  tagSetType = (listOf str) // {
    merge = loc: defs: lib.unique ((listOf str).merge loc defs);
  };

  intentsOptions = {
    visibility = mkOption {
      description = "The intended audience of the address.";
      type = enum visibilityValues;
      default = "cluster";
    };
  };

  # Framework-owned declaration fields. Address types contribute only their
  # payload options; providers must not redeclare these fields.
  declarationLeafOptions = {
    tags = mkOption {
      description = ''
        Free-form classification used by address and endpoint selectors.
      '';
      type = tagSetType;
      default = [ ];
    };

    intents = mkOption {
      description = "Structured address semantics.";
      type = submodule { options = intentsOptions; };
      default = { };
    };
  };

  # Common resolved fields. The type-specific payload is appended by the
  # address-type registry when the resolved view is generated.
  metadataFieldNames = [
    "provider"
    "input"
    "network"
    "tags"
    "intents"
  ];

  resolvedMetadataOptions = {
    provider = mkOption {
      description = "The provider that produced the address.";
      type = str;
    };

    input = mkOption {
      description = "The provider input that produced the address, or null for an inputless provider.";
      type = nullOr str;
      default = null;
    };

    network = mkOption {
      description = "The cluster network that owns this address, or null for standalone addresses.";
      type = nullOr str;
      default = null;
    };

    tags = mkOption {
      description = ''
        Free-form classification used by address and endpoint selectors.
      '';
      type = tagSetType;
      default = [ ];
    };

    intents = mkOption {
      description = "Structured address semantics.";
      type = submodule { options = intentsOptions; };
      default = { };
    };
  };

in
{
  inherit
    declarationLeafOptions
    intentsOptions
    metadataFieldNames
    resolvedMetadataOptions
    visibilityValues
    ;
}
