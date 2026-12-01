# Cluster-scope alias for one concrete address on a machine or VM.
#
# The input is the source node name. Machines and VMs share the node namespace;
# the target must be concrete because aliases cannot chain.
{ config, lib, ... }:

let
  addressOption = lib.mkOption {
    description = "The name of the concrete address on the source node.";
    type = lib.types.str;
  };

in
{
  config.extensions.addressProviders.nodeAddress = {
    type = null;

    cluster = {
      inputOptions = { };
      addressOptions = {
        address = addressOption;
      };

      resolve =
        { providerConfig, input, resolveAddress, ... }:
        {
          addresses = lib.mapAttrs (
            _: declaration:
            resolveAddress {
              scope = "node";
              nodeName = input;
              addressName = declaration.address;
            }
          ) providerConfig.${input}.addresses;
        };
    };
  };
}
