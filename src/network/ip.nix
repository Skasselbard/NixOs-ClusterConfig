# Pure `ip` payload helpers shared by providers through clusterlib.network.ip.
# The provider returns a resolved payload; these helpers translate it into the
# NixOS and systemd-networkd representations.
{ lib }:

let

  concatMap = lib.concatMap;

  familyAddress =
    family: value:
    if value == null then
      [ ]
    else
      [ { inherit (value) address prefixLength; } ];

  familyAddresses =
    family: addresses:
    concatMap (address: familyAddress family (address.${family} or null)) (lib.attrValues addresses);

  nixosInterface =
    addresses:
    {
      ipv4.addresses = familyAddress "ipv4" (addresses.ipv4 or null);
      ipv6.addresses = familyAddress "ipv6" (addresses.ipv6 or null);
    };

  # Provider modules receive a set of named addresses for one input. Each name
  # can contribute an IPv4 and/or IPv6 payload to the same interface.
  nixosInterfaceAddresses =
    addresses:
    {
      ipv4.addresses = familyAddresses "ipv4" addresses;
      ipv6.addresses = familyAddresses "ipv6" addresses;
    };

  networkdAddress =
    family: value:
    if value == null then
      [ ]
    else
      [ { Address = "${value.address}/${toString value.prefixLength}"; } ];

  networkdAddresses =
    addresses:
    concatMap (
      address: concatMap (family: networkdAddress family (address.${family} or null)) [ "ipv4" "ipv6" ]
    ) (lib.attrValues addresses);

  payload =
    address:
    {
      ipv4 = address.ipv4 or null;
      ipv6 = address.ipv6 or null;
    };

in
{
  inherit
    nixosInterface
    nixosInterfaceAddresses
    networkdAddresses
    payload
    ;
}
