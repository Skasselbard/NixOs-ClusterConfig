# Name-based interface provider. Hardware selection by MAC/path belongs to the
# separate `match` provider.
{ config, lib, clusterlib, ... }:

let
  # Provider-facing IP helpers live in clusterlib so external providers use the
  # same representation as the built-ins.
  ip = clusterlib.network.ip;
in
{
  config.extensions.addressProviders.interface = {
    type = "ip";

    node = {
      inputOptions = { };
      addressOptions = config.extensions.addressTypes.ip.declarationOptions;

      modules =
        { providerConfig, input, ... }:
        [
          {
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
