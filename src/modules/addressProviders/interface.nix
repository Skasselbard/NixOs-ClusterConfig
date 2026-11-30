{ lib, ... }:

let
  addressTypes = import ../../options/addressTypes.nix { inherit lib; };
  ip = import ../../network/ip.nix { inherit lib; };
in
{
  config.extensions.addressProviders.interface = {
    type = "ip";

    node = {
      inputOptions = { };
      addressOptions = addressTypes.ipAddressOptions;

      modules =
        { providerConfig, input, ... }:
        [
          {
            networking.interfaces.${input} = ip.nixosInterface providerConfig.${input}.addresses;
          }
        ];

      resolve =
        { providerConfig, input, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.${input}.addresses;
        };
    };
  };
}
