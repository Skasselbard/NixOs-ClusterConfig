# Alias provider for copying a concrete address in the same scope and network.
# An alias provider has no fixed addressTypes; resolveAddress returns the target
# entry's type, payload, and network context.
{ lib, ... }:

let
  resolveReference =
    { scope, nodeName ? null, providerConfig, input, resolveAddress, addressContexts }:
    {
      addresses = lib.mapAttrs (
        name: _:
        let
          context = addressContexts.${name};
        in
        resolveAddress {
          inherit scope;
          nodeName = if scope == "node" then nodeName else null;
          addressName = input;
          expectedNetwork = context.network or null;
          expectedAddressType = context.addressType;
        }
      ) providerConfig.${input}.addresses;
    };

in
{
  config.extensions.addressProviders.reference = {
    addressTypes = null;

    node = {
      inputOptions = { };
      addressOptions = { };

      resolve =
        { nodeName, providerConfig, input, resolveAddress, addressContexts, ... }:
        resolveReference {
          scope = "node";
          inherit nodeName providerConfig input resolveAddress addressContexts;
        };
    };

    cluster = {
      inputOptions = { };
      addressOptions = { };

      resolve =
        { providerConfig, input, resolveAddress, addressContexts, ... }:
        resolveReference {
          scope = "cluster";
          inherit providerConfig input resolveAddress addressContexts;
        };
    };
  };
}
