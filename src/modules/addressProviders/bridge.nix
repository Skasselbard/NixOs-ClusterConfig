# Bridge provider. The bridge itself and all nested addresses share one input.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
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

      addressOptions = config.extensions.addressTypes.ip.declarationOptions;

      modules =
        { providerConfig, input, ... }:
        [
          {
            networking.bridges.${input}.interfaces = providerConfig.${input}.members;
            networking.interfaces.${input} = ip.nixosInterfaceAddresses providerConfig.${input}.addresses;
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
