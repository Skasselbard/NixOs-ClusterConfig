# Framework-internal address resolver.
#
# Concrete providers return only type-defined payloads. Alias providers have
# `type = null` and return { type, payload; } entries from `resolveAddress`.
# This module owns strict name matching, type validation delegation, metadata
# assembly, uniqueness, and the one-level alias target lookup. It is
# intentionally not exported through clusterlib: provider code must use the
# resolver passed into its callbacks.
{ lib }:

let

  attrsets = lib.attrsets;

  filter = builtins.filter;
  attrNames = builtins.attrNames;
  elem = builtins.elem;
  isAttrs = builtins.isAttrs;

  sortedNames = names: lib.sort builtins.lessThan names;

  providerNames = config: attrNames config.extensions.addressProviders;

  # Payload validation belongs to the registered address type. The resolver
  # only enforces that the type exists and that the provider returned exactly
  # the declared names.
  # Framework-owned metadata comes from the declaration. Providers never set
  # these fields and aliases must not inherit them from their target.
  metadata =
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
      cluster = config.domain.clusters.${clusterName} or (throw "cluster '${clusterName}' does not exist");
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
      providers = config.extensions.addressProviders;

      # `type = null` is the alias marker. Concrete providers always have a
      # registered type; aliases inherit the target entry's type per address.
      concreteProviderNames = filter (name: providers.${name}.type != null) (providerNames config);
      aliasProviderNames = filter (name: providers.${name}.type == null) (providerNames config);

      normalizePayload =
        { providerName, type, name, payload }:
        let
          typeDefinition =
            config.extensions.addressTypes.${type}
              or (throw "address provider '${providerName}' uses unregistered address type '${type}'");
          validate = typeDefinition.validate;
        in
        if validate == null then
          payload
        else
          validate { inherit providerName name payload; };

      scopeArgs =
        {
          scope,
          providerConfig,
          input,
          nodeName ? null,
          nodeConfig ? null,
          resolveAddress,
        }:
        if scope == "node" then
          {
            inherit
              clusterConfig
              nodeName
              nodeConfig
              providerConfig
              input
              resolveAddress
              ;
          }
        else
          {
            inherit
              clusterConfig
              providerConfig
              input
              resolveAddress
              ;
          };

      # Resolve one provider input and wrap each payload with framework
      # metadata. This is the only place that enforces strict name matching.
      callResolve =
        {
          scope,
          providerName,
          providerConfig,
          input,
          declared,
          nodeName ? null,
          nodeConfig ? null,
          resolveAddress,
        }:
        let
          provider = providers.${providerName};
          branch = provider.${scope} or null;
          resolved =
            if branch.resolve == null then
              { addresses = { }; }
            else
              branch.resolve (
                scopeArgs {
                  inherit
                    scope
                    providerConfig
                    input
                    nodeName
                    nodeConfig
                    resolveAddress
                    ;
                }
              );
          resolvedAddresses =
            if isAttrs resolved && resolved ? addresses && isAttrs resolved.addresses then
              resolved.addresses
            else
              throw "address provider '${providerName}' must return { addresses = { ... }; }";
          declaredNames = sortedNames (attrNames declared);
          resolvedNames = sortedNames (attrNames resolvedAddresses);
          missing = filter (name: !(elem name resolvedNames)) declaredNames;
          extra = filter (name: !(elem name declaredNames)) resolvedNames;

          entryFor =
            name: payload:
            {
              type = provider.type;
              value =
                {
                  provider = providerName;
                  inherit input;
                }
                // metadata declared.${name}
                // normalizePayload {
                  inherit providerName name;
                  type = provider.type;
                  inherit payload;
                };
            };

          # Alias resolvers return the wrapper produced by `resolveAddress`.
          # Enforce that wrapper here so alias providers cannot accidentally
          # return a concrete payload or an untyped entry.
          aliasEntryFor =
            name: entry:
            let
              fields = if isAttrs entry then sortedNames (attrNames entry) else [ ];
            in
            if !(isAttrs entry) || fields != [ "payload" "type" ] then
              throw "address provider '${providerName}' is an alias and must resolve each address to { type, payload; }"
            else if !(builtins.isString entry.type) || entry.type == "" then
              throw "address provider '${providerName}' resolved alias '${name}' without a non-empty type"
            else
              {
                type = entry.type;
                value =
                  {
                    provider = providerName;
                    inherit input;
                  }
                  // metadata declared.${name}
                  // normalizePayload {
                    inherit providerName name;
                    type = entry.type;
                    payload = entry.payload;
                  };
              };
        in
        if declaredNames == [ ] && resolvedNames == [ ] then
          { }
        else if missing != [ ] then
          throw "address provider '${providerName}' did not resolve declared address(es): ${lib.concatStringsSep ", " missing}"
        else if extra != [ ] then
          throw "address provider '${providerName}' resolved undeclared address(es): ${lib.concatStringsSep ", " extra}"
        else if provider.type == null then
          attrsets.mapAttrs aliasEntryFor resolvedAddresses
        else
          attrsets.mapAttrs entryFor resolvedAddresses;

      # Every declared input produces exactly one resolver invocation. An
      # inputless provider has the single synthetic input `null`.
      inputsFor =
        { providerName, targetScope, targetNetwork }:
        let
          provider = providers.${providerName};
          branch = provider.${targetScope} or null;
          providerConfig = targetNetwork.${providerName} or { };
        in
        if branch == null then
          [ ]
        else if branch.inputOptions == null then
          [ { input = null; inputConfig = providerConfig; } ]
        else
          map (input: { inherit input; inputConfig =
              providerConfig.${input};
            }) (attrNames providerConfig);

      # Resolve all declared inputs for one provider. The output is a list of
      # per-input maps so the final fold can keep the existing duplicate-name
      # diagnostics.
      resolveProviderEntries =
        {
          providerName,
          targetScope,
          targetNetwork,
          targetNodeName ? null,
          targetNodeConfig ? null,
        }:
        map (
          inputInfo:
          callResolve {
            scope = targetScope;
            inherit providerName;
            providerConfig = targetNetwork.${providerName} or { };
            inherit (inputInfo) input;
            declared = inputInfo.inputConfig.addresses or { };
            nodeName = targetNodeName;
            nodeConfig = targetNodeConfig;
            inherit resolveAddress;
          }
        ) (inputsFor { inherit providerName targetScope; targetNetwork = targetNetwork; });

      # The concrete-only view is safe to read from an alias resolver. It
      # never contains an alias provider, so resolving an alias cannot force
      # the view that contains that alias.
      concreteEntriesFor =
        {
          targetScope,
          targetNetwork,
          targetNodeName ? null,
          targetNodeConfig ? null,
        }:
        lib.concatMap (
          providerName:
          resolveProviderEntries {
            inherit providerName targetScope targetNetwork targetNodeName targetNodeConfig;
          }
        ) concreteProviderNames;

      # Build a name -> resolved-entry map for a concrete view and reject
      # duplicate concrete names while doing so.
      concreteIndexFor =
        {
          targetScope,
          targetNetwork,
          targetNodeName ? null,
          targetNodeConfig ? null,
          targetLabel,
        }:
        let
          entries = concreteEntriesFor {
            inherit targetScope targetNetwork targetNodeName targetNodeConfig;
          };
        in
        lib.foldl' (
          state: entryGroup:
          attrsets.foldlAttrs (
            state: name: entry:
            if state ? ${name} then
              throw "resolveAddress: duplicate concrete address '${name}' in ${targetLabel}"
            else
              state // { ${name} = entry; }
          ) state entryGroup
        ) { } entries;

      # Alias declarations are checked only for diagnostics. They are not
      # resolved by `resolveAddress`; aliases cannot target aliases.
      aliasDeclaredNamesFor =
        {
          targetScope,
          targetNetwork,
        }:
        lib.concatMap (
          providerName:
          lib.concatMap (
            inputInfo: attrNames (inputInfo.inputConfig.addresses or { })
          ) (inputsFor { inherit providerName targetScope targetNetwork; })
        ) aliasProviderNames;

      payloadOf = entry: builtins.removeAttrs entry.value [ "provider" "input" "tags" "intents" ];

      # Alias target lookup. A node target can be a machine or VM; the target
      # scope's concrete providers are resolved on demand, never the full
      # alias-inclusive view.
      resolveAddress =
        { scope, nodeName ? null, addressName }:
        let
          targetScope = scope;
          targetNodeName =
            if targetScope == "node" then
              if nodeName == null then
                throw "resolveAddress: nodeName is required for node scope"
              else
                nodeName
            else
              null;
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
          targetNodeConfig =
            if targetScope == "node" then
              targetNodeDefinition.nixosConfiguration.config
            else
              null;
          targetLabel =
            if targetScope == "node" then
              "node '${targetNodeName}' in cluster '${clusterName}'"
            else
              "cluster '${clusterName}'";
          targetEntries = concreteIndexFor {
            inherit targetScope targetNetwork targetNodeName targetNodeConfig targetLabel;
          };
          aliasNames = aliasDeclaredNamesFor { inherit targetScope targetNetwork; };
          available = sortedNames (attrNames targetEntries);
        in
        if targetEntries ? ${addressName} && elem addressName aliasNames then
          throw "resolveAddress: address '${addressName}' in ${targetLabel} is ambiguous between a concrete provider and an alias"
        else if targetEntries ? ${addressName} then
          let
            entry = targetEntries.${addressName};
          in
          {
            inherit (entry) type;
            payload = payloadOf entry;
          }
        else if elem addressName aliasNames then
          throw "resolveAddress: address '${addressName}' in ${targetLabel} is provided by an alias and cannot be used as an alias target"
        else
          throw "resolveAddress: no concrete address '${addressName}' in ${targetLabel}; available concrete addresses: ${
            if available == [ ] then "none" else lib.concatStringsSep ", " available
          }";

    in
    let
      currentConcreteEntries = concreteEntriesFor {
        targetScope = scope;
        targetNetwork = network;
        targetNodeName = nodeName;
        targetNodeConfig = nodeConfig;
      };
      currentAliasEntries = lib.concatMap (
        providerName:
        resolveProviderEntries {
          inherit providerName;
          targetScope = scope;
          targetNetwork = network;
          targetNodeName = nodeName;
          targetNodeConfig = nodeConfig;
        }
      ) aliasProviderNames;
      allEntries = currentConcreteEntries ++ currentAliasEntries;
    in
    # Address names are unique across providers, inputs, and types in one
    # scope. The type is the first key of the resolved view.
    lib.foldl' (
      state: entries:
      attrsets.foldlAttrs (
        state: name: entry:
        let
          type = entry.type;
          existing = state.${type} or { };
          duplicate = lib.any (otherType: (state.${otherType} or { }) ? ${name}) (attrNames state);
        in
        if duplicate then
          throw "clusterConfig: duplicate ${scope} address name '${name}'"
        else
          state // { ${type} = existing // { ${name} = entry.value; }; }
      ) state entries
    ) { } allEntries;

in
{
  inherit resolveScope;
}
