{ lib, ... }:

let
  ipAddress = import ../../options/ipAddress.nix { inherit lib; family = "ipv6"; };
in
{
  config.extensions.addressTypes.ipv6 = {
    description = "An IPv6 address.";
    placements = [ "network" "standalone" ];
    declarationOptions = ipAddress.declarationOptions;
    resolvedOptions = ipAddress.resolvedOptions;
    networkLinkedFields = [ "prefixLength" ];
    validate = ipAddress.validate;
  };
}
