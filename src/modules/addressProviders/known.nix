{ lib, ... }:

let
  addressTypes = import ../../options/addressTypes.nix { inherit lib; };
  ip = import ../../network/ip.nix { inherit lib; };
in
{
  config.extensions.addressProviders.known = {
    type = "ip";

    node = {
      inputOptions = null;
      addressOptions = addressTypes.ipAddressOptions;

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };

    cluster = {
      inputOptions = null;
      addressOptions = addressTypes.ipAddressOptions;

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };
  };
}
