# Bridge provider. The bridge itself and all nested addresses share one input.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
  uniqueListOfStrings = (lib.types.listOf lib.types.str) // {
    merge = loc: defs: lib.unique ((lib.types.listOf lib.types.str).merge loc defs);
  };
in
{
  config.extensions.addressProviders.bridge = {
    addressTypes = [ "ipv4" "ipv6" ];
    validateDeclaration = ip.requireStandalonePrefix "bridge";

    node = {
      inputOptions = {
        members = lib.mkOption {
          description = "Interfaces enslaved to this bridge.";
          type = uniqueListOfStrings;
          default = [ ];
        };
      };

      addressOptions = { };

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
