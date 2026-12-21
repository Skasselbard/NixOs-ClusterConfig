# Route resolution for subnet-owned routes and node-local hostRoutes.
#
# Subnet routes resolve named gateways per member node against addresses in
# that network, honor membership overrides, expand network destinations, and
# produce normalized records for the shared route-realization engine.
#
# Design references: Routes.md, D39-D67, D78.
{ lib }:

let

  cidr = import ./cidr.nix { inherit lib; };

  attrsets = lib.attrsets;
  lists = lib.lists;

  sortedNames = names: lib.sort builtins.lessThan names;

  allowedOptionKeys = [
    "scope"
    "src"
    "mtu"
    "advmss"
    "initcwnd"
    "initrwnd"
    "hoplimit"
    "congctl"
    "quickack"
  ];

  reservedOptionKeys = [
    "table"
    "onlink"
    "via"
    "dev"
    "nexthop"
    "nexthops"
    "proto"
  ];

  optionValuePattern = "[A-Za-z0-9_.:/@%+-]*";

  looksLikeIp = value: builtins.match "^[0-9.]+$" value != null || lib.hasInfix ":" value;

  familyOfAddressType = addressType: if addressType == "ipv6" then "ipv6" else "ipv4";

  parseHostAddress =
    { value, routeName, scopeLabel }:
    let
      family = if lib.hasInfix ":" value then "ipv6" else "ipv4";
      width = if family == "ipv6" then 128 else 32;
      parsed = builtins.tryEval (
        let
          result = cidr.parse "${value}/${toString width}";
        in
        builtins.deepSeq result.bits result
      );
    in
    if lib.hasInfix "/" value then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has next hop ip '${value}', which is a prefix. A next hop is a single host address; use `destination` for a prefix"
    else if !parsed.success then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has next hop ip '${value}', which is not a valid IPv4 or IPv6 address${
        if builtins.match "^[A-Za-z_][A-Za-z0-9_.-]*$" value != null then
          "; if '${value}' is an address entry name, use `address = \"${value}\";`"
        else ""
      }"
    else
      family;

  validateOptions =
    { routeName, scopeLabel, options }:
    let
      optionKeys = builtins.attrNames options;
      unknownKeys = builtins.filter (
        key: !(builtins.elem key allowedOptionKeys)
      ) optionKeys;
      reservedKeys = builtins.filter (key: builtins.elem key reservedOptionKeys) optionKeys;
      badValues = builtins.filter (
        key: builtins.match optionValuePattern options.${key} == null
      ) optionKeys;
    in
    if reservedKeys != [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} sets reserved option(s) ${
        lib.concatStringsSep ", " reservedKeys
      }. `table` is deferred to a policy-routing phase, `onlink` is derived, and `via`/`dev`/`nexthop`/`proto` are framework-owned"
    else if unknownKeys != [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} sets unknown option(s) ${
        lib.concatStringsSep ", " unknownKeys
      }. Allowed options: ${lib.concatStringsSep ", " allowedOptionKeys}"
    else if badValues != [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has an invalid value for option(s) ${
        lib.concatStringsSep ", " badValues
      }; values must match ${optionValuePattern}"
    else
      options;

  # ---------------------------------------------------------------------------
  # guards

  checkOwnSubnet =
    { destination, ownAddresses, routeName, scopeLabel, allowConnected ? false }:
    let
      parsed = cidr.parse destination;
      connected = builtins.filter (
        address: (address.prefixLength or null) != null
      ) ownAddresses;
      flat = map (
        address:
        {
          inherit (address) name;
          family = if (address.addressType or null) == "ipv6" then "ipv6" else "ipv4";
          inherit (address) address;
          inherit (address) prefixLength;
        }
      ) connected;
      overlaps =
        entry:
        entry.family == parsed.family
        && parsed.prefixLength >= entry.prefixLength
        && cidr.contains parsed entry.family entry.address;
      shadowed = builtins.filter overlaps flat;
    in
    if allowConnected || shadowed == [ ] then
      true
    else
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination '${destination}' would capture the node's own connected prefix of address '${
        (builtins.head shadowed).name
      }'. Declare it at node scope with `allowConnected = true` if this is intentional";

  # ---------------------------------------------------------------------------
  # hostRoutes escape hatch

  asAttrs = value: if builtins.isAttrs value then value else { };

  resolveHostNextHop =
    { entry, routeName, scopeLabel, ownAddresses }:
    let
      selector = asAttrs entry;
      device = selector.device or null;
      literalValue = if builtins.isString entry then entry else (selector.ip or null);
      literal =
        if literalValue == null then
          null
        else
          {
            address = literalValue;
            family = parseHostAddress {
              value = literalValue;
              inherit routeName scopeLabel;
            };
          };
      linkScope = literal == null && device != null;
      chosen =
        if literal != null then
          literal
        else if linkScope then
          { address = null; family = null; }
        else
          throw "clusterConfig: route '${routeName}' in ${scopeLabel} has a host route next hop with neither ip nor device";
      devicePrefixes = builtins.filter (
        address: (address.input or null) == device && (address.prefixLength or null) != null
      ) ownAddresses;
      onLink =
        device == null
        || linkScope
        || lists.any (
          prefix:
          let
            prefixFamily = if (prefix.addressType or null) == "ipv6" then "ipv6" else "ipv4";
          in
          prefixFamily == chosen.family
          && cidr.contains (cidr.parse "${prefix.address}/${toString prefix.prefixLength}") chosen.family chosen.address
        ) devicePrefixes;
    in
    {
      inherit (chosen) address family;
      inherit device;
      onlink = device != null && !onLink;
    };

  resolveHostRoute =
    { routeName, declaration, scopeLabel, ownAddresses }:
    let
      destination = declaration.destination;
      parsedDestination = cidr.parse destination;
      hasVia = (declaration.via or null) != null;
      hasNexthops = (declaration.nexthops or null) != null;
      nexthopEntries = if hasNexthops then declaration.nexthops else [ declaration.via ];
      resolvedNexthops = map (
        entry:
        resolveHostNextHop {
          inherit entry routeName scopeLabel ownAddresses;
        }
      ) nexthopEntries;
      metric = declaration.metric or null;
      options = validateOptions {
        inherit routeName scopeLabel;
        options = declaration.options or { };
      };
      routeType = declaration.type or "unicast";
      allowConnected = declaration.allowConnected or false;
      single = builtins.head resolvedNexthops;
      family =
        if single.family == null then parsedDestination.family else single.family;
      badFamilies = builtins.filter (
        nexthop: nexthop.family != null && nexthop.family != parsedDestination.family
      ) resolvedNexthops;
    in
    if hasVia && hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares both `via` and `nexthops`"
    else if !hasVia && !hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares neither `via` nor `nexthops`"
    else if hasNexthops && builtins.length resolvedNexthops == 0 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has an empty `nexthops` list"
    else if hasNexthops && lists.any (nexthop: nexthop.address == null) resolvedNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has a multipath next hop without an ip"
    else if badFamilies != [ ] && !hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination '${destination}' (${parsedDestination.family}) does not match next hop family '${single.family}'"
    else if hasNexthops then
      [
        {
          inherit routeName destination metric;
          address = null;
          family = parsedDestination.family;
          device = null;
          onlink = false;
          inherit routeType options allowConnected;
          type = routeType;
          nexthops = resolvedNexthops;
          multipath = true;
        }
      ]
    else
      [
        {
          inherit routeName destination metric;
          inherit (single) address device onlink;
          inherit family;
          type = routeType;
          inherit options allowConnected;
          nexthops = resolvedNexthops;
          multipath = false;
        }
      ];

  resolveHostRoutes =
    { declarations, ownAddresses, scopeLabel }:
    let
      names = sortedNames (builtins.attrNames declarations);
    in
    lists.concatMap (
      routeName:
      resolveHostRoute {
        inherit routeName scopeLabel ownAddresses;
        declaration = declarations.${routeName};
      }
    ) names;

  # ---------------------------------------------------------------------------
  # subnet routes

  normalizeGatewayNexthop =
    entry:
    if builtins.isString entry then
      { gateway = entry; weight = null; }
    else
      { inherit (entry) gateway; weight = entry.weight or null; };

  expandDestination =
    { destination, networkName, networkDeclaration, allNetworks, routeName, scopeLabel }:
    let
      expectedFamily = familyOfAddressType networkDeclaration.addressType;
      networkNames = sortedNames (builtins.attrNames allNetworks);
      targetCidr =
        referenceName:
        let
          target =
            allNetworks.${referenceName}
            or (throw "clusterConfig: route '${routeName}' in ${scopeLabel} references unknown network '${referenceName}'. Declared networks: ${
              if networkNames == [ ] then "none" else lib.concatStringsSep ", " networkNames
            }");
        in
        if target.typeName != "subnet" then
          throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination network '${referenceName}' is not a subnet network"
        else if target.addressType != networkDeclaration.addressType then
          throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination network '${referenceName}' has addressType '${target.addressType}', expected '${networkDeclaration.addressType}'"
        else
          target.declaration.cidr;
      selectByTags =
        wanted:
        let
          matches = builtins.filter (
            name:
            let
              target = allNetworks.${name};
            in
            target.typeName == "subnet"
            && target.addressType == networkDeclaration.addressType
            && lists.all (tag: builtins.elem tag (target.declaration.tags or [ ])) wanted
          ) networkNames;
        in
        if matches == [ ] then
          throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination tags ${lib.concatStringsSep "+" wanted} match no subnet network"
        else
          map targetCidr matches;
    in
    if builtins.isString destination then
      let
        parsed = cidr.parse destination;
      in
      if parsed.family != expectedFamily then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} destination '${destination}' (${parsed.family}) does not match subnet '${networkName}' addressType '${networkDeclaration.addressType}'"
      else
        [ destination ]
    else
      let
        reference = destination.network or null;
      in
      if reference == null then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} has a destination object without a network reference"
      else if builtins.isString reference then
        [ (targetCidr reference) ]
      else
        selectByTags ((asAttrs reference).tags or [ ]);

  resolveGatewayForNode =
    { gatewayName, gatewayDeclaration, networkName, networkDeclaration, nodeAddresses, clusterAddresses, routeName, scopeLabel }:
    let
      expectedFamily = familyOfAddressType networkDeclaration.addressType;
      networkCidr = cidr.parse networkDeclaration.cidr;
      literal = gatewayDeclaration.ip or null;
      wantedAddress = gatewayDeclaration.address or null;
      wantedTags = gatewayDeclaration.tags or [ ];
      allCandidates =
        lib.optional (nodeAddresses ? ${wantedAddress}) {
          name = wantedAddress;
          scope = "node";
          entry = nodeAddresses.${wantedAddress};
        }
        ++ lib.optional (clusterAddresses ? ${wantedAddress}) {
          name = wantedAddress;
          scope = "cluster";
          entry = clusterAddresses.${wantedAddress};
        };
      tagCandidates =
        if wantedTags == [ ] then
          [ ]
        else
          let
            nodeEntries = map (name: { inherit name; entry = nodeAddresses.${name}; scope = "node"; }) (builtins.attrNames nodeAddresses);
            clusterEntries = map (name: { inherit name; entry = clusterAddresses.${name}; scope = "cluster"; }) (builtins.attrNames clusterAddresses);
          in
          builtins.filter (
            candidate:
            lists.all (tag: builtins.elem tag (candidate.entry.tags or [ ])) wantedTags
          ) (nodeEntries ++ clusterEntries);
      candidates = if wantedAddress != null then allCandidates else tagCandidates;
      describe =
        candidate:
        "${candidate.scope}:${candidate.name} (${candidate.entry.address or "<no address>"})";
    in
    if literal != null then
      let
        family = parseHostAddress {
          value = literal;
          inherit routeName scopeLabel;
        };
      in
      if family != expectedFamily then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} gateway '${gatewayName}' ip '${literal}' does not match subnet '${networkName}' addressType '${networkDeclaration.addressType}'"
      else if !(cidr.contains networkCidr expectedFamily literal) then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} gateway '${gatewayName}' ip '${literal}' is outside subnet '${networkName}' cidr '${networkDeclaration.cidr}'"
      else
        { address = literal; inherit family; }
    else if builtins.length candidates == 0 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} gateway '${gatewayName}' matches no address in network '${networkName}'. Network candidates must be node or cluster addresses in this network"
    else if builtins.length candidates > 1 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} gateway '${gatewayName}' matches multiple addresses in network '${networkName}': ${lib.concatStringsSep ", " (map describe candidates)}. Use a unique address name or tag"
    else
      let
        candidate = builtins.head candidates;
        entry = candidate.entry;
        family = expectedFamily;
      in
      if (entry.address or null) == null then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} gateway '${gatewayName}' resolved to a non-IP address in network '${networkName}'"
      else
        { address = entry.address; inherit family; };

  resolveNetworkRoute =
    {
      routeName,
      networkName,
      networkDeclaration,
      declaration,
      nodeAddresses,
      clusterAddresses,
      allNetworks,
      scopeLabel,
    }:
    let
      destinations = expandDestination {
        destination = declaration.destination;
        inherit networkName networkDeclaration allNetworks routeName scopeLabel;
      };
      hasGateway = (declaration.gateway or null) != null;
      hasNexthops = (declaration.nexthops or null) != null;
      metric = declaration.metric or null;
      options = validateOptions {
        inherit routeName scopeLabel;
        options = declaration.options or { };
      };
      routeType = declaration.type or "unicast";
      allowConnected = declaration.allowConnected or false;
      gatewayEntry =
        name:
        networkDeclaration.gateways.${name}
        or (throw "clusterConfig: route '${routeName}' in ${scopeLabel} references unknown gateway '${name}' in network '${networkName}'");
      resolveOneGateway = gatewayName:
        resolveGatewayForNode {
          inherit
            gatewayName
            networkName
            networkDeclaration
            nodeAddresses
            clusterAddresses
            routeName
            scopeLabel
            ;
          gatewayDeclaration = gatewayEntry gatewayName;
        };
      resolvedSingle = if hasGateway then resolveOneGateway declaration.gateway else null;
      resolvedNexthops =
        if hasNexthops then
          map (
            entry:
            let
              normalized = normalizeGatewayNexthop entry;
              nextHop = resolveOneGateway normalized.gateway;
            in
            {
              inherit (nextHop) address family;
              device = null;
              onlink = false;
              inherit (normalized) weight;
              gateway = normalized.gateway;
            }
          ) declaration.nexthops
        else
          [ ];
      multipathFamily =
        if resolvedNexthops == [ ] then null else (builtins.head resolvedNexthops).family;
      badMultipathFamilies = builtins.filter (
        nexthop: nexthop.family != multipathFamily
      ) resolvedNexthops;
      fullRouteName = "${networkName}.${routeName}";
    in
    if hasGateway && hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares both gateway and nexthops"
    else if !hasGateway && !hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares neither gateway nor nexthops"
    else if hasNexthops && builtins.length resolvedNexthops == 0 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has an empty nexthops list"
    else if badMultipathFamilies != [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} mixes gateway address families"
    else
      lists.concatMap (
        destination:
        if hasNexthops then
          [
            {
              routeName = fullRouteName;
              inherit destination metric routeType options allowConnected;
              address = null;
              family = multipathFamily;
              device = null;
              onlink = false;
              type = routeType;
              nexthops = resolvedNexthops;
              multipath = true;
            }
          ]
        else
          [
            {
              routeName = fullRouteName;
              inherit destination metric routeType options allowConnected;
              inherit (resolvedSingle) address family;
              device = null;
              onlink = false;
              type = routeType;
              nexthops = [
                {
                  inherit (resolvedSingle) address family;
                  device = null;
                  onlink = false;
                  weight = null;
                  gateway = declaration.gateway;
                }
              ];
              multipath = false;
            }
          ]
      ) destinations;

in
{
  inherit
    checkOwnSubnet
    expandDestination
    parseHostAddress
    resolveHostRoutes
    resolveNetworkRoute
    validateOptions
    ;
}
