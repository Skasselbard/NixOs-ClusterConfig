# Resolve and realize subnet network routes and node hostRoutes.
#
# Runs as a module transformation after address resolution. Subnet routes are
# inherited by member nodes, overridden per membership, resolved against
# per-network gateway addresses, and combined with node-local hostRoutes before
# the shared guards and realization unit are applied.
{ lib, clusterlib }:

let

  add = clusterlib.add;
  eval = clusterlib.eval;

  routes = import ./routes.nix { inherit lib; };
  realization = import ./routeRealization.nix { inherit lib; };
  placements = import ./providerPlacements.nix { inherit lib; };

  sortedNames = names: lib.sort builtins.lessThan names;

  lookupCluster =
    clusterConfig: clusterName:
    if clusterName == null then
      { }
    else
      (clusterConfig.clusters or { }).${clusterName} or { };

  flattenAddresses =
    addresses:
    lib.concatMap (
      typeName:
      lib.mapAttrsToList (
        name: entry:
        entry // {
          inherit name;
          inherit typeName;
          addressType = typeName;
        }
      ) (addresses.${typeName} or { })
    ) (sortedNames (builtins.attrNames addresses));

  nodeAddressView =
    clusterConfig: clusterName: nodeName:
    let
      cluster = lookupCluster clusterConfig clusterName;
      nodes = cluster.nodes or { };
      node = if nodeName == null then { } else nodes.${nodeName} or { };
      addresses = (node.network or { }).addresses or { };
      thisNode = ((clusterConfig.clusters or { }).this or { }).nodes.this or { };
      thisAddresses = (thisNode.network or { }).addresses or { };
    in
    if addresses != { } then addresses else thisAddresses;

  clusterAddressView =
    clusterConfig: clusterName:
    let
      cluster = lookupCluster clusterConfig clusterName;
    in
    (cluster.network or { }).addresses or { };

  addressesInNetwork =
    addresses: networkName:
    let
      flat = if builtins.isList addresses then addresses else flattenAddresses addresses;
    in
    builtins.listToAttrs (
      map (
        address:
        {
          inherit (address) name;
          value = address;
        }
      ) (builtins.filter (address: (address.network or null) == networkName) flat)
    );

  checkDuplicates =
    { resolved, scopeLabel }:
    let
      keys = map (route: "${route.destination}|${toString route.metric}") resolved;
      duplicates = lib.unique (
        builtins.filter (key: builtins.length (builtins.filter (other: other == key) keys) > 1) keys
      );
    in
    if duplicates == [ ] then
      true
    else
      throw "clusterConfig: ${scopeLabel} declares more than one route for the same destination and metric: ${
        lib.concatStringsSep ", " duplicates
      }. Use distinct metrics to express preference";

  checkOwnSubnets =
    { resolved, ownAddresses, scopeLabel }:
    builtins.deepSeq (map (
      route:
      routes.checkOwnSubnet {
        inherit (route) destination;
        inherit ownAddresses scopeLabel;
        routeName = route.routeName;
        allowConnected = route.allowConnected or false;
      }
    ) resolved) true;

  resolveNetworkRoutesForNode =
    {
      clusterName,
      nodeName,
      nodeNetwork,
      networkDefinitions,
      ownAddresses,
      clusterAddresses,
      scopeLabel,
    }:
    let
      memberships = nodeNetwork.networks or { };
      membershipNames = sortedNames (builtins.attrNames memberships);
      resolveMembership =
        membershipName:
        let
          membership = memberships.${membershipName};
          networkEntry =
            networkDefinitions.${membershipName}
            or (throw "clusterConfig: node '${nodeName}' in cluster '${clusterName}' belongs to unknown network '${membershipName}'");
          overrides = membership.routes or { };
        in
        if networkEntry.typeName != "subnet" then
          [ ]
        else
          let
            networkDeclaration = networkEntry.declaration;
            declaredRoutes = networkDeclaration.routes or { };
            unknownOverrides = builtins.filter (
              name: !(declaredRoutes ? ${name})
            ) (builtins.attrNames overrides);
            nodeNetworkAddresses = addressesInNetwork ownAddresses membershipName;
            clusterNetworkAddresses = addressesInNetwork clusterAddresses membershipName;
          in
          if unknownOverrides != [ ] then
            throw "clusterConfig: node '${nodeName}' membership '${membershipName}' overrides unknown route(s): ${
              lib.concatStringsSep ", " unknownOverrides
            }"
          else
            lib.concatMap (
              routeName:
              let
                baseDeclaration = declaredRoutes.${routeName};
                override = overrides.${routeName} or null;
              in
              if override == null && (overrides ? ${routeName}) then
                [ ]
              else
                let
                  patch =
                    if override == null then
                      { }
                    else
                      lib.filterAttrs (_: value: value != null) override;
                  declaration = baseDeclaration // patch;
                in
                routes.resolveNetworkRoute {
                  inherit routeName networkDeclaration declaration scopeLabel;
                  networkName = membershipName;
                  nodeAddresses = nodeNetworkAddresses;
                  clusterAddresses = clusterNetworkAddresses;
                  allNetworks = networkDefinitions;
                }
            ) (sortedNames (builtins.attrNames declaredRoutes));
    in
    lib.concatMap resolveMembership membershipNames;

in
{
  transformation =
    config:
    add.nixosModule config (
      clusterName: nodeName: nodeConfig:
      let
        clusterConfig = eval.clusterConfig config { inherit clusterName nodeName; };
        clusterDefinition = config.domain.clusters.${clusterName};
        clusterNetwork = clusterDefinition.network or { };
        nodeNetwork = nodeConfig.network or { };

        networkDefinitions = placements.networkDefinitions { inherit config clusterName; };

        ownAddresses = flattenAddresses (nodeAddressView clusterConfig clusterName nodeName);
        clusterAddresses = flattenAddresses (clusterAddressView clusterConfig clusterName);

        scopeLabel = "node '${clusterName}.${nodeName}'";

        networkRoutes = resolveNetworkRoutesForNode {
          inherit
            clusterName
            nodeName
            nodeNetwork
            networkDefinitions
            ownAddresses
            clusterAddresses
            scopeLabel
            ;
        };

        hostRoutes = routes.resolveHostRoutes {
          declarations = nodeNetwork.hostRoutes or { };
          inherit ownAddresses scopeLabel;
        };

        resolved = hostRoutes ++ networkRoutes;

        checked = builtins.seq (checkDuplicates {
          inherit resolved scopeLabel;
        }) (builtins.seq (checkOwnSubnets {
          inherit resolved ownAddresses scopeLabel;
        }) resolved);

        hasV4Default = builtins.any (route: route.destination == "0.0.0.0/0") checked;
        hasV6Default = builtins.any (route: route.destination == "::/0") checked;
      in
      if resolved == [ ] then
        [ ]
      else
        [
          ({ pkgs, config, ... }: {
            # Keep networkd from flushing framework-owned proto 240 routes.
            systemd.network.config.networkConfig.ManageForeignRoutes = lib.mkIf
              (config.systemd.network.enable or false)
              false;

            assertions = [
              {
                assertion = !(hasV4Default && (config.networking.defaultGateway or null) != null);
                message = "clusterConfig: ${scopeLabel} declares a framework default route (0.0.0.0/0) while networking.defaultGateway is set. `ip route replace` matches on destination and metric, not proto, so the framework route would silently replace the NixOS gateway. Keep one mechanism per destination: remove networking.defaultGateway, or declare a non-default route";
              }
              {
                assertion = !(hasV6Default && (config.networking.defaultGateway6 or null) != null);
                message = "clusterConfig: ${scopeLabel} declares a framework default route (::/0) while networking.defaultGateway6 is set. `ip route replace` matches on destination and metric, not proto, so the framework route would silently replace the NixOS gateway. Keep one mechanism per destination: remove networking.defaultGateway6, or declare a non-default route";
              }
            ];
            systemd.services.clusterconfig-routes = {
              description = "ClusterConfig static routes";
              wantedBy = [ "network.target" ];
              after = [ "network-pre.target" ];
              before = [ "network.target" ];
              unitConfig.ConditionCapability = "CAP_NET_ADMIN";
              path = [ pkgs.iproute2 ];
              serviceConfig = {
                Type = "oneshot";
                RemainAfterExit = true;
              };
              script = realization.scriptFor checked;
              preStop = realization.stopScriptFor checked;
            };
          })
        ]
    );
}
