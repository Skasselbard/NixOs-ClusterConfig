# Pure name aggregation used by `eval.clusterConfig`.
#
# Endpoint resolution produces flat endpoint-name entries. Node declarations
# contribute intrinsic node names with their own addresses. This module groups
# both sources by name type and FQDN, merges duplicate contributions, and
# exposes full resolved endpoint objects plus source metadata in the aggregate.
{ lib }:

let

  attrsets = lib.attrsets;
  lists = lib.lists;

  helpers = import ./endpointHelpers.nix { inherit lib; };

  frameworkNameFields = [
    "cluster"
    "managed"
    "visibility"
    "addresses"
    "endpoints"
    "nodes"
  ];

  sortedNames = names: lib.sort builtins.lessThan names;

  typeSpecific = entry: removeAttrs entry frameworkNameFields;

  # Endpoint entries and node-only name types need one flat resolved schema.
  # Endpoint options win when both sources are supported; node-only types fall
  # back to their node options.
  resolvedOptions =
    typeDefinition:
    if typeDefinition.endpoints.options != null then
      typeDefinition.endpoints.options
    else
      typeDefinition.node.options;

  endpointKey = endpoint: "${endpoint.service}/${endpoint.type}/${endpoint.name}";

  nameEntry =
    {
      nameTypes,
      typeName,
      name,
      entry,
    }:
    let
      typeDefinition = nameTypes.${typeName};
      validateName = typeDefinition.validateName or null;
      validatedName = if validateName == null then null else validateName name;
      normalized =
        (lib.evalModules {
          modules = [
            {
              options = resolvedOptions typeDefinition;
              config = typeSpecific entry;
            }
          ];
        }).config;
    in
    builtins.seq validatedName (
      normalized
      // {
        managed = entry.managed;
        visibility = entry.visibility;
        addresses = entry.addresses or [ ];
      }
    );

  mergeContributions =
    {
      nameTypes,
      typeName,
      name,
      clusterName,
      contributions,
    }:
    let
      entries = map (
        contribution:
        nameEntry {
          inherit nameTypes typeName name;
          inherit (contribution) entry;
        }
      ) contributions;
      first = builtins.head entries;
      fields = typeSpecific first;
      managed = first.managed;
      conflicting = builtins.filter (entry: typeSpecific entry != fields || entry.managed != managed) (
        builtins.tail entries
      );
      endpointContributions = builtins.filter (contribution: contribution ? endpoint) contributions;
      nodeContributions = builtins.filter (contribution: contribution ? nodeName) contributions;
      endpointMap = builtins.listToAttrs (
        map (
          contribution:
          let
            endpoint = contribution.endpoint;
          in
          {
            name = endpointKey endpoint;
            value = endpoint;
          }
        ) endpointContributions
      );
      endpointObjects = map (key: endpointMap.${key}) (sortedNames (builtins.attrNames endpointMap));
      nodes = sortedNames (lists.unique (map (contribution: contribution.nodeName) nodeContributions));
      addresses = lists.unique (lib.concatMap (entry: entry.addresses or [ ]) entries);
      visibility = lib.foldl' helpers.minVisibility "public" (map (entry: entry.visibility) entries);
    in
    if conflicting != [ ] then
      throw "clusterConfig: name '${name}' of type '${typeName}' has conflicting entries"
    else
      fields
      // {
        inherit
          managed
          visibility
          addresses
          nodes
          ;
        cluster = clusterName;
        endpoints = endpointObjects;
      };

  addressList = contribution: contribution.entry.addresses or [ ];

  disjointAddresses =
    left: right:
    let
      leftAddresses = addressList left;
      rightAddresses = addressList right;
    in
    leftAddresses != [ ]
    && rightAddresses != [ ]
    && !(lib.any (address: builtins.elem address leftAddresses) rightAddresses);

  contributionsHaveDisjointAddresses =
    contributions:
    let
      indices = lib.range 0 (builtins.length contributions - 1);
    in
    lib.any (
      leftIndex:
      lib.any (
        rightIndex:
        leftIndex < rightIndex
        && disjointAddresses (builtins.elemAt contributions leftIndex) (
          builtins.elemAt contributions rightIndex
        )
      ) indices
    ) indices;

  providerRegistrations =
    { config, services }:
    builtins.listToAttrs (
      map (
        serviceName:
        let
          registration = config.extensions.clusterServices.${serviceName}.names.provide or { };
          filters = builtins.filter (typeName: registration.${typeName} != null) (
            builtins.attrNames registration
          );
        in
        {
          name = serviceName;
          value = {
            inherit filters;
            service = services.${serviceName};
          };
        }
      ) (builtins.attrNames services)
    );

  nodeDefinitionFor =
    { config, clusterName, nodeName }:
    let
      clusterDefinition = config.domain.clusters.${clusterName};
    in
    if builtins.hasAttr nodeName clusterDefinition.machines then
      clusterDefinition.machines.${nodeName}
    else if builtins.hasAttr nodeName (clusterDefinition.vms or { }) then
      clusterDefinition.vms.${nodeName}
    else
      throw "clusterConfig: node '${nodeName}' does not exist in cluster '${clusterName}'";

  # Build node-name contributions from a node's declaration and its resolved
  # IP addresses. Node names are an intrinsic source: they are not endpoints,
  # but they share the same aggregate and provider contract.
  nodeNameContributions =
    {
      config,
      clusterName,
      nameTypes,
      nodeName,
      node,
    }:
    let
      nodeDefinition = nodeDefinitionFor { inherit config clusterName nodeName; };
      nameDeclarations = nodeDefinition.network.name or { };
      nodeAddresses = node.network.addresses.ip or { };
      visibilityOf = address: address.intents.visibility or "cluster";
      eligibleAddressNames = builtins.attrNames (
        lib.filterAttrs (_: address: !(helpers.isLocalVisibility (visibilityOf address))) nodeAddresses
      );
    in
    lib.concatMap (
      typeName:
      let
        typeDefinition = nameTypes.${typeName};
        nodeOptions = typeDefinition.node.options;
      in
      if nodeOptions == null then
        [ ]
      else
        let
          declaration = nameDeclarations.${typeName} or { };
          resolvedTypeOptions = resolvedOptions typeDefinition;
          requestedAddresses = declaration.addresses or null;
          unknownAddresses =
            if requestedAddresses == null then
              [ ]
            else
              builtins.filter (addressName: !(builtins.hasAttr addressName nodeAddresses)) requestedAddresses;
          localAddresses =
            if requestedAddresses == null then
              [ ]
            else
              builtins.filter (
                addressName:
                builtins.hasAttr addressName nodeAddresses
                && !(builtins.elem addressName eligibleAddressNames)
              ) requestedAddresses;
          selectedAddressNames =
            if requestedAddresses == null then
              eligibleAddressNames
            else
              builtins.filter (addressName: builtins.elem addressName eligibleAddressNames) requestedAddresses;
          selectedAddresses = map (addressName: {
            inherit addressName;
            value = nodeAddresses.${addressName};
          }) selectedAddressNames;
          sortedAddresses = lib.sort (
            left: right:
            let
              leftPrimary = left.addressName == "primary";
              rightPrimary = right.addressName == "primary";
            in
            if leftPrimary != rightPrimary then leftPrimary else builtins.lessThan left.addressName right.addressName
          ) selectedAddresses;
          addresses = map (entry: entry.value) sortedAddresses;
          visibility = lib.foldl' helpers.minVisibility "public" (
            map (entry: visibilityOf entry.value) sortedAddresses
          );
          canonical = declaration.canonical or true;
          aliases = declaration.aliases or [ ];
          typeFields = builtins.intersectAttrs resolvedTypeOptions (
            removeAttrs declaration [
              "managed"
              "addresses"
            ]
          );
          commonEntry = typeFields // {
            managed = declaration.managed;
            inherit visibility addresses;
          };
          canonicalEntries =
            if canonical then
              [
                {
                  name = node.fqdn;
                  entry = commonEntry // lib.optionalAttrs (resolvedTypeOptions ? aliasOf) { aliasOf = null; };
                }
              ]
            else
              [ ];
          aliasEntries = map (alias: {
            name = alias;
            entry =
              commonEntry
              // lib.optionalAttrs (resolvedTypeOptions ? canonical) { canonical = false; }
              // lib.optionalAttrs (resolvedTypeOptions ? aliases) { aliases = [ ]; }
              // lib.optionalAttrs (resolvedTypeOptions ? aliasOf) {
                aliasOf = if canonical then node.fqdn else null;
              };
          }) aliases;
        in
        if requestedAddresses != null && unknownAddresses != [ ] then
          throw "clusterConfig: node '${nodeName}' references unknown node address(es): ${
            lib.concatStringsSep ", " unknownAddresses
          }"
        else if requestedAddresses != null && localAddresses != [ ] then
          throw "clusterConfig: node '${nodeName}' node name cannot use loopback or node-local address(es): ${
            lib.concatStringsSep ", " localAddresses
          }"
        else if sortedAddresses == [ ] then
          [ ]
        else
          map (entry: entry // { inherit nodeName; nameTypeName = typeName; }) (canonicalEntries ++ aliasEntries)
    ) (builtins.attrNames nameTypes);

  resolve =
    {
      config,
      cluster,
      clusterConfig,
      clusterName,
    }:
    let
      nameTypes = config.extensions.nameTypes;
      endpoints = cluster.network.endpoints or { };
      services = cluster.services or { };
      nodes = cluster.nodes or { };

      endpointContributions = lib.concatMap (
        serviceName:
        let
          serviceEndpoints = endpoints.${serviceName} or { };
        in
        lib.concatMap (
          typeName:
          let
            typeEndpoints = serviceEndpoints.${typeName} or { };
          in
          lib.concatMap (
            endpointName:
            let
              endpoint = typeEndpoints.${endpointName};
              endpointNames = endpoint.names or { };
            in
            lib.concatMap (
              nameTypeName:
              if !(builtins.hasAttr nameTypeName nameTypes) then
                throw "clusterConfig: endpoint ${serviceName}.${typeName}.${endpointName} returned unregistered name type '${nameTypeName}'"
              else if nameTypes.${nameTypeName}.endpoints.options == null then
                throw "clusterConfig: endpoint ${serviceName}.${typeName}.${endpointName} returned name type '${nameTypeName}', which does not support endpoint names"
              else
                lib.mapAttrsToList (name: entry: {
                  inherit
                    nameTypeName
                    name
                    endpoint
                    entry
                    ;
                }) (endpointNames.${nameTypeName} or { })
            ) (builtins.attrNames endpointNames)
          ) (builtins.attrNames typeEndpoints)
        ) (builtins.attrNames serviceEndpoints)
      ) (builtins.attrNames endpoints);

      nodeContributions = lib.concatMap (
        nodeName:
        nodeNameContributions {
          inherit
            config
            clusterName
            nameTypes
            nodeName
            ;
          node = nodes.${nodeName};
        }
      ) (sortedNames (builtins.attrNames nodes));

      contributions = endpointContributions ++ nodeContributions;

      grouped = lib.foldl' (
        state: contribution:
        let
          typeName = contribution.nameTypeName;
          name = contribution.name;
        in
        state
        // {
          ${typeName} = (state.${typeName} or { }) // {
            ${name} = (state.${typeName}.${name} or [ ]) ++ [ contribution ];
          };
        }
      ) { } contributions;

      aggregate = builtins.mapAttrs (
        typeName: entries:
        builtins.mapAttrs (
          name: contributionsForName:
          mergeContributions {
            inherit nameTypes typeName name clusterName;
            contributions = contributionsForName;
          }
        ) entries
      ) grouped;

      providers = attrsets.filterAttrs (_: provider: provider.filters != [ ]) (providerRegistrations {
        inherit config services;
      });

      providerTypeNames = lists.unique (
        lib.concatMap (provider: provider.filters) (builtins.attrValues providers)
      );

      providerViews = builtins.mapAttrs (providerName: provider: {
        service = provider.service;
        names = builtins.listToAttrs (
          map (typeName: {
            name = typeName;
            value = lib.filterAttrs (
              name: entry:
              let
                filter = config.extensions.clusterServices.${providerName}.names.provide.${typeName};
                result = filter {
                  inherit name entry clusterConfig;
                  settings = provider.service;
                };
              in
              entry.managed
              && (
                if !(builtins.isFunction filter) then
                  throw "clusterConfig: name provider '${providerName}' filter is not a function"
                else if !(builtins.isBool result) then
                  throw "clusterConfig: name provider '${providerName}' filter for '${name}' did not return a boolean"
                else
                  result
              )
            ) (aggregate.${typeName} or { });
          }) provider.filters
        );
      }) providers;

      unprovidedWarnings = lib.concatMap (
        typeName:
        if builtins.elem typeName providerTypeNames then
          [ ]
        else
          map (
            name:
            "clusterConfig: managed name '${name}' of type '${typeName}' in cluster '${clusterName}' has no name provider"
          ) (builtins.attrNames (lib.filterAttrs (_: entry: entry.managed) (aggregate.${typeName} or { })))
      ) (builtins.attrNames aggregate);

      disjointWarnings = builtins.filter (message: message != null) (
        lib.concatMap (
          typeName:
          lib.mapAttrsToList (
            name: contributionsForName:
            if
              (builtins.head contributionsForName).entry.managed
              && builtins.length contributionsForName > 1
              && contributionsHaveDisjointAddresses contributionsForName
            then
              "clusterConfig: managed name '${name}' of type '${typeName}' in cluster '${clusterName}' has disjoint address sets"
            else
              null
          ) grouped.${typeName}
        ) (builtins.attrNames grouped)
      );

      names = lib.foldl' (value: message: lib.warn message value) aggregate (
        disjointWarnings ++ unprovidedWarnings
      );
    in
    {
      inherit names providerViews;
    };

in
{
  inherit resolve;
}
