# Resolve and realize routes.
#
# Runs as a module transformation, after address resolution, so the resolved
# address view is available. It resolves every node's routes, applies the
# own-subnet and duplicate guards, and injects one realization unit per node.
#
# Design references: D39, D43 (cluster inheritance), D46 (oneshot realization),
# D51 (failure isolation), D52 (ownership), D54 (no cluster device), D58, D59.
{ lib, clusterlib }:

let

  add = clusterlib.add;
  eval = clusterlib.eval;

  routes = import ./routes.nix { inherit lib; };
  realization = import ./routeRealization.nix { inherit lib; };

  sortedNames = names: lib.sort builtins.lessThan names;

  # The resolved address view of one node, or an empty view.
  # `clusterConfig.clusters` is keyed by cluster name and also carries `this`.
  # A null name means "not resolved", which yields an empty view.
  lookupCluster =
    clusterConfig: clusterName:
    if clusterName == null then
      { }
    else
      let
        clusters = clusterConfig.clusters or { };
      in
      clusters.${clusterName} or { };

  # The node's own resolved addresses.
  #
  # This must NOT read `clusterConfig`, because the route module is injected
  # into the node configuration and `clusterConfig` is built from that same
  # configuration: reading it here makes the address view depend on the module
  # that depends on the address view, and the provider modules silently
  # disappear. The declaration tree is read instead, which is what the address
  # resolver itself consumes.
  # The node's own resolved addresses, read from the cluster view that the
  # framework already builds. `clusters.this.nodes.this` is the current node.
  nodeAddresses =
    clusterConfig: clusterName: nodeName:
    let
      cluster = lookupCluster clusterConfig clusterName;
      nodes = cluster.nodes or { };
      node = if nodeName == null then { } else nodes.${nodeName} or { };
      network = node.network or { };
      addresses = network.addresses or { };
      thisCluster = (clusterConfig.clusters or { }).this or { };
      thisNodes = thisCluster.nodes or { };
      thisNode = thisNodes.this or { };
      thisNetwork = thisNode.network or { };
      thisAddresses = thisNetwork.addresses or { };
    in
    if (addresses.ip or { }) != { } then addresses.ip else thisAddresses.ip or { };

  # The cluster-scope addresses of one cluster.
  clusterScopeAddresses =
    clusterConfig: clusterName:
    let
      cluster = lookupCluster clusterConfig clusterName;
      network = cluster.network or { };
      addresses = network.addresses or { };
    in
    addresses.ip or { };

  # A cross-cluster next hop resolves against the target cluster's
  # cluster-scope addresses and node addresses. Views stay separate so a
  # selector matching the same name in more than one view is reported as
  # ambiguous instead of silently overwritten.
  clusterAddressViewsFor =
    clusterConfig: clusterName:
    let
      cluster = lookupCluster clusterConfig clusterName;
      nodes = cluster.nodes or { };
      nodeViews = builtins.mapAttrs (
        _: node:
        let
          network = node.network or { };
          addresses = network.addresses or { };
        in
        addresses.ip or { }
      ) nodes;
    in
    [ (clusterScopeAddresses clusterConfig clusterName) ] ++ builtins.attrValues nodeViews;

  # Resolve one scope's declarations into concrete routes.
  resolveScope =
    {
      declarations,
      scopeLabel,
      ownAddresses,
      ownClusterAddresses,
      clusterAddressViewsFor,
      ownCluster,
      networks,
    }:
    let
      names = sortedNames (builtins.attrNames declarations);
      resolved = lib.concatMap (
        routeName:
        routes.resolveRoute {
          inherit routeName scopeLabel ownAddresses ownClusterAddresses networks;
          declaration = declarations.${routeName};
          inherit clusterAddressViewsFor ownCluster;
        }
      ) names;
    in
    resolved;

  # D59: two realized routes for the same (destination, metric) are rejected.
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

  # D58: a route may not capture one of the node's own connected prefixes.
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

  # D54: a cluster route may not state a device.
  checkClusterDevices =
    { declarations, scopeLabel }:
    let
      offenders = builtins.filter (
        routeName:
        let
          declaration = declarations.${routeName};
          entries =
            if (declaration.nexthops or null) != null then
              declaration.nexthops
            else
              [ (declaration.via or null) ];
          hasDevice = builtins.any (
            entry: builtins.isAttrs entry && (entry.device or null) != null
          ) entries;
        in
        hasDevice
      ) (builtins.attrNames declarations);
    in
    if offenders == [ ] then
      true
    else
      throw "clusterConfig: ${scopeLabel} route(s) ${
        lib.concatStringsSep ", " offenders
      } state a device. A kernel device name is node-local, so a cluster route must use a node-independent next hop; declare the route at node scope instead";

  # A cluster route is inherited by every node whose `via` selector resolves.
  # A node without a matching address does not get the route and does not fail.
  inheritedFor =
    { declarations, clusterConfig, clusterName, nodeName, networks }:
    let
      ownAddresses = nodeAddresses clusterConfig clusterName nodeName;
      ownClusterAddresses = clusterScopeAddresses clusterConfig clusterName;
      names = sortedNames (builtins.attrNames declarations);
      attempt =
        routeName:
        let
          declaration = declarations.${routeName};
          entries =
            if (declaration.nexthops or null) != null then
              declaration.nexthops
            else
              [ (declaration.via or null) ];
          resolvable = builtins.all (
            entry:
            let
              selector = if builtins.isAttrs entry then entry else { };
              wantedName = selector.address or null;
              wantedTags = selector.tags or [ ];
              clusterOf =
                let
                  declared = selector.cluster or null;
                in
                if declared == null then clusterName else declared;
              addressViews =
                if clusterOf == clusterName then
                  [ ownAddresses ownClusterAddresses ]
                else
                  clusterAddressViewsFor clusterConfig clusterOf;
            in
            (wantedName != null || wantedTags != [ ])
            && (
              let
                matches = routes.selectAddresses {
                  inherit addressViews;
                  selector = selector;
                  inherit routeName;
                  scopeLabel = "cluster '${clusterName}'";
                };
              in
              builtins.length matches == 1
            )
          ) entries;
        in
        if resolvable then
          routes.resolveRoute {
            inherit routeName networks;
            declaration = declaration;
            scopeLabel = "cluster '${clusterName}'";
            inherit ownAddresses ownClusterAddresses;
            ownCluster = clusterName;
            clusterAddressViewsFor = clusterAddressViewsFor clusterConfig;
          }
        else
          [ ];
      # A selector that matches nothing is inert, not an error (D43). A selector
      # that matches several is still an error, so the match count is checked
      # explicitly rather than swallowing every failure with tryEval.
      matchCount =
        entry:
        let
          selector = if builtins.isAttrs entry then entry else { };
          wantedName = selector.address or null;
          wantedTags = selector.tags or [ ];
          clusterOf =
            let
              declared = selector.cluster or null;
            in
            if declared == null then clusterName else declared;
          addressViews =
            if clusterOf == clusterName then
              [ ownAddresses ownClusterAddresses ]
            else
              clusterAddressViewsFor clusterConfig clusterOf;
        in
        if wantedName == null && wantedTags == [ ] then
          0
        else
          builtins.length (routes.matchAddresses { inherit addressViews selector; });
      safeAttempt =
        routeName:
        let
          declaration = declarations.${routeName};
          entries =
            if (declaration.nexthops or null) != null then
              declaration.nexthops
            else
              [ (declaration.via or null) ];
          counts = map matchCount entries;
        in
        if builtins.any (count: count > 1) counts then
          throw "clusterConfig: cluster route '${routeName}' in cluster '${clusterName}' matches more than one address on node '${nodeName}'; disambiguate the selector"
        else if builtins.all (count: count == 1) counts then
          routes.resolveRoute {
            inherit routeName networks;
            declaration = declaration;
            scopeLabel = "cluster '${clusterName}'";
            inherit ownAddresses ownClusterAddresses;
            ownCluster = clusterName;
            clusterAddressViewsFor = clusterAddressViewsFor clusterConfig;
          }
        else
          [ ];
    in
    lib.concatMap safeAttempt names;

in
{
  transformation =
    config:
    add.nixosModule config (
      clusterName: nodeName: nodeConfig:
      let
        clusterConfig = eval.clusterConfig config { inherit clusterName nodeName; };
        cluster = config.domain.clusters.${clusterName};
        clusterNetwork = cluster.network or { };
        nodeNetwork = nodeConfig.network or { };

        networks = clusterNetwork.networks or { };
        clusterRoutes = clusterNetwork.routes or { };
        nodeRoutes = nodeNetwork.routes or { };

        ownAddresses = nodeAddresses clusterConfig clusterName nodeName;
        ownClusterAddresses = clusterScopeAddresses clusterConfig clusterName;

        nodeResolved = resolveScope {
          declarations = nodeRoutes;
          scopeLabel = "node '${clusterName}.${nodeName}'";
          inherit ownAddresses ownClusterAddresses networks;
          ownCluster = clusterName;
          clusterAddressViewsFor = clusterAddressViewsFor clusterConfig;
        };

        # D54: a cluster route may not state a device, because a kernel device
        # name is node-local.
        clusterDevicesChecked = builtins.deepSeq (checkClusterDevices {
          declarations = clusterRoutes;
          scopeLabel = "cluster '${clusterName}'";
        }) true;

        inherited = builtins.seq clusterDevicesChecked (inheritedFor {
          declarations = clusterRoutes;
          inherit clusterConfig clusterName nodeName networks;
        });

        resolved = nodeResolved ++ inherited;

        # Guards run on the combined set so a node route cannot collide with an
        # inherited one.
        checked = builtins.seq (checkDuplicates {
          inherit resolved;
          scopeLabel = "node '${clusterName}.${nodeName}'";
        }) (builtins.seq (checkOwnSubnets {
          inherit resolved ownAddresses;
          scopeLabel = "node '${clusterName}.${nodeName}'";
        }) resolved);

        # F1: `ip route replace` matches on destination and metric, not on
        # `proto`, so a framework default route silently replaces a NixOS
        # `networking.defaultGateway`. Refuse the combination rather than let
        # one mechanism quietly win.
        defaultDestinations = builtins.filter (
          route: route.destination == "0.0.0.0/0" || route.destination == "::/0"
        ) checked;
        hasV4Default = builtins.any (route: route.destination == "0.0.0.0/0") defaultDestinations;
        hasV6Default = builtins.any (route: route.destination == "::/0") defaultDestinations;
        scopeLabel = "node '${clusterName}.${nodeName}'";
      in
      if resolved == [ ] then
        [ ]
      else
        [
          ({ pkgs, config, ... }: {
            # The guard runs in the node module so it can read the NixOS
            # gateway options. Reading them here does not recurse: this module
            # writes only `systemd.services`.
            assertions = [
              {
                assertion = !(hasV4Default && (config.networking.defaultGateway or null) != null);
                message = "clusterConfig: ${scopeLabel} declares a network.routes default route (0.0.0.0/0) while networking.defaultGateway is set. `ip route replace` matches on destination and metric, not proto, so the framework route would silently replace the NixOS gateway. Keep one mechanism per destination: remove networking.defaultGateway, or declare a non-default route";
              }
              {
                assertion = !(hasV6Default && (config.networking.defaultGateway6 or null) != null);
                message = "clusterConfig: ${scopeLabel} declares a network.routes default route (::/0) while networking.defaultGateway6 is set. `ip route replace` matches on destination and metric, not proto, so the framework route would silently replace the NixOS gateway. Keep one mechanism per destination: remove networking.defaultGateway6, or declare a non-default route";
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
