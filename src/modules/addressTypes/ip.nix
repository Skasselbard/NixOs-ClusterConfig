{ lib, ... }:

let
  ipAddress = import ../../options/ipAddress.nix { inherit lib; };
in
{
  config.extensions.addressTypes.ip = {
    description = "IPv4 and IPv6 addresses.";

    # These are the payload options providers reuse when the declaration holds
    # literal addresses. The resolved schema is the same for `ip`.
    declarationOptions = ipAddress.declarationOptions;
    resolvedOptions = ipAddress.resolvedOptions;
    validate = ipAddress.validate;
  };
}
