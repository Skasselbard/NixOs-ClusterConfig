# Collects provider declarations from all network/standalone placements, merges
# shared provider inputs using Nix option semantics, and derives per-address
# network context. Shared by address resolution, provider module injection,
# keepalived, and deployment target resolution.
{ lib }:

let

  attrsets = lib.attrsets;
  lists = lib.lists;

  attrNames = builtins.attrNames;
  isAttrs = builtins.isAttrs;
  isOption = value: isAttrs value && (value._type or null) == "option";

  sortedNames = names: lib.sort builtins.lessThan names;

  networkDefinitions =
    { config, clusterName }:
    let
      cluster = config.domain.clusters.${clusterName}
        or (throw "clusterConfig: cluster '${clusterName}' does not exist");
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
        ) (sortedNames (attrNames declarations))
      ) (attrNames networkTypes);
    in
    lib.foldl' (
      state: entry:
      if state ? ${entry.name} then
        throw "clusterConfig: network name '${entry.name}' is declared more than once in cluster '${clusterName}' (types '${state.${entry.name}.typeName}' and '${entry.typeName}')"
      else
        state // { ${entry.name} = entry; }
    ) { } entries;

  definitionByAddressType =
    config: addressTypeName:
    config.extensions.addressTypes.${addressTypeName}
    or (throw "clusterConfig: unregistered address type '${addressTypeName}'");

  enrichPlacementAddresses =
    { config, providerName, provider, context, addresses, input ? null }:
    let
      typeDefinition = definitionByAddressType config context.addressType;
      networkTypeDefinition =
        if context.placement == "network" then
          config.extensions.networkTypes.${context.networkType}
          or (throw "clusterConfig: unregistered network type '${context.networkType}'")
        else
          null;
      allowPlacement = builtins.elem context.placement (typeDefinition.placements or [ ]);
      providerSupports =
        provider.addressTypes == null || builtins.elem context.addressType provider.addressTypes;
      networkSupports =
        context.placement != "network"
        || builtins.elem context.addressType (networkTypeDefinition.addressTypes or [ ]);
      linkedFields = typeDefinition.networkLinkedFields or [ ];
      enrichOne =
        name: raw:
        let
          placementLabel =
            if context.placement == "network" then
              "network '${context.network}'"
            else
              "standalone '${context.addressType}'";
          setLinked = builtins.filter (
            field: (raw.${field} or null) != null
          ) linkedFields;
          derived =
            if context.placement == "network" then
              if networkTypeDefinition.deriveAddress == null then
                throw "clusterConfig: network type '${context.networkType}' does not implement deriveAddress for address '${name}' in network '${context.network}'"
              else
                networkTypeDefinition.deriveAddress {
                  network = context.networkDefinition;
                  address = raw;
                }
            else
              { };
          unknownDerived =
            if context.placement == "network" then
              builtins.filter (field: !(builtins.elem field linkedFields)) (attrNames derived)
            else
              [ ];
          missingDerived =
            if context.placement == "network" then
              builtins.filter (field: !(derived ? ${field}) || derived.${field} == null) linkedFields
            else
              [ ];
        in
        if !allowPlacement then
          throw "clusterConfig: address type '${context.addressType}' does not allow ${context.placement} placement (used by '${name}' in ${placementLabel})"
        else if !providerSupports then
          throw "clusterConfig: address provider '${providerName}' does not support address type '${context.addressType}' (used by '${name}' in ${placementLabel})"
        else if !networkSupports then
          throw "clusterConfig: network type '${context.networkType}' does not allow address type '${context.addressType}'"
        else if context.placement == "network" && setLinked != [ ] then
          throw "clusterConfig: address '${name}' in ${placementLabel} must not set network-linked field(s) ${lib.concatStringsSep ", " setLinked}; they are derived from the network"
        else if unknownDerived != [ ] then
          throw "clusterConfig: network type '${context.networkType}' derived unknown address field(s) ${lib.concatStringsSep ", " unknownDerived} for '${name}'"
        else if missingDerived != [ ] then
          throw "clusterConfig: network type '${context.networkType}' did not derive required address field(s) ${lib.concatStringsSep ", " missingDerived} for '${name}'"
        else
          let
            enrichedDeclaration =
              raw
              // derived
              // {
                addressType = context.addressType;
                network = context.network or null;
              };
            hookResult =
              if provider.validateDeclaration == null then
                true
              else
                provider.validateDeclaration {
                  inherit providerName input;
                  scope = context.scope or null;
                  placement = context.placement;
                  addressType = context.addressType;
                  network = context.network or null;
                  networkDefinition = context.networkDefinition or null;
                  declaration = enrichedDeclaration;
                };
          in
          if hookResult == false then
            throw "clusterConfig: address '${name}' from provider '${providerName}' was rejected by its validateDeclaration hook"
          else
            {
              declaration = raw;
              value = enrichedDeclaration;
              context = context // {
                inherit providerName;
              };
            };
    in
    lib.mapAttrs enrichOne addresses;

  collectPlacements =
    { config, clusterName, scope, nodeName ? null, network }:
    let
      providers = config.extensions.addressProviders;
      addressTypes = config.extensions.addressTypes;
      providerNames = attrNames providers;
      networks = networkDefinitions { inherit config clusterName; };

      providerEntries =
        { context, scopeConfig }:
        lists.concatMap (
          providerName:
          let
            provider = providers.${providerName};
            branch = provider.${scope} or null;
            declaration = scopeConfig.${providerName} or null;
          in
          if branch == null || declaration == null then
            [ ]
          else if branch.inputOptions == null then
            if (declaration.addresses or { }) == { } then
              [ ]
            else
              [
                {
                  inherit providerName provider branch context scope;
                  input = null;
                  inputConfig = declaration;
                  addresses = declaration.addresses or { };
                }
              ]
          else
            map (
              input:
              let
                inputConfig = declaration.${input};
              in
              {
                inherit providerName provider branch context scope input inputConfig;
                addresses = inputConfig.addresses or { };
              }
            ) (sortedNames (attrNames declaration))
        ) providerNames;

      networkPlacements = lists.concatMap (
        networkEntry:
        let
          context = {
            scope = "cluster";
            placement = "network";
            addressType = networkEntry.addressType;
            network = networkEntry.name;
            networkType = networkEntry.typeName;
            networkDefinition = networkEntry.declaration;
          };
        in
        providerEntries {
          inherit context;
          scopeConfig = networkEntry.declaration;
        }
      ) (builtins.attrValues networks);

      standalonePlacements = lists.concatMap (
        typeName:
        let
          typeDefinition = addressTypes.${typeName};
          hasPlacement = builtins.elem "standalone" (typeDefinition.placements or [ ]);
          root = network.${typeName} or { };
          context = {
            inherit scope;
            placement = "standalone";
            addressType = typeName;
            network = null;
            networkType = null;
            networkDefinition = null;
          };
        in
        if hasPlacement then
          providerEntries { inherit context; scopeConfig = root; }
        else
          [ ]
      ) (sortedNames (attrNames addressTypes));

      networkPlacementsForNode =
        if scope != "node" then
          [ ]
        else
          let
            memberships = network.networks or { };
          in
          lists.concatMap (
            membershipName:
            let
              networkEntry =
                networks.${membershipName}
                or (throw "clusterConfig: node '${nodeName}' in cluster '${clusterName}' belongs to unknown network '${membershipName}'");
              context = {
                scope = "node";
                placement = "network";
                addressType = networkEntry.addressType;
                network = membershipName;
                networkType = networkEntry.typeName;
                networkDefinition = networkEntry.declaration;
              };
            in
            providerEntries {
              inherit context;
              scopeConfig = memberships.${membershipName};
            }
          ) (sortedNames (attrNames memberships));
    in
    if scope == "cluster" then
      networkPlacements ++ standalonePlacements
    else
      networkPlacementsForNode ++ standalonePlacements;

  # Merge evaluated provider input options using normal Nix option merge
  # semantics. Defaults from each placement are stripped first; identical
  # scalar declarations are collapsed so shared values agree without a false
  # conflict, while differing scalars reach the module system and error.
  stripDefaults =
    defaults: value:
    if isAttrs value && isAttrs defaults then
      let
        keys = attrNames value;
        entries = lib.concatMap (
          key:
          let
            result = stripDefaults (defaults.${key} or null) value.${key};
          in
          if result.keep then [ { name = key; value = result.value; } ] else [ ]
        ) keys;
      in
      if entries == [ ] then
        { keep = false; }
      else
        { keep = true; value = builtins.listToAttrs entries; }
    else if builtins.isList value then
      { keep = true; inherit value; }
    else if value == defaults then
      { keep = false; }
    else
      { keep = true; inherit value; };

  # Merge one explicit input fragment against values already seen, collapsing
  # identical scalars while leaving list definitions separate for option merge.
  recurse =
    seen: value:
    if isAttrs value && isAttrs seen then
      let
        entries = lib.concatMap (
          key:
          let
            entry =
              if seen ? ${key} then
                if isAttrs value.${key} && isAttrs seen.${key} then
                  recurse seen.${key} value.${key}
                else if builtins.isList value.${key} then
                  { keep = true; value = value.${key}; }
                else if value.${key} == seen.${key} then
                  { keep = false; }
                else
                  { keep = true; value = value.${key}; }
              else
                { keep = true; value = value.${key}; };
          in
          if entry.keep then [ { name = key; value = entry.value; } ] else [ ]
        ) (attrNames value);
      in
      if entries == [ ] then
        { keep = false; }
      else
        { keep = true; value = builtins.listToAttrs entries; }
    else if builtins.isList value then
      { keep = true; value = value; }
    else if seen == value then
      { keep = false; }
    else
      { keep = true; value = value; };

  mergeSeen =
    seen: value:
    if isAttrs seen && isAttrs value then
      seen // builtins.mapAttrs (key: child: mergeSeen (seen.${key} or null) child) value
    else
      value;

  optionsDefaults =
    inputOptions:
    let
      evaluated = lib.evalModules {
        modules = [ { options = inputOptions; } ];
      };
      defaultsAt =
        tree: path:
        builtins.listToAttrs (
          lib.concatMap (
            name:
            let
              node = tree.${name};
            in
            if isOption node then
              if node ? default then
                [
                  {
                    inherit name;
                    value = lib.attrByPath (path ++ [ name ]) null evaluated.config;
                  }
                ]
              else
                [ ]
            else if isAttrs node then
              [ { inherit name; value = defaultsAt node (path ++ [ name ]); } ]
            else
              [ ]
          ) (attrNames tree)
        );
    in
    defaultsAt inputOptions [ ];

  mergeInputFragments =
    { providerName, provider, scope, input, placements, addressContexts }:
    let
      branch = provider.${scope};
      inputOptions = branch.inputOptions;
      defaults = if inputOptions == null then { } else optionsDefaults inputOptions;
      fragments = map (
        placement:
        let
          raw = removeAttrs placement.inputConfig [ "addresses" ];
          stripped = stripDefaults defaults raw;
        in
        if stripped.keep then stripped.value else { }
      ) placements;
      folded = lib.foldl' (
        state: fragment:
        let
          deduped = recurse state.seen fragment;
        in
        if deduped.keep then
          {
            seen = mergeSeen state.seen deduped.value;
            definitions = state.definitions ++ [ deduped.value ];
          }
        else
          state
      ) { seen = { }; definitions = [ ]; } fragments;
      merged =
        if inputOptions == null then
          { }
        else
          (lib.evalModules {
            modules = [ { options = inputOptions; } ]
              ++ map (fragment: { config = fragment; }) folded.definitions;
          }).config;
    in
    if provider.mergeInput == null then
      merged
    else
      provider.mergeInput {
        inherit providerName scope input;
        definitions = folded.definitions;
        inherit merged addressContexts;
      };

  groupPlacements =
    { config, clusterName, scope, nodeName ? null, network }:
    let
      placements = collectPlacements { inherit config clusterName scope nodeName network; };
      keyOf = placement: "${placement.providerName}\u0000${if placement.input == null then "" else placement.input}";
      grouped = lib.foldl' (
        state: placement:
        let
          key = keyOf placement;
          existing = state.${key} or null;
        in
        state // {
          ${key} = if existing == null then [ placement ] else existing ++ [ placement ];
        }
      ) { } placements;
      groupForKey =
        key: groupPlacements:
        let
          first = builtins.head groupPlacements;
          providerName = first.providerName;
          provider = first.provider;
          input = first.input;
          enrichedPerPlacement = map (
            placement:
            enrichPlacementAddresses {
              inherit config providerName provider;
              context = placement.context;
              addresses = placement.addresses;
              input = placement.input;
            }
          ) groupPlacements;
          mergedAddresses = lib.foldl' (
            state: enriched:
            attrsets.foldlAttrs (
              state: name: entry:
              if state ? ${name} then
                throw "clusterConfig: duplicate ${scope} address name '${name}'"
              else
                state // { ${name} = entry.value; }
            ) state enriched
          ) { } enrichedPerPlacement;
          mergedContexts = lib.foldl' (
            state: enriched:
            attrsets.foldlAttrs (
              state: name: entry:
              state // { ${name} = entry.context; }
            ) state enriched
          ) { } enrichedPerPlacement;
          mergedInput = mergeInputFragments {
            inherit providerName provider scope input;
            placements = groupPlacements;
            addressContexts = mergedContexts;
          };
          providerConfig =
            if input == null then
              mergedInput // { addresses = mergedAddresses; }
            else
              {
                ${input} = mergedInput // { addresses = mergedAddresses; };
              };
        in
        {
          inherit
            providerName
            provider
            scope
            input
            providerConfig
            mergedInput
            ;
          addresses = mergedAddresses;
          addressContexts = mergedContexts;
          placements = groupPlacements;
        };
    in
    map (key: groupForKey key grouped.${key}) (sortedNames (attrNames grouped));

in
{
  inherit
    collectPlacements
    definitionByAddressType
    enrichPlacementAddresses
    groupPlacements
    networkDefinitions
    ;
}
