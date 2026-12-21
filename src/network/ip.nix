# Pure single-family payload helpers shared by providers through
# clusterlib.network.ip. Provider declarations are enriched by the framework
# with addressType and (derived or manual) prefixLength before modules run.
{ lib }:

let

  prefixLengthOf = address: address.prefixLength or null;

  familyEntries =
    family: addresses:
    let
      selected = lib.filterAttrs (
        _: address: (address.addressType or null) == family && prefixLengthOf address != null
      ) addresses;
    in
    map (address: {
      inherit (address) address;
      inherit (address) prefixLength;
    }) (lib.attrValues selected);

  nixosInterfaceAddresses =
    addresses:
    {
      ipv4.addresses = familyEntries "ipv4" addresses;
      ipv6.addresses = familyEntries "ipv6" addresses;
    };

  networkdAddresses =
    addresses:
    lib.concatMap (
      address:
      if prefixLengthOf address == null then
        [ ]
      else
        [ { Address = "${address.address}/${toString address.prefixLength}"; } ]
    ) (lib.attrValues addresses);

  payload =
    address:
    {
      address = address.address;
      prefixLength = address.prefixLength or null;
    };

  requireStandalonePrefix =
    providerName:
    { placement, declaration, ... }:
    if placement == "standalone" && (declaration.prefixLength or null) == null then
      throw "clusterConfig: standalone address from provider '${providerName}' requires an explicit prefixLength"
    else
      true;

in
{
  inherit
    familyEntries
    nixosInterfaceAddresses
    networkdAddresses
    payload
    prefixLengthOf
    requireStandalonePrefix
    ;
}
