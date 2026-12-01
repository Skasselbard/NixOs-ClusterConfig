# Alias provider for copying a concrete address in the same scope.
#
# An alias provider has no fixed `type`; `resolveAddress` returns the target
# entry's type and payload and the framework adds this declaration's metadata.
{ lib, ... }:

let
  resolveReference =
    { scope, nodeName ? null, providerConfig, input, resolveAddress }:
    {
      addresses = lib.mapAttrs (
        _: _:
        resolveAddress {
          inherit scope nodeName;
          addressName = input;
        }
      ) providerConfig.${input}.addresses;
    };

in
{
  config.extensions.addressProviders.reference = {
    type = null;

    node = {
      inputOptions = { };
      addressOptions = { };

      resolve =
        { nodeName, providerConfig, input, resolveAddress, ... }:
        resolveReference {
          scope = "node";
          inherit nodeName providerConfig input resolveAddress;
        };
    };

    cluster = {
      inputOptions = { };
      addressOptions = { };

      resolve =
        { providerConfig, input, resolveAddress, ... }:
        resolveReference {
          scope = "cluster";
          inherit providerConfig input resolveAddress;
        };
    };
  };
}
