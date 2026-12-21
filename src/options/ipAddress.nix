# Single-family IP address payload options/validator shared by ipv4 and ipv6.
{ lib, family }:

let

  mkOption = lib.mkOption;

  nullOr = lib.types.nullOr;
  str = lib.types.str;

  width = if family == "ipv6" then 128 else 32;

  cidr = import ../network/cidr.nix { inherit lib; };

  payloadOptions = {
    address = mkOption {
      description = "The ${family} address without a prefix length.";
      type = str;
    };

    prefixLength = mkOption {
      description = ''
        Standalone routing prefix length. In a network placement this field is
        linked from the network and must not be set by the declaration.
      '';
      type = nullOr (lib.types.ints.between 0 width);
      default = null;
    };
  };

  validate =
    { providerName, name, payload }:
    if !(builtins.isAttrs payload) then
      throw "address '${name}' from provider '${providerName}' must resolve to an attribute set"
    else
      let
        unknown = builtins.filter (
          field: !(builtins.elem field [ "address" "prefixLength" ])
        ) (builtins.attrNames payload);
        address = payload.address or null;
        prefixLength = payload.prefixLength or null;
        parsed = builtins.tryEval (
          let
            result = cidr.parse "${toString address}/${toString width}";
          in
          builtins.deepSeq result.bits result
        );
      in
      if unknown != [ ] then
        throw "address '${name}' from provider '${providerName}' has unknown field(s): ${lib.concatStringsSep ", " unknown}"
      else if !(builtins.isString address) || address == "" then
        throw "address '${name}' from provider '${providerName}' requires a non-empty ${family} address"
      else if lib.hasInfix "/" address then
        throw "address '${name}' from provider '${providerName}' must be a host address without a prefix; got '${address}'"
      else if !parsed.success then
        throw "address '${name}' from provider '${providerName}' is not a valid ${family} address: '${address}'"
      else if prefixLength != null && !(builtins.isInt prefixLength) then
        throw "address '${name}' from provider '${providerName}' prefixLength must be an integer or null"
      else if prefixLength != null && (prefixLength < 0 || prefixLength > width) then
        throw "address '${name}' from provider '${providerName}' prefixLength is out of range for ${family}"
      else
        {
          inherit address prefixLength;
        };

in
{
  declarationOptions = payloadOptions;
  resolvedOptions = payloadOptions;
  inherit validate;
}
