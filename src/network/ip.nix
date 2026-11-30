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

  nixosInterface =
    addresses:
    {
      ipv4.addresses = familyAddress "ipv4" (addresses.ipv4 or null);
      ipv6.addresses = familyAddress "ipv6" (addresses.ipv6 or null);
    };

  networkdAddress =
    family: value:
    if value == null then
      [ ]
    else
      [ { Address = "${value.address}/${toString value.prefixLength}"; } ];

  networkdAddresses =
    addresses:
    concatMap (family: networkdAddress family (addresses.${family} or null)) [
      "ipv4"
      "ipv6"
    ];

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
    networkdAddresses
    payload
    ;
}
