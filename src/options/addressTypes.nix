{ lib }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  enum = lib.types.enum;
  int = lib.types.int;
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

  # Tags are a set: modules may add tags without repeating values.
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

  familyType = submodule {
    options = {
      address = mkOption {
        description = "The IP address without a prefix length.";
        type = str;
      };

      prefixLength = mkOption {
        description = "The routing prefix length.";
        type = lib.types.ints.between 0 128;
      };
    };
  };

  ipAddressOptions = {
    ipv4 = mkOption {
      description = "The IPv4 address payload.";
      type = nullOr familyType;
      default = null;
    };

    ipv6 = mkOption {
      description = "The IPv6 address payload.";
      type = nullOr familyType;
      default = null;
    };
  };

  resolvedLeafOptions = declarationLeafOptions // ipAddressOptions // {
    provider = mkOption {
      description = "The provider that produced the address.";
      type = str;
    };

    input = mkOption {
      description = "The provider input that produced the address, or null for an inputless provider.";
      type = nullOr str;
      default = null;
    };
  };

  resolvedAddressesType = attrsOf (
    attrsOf (
      submodule {
        options = resolvedLeafOptions;
      }
    )
  );

in
{
  inherit
    declarationLeafOptions
    familyType
    intentsOptions
    ipAddressOptions
    resolvedAddressesType
    resolvedLeafOptions
    visibilityValues
    ;
}
