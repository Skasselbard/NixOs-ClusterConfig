# Pure name aggregation used by `eval.clusterConfig`.
#
# Endpoint resolution already produced flat name entries with framework-owned
# `managed`, `visibility`, and `addresses`. This module groups those entries by
# name type and FQDN, merges duplicate contributions, and exposes full resolved
# endpoint objects in the aggregate. Endpoint name entries deliberately contain
# no `endpoints` field, so aggregate entries can point at full endpoint objects
# without creating a recursive structure.
{ lib }:

let

  attrsets = lib.attrsets;
  lists = lib.lists;

  helpers = import ./endpointHelpers.nix { inherit lib; };

  frameworkNameFields = [
    "managed"
    "visibility"
    "addresses"
    "endpoints"
  ];

  sortedNames = names: lib.sort builtins.lessThan names;

  typeSpecific = entry: removeAttrs entry frameworkNameFields;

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
              options = typeDefinition.options;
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
        ) contributions
      );
      endpointObjects = map (key: endpointMap.${key}) (sortedNames (builtins.attrNames endpointMap));
      addresses = lists.unique (lib.concatMap (entry: entry.addresses or [ ]) entries);
      visibility = lib.foldl' helpers.minVisibility "public" (map (entry: entry.visibility) entries);
    in
    if conflicting != [ ] then
      throw "clusterConfig: name '${name}' of type '${typeName}' has conflicting entries"
    else
      fields
      // {
        inherit managed visibility addresses;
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

      contributions = lib.concatMap (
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
            inherit nameTypes typeName name;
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
