# Resolve cluster network declarations into the resolved network view.
#
# Network payload validation belongs to the registered network type. The
# framework adds cluster-unique name, membership set, and grouped resolved
# addresses from the cluster/node address views.
{ lib }:

let

  networkLib = import ./lib.nix { inherit lib; };

  inherit (networkLib.get) sortedNames;

  networkAddresses =
    { addressesFor, networkName }:
    networkLib.get.addressMap (
      networkLib.get.entriesInNetwork {
        entries = networkLib.get.addressEntries addressesFor;
        inherit networkName;
      }
    );

  resolve =
    {
      config,
      clusterName,
      clusterNetwork,
      nodeDefinitions,
      clusterAddresses,
      nodes,
    }:
    let
      networkDefinitions = networkLib.get.networkDefinitions { inherit config clusterName; };
      entries = map (
        name:
        let
          definition = networkDefinitions.${name};
          inherit (definition) typeName declaration;
          typeDefinition = networkLib.get.networkType { inherit config; name = typeName; };
          validatedPayload = networkLib.validate.networkDeclaration {
            inherit typeDefinition name declaration;
          };
          resolvedPayload = builtins.intersectAttrs (typeDefinition.resolvedOptions or { }) validatedPayload;
          members = sortedNames (
            builtins.filter (
              nodeName:
              let
                nodeDef = nodeDefinitions.${nodeName};
              in
              ((nodeDef.network or { }).networks or { }) ? ${name}
            ) (sortedNames (builtins.attrNames nodeDefinitions))
          );
          clusterGroup = networkAddresses {
            addressesFor = clusterAddresses;
            networkName = name;
          };
          nodeGroups = lib.listToAttrs (
            map (
              nodeName:
              {
                name = nodeName;
                value = networkAddresses {
                  addressesFor = (nodes.${nodeName}.network or { }).addresses or { };
                  networkName = name;
                };
              }
            ) members
          );
        in
        {
          inherit name typeName members;
          value = resolvedPayload // {
            type = typeName;
            tags = declaration.tags or [ ];
            inherit members;
            addresses = {
              cluster = clusterGroup;
              nodes = nodeGroups;
            };
          };
        }
      ) (sortedNames (builtins.attrNames networkDefinitions));
    in
    builtins.listToAttrs (
      map (entry: { inherit (entry) name value; }) entries
    );

in
{
  inherit resolve;
}
