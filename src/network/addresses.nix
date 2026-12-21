# Framework-internal address resolver.
#
# Collects provider declarations from network memberships, network declarations,
# and standalone address-type roots. It merges provider inputs with Nix option
# semantics, enriches declarations with network-derived linked fields, invokes
# concrete/alias providers, validates placement/type/network membership, and
# assembles the resolved type-grouped view.
{ lib }:

let

  attrsets = lib.attrsets;
  lists = lib.lists;

  filter = builtins.filter;
  attrNames = builtins.attrNames;
  elem = builtins.elem;
  isAttrs = builtins.isAttrs;

  sortedNames = names: lib.sort builtins.lessThan names;

  placements = import ./providerPlacements.nix { inherit lib; };

  metadataFields = [
    "provider"
    "input"
    "network"
    "tags"
    "intents"
  ];

  payloadOf = entry: builtins.removeAttrs entry.value metadataFields;

  metadataOf =
    declaration:
    {
      tags = declaration.tags or [ ];
      intents = {
        visibility = (declaration.intents or { }).visibility or "cluster";
      };
    };

  getNodeDefinition =
    config: clusterName: nodeName:
    let
      cluster = config.domain.clusters.${clusterName}
        or (throw "clusterConfig: cluster '${clusterName}' does not exist");
    in
    if cluster.machines ? ${nodeName} then
      cluster.machines.${nodeName}
    else if (cluster.vms or { }) ? ${nodeName} then
      cluster.vms.${nodeName}
    else
      throw "resolveAddress: node '${nodeName}' does not exist in cluster '${clusterName}'";

  resolveScope =
    {
      config,
      clusterConfig,
      scope,
      clusterName,
      nodeName ? null,
      nodeConfig ? null,
      network,
    }:
    let
      typeDefinition =
        addressTypeName:
        config.extensions.addressTypes.${addressTypeName}
        or (throw "clusterConfig: unregistered address type '${addressTypeName}'");

      normalizePayload =
        { providerName, name, addressType, payload }:
        let
          validator = (typeDefinition addressType).validate;
        in
        if validator == null then
          payload
        else
          validator { inherit providerName name payload; };

      callResolve =
        {
          group,
          resolveAddress,
          targetClusterConfig ? clusterConfig,
          targetNodeConfig ? nodeConfig,
          targetNodeName ? nodeName,
        }:
        let
          groupScope = group.scope or scope;
          branch = group.provider.${groupScope};
          scopeArgs =
            {
              inherit clusterConfig providerConfig input addressContexts resolveAddress;
              scope = groupScope;
            }
            // (if groupScope == "node" then
              {
                inherit nodeName nodeConfig;
              }
            else
              { });
          providerConfig = group.providerConfig;
          input = group.input;
          addressContexts = group.addressContexts;
          resolved =
            if branch.resolve == null then
              { addresses = { }; }
            else
              branch.resolve scopeArgs;
          resolvedAddresses =
            if isAttrs resolved && resolved ? addresses && isAttrs resolved.addresses then
              resolved.addresses
            else
              throw "address provider '${group.providerName}' must return { addresses = { ... }; }";
          declaredNames = sortedNames (attrNames group.addresses);
          resolvedNames = sortedNames (attrNames resolvedAddresses);
          missing = filter (name: !(elem name resolvedNames)) declaredNames;
          extra = filter (name: !(elem name declaredNames)) resolvedNames;
          label =
            if groupScope == "node" then
              "node '${nodeName}' in cluster '${clusterName}'"
            else
              "cluster '${clusterName}'";
        in
        if missing != [ ] then
          throw "address provider '${group.providerName}' did not resolve declared address(es) in ${label}: ${lib.concatStringsSep ", " missing}"
        else if extra != [ ] then
          throw "address provider '${group.providerName}' resolved undeclared address(es) in ${label}: ${lib.concatStringsSep ", " extra}"
        else
          resolvedAddresses;

      buildEntry =
        { group, context, normalized }:
        let
          declaration = group.addresses.${normalized.name or ""} or { };
          resolved =
            metadataOf declaration
            // {
              provider = group.providerName;
              input = group.input;
              network = context.network or null;
            }
            // normalized.payload;
          validated =
            if context.placement == "network" then
              let
                networkTypeDef = config.extensions.networkTypes.${context.networkType};
                networkWithName = context.networkDefinition // { name = context.network; };
              in
              if networkTypeDef.validateAddress == null then
                resolved
              else
                networkTypeDef.validateAddress {
                  network = networkWithName;
                  address = resolved;
                }
            else
              resolved;
        in
        {
          type = context.addressType;
          value = validated;
        };

      resolveConcreteGroup =
        { group, resolveAddress }:
        let
          resolvedAddresses = callResolve { inherit group resolveAddress; };
        in
        lib.mapAttrsToList (
          name: payload:
          let
            context = group.addressContexts.${name};
            normalizedPayload = normalizePayload {
              providerName = group.providerName;
              inherit name payload;
              addressType = context.addressType;
            };
            declaration = group.addresses.${name};
            entry = {
              type = context.addressType;
              value =
                metadataOf declaration
                // {
                  provider = group.providerName;
                  input = group.input;
                  network = context.network or null;
                }
                // normalizedPayload;
            };
            validated =
              if context.placement == "network" then
                let
                  networkTypeDef = config.extensions.networkTypes.${context.networkType};
                  networkWithName = context.networkDefinition // { name = context.network; };
                in
                if networkTypeDef.validateAddress == null then
                  entry.value
                else
                  networkTypeDef.validateAddress {
                    network = networkWithName;
                    address = entry.value;
                  }
              else
                entry.value;
          in
          {
            inherit name;
            type = context.addressType;
            value = validated;
            context = context;
          }
        ) resolvedAddresses;

      resolveAliasGroup =
        { group, resolveAddress }:
        let
          resolvedAddresses = callResolve { inherit group resolveAddress; };
        in
        lib.mapAttrsToList (
          name: wrapper:
          let
            context = group.addressContexts.${name};
            fields = if isAttrs wrapper then sortedNames (attrNames wrapper) else [ ];
            allowed =
              elem fields [ [ "network" "payload" "type" ] ]
              || elem fields [ [ "payload" "type" ] ];
            wrapperType = wrapper.type or null;
            wrapperNetwork = wrapper.network or null;
          in
          if !isAttrs wrapper || !allowed then
            throw "address provider '${group.providerName}' is an alias and must resolve each address to { type, payload, network; }"
          else if !(builtins.isString wrapperType) || wrapperType == "" then
            throw "address provider '${group.providerName}' resolved alias '${name}' without a non-empty type"
          else if wrapperType != context.addressType then
            throw "address provider '${group.providerName}' alias '${name}' has type '${wrapperType}', expected '${context.addressType}'"
          else if wrapperNetwork != (context.network or null) then
            throw "address provider '${group.providerName}' alias '${name}' resolves in network '${toString wrapperNetwork}', expected '${toString (context.network or null)}'"
          else
            let
              normalizedPayload = normalizePayload {
                providerName = group.providerName;
                inherit name;
                addressType = context.addressType;
                payload = wrapper.payload;
              };
              declaration = group.addresses.${name};
              entry = {
                type = wrapperType;
                value =
                  metadataOf declaration
                  // {
                    provider = group.providerName;
                    input = group.input;
                    network = context.network or null;
                  }
                  // normalizedPayload;
              };
              validated =
                if context.placement == "network" then
                  let
                    networkTypeDef = config.extensions.networkTypes.${context.networkType};
                    networkWithName = context.networkDefinition // { name = context.network; };
                  in
                  if networkTypeDef.validateAddress == null then
                    entry.value
                  else
                    networkTypeDef.validateAddress {
                      network = networkWithName;
                      address = entry.value;
                    }
                else
                  entry.value;
            in
            {
              inherit name;
              type = wrapperType;
              value = validated;
              context = context;
            }
        ) resolvedAddresses;

      # Resolve concrete target entries only (used by alias providers). Aliases
      # never resolve other aliases, so this function never recurses through
      # the alias-inclusive view.
      resolveTargetConcrete =
        { targetScope, targetNodeName ? null, targetNodeConfig ? null }:
        let
          targetNodeDefinition =
            if targetScope == "node" then
              getNodeDefinition config clusterName targetNodeName
            else
              null;
          targetNetwork =
            if targetScope == "node" then
              targetNodeDefinition.network or { }
            else
              (config.domain.clusters.${clusterName}.network or { });
          targetGroups = placements.groupPlacements {
            inherit config clusterName;
            scope = targetScope;
            nodeName = targetNodeName;
            network = targetNetwork;
          };
          concreteGroups = filter (group: group.provider.addressTypes != null) targetGroups;
          aliasGroups = filter (group: group.provider.addressTypes == null) targetGroups;
          resolved =
            lists.concatMap (
              group:
              resolveConcreteGroup {
                inherit group;
                resolveAddress = resolveAddress;
              }
            ) concreteGroups;
          aliasNames = lists.unique (
            lists.concatMap (group: attrNames group.addresses) aliasGroups
          );
          targetLabel =
            if targetScope == "node" then
              "node '${targetNodeName}' in cluster '${clusterName}'"
            else
              "cluster '${clusterName}'";
        in
        {
          inherit resolved aliasNames targetLabel;
        };

      resolveAddress =
        {
          scope,
          nodeName ? null,
          addressName,
          expectedNetwork ? "__any",
          expectedAddressType ? null,
        }:
        let
          targetScope = scope;
          targetNodeConfiguration =
            if targetScope == "node" then
              let
                nodeDef = getNodeDefinition config clusterName nodeName;
              in
              nodeDef.nixosConfiguration.config
            else
              nodeConfig;
          target =
            resolveTargetConcrete {
              inherit targetScope;
              targetNodeName = if targetScope == "node" then nodeName else null;
              targetNodeConfig = targetNodeConfiguration;
            };
          matching = filter (entry: entry.name == addressName) target.resolved;
          available = sortedNames (lists.unique (map (entry: entry.name) target.resolved));
        in
        if !(builtins.isString addressName) || addressName == "" then
          throw "resolveAddress: addressName must be a non-empty string"
        else if builtins.length matching > 1 then
          throw "resolveAddress: duplicate concrete address '${addressName}' in ${target.targetLabel}"
        else if matching != [ ] then
          let
            entry = builtins.head matching;
            context = entry.context;
            networkOk =
              expectedNetwork == "__any" || (context.network or null) == expectedNetwork;
            typeOk = expectedAddressType == null || entry.type == expectedAddressType;
          in
          if !networkOk then
            throw "resolveAddress: address '${addressName}' in ${target.targetLabel} belongs to network '${toString (context.network or null)}', expected '${toString expectedNetwork}'"
          else if !typeOk then
            throw "resolveAddress: address '${addressName}' in ${target.targetLabel} has type '${entry.type}', expected '${expectedAddressType}'"
          else
            {
              type = entry.type;
              network = context.network or null;
              payload = payloadOf entry;
            }
        else if elem addressName target.aliasNames then
          throw "resolveAddress: address '${addressName}' in ${target.targetLabel} is provided by an alias and cannot be used as an alias target"
        else
          throw "resolveAddress: no concrete address '${addressName}' in ${target.targetLabel}; available concrete addresses: ${
            if available == [ ] then "none" else lib.concatStringsSep ", " available
          }";

      groups = placements.groupPlacements {
        inherit config clusterName scope nodeName network;
      };
      concreteGroups = filter (group: group.provider.addressTypes != null) groups;
      aliasGroups = filter (group: group.provider.addressTypes == null) groups;
      concreteEntries = lists.concatMap (
        group: resolveConcreteGroup { inherit group resolveAddress; }
      ) concreteGroups;
      aliasEntries = lists.concatMap (
        group: resolveAliasGroup { inherit group resolveAddress; }
      ) aliasGroups;
      allEntries = concreteEntries ++ aliasEntries;
      entryNames = map (entry: entry.name) allEntries;
      duplicateNames = lib.unique (
        builtins.filter (
          name: builtins.length (builtins.filter (other: other == name) entryNames) > 1
        ) entryNames
      );
    in
    if duplicateNames != [ ] then
      throw "clusterConfig: duplicate ${scope} address name '${builtins.head duplicateNames}' in ${
        if scope == "node" then "node '${nodeName}' of cluster '${clusterName}'" else "cluster '${clusterName}'"
      }"
    else
      lib.foldl' (
        state: entry:
        let
          typeName = entry.type;
          existing = state.${typeName} or { };
        in
        state // { ${typeName} = existing // { ${entry.name} = entry.value; }; }
      ) { } allEntries;

in
{
  inherit resolveScope;
}
