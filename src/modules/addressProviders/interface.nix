# Name-based interface provider. Hardware selection by MAC/path belongs to the
# separate `match` provider.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
in
{
  config.extensions.addressProviders.interface = {
    addressTypes = [ "ipv4" "ipv6" ];
    validateDeclaration = ip.requireStandalonePrefix "interface";

    node = {
      inputOptions = { };
      addressOptions = { };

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
