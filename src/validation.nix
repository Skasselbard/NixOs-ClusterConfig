{ lib, clusterlib, ... }:
config:
let
  clusters = config.domain.clusters;
  clusterNames = builtins.attrNames clusters;
  entries = lib.concatMap (
    clusterName:
    let
      cluster = clusters.${clusterName};
    in
    map (nodeName: {
      inherit clusterName nodeName;
      qualified = "${clusterName}-${nodeName}";
    }) (builtins.attrNames cluster.machines ++ builtins.attrNames cluster.vms)
  ) clusterNames;
  placements = lib.concatMap (
    clusterName:
    lib.mapAttrsToList (name: vm: {
      inherit name clusterName;
      host = clusterlib.get.vmHost vm.host config;
    }) clusters.${clusterName}.vms
  ) clusterNames;

  # Address registries are validated after evaluation because their names are
  # config values. Reading them while declaring the extension options would
  # create a config -> option-type -> config cycle.
  reservedProviderNames = [
    "addresses"
    "endpoints"
    "name"
    "names"
    "nameProviders"
  ];

  reservedAddressOptionNames = [
    "addresses"
    "tags"
    "intents"
  ];

  reservedResolvedAddressNames = [
    "provider"
    "input"
    "tags"
    "intents"
  ];

  addressProviders = config.extensions.addressProviders;
  addressProviderNames = builtins.attrNames addressProviders;
  addressTypes = config.extensions.addressTypes;
  addressTypeNames = builtins.attrNames addressTypes;

  hasReservedAddressOption =
    options:
    lib.any (name: builtins.elem name reservedAddressOptionNames) (
      builtins.attrNames (if builtins.isAttrs options then options else { })
    );

  scopeReservedConflict =
    provider: scope:
    let
      branch = provider.${scope} or null;
    in
    branch != null
    && (
      hasReservedAddressOption branch.addressOptions
      || (
        branch.inputOptions != null
        && builtins.elem "addresses" (builtins.attrNames branch.inputOptions)
      )
    );

  resolvedAddressOptionConflict =
    addressType:
    lib.any (
      name: builtins.elem name reservedResolvedAddressNames
    ) (builtins.attrNames (addressType.resolvedOptions or { }));

  addressRegistryChecks =
    lib.concatMap (
      providerName:
      let
        provider = addressProviders.${providerName};
      in
      [
        (
          if builtins.elem providerName reservedProviderNames then
            throw "clusterConfig: address provider name '${providerName}' collides with the framework network namespaces: ${
              lib.concatStringsSep ", " reservedProviderNames
            }"
          else
            true
        )
        (
          if (provider.node or null) == null && (provider.cluster or null) == null then
            throw "clusterConfig: address provider '${providerName}' must declare a node and/or cluster scope"
          else
            true
        )
        (
          if
            provider.type != null
            && !(builtins.hasAttr provider.type addressTypes)
          then
            throw "clusterConfig: address provider '${providerName}' uses unregistered address type '${provider.type}'. Registered address types: ${
              lib.concatStringsSep ", " addressTypeNames
            }"
          else
            true
        )
        (
          if scopeReservedConflict provider "node" || scopeReservedConflict provider "cluster" then
            throw "clusterConfig: address provider '${providerName}' options must not redeclare the framework fields addresses, tags, or intents"
          else
            true
        )
      ]
    ) addressProviderNames
    ++ map (
      addressTypeName:
      if resolvedAddressOptionConflict addressTypes.${addressTypeName} then
        throw "clusterConfig: address type '${addressTypeName}' must not redeclare the framework fields provider, input, tags, or intents"
      else
        true
    ) addressTypeNames;
  endpointTypes = config.extensions.endpointTypes;
  endpointTypeNames = builtins.attrNames endpointTypes;
  nameTypes = config.extensions.nameTypes;
  nameTypeNames = builtins.attrNames nameTypes;
  clusterServices = config.extensions.clusterServices;

  reservedNameEntryNames = [
    "managed"
    "visibility"
    "endpoints"
    "nodes"
    "cluster"
    "addresses"
  ];

  reservedNodeNameOptionNames = [
    "managed"
    "visibility"
    "endpoints"
    "nodes"
    "cluster"
    "addresses"
    "aliasOf"
  ];

  nameTypeRegistryChecks = map (
    nameTypeName:
    let
      nameType = nameTypes.${nameTypeName};
      endpointOptions = nameType.endpoints.options;
      nodeOptions = nameType.node.options;
      endpointConflicts =
        if endpointOptions == null then
          [ ]
        else
          builtins.filter (name: builtins.elem name reservedNameEntryNames) (
            builtins.attrNames endpointOptions
          );
      nodeConflicts =
        if nodeOptions == null then
          [ ]
        else
          builtins.filter (name: builtins.elem name reservedNodeNameOptionNames) (
            builtins.attrNames nodeOptions
          );
      unknownNodeOptions =
        if endpointOptions == null || nodeOptions == null then
          [ ]
        else
          builtins.filter (name: !(builtins.hasAttr name endpointOptions)) (builtins.attrNames nodeOptions);
    in
    if endpointOptions == null && nodeOptions == null then
      throw "clusterConfig: name type '${nameTypeName}' must declare endpoints.options, node.options, or both"
    else if endpointConflicts != [ ] then
      throw "clusterConfig: name type '${nameTypeName}' endpoint options must not declare framework fields: ${
        lib.concatStringsSep ", " endpointConflicts
      }"
    else if nodeConflicts != [ ] then
      throw "clusterConfig: name type '${nameTypeName}' node options must not declare framework fields: ${
        lib.concatStringsSep ", " nodeConflicts
      }"
    else if unknownNodeOptions != [ ] then
      throw "clusterConfig: name type '${nameTypeName}' node options are not part of its endpoint entry schema: ${
        lib.concatStringsSep ", " unknownNodeOptions
      }"
    else if nameType.validateName != null && !(builtins.isFunction nameType.validateName) then
      throw "clusterConfig: name type '${nameTypeName}' validateName must be a function"
    else
      true
  ) nameTypeNames;

  endpointRegistryChecks =
    lib.concatMap (
      serviceName:
      let
        serviceDefinition = clusterServices.${serviceName};
        endpoints = serviceDefinition.endpoints or { };
        exposes = endpoints.exposes or { };
        requirements = kind: endpoints.${kind} or { };
      in
      lib.concatMap (
        typeName:
        let
          typeRegistrations = exposes.${typeName} or { };
        in
        lib.concatMap (
          endpointName:
          let
            registration = typeRegistrations.${endpointName};
            servingRoles = registration.servingRoles or [ ];
            unknownRoles = builtins.filter (role: !(builtins.elem role serviceDefinition.roles)) servingRoles;
          in
          [
            (
              if !(builtins.hasAttr typeName endpointTypes) then
                throw "clusterConfig: service '${serviceName}' registers endpoint '${typeName}.${endpointName}' with an unregistered endpoint type. Registered endpoint types: ${
                  lib.concatStringsSep ", " endpointTypeNames
                }"
              else
                true
            )
            (
              if (registration.required or null) == null then
                throw "clusterConfig: service '${serviceName}' endpoint '${typeName}.${endpointName}' must set required"
              else
                true
            )
            (
              if unknownRoles != [ ] then
                throw "clusterConfig: service '${serviceName}' endpoint '${typeName}.${endpointName}' references unknown role(s): ${
                  lib.concatStringsSep ", " unknownRoles
                }"
              else
                true
            )
          ]
        ) (builtins.attrNames typeRegistrations)
      ) (builtins.attrNames exposes)
      ++ lib.concatMap (
        kind:
        lib.mapAttrsToList (
          requirementName: requirement:
          let
            types = requirement.types or [ ];
            unknownTypes = builtins.filter (typeName: !(builtins.hasAttr typeName endpointTypes)) types;
          in
          if types == [ ] then
            throw "clusterConfig: service '${serviceName}' ${kind} '${requirementName}' must declare at least one endpoint type"
          else if unknownTypes != [ ] then
            throw "clusterConfig: service '${serviceName}' ${kind} '${requirementName}' uses unregistered endpoint type(s): ${
              lib.concatStringsSep ", " unknownTypes
            }"
          else
            true
        ) (requirements kind)
      ) [
        "requires"
        "wants"
      ]
    ) (builtins.attrNames clusterServices);

  checkName =
    kind: name:
    if name == "this" || builtins.match "[A-Za-z0-9_][A-Za-z0-9_-]*" name == null then
      throw "clusterConfig: invalid ${kind} name '${name}': names must be non-empty, contain only letters, digits, '_' or '-', and cannot be 'this'"
    else
      true;

  # Tags and labels are shared vocabulary: selectors, documentation and (later)
  # Kubernetes labels consume them, so they are restricted to the characters
  # that stay valid in all of those contexts.
  labelValuePattern = "[A-Za-z0-9]([A-Za-z0-9._-]{0,61}[A-Za-z0-9])?";

  checkNodeMetadata =
    clusterName: nodeName: node:
    let
      check =
        kind: value:
        if builtins.match labelValuePattern value != null then
          true
        else
          throw "clusterConfig: invalid ${kind} '${value}' on node '${clusterName}.${nodeName}': it must match ${labelValuePattern}";
    in
    map (check "tag") (node.tags or [ ])
    ++ map (check "label key") (builtins.attrNames (node.labels or { }))
    ++ map (check "label value") (builtins.attrValues (node.labels or { }));

  metadataChecks = lib.concatMap (
    clusterName:
    let
      cluster = clusters.${clusterName};
    in
    lib.concatMap (nodeName: checkNodeMetadata clusterName nodeName cluster.machines.${nodeName}) (
      builtins.attrNames cluster.machines
    )
    ++ lib.concatMap (nodeName: checkNodeMetadata clusterName nodeName cluster.vms.${nodeName}) (
      builtins.attrNames (cluster.vms or { })
    )
  ) clusterNames;

  checks =
    map (name: checkName "cluster" name) clusterNames
    ++ map (
      entry:
      if !(checkName "node" entry.nodeName) then
        false
      else if
        clusters.${entry.clusterName}.machines ? ${entry.nodeName}
        && clusters.${entry.clusterName}.vms ? ${entry.nodeName}
      then
        throw "clusterConfig: node '${entry.nodeName}' in cluster '${entry.clusterName}' is defined as both a machine and a VM"
      else
        let
          matches = builtins.filter (other: other.qualified == entry.qualified) entries;
        in
        if builtins.length matches > 1 then
          throw "clusterConfig: qualified node name '${entry.qualified}' collides: ${
            lib.concatMapStringsSep ", " (x: "${x.clusterName}.${x.nodeName}") matches
          }"
        else
          true
    ) entries
    ++ map (
      vm:
      let
        matching = builtins.filter (other: other.name == vm.name && other.host == vm.host) placements;
      in
      if builtins.length matching > 1 then
        throw "clusterConfig: host '${vm.host.machine}.${vm.host.cluster}' has multiple VMs named '${vm.name}': ${
          lib.concatMapStringsSep ", " (x: "${x.clusterName}.${x.name}") matching
        }"
      else
        true
    ) placements;
  scopeConflicts =
    lib.concatMap
      (
        scope:
        let
          conflicts = builtins.filter (name: builtins.hasAttr name config.extensions.${scope}.packages) (
            builtins.attrNames config.extensions.nodes.packages
          );
        in
        if conflicts == [ ] then
          [ ]
        else
          [
            (throw "clusterConfig: conflicting ${scope} and node packages: ${lib.concatStringsSep ", " conflicts}")
          ]
      )
      [
        "machines"
        "vms"
      ];
in
builtins.deepSeq (checks ++ scopeConflicts ++ metadataChecks ++ addressRegistryChecks ++ endpointRegistryChecks ++ nameTypeRegistryChecks) config
