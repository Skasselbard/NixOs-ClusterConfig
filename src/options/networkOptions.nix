# Generates the provider-keyed declaration tree under network.<provider>.
# The resolved network view is generated separately in nixosOptions.nix and
# never contains these declaration options.
{ lib, config }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  submodule = lib.types.submodule;

  addressTypes = import ./addressTypes.nix { inherit lib; };

  listToAttrs = builtins.listToAttrs;

  providerNames = builtins.attrNames config.extensions.addressProviders;

  addressesOption =
    providerName: scope: branch:
    mkOption {
      description = ''
        Addresses declared for the ${scope}-scope provider '${providerName}'.
      '';
      type = attrsOf (
        submodule {
          options = addressTypes.declarationLeafOptions // branch.addressOptions;
        }
      );
      default = { };
    };

  providerOption =
    scope: providerName: provider:
    let
      branch = provider.${scope} or null;
    in
    if branch == null then
      null
    else if branch.inputOptions == null then
      mkOption {
        description = ''
          Addresses declared for the inputless ${scope}-scope provider
          '${providerName}'.
        '';
        type = submodule {
          options = {
            addresses = addressesOption providerName scope branch;
          };
        };
        default = { };
      }
    else
      mkOption {
        description = ''
          Inputs for the ${scope}-scope provider '${providerName}'.
        '';
        type = attrsOf (
          submodule {
            options = branch.inputOptions // {
              addresses = addressesOption providerName scope branch;
            };
          }
        );
        default = { };
      };

  networkOptionsForScope =
    scope:
    listToAttrs (
      lib.concatMap (
        providerName:
        let
          provider = config.extensions.addressProviders.${providerName};
          option = providerOption scope providerName provider;
        in
        if option == null then [ ] else [ { name = providerName; value = option; } ]
      ) providerNames
    );

in
{
  inherit networkOptionsForScope;
}
