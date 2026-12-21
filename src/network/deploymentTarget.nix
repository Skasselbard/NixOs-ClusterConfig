# Resolve `deployment.targetHost` literals and node-address selectors.
#
# A selector resolves against the node's own resolved addresses and must match
# exactly one IP address. Cluster addresses and other nodes' addresses are not
# eligible. The old literal `{hostname}` sentinel is rejected.
{ lib }:

let

  sortedNames = names: lib.sort builtins.lessThan names;

  flattenAddresses =
    addresses:
    lib.concatMap (
      typeName:
      lib.mapAttrsToList (
        name: entry:
        entry // {
          inherit name;
          addressType = typeName;
        }
      ) (addresses.${typeName} or { })
    ) (sortedNames (builtins.attrNames addresses));

  resolve =
    { clusterConfig, clusterName, nodeName, targetHost }:
    if targetHost == null then
      null
    else if builtins.isString targetHost then
      if targetHost == "{hostname}" then
        throw "clusterConfig: deployment.targetHost for node '${nodeName}' no longer accepts the literal '{hostname}'. Use an explicit hostname/IP or a node address selector such as { address = \"primary4\"; }"
      else
        targetHost
    else if builtins.isAttrs targetHost then
      let
        selector = targetHost;
        hasAddress = (selector.address or null) != null;
        hasTags = (selector.tags or null) != null;
        tags = selector.tags or [ ];
        cluster = clusterConfig.clusters.${clusterName} or { };
        node = (cluster.nodes or { }).${nodeName} or { };
        addresses = (node.network or { }).addresses or { };
        flat = flattenAddresses addresses;
        candidates =
          if hasAddress then
            builtins.filter (address: address.name == selector.address) flat
          else
            builtins.filter (
              address: lib.all (tag: builtins.elem tag (address.tags or [ ])) tags
            ) flat;
        describe =
          address:
          "${address.name} (${address.addressType} ${address.address or "<no address>"})";
      in
      if !hasAddress && !hasTags then
        throw "clusterConfig: deployment.targetHost selector for node '${nodeName}' must set exactly one of address or tags"
      else if hasAddress && hasTags then
        throw "clusterConfig: deployment.targetHost selector for node '${nodeName}' must set exactly one of address or tags"
      else if hasTags && (!(builtins.isList tags) || tags == [ ]) then
        throw "clusterConfig: deployment.targetHost tag selector for node '${nodeName}' requires a non-empty tag list"
      else if builtins.length candidates == 0 then
        throw "clusterConfig: deployment.targetHost selector for node '${nodeName}' matched no node address; available addresses: ${
          if flat == [ ] then "none" else lib.concatStringsSep ", " (map describe flat)
        }"
      else if builtins.length candidates > 1 then
        throw "clusterConfig: deployment.targetHost selector for node '${nodeName}' matched multiple node addresses: ${lib.concatStringsSep ", " (map describe candidates)}"
      else
        let
          selected = builtins.head candidates;
        in
        if !(builtins.isString (selected.address or null)) || selected.address == "" then
          throw "clusterConfig: deployment.targetHost selector for node '${nodeName}' matched a non-IP address '${selected.name}'"
        else
          selected.address
    else
      throw "clusterConfig: deployment.targetHost for node '${nodeName}' must be null, a literal hostname/IP, or an address selector { address = ...; } / { tags = [...]; }";

in
{
  inherit resolve;
}
