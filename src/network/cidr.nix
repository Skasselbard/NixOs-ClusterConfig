# IPv4/IPv6 CIDR parsing and containment used by the inference provider.
#
# Containment is decided on bit lists rather than integer masks. Nix integers
# are too small for a 128-bit IPv6 address, so converting to an integer would
# overflow before the prefix comparison.
{ lib }:

let

  range = lib.range;
  foldl' = lib.foldl';
  splitString = lib.splitString;
  hasInfix = lib.hasInfix;
  toInt = lib.toInt;
  fromHexString = lib.fromHexString;

  familyOfAddressType = addressType: if addressType == "ipv6" then "ipv6" else "ipv4";

  widthOf = family: if family == "ipv6" then 128 else 32;

  format =
    { address, prefixLength }:
    "${toString address}/${toString prefixLength}";

  pow2 =
    exponent:
    if exponent == 0 then
      1
    else
      foldl' (acc: _: acc * 2) 1 (range 1 exponent);

  parseIPv4 =
    value:
    let
      parts = splitString "." value;
      numbers = map (
        part:
        if builtins.match "^(0|[1-9][0-9]{0,2})$" part == null then
          throw "invalid IPv4 octet '${part}' in '${value}'"
        else
          let
            number = toInt part;
          in
          if number > 255 then
            throw "invalid IPv4 octet '${part}' in '${value}'"
          else
            number
      ) parts;
    in
    if builtins.length parts != 4 then
      throw "invalid IPv4 address '${value}'"
    else
      numbers;

  bitsOf =
    width: value:
    map (
      index:
      if builtins.bitAnd value (pow2 (width - 1 - index)) != 0 then 1 else 0
    ) (range 0 (width - 1));

  ipv4Bits = value: lib.concatMap (octet: bitsOf 8 octet) (parseIPv4 value);

  ipv6Bits =
    value:
    let
      parsed = lib.network.ipv6.fromString value;
      hextets = splitString ":" parsed.address;
    in
    if hasInfix "%" value || hasInfix "." value then
      throw "invalid IPv6 address '${value}' (zone IDs and IPv4-mapped forms are not supported)"
    else if builtins.length hextets != 8 then
      throw "invalid IPv6 address '${value}'"
    else
      lib.concatMap (hextet: bitsOf 16 (fromHexString hextet)) hextets;

  addressBits =
    family: value:
    if family == "ipv4" then
      ipv4Bits value
    else if family == "ipv6" then
      ipv6Bits value
    else
      throw "unsupported address family '${family}'";

  prefixMatches =
    prefixLength: cidrBits: addressBits:
    lib.take prefixLength cidrBits == lib.take prefixLength addressBits;

  # Parse a CIDR value. The address part may be in host form; containment
  # compares the normalized network, not the address's own prefix length.
  parse =
    value:
    let
      parts = splitString "/" value;
    in
    if builtins.length parts != 2 then
      throw "invalid CIDR '${value}' (expected address/prefix)"
    else
      let
        address = builtins.elemAt parts 0;
        prefixText = builtins.elemAt parts 1;
        family = if hasInfix ":" address then "ipv6" else "ipv4";
        width = widthOf family;
        prefixLength =
          if builtins.match "^(0|[1-9][0-9]{0,2})$" prefixText == null then
            throw "invalid prefix length '${prefixText}' in CIDR '${value}'"
          else
            let
              number = toInt prefixText;
            in
            if number > width then
              throw "prefix length '${prefixText}' is out of range for ${family} in CIDR '${value}'"
            else
              number;
      in
      {
        inherit
          family
          prefixLength
          ;
        bits = addressBits family address;
      };

  tryParse =
    value:
    builtins.tryEval (
      let
        result = parse value;
      in
      builtins.deepSeq result.bits result
    );

  tryParseAddress =
    { family, value }:
    tryParse (format { address = value; prefixLength = widthOf family; });

  contains =
    cidr: family: address:
    prefixMatches cidr.prefixLength cidr.bits (addressBits family address);

in
{
  inherit
    contains
    familyOfAddressType
    format
    parse
    tryParse
    tryParseAddress
    widthOf
    ;
}
