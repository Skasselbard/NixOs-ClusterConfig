# Generates the placement-aware network declaration option trees:
# - cluster networks: network.networks.<type>.<name>
# - node memberships: network.networks.<name>
# - standalone address roots: network.<addressType>.<provider>...
#
# Provider declarations are flattened later by src/network/providerPlacements.nix;
# the resolved view is generated in nixosOptions.nix and never contains these
# declaration options.
{ lib, config }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  submodule = lib.types.submodule;

  addressMeta = import ./addressTypes.nix { inherit lib; };
  networkMetadata = import ./networkMetadata.nix { inherit lib; };

  addressTypes = config.extensions.addressTypes;
  addressProviders = config.extensions.addressProviders;
  networkTypes = config.extensions.networkTypes;

  isOption = value: builtins.isAttrs value && (value._type or null) == "option";

  # Merge option trees leniently for the declaration leaf schema. Built-in
  # address types share the same address/prefixLength leaf shape; a custom
  # network type with two address types validates the concrete payload later.
  mergeOptionTrees =
    left: right:
    builtins.mapAttrs (
      name: rightValue:
      let
        leftValue = left.${name} or null;
      in
      if leftValue == null then
        rightValue
      else if isOption leftValue || isOption rightValue then
        leftValue
      else if builtins.isAttrs leftValue && builtins.isAttrs rightValue then
        mergeOptionTrees leftValue rightValue
      else
        rightValue
    ) (right // left);

  optionTreeValues = tree: builtins.attrValues tree;

  declaredOptions =
    optionTree:
    builtins.filter isOption (optionTreeValues optionTree)
    ++ lib.concatMap (
      value:
      if builtins.isAttrs value && !isOption value then declaredOptions value else [ ]
    ) (optionTreeValues optionTree);

  declarationOptionsFor =
    typeNames:
    lib.foldl' mergeOptionTrees { } (
      map (typeName: addressTypes.${typeName}.declarationOptions or { }) (
        builtins.filter (typeName: addressTypes ? ${typeName}) typeNames
      )
    );

  leafOptionsFor =
    { typeNames, providerBranch }:
    let
      typeOptions =
        if providerBranch.includeAddressTypeOptions or true then
          declarationOptionsFor typeNames
        else
          { };
      providerOptions = providerBranch.addressOptions or { };
      conflicts = builtins.filter (name: builtins.hasAttr name typeOptions) (builtins.attrNames providerOptions);
    in
    if conflicts != [ ] then
      throw "clusterConfig: address provider addressOptions collide with address-type options: ${lib.concatStringsSep ", " conflicts}"
    else
      addressMeta.declarationLeafOptions // typeOptions // providerOptions;

  addressesOption =
    { leafOptions }:
    mkOption {
      description = "Addresses declared for this provider input.";
      type = attrsOf (
        submodule {
          options = leafOptions;
        }
      );
      default = { };
    };

  providerSupportsAddressTypes =
    provider: typeNames:
    provider.addressTypes == null
    || lib.any (typeName: builtins.elem typeName provider.addressTypes) typeNames;

  providerOption =
    { scope, providerName, provider, typeNames }:
    let
      branch = provider.${scope} or null;
      leafOptions = leafOptionsFor {
        typeNames = if provider.addressTypes == null then [ ] else typeNames;
        providerBranch = branch;
      };
    in
    if branch == null then
      null
    else if branch.inputOptions == null then
      mkOption {
        description = "Addresses for inputless ${scope}-scope provider '${providerName}'.";
        type = submodule {
          options = {
            addresses = addressesOption { inherit leafOptions; };
          };
        };
        default = { };
      }
    else
      mkOption {
        description = "Inputs for ${scope}-scope provider '${providerName}'.";
        type = attrsOf (
          submodule {
            options = branch.inputOptions // {
              addresses = addressesOption { inherit leafOptions; };
            };
          }
        );
        default = { };
      };

  providerTree =
    { scope, typeNames, excludeNames ? [ ] }:
    let
      entries = lib.concatMap (
        providerName:
        let
          provider = addressProviders.${providerName};
        in
        if builtins.elem providerName excludeNames then
          [ ]
        else if !(providerSupportsAddressTypes provider typeNames) then
          [ ]
        else
          let
            option = providerOption { inherit scope providerName provider typeNames; };
          in
          if option == null then [ ] else [ { name = providerName; value = option; } ]
      ) (builtins.attrNames addressProviders);
    in
    builtins.listToAttrs entries;

  mergeBlockOptions =
    { blockName, baseOptions, providers }:
    let
      collisions = builtins.filter (name: builtins.hasAttr name baseOptions) (builtins.attrNames providers);
    in
    if collisions != [ ] then
      throw "clusterConfig: address provider name(s) ${lib.concatStringsSep ", " collisions} collide with ${blockName} options"
    else
      baseOptions // providers;

  allAddressTypeNames = builtins.attrNames addressTypes;

  standaloneRootsForScope =
    scope:
    builtins.listToAttrs (
      lib.concatMap (
        typeName:
        let
          typeDefinition = addressTypes.${typeName};
          hasPlacement = builtins.elem "standalone" (typeDefinition.placements or [ ]);
        in
        if !hasPlacement then
          [ ]
        else
          [
            {
              name = typeName;
              value = mkOption {
                description = ''
                  Standalone '${typeName}' address providers at ${scope} scope.
                '';
                type = submodule {
                  options = providerTree {
                    inherit scope;
                    typeNames = [ typeName ];
                  };
                };
                default = { };
              };
            }
          ]
      ) allAddressTypeNames
    );

  # Cluster network declarations: network.networks.<type>.<name>. The instance
  # options combine the network type's declaration payload with cluster-scope
  # address providers.
  clusterNetworksOption = mkOption {
    description = "Cluster network declarations by registered network type.";
    type = submodule {
      options = builtins.listToAttrs (
        lib.concatMap (
          typeName:
          let
            typeDefinition = networkTypes.${typeName};
            allowedTypes = builtins.filter (n: addressTypes ? ${n}) typeDefinition.addressTypes;
            providerOptions = providerTree {
              scope = "cluster";
              typeNames = allowedTypes;
            };
            typeDeclarationNames = builtins.attrNames typeDefinition.declarationOptions;
            reservedConflicts = builtins.filter (
              name: builtins.elem name networkMetadata.declarationFieldNames
            ) typeDeclarationNames;
            baseOptions =
              if reservedConflicts != [ ] then
                throw "clusterConfig: network type '${typeName}' must not declare framework network field(s): ${
                  lib.concatStringsSep ", " reservedConflicts
                }"
              else
                networkMetadata.declarationOptions // typeDefinition.declarationOptions;
            instanceOptions = mergeBlockOptions {
              blockName = "network type '${typeName}' declaration";
              baseOptions = baseOptions;
              providers = providerOptions;
            };
          in
          [
            {
              name = typeName;
              value = mkOption {
                description = "Declarations of network type '${typeName}'.";
                type = attrsOf (
                  submodule {
                    options = instanceOptions;
                  }
                );
                default = { };
              };
            }
          ]
        ) (builtins.attrNames networkTypes)
      );
    };
    default = { };
  };

  membershipBaseOptions = lib.foldl' mergeOptionTrees { } (
    map (typeName: networkTypes.${typeName}.membershipOptions) (builtins.attrNames networkTypes)
  );

  nodeMembershipOptions =
    let
      membershipTypes = lib.unique (
        lib.concatMap (typeName: networkTypes.${typeName}.addressTypes or [ ]) (
          builtins.attrNames networkTypes
        )
      );
      providerOptions = providerTree {
        scope = "node";
        typeNames = membershipTypes;
      };
    in
    mergeBlockOptions {
      blockName = "network membership";
      baseOptions = membershipBaseOptions;
      providers = providerOptions;
    };

  nodeNetworksOption = mkOption {
    description = "Node network memberships by cluster network name.";
    type = attrsOf (
      submodule {
        options = nodeMembershipOptions;
      }
    );
    default = { };
  };

in
{
  clusterNetworkOptions = standaloneRootsForScope "cluster" // {
    networks = clusterNetworksOption;
  };

  nodeNetworkOptions = standaloneRootsForScope "node" // {
    networks = nodeNetworksOption;
  };
}
