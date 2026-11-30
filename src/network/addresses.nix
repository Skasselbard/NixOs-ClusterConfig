# Framework-internal address resolver.
#
# Providers return only type-defined payloads. This module owns strict name
# matching, type validation delegation, metadata assembly, uniqueness, and the
# one-level `resolveAddress` helper. It is intentionally not exported through
# clusterlib: provider code must use the resolver passed into its callbacks.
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
      throw "node '${nodeName}' does not exist in cluster '${clusterName}'";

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
        in
        if declaredNames == [ ] && resolvedNames == [ ] then
          { }
        else if provider.type == null then
          throw "address provider '${providerName}' does not declare a type"
        else if missing != [ ] then
          throw "address provider '${providerName}' did not resolve declared address(es): ${lib.concatStringsSep ", " missing}"
        else if extra != [ ] then
          throw "address provider '${providerName}' resolved undeclared address(es): ${lib.concatStringsSep ", " extra}"
        else
          attrsets.mapAttrs (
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
                  inherit providerName name payload;
                  type = provider.type;
                };
            }
          ) resolvedAddresses;

      # Every declared input produces exactly one resolver invocation. An
      # inputless provider has the single synthetic input `null`.
      inputsFor =
        providerName:
        let
          provider = providers.${providerName};
          branch = provider.${scope} or null;
          providerConfig = network.${providerName} or { };
        in
        if branch == null then
          [ ]
        else if branch.inputOptions == null then
          [ { input = null; inputConfig = providerConfig; } ]
        else
          map (input: { inherit input; inputConfig = providerConfig.${input}; }) (attrNames providerConfig);

      # Alias support is deliberately one level deep: the target must be found
      # unambiguously and is resolved by its own concrete provider.
      resolveAddress =
        { scope, nodeName ? null, addressName }:
        let
          targetScope = scope;

          targetNodeName =
            if targetScope == "node" then
              if targetNodeName == null then
                throw "resolveAddress: nodeName is required for node scope"
              else
                targetNodeName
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
          candidates = lib.concatMap (
            providerName:
            let
              provider = providers.${providerName};
              branch = provider.${targetScope} or null;
              providerConfig = targetNetwork.${providerName} or { };
              inputs =
                if branch == null then
                  [ ]
                else if branch.inputOptions == null then
                  [ { input = null; inputConfig = providerConfig; } ]
                else
                  map (input: { inherit input; inputConfig = providerConfig.${input}; }) (attrNames providerConfig);
              matches = filter (candidate: (candidate.inputConfig.addresses or { }) ? ${addressName}) inputs;
            in
            if branch == null then
              [ ]
            else
              map (candidate: candidate // { inherit providerName providerConfig; }) matches
          ) (providerNames config);
        in
        if builtins.length candidates != 1 then
          throw "resolveAddress: expected exactly one address '${addressName}' in ${targetScope} scope, found ${toString (builtins.length candidates)}"
        else
          let
            candidate = builtins.head candidates;
            entries = callResolve {
              scope = targetScope;
              inherit (candidate) providerName providerConfig input;
              declared = candidate.inputConfig.addresses or { };
              nodeName = targetNodeName;
              nodeConfig = targetNodeConfig;
              inherit resolveAddress;
            };
          in
          entries.${addressName}.value;

    in
    let
      allEntries = lib.concatMap (
        providerName:
        map (
          inputInfo:
          callResolve {
            inherit scope providerName;
            providerConfig = network.${providerName} or { };
            inherit (inputInfo) input;
            declared = inputInfo.inputConfig.addresses or { };
            inherit nodeName nodeConfig;
            inherit resolveAddress;
          }
        ) (inputsFor providerName)
      ) (providerNames config);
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
