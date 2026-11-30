{ lib, ... }:

let
  addressTypes = import ../../options/addressTypes.nix { inherit lib; };
  ip = import ../../network/ip.nix { inherit lib; };
in
{
  config.extensions.addressProviders.bridge = {
    type = "ip";

    node = {
      inputOptions = {
        members = lib.mkOption {
          description = "Interfaces enslaved to this bridge.";
          type = lib.types.listOf lib.types.str;
          default = [ ];
        };
      };

      addressOptions = addressTypes.ipAddressOptions;

      modules =
        { providerConfig, input, ... }:
        [
          {
            networking.bridges.${input}.interfaces = providerConfig.${input}.members;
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
