{ lib, ... }:

let
  ipAddress = import ../../options/ipAddress.nix { inherit lib; family = "ipv4"; };
in
{
  config.extensions.addressTypes.ipv4 = {
    description = "An IPv4 address.";
    placements = [ "network" "standalone" ];
    declarationOptions = ipAddress.declarationOptions;
    resolvedOptions = ipAddress.resolvedOptions;
    networkLinkedFields = [ "prefixLength" ];
    validate = ipAddress.validate;
  };
}
