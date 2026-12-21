# Inputless provider for stable addresses that ClusterConfig must not configure.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
in
{
  config.extensions.addressProviders.known = {
    addressTypes = [ "ipv4" "ipv6" ];

    node = {
      inputOptions = null;
      addressOptions = { };

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };

    cluster = {
      inputOptions = null;
      addressOptions = { };

      resolve =
        { providerConfig, ... }:
        {
          addresses = lib.mapAttrs (_: address: ip.payload address) providerConfig.addresses;
        };
    };
  };
}
