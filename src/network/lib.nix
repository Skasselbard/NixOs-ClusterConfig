# Shared, pure network-domain helpers.
#
# This module is the lower layer used by network resolvers, transformations,
# endpoint/name helpers, and validation. It must not import resolver or
# transformation modules; those modules import this file instead.
#
# Helpers are grouped by purpose:
# - `get`: pure lookups, projections, and derived values
# - `validate`: shared validator protocol steps, not policy
# - `selectors`: tag/selector matching helpers
# - `visibility`: shared visibility ordering and classification
# - `metadata`: framework field names owned by the options layer
# - `cidr` / `ip`: provider-facing pure helpers
{ lib }:

let
  lists = lib.lists;

  cidr = import ./cidr.nix { inherit lib; };
  ip = import ./ip.nix { inherit lib; };

  addressMeta = import ../options/addressTypes.nix { inherit lib; };
  networkMetadata = import ../options/networkMetadata.nix { inherit lib; };

  sortedNames = names: lib.sort builtins.lessThan names;

  duplicates =
    values:
    let
      uniqueValues = lists.unique values;
    in
    builtins.filter (
      value: builtins.length (builtins.filter (other: other == value) values) > 1
    ) uniqueValues;

  scopeLabel =
    { scope, clusterName, nodeName ? null }:
    if scope == "node" then
      "node '${nodeName}' in cluster '${clusterName}'"
    else
      "cluster '${clusterName}'";

  clusterDefinition =
    { config, clusterName, errorPrefix ? "clusterConfig" }:
    config.domain.clusters.${clusterName}
    or (throw "${errorPrefix}: cluster '${clusterName}' does not exist");

  nodeDefinition =
    {
      config,
      clusterName,
      nodeName,
      errorPrefix ? "clusterConfig",
    }:
    let
      cluster = clusterDefinition { inherit config clusterName errorPrefix; };
    in
    if cluster.machines ? ${nodeName} then
      cluster.machines.${nodeName}
    else if (cluster.vms or { }) ? ${nodeName} then
      cluster.vms.${nodeName}
    else
      throw "${errorPrefix}: node '${nodeName}' does not exist in cluster '${clusterName}'";

  networkDefinitions =
    { config, clusterName }:
    let
      cluster = clusterDefinition { inherit config clusterName; };
      networks = (cluster.network or { }).networks or { };
      networkTypes = config.extensions.networkTypes;
      entries = lists.concatMap (
        typeName:
        let
          declarations = networks.${typeName} or { };
        in
        map (
          name:
          let
            declaration = declarations.${name};
          in
          {
            inherit name typeName declaration;
            addressType = declaration.addressType or null;
          }
        ) (sortedNames (builtins.attrNames declarations))
      ) (sortedNames (builtins.attrNames networkTypes));
    in
    lib.foldl' (
      state: entry:
      if state ? ${entry.name} then
        throw "clusterConfig: network name '${entry.name}' is declared more than once in cluster '${clusterName}' (types '${state.${entry.name}.typeName}' and '${entry.typeName}')"
      else
        state // { ${entry.name} = entry; }
    ) { } entries;

  membershipNetwork =
    {
      definitions,
      clusterName,
      nodeName,
      networkName,
    }:
    definitions.${networkName}
    or (throw "clusterConfig: node '${nodeName}' in cluster '${clusterName}' belongs to unknown network '${networkName}'");

  addressTypeDefinition =
    { config, name }:
    config.extensions.addressTypes.${name}
    or (throw "clusterConfig: unregistered address type '${name}'");

  networkTypeDefinition =
    { config, name }:
    config.extensions.networkTypes.${name}
    or (throw "clusterConfig: unregistered network type '${name}'");

  # Canonical resolved-address entry shape:
  #   { name, type, value }
  # where `value` is the resolved address attrset.
  addressEntries =
    addresses:
    lists.concatMap (
      type:
      let
        typeAddresses = addresses.${type} or { };
      in
      map (
        name:
        {
          inherit name type;
          value = typeAddresses.${name};
        }
      ) (sortedNames (builtins.attrNames typeAddresses))
    ) (sortedNames (builtins.attrNames addresses));

  addressEntriesFor =
    types: addresses:
    builtins.filter (entry: builtins.elem entry.type types) (addressEntries addresses);

  entriesInNetwork =
    { entries, networkName }:
    builtins.filter (entry: (entry.value.network or null) == networkName) entries;

  flatAddressEntry =
    entry:
    entry.value
    // {
      inherit (entry) name;
      addressType = entry.type;
    };

  addressMap =
    entries:
    builtins.listToAttrs (
      map (entry: {
        inherit (entry) name;
        value = entry.value;
      }) entries
    );

  flatAddressMap =
    entries:
    builtins.listToAttrs (
      map (entry: {
        inherit (entry) name;
        value = flatAddressEntry entry;
      }) entries
    );

  matchesTags =
    tags: value:
    lib.all (tag: builtins.elem tag (value.tags or [ ])) tags;

  visibilityOrder = {
    loopback = 0;
    node = 1;
    cluster = 2;
    site = 3;
    public = 4;
  };

  visibilityValue = visibility: visibilityOrder.${visibility};

  minVisibility =
    left: right:
    if visibilityValue left <= visibilityValue right then left else right;

  minVisibilityOf = visibilities: lib.foldl' minVisibility "public" visibilities;

  isLocalVisibility = visibility: visibility == "loopback" || visibility == "node";

  visibility = {
    values = addressMeta.visibilityValues;
    order = visibilityOrder;
    inherit
      visibilityValue
      minVisibility
      minVisibilityOf
      isLocalVisibility
      ;
  };

  metadata = {
    addressFields = addressMeta.metadataFieldNames;
    networkDeclarationFields = networkMetadata.declarationFieldNames;
    networkResolvedFields = networkMetadata.resolvedFieldNames;
  };

  validateHook =
    {
      validator ? null,
      args,
      fallback,
    }:
    if validator == null then fallback else validator args;

  networkDeclaration =
    {
      typeDefinition,
      name,
      declaration,
    }:
    let
      declarationPayload = builtins.intersectAttrs (typeDefinition.declarationOptions or { }) declaration;
    in
    validateHook {
      validator = typeDefinition.validate or null;
      args = {
        inherit name;
        payload = declarationPayload;
      };
      fallback = declarationPayload;
    };

in
{
  inherit cidr ip metadata visibility;

  get = {
    inherit
      sortedNames
      duplicates
      scopeLabel
      addressEntries
      addressEntriesFor
      entriesInNetwork
      flatAddressEntry
      addressMap
      flatAddressMap
      clusterDefinition
      nodeDefinition
      networkDefinitions
      membershipNetwork
      addressTypeDefinition
      networkTypeDefinition
      ;
    cluster = clusterDefinition;
    node = nodeDefinition;
    addressType = addressTypeDefinition;
    networkType = networkTypeDefinition;
  };

  selectors = {
    inherit matchesTags;
  };

  validate = {
    hook = validateHook;
    inherit networkDeclaration;
  };
}
