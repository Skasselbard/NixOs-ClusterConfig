# Cluster-scope alias for one concrete address on a machine or VM.
# The input is the source node name. Machines and VMs share the node namespace.
{ config, lib, ... }:

let
  addressOption = lib.mkOption {
    description = "The name of the concrete address on the source node.";
    type = lib.types.str;
  };

in
{
  config.extensions.addressProviders.nodeAddress = {
    addressTypes = null;

    cluster = {
      inputOptions = { };
      addressOptions = {
        address = addressOption;
      };

      resolve =
        { providerConfig, input, resolveAddress, addressContexts, ... }:
        {
          addresses = lib.mapAttrs (
            name: declaration:
            let
              context = addressContexts.${name};
            in
            resolveAddress {
              scope = "node";
              nodeName = input;
              addressName = declaration.address;
              expectedNetwork = context.network or null;
              expectedAddressType = context.addressType;
            }
          ) providerConfig.${input}.addresses;
        };
    };
  };
}
