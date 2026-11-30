# Inputless provider for stable addresses that ClusterConfig must not configure.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
in
{
  config.extensions.addressProviders.known = {
    type = "ip";

    node = {
      inputOptions = null;
      addressOptions = config.extensions.addressTypes.ip.declarationOptions;

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };

    cluster = {
      inputOptions = null;
      addressOptions = config.extensions.addressTypes.ip.declarationOptions;

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };
  };
}
