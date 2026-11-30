# Built-in `ip` address type: declaration/resolved payload options and the
# closed-payload validator. Providers may reuse `declarationOptions`, but the
# framework only calls `validate` on resolver output.
{ lib }:

let

  mkOption = lib.mkOption;

  nullOr = lib.types.nullOr;
  str = lib.types.str;
  submodule = lib.types.submodule;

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

  ipOptions = {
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

  # Normalize one family payload. The resolver uses this validator instead of
  # knowing the `ip` shape itself.
  normalizeFamily =
    familyName: value:
    if value == null then
      null
    else if !(builtins.isAttrs value) then
      throw "address payload ${familyName} must be an attribute set"
    else
      let
        unknown = builtins.filter (
          name: !(builtins.elem name [ "address" "prefixLength" ])
        ) (builtins.attrNames value);
      in
      if unknown != [ ] then
        throw "address payload ${familyName} has unknown field(s): ${lib.concatStringsSep ", " unknown}"
      else if !(value ? address) || !(value ? prefixLength) then
        throw "address payload ${familyName} requires address and prefixLength"
      else if !(builtins.isString value.address) || value.address == "" then
        throw "address payload ${familyName}.address must be a non-empty string"
      else if !(builtins.isInt value.prefixLength) then
        throw "address payload ${familyName}.prefixLength must be an integer"
      else if
        value.prefixLength < 0
        || value.prefixLength > (if familyName == "ipv4" then 32 else 128)
      then
        throw "address payload ${familyName}.prefixLength is out of range"
      else
        {
          inherit (value) address prefixLength;
        };

  validate =
    { providerName, name, payload }:
    if !(builtins.isAttrs payload) then
      throw "address '${name}' from provider '${providerName}' must resolve to an attribute set"
    else
      let
        unknown = builtins.filter (
          field: !(builtins.elem field [ "ipv4" "ipv6" ])
        ) (builtins.attrNames payload);
        ipv4 = normalizeFamily "ipv4" (payload.ipv4 or null);
        ipv6 = normalizeFamily "ipv6" (payload.ipv6 or null);
      in
      if unknown != [ ] then
        throw "address '${name}' from provider '${providerName}' has unknown payload field(s): ${lib.concatStringsSep ", " unknown}"
      else if ipv4 == null && ipv6 == null then
        throw "address '${name}' from provider '${providerName}' requires at least one of ipv4 or ipv6"
      else
        { inherit ipv4 ipv6; };

in
{
  declarationOptions = ipOptions;
  resolvedOptions = ipOptions;
  inherit validate;
}
