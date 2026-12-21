# Resolve cluster network declarations into the resolved network view.
#
# Network payload validation belongs to the registered network type. The
# framework adds cluster-unique name, membership set, and grouped resolved
# addresses from the cluster/node address views.
{ lib }:

let

  attrNames = builtins.attrNames;
  elem = builtins.elem;

  sortedNames = names: lib.sort builtins.lessThan names;

  flattenAddresses =
    addresses:
    lib.concatMap (
      typeName:
      lib.mapAttrsToList (
        name: entry:
        {
          inherit name typeName;
          entry = entry;
        }
      ) (addresses.${typeName} or { })
    ) (sortedNames (attrNames addresses));

  networkAddresses =
    { addressesFor, networkName }:
    lib.listToAttrs (
      map (
        address:
        {
          inherit (address) name;
          value = address.entry;
        }
      ) (builtins.filter (address: (address.entry.network or null) == networkName) (flattenAddresses addressesFor))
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
      networkTypes = config.extensions.networkTypes;
      declaredByType = clusterNetwork.networks or { };
      entries = lib.concatMap (
        typeName:
        let
          declarations = declaredByType.${typeName} or { };
          typeDefinition = networkTypes.${typeName};
        in
        map (
          name:
          let
            declaration = declarations.${name};
            declarationOptions = typeDefinition.declarationOptions or { };
            resolvedOptions = typeDefinition.resolvedOptions or { };
            declarationPayload = builtins.intersectAttrs declarationOptions declaration;
            validatedPayload =
              if typeDefinition.validate == null then
                declarationPayload
              else
                typeDefinition.validate {
                  inherit name;
                  payload = declarationPayload;
                };
            resolvedPayload = builtins.intersectAttrs resolvedOptions validatedPayload;
            members = sortedNames (
              builtins.filter (
                nodeName:
                let
                  nodeDef = nodeDefinitions.${nodeName};
                in
                ((nodeDef.network or { }).networks or { }) ? ${name}
              ) (sortedNames (attrNames nodeDefinitions))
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
        ) (sortedNames (attrNames declarations))
      ) (sortedNames (attrNames networkTypes));
      duplicates = lib.unique (
        lib.concatMap (
          entry:
          map (other: entry.name) (builtins.filter (other: other.name == entry.name && other != entry) entries)
        ) entries
      );
    in
    if duplicates != [ ] then
      throw "clusterConfig: network name '${builtins.head duplicates}' is declared more than once in cluster '${clusterName}'"
    else
      builtins.listToAttrs (
        map (entry: { inherit (entry) name value; }) entries
      );

in
{
  inherit resolve;
}
