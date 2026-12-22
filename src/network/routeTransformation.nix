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
  networkLib = import ./lib.nix { inherit lib; };

  inherit (networkLib.get) sortedNames;
  duplicateValues = networkLib.get.duplicates;

  lookupCluster =
    clusterConfig: clusterName:
    if clusterName == null then
      { }
    else
      (clusterConfig.clusters or { }).${clusterName} or { };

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

  checkDuplicates =
    { resolved, scopeLabel }:
    let
      keys = map (route: "${route.destination}|${toString route.metric}") resolved;
      duplicates = duplicateValues keys;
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
      ownAddressEntries,
      clusterAddressEntries,
      scopeLabel,
    }:
    let
      memberships = nodeNetwork.networks or { };
      membershipNames = sortedNames (builtins.attrNames memberships);
      resolveMembership =
        membershipName:
        let
          membership = memberships.${membershipName};
          networkEntry = networkLib.get.membershipNetwork {
            definitions = networkDefinitions;
            inherit clusterName nodeName;
            networkName = membershipName;
          };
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
            nodeNetworkAddresses = networkLib.get.flatAddressMap (
              networkLib.get.entriesInNetwork {
                entries = ownAddressEntries;
                networkName = membershipName;
              }
            );
            clusterNetworkAddresses = networkLib.get.flatAddressMap (
              networkLib.get.entriesInNetwork {
                entries = clusterAddressEntries;
                networkName = membershipName;
              }
            );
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
        nodeNetwork = nodeConfig.network or { };

        networkDefinitions = networkLib.get.networkDefinitions { inherit config clusterName; };

        ownAddressEntries = networkLib.get.addressEntries (
          nodeAddressView clusterConfig clusterName nodeName
        );
        clusterAddressEntries = networkLib.get.addressEntries (
          clusterAddressView clusterConfig clusterName
        );
        ownAddresses = map networkLib.get.flatAddressEntry ownAddressEntries;

        scopeLabel = "node '${clusterName}.${nodeName}'";

        networkRoutes = resolveNetworkRoutesForNode {
          inherit
            clusterName
            nodeName
            nodeNetwork
            networkDefinitions
            ownAddressEntries
            clusterAddressEntries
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
              # `network.target` has RefuseManualStart=yes, so a new unit
              # wanted only by it is not started by `nixos-rebuild switch`.
              # multi-user.target is manually startable and still pulls this
              # unit in before network.target through the ordering below.
              wantedBy = [ "multi-user.target" ];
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
