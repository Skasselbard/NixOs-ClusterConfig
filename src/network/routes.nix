# Route resolution.
#
# Resolves `network.routes` at node and cluster scope into a per-node list of
# concrete routes, and expands cluster-network destinations. Pure: it reads the
# resolved address view and the declaration tree, and returns data.
#
# Design references: D39 (framework-owned), D40 (`via.device`), D41 (devices are
# named), D42 (`onlink` derived), D43 (cluster inheritance), D44 (no expansion),
# D47 (cluster networks), D48 (cross-cluster next hops), D54 (no cluster device),
# D58 (own-subnet guard), D59 (duplicate guard).
{ lib }:

let

  cidr = import ./cidr.nix { inherit lib; };

  attrsets = lib.attrsets;
  lists = lib.lists;

  sortedNames = names: lib.sort builtins.lessThan names;

  # `options` is an allowlist (D60). Values are pattern-checked as defence in
  # depth on top of argument quoting (D56).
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

  # A route is a plain string or an attrset. Normalise to an attrset so the
  # resolver has one shape to work with.
  asAttrs = value: if builtins.isAttrs value then value else { };

  # ---------------------------------------------------------------------------
  # destination

  # Expand a destination declaration into a list of CIDR strings.
  expandDestination =
    { destination, networks, routeName, scopeLabel }:
    if builtins.isString destination then
      [ destination ]
    else
      let
        reference = destination.network or null;
        networkNames = sortedNames (builtins.attrNames networks);
        selectNetwork =
          name:
          let
            network = networks.${name};
          in
          if (network.cidrs or [ ]) == [ ] then
            throw "clusterConfig: route '${routeName}' in ${scopeLabel} uses cluster network '${name}', which declares no cidrs"
          else
            network.cidrs;
        matches =
          if builtins.isString reference then
            if networks ? ${reference} then
              [ reference ]
            else
              throw "clusterConfig: route '${routeName}' in ${scopeLabel} references unknown cluster network '${reference}'. Declared networks: ${
                if networkNames == [ ] then "none" else lib.concatStringsSep ", " networkNames
              }"
          else
            let
              wanted = (asAttrs reference).tags or [ ];
            in
            builtins.filter (
              name: lists.all (tag: builtins.elem tag (networks.${name}.tags or [ ])) wanted
            ) networkNames;
      in
      if reference == null then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} has a destination object without a network reference"
      else if matches == [ ] then
        throw "clusterConfig: route '${routeName}' in ${scopeLabel} matches no cluster network"
      else
        lists.concatMap selectNetwork matches;

  # ---------------------------------------------------------------------------
  # next hops

  # Resolve one selector against a resolved address view. Returns the matching
  # entries as { name, provider, input, family, address, prefixLength }.
  #
  # `addresses` is the resolved `network.addresses.ip` view of one scope.
  # Non-throwing matcher. Returns the matching entries; an empty list means the
  # selector matched nothing, which is inert at cluster scope (D43).
  matchAddresses =
    { addresses, selector }:
    let
      wantedName = selector.address or null;
      wantedTags = selector.tags or [ ];
      entries = attrsets.mapAttrsToList (
        name: entry:
        let
          families = lists.filter (family: (entry.${family} or null) != null) [
            "ipv4"
            "ipv6"
          ];
        in
        map (family: {
          inherit name family;
          inherit (entry) provider input;
          inherit (entry.${family}) address prefixLength;
        }) families
      ) addresses;
      flat = lists.concatMap (value: value) entries;
      byName = builtins.filter (entry: entry.name == wantedName) flat;
      byTags = builtins.filter (
        entry: lists.all (tag: builtins.elem tag (addresses.${entry.name}.tags or [ ])) wantedTags
      ) flat;
      candidates = if wantedName != null then byName else byTags;
    in
    candidates;

  # Throwing wrapper used where a match is required.
  selectAddresses =
    { addresses, selector, routeName, scopeLabel }:
    let
      candidates = matchAddresses { inherit addresses selector; };
      wantedName = selector.address or null;
      wantedTags = selector.tags or [ ];
      entries = attrsets.mapAttrsToList (
        name: entry:
        let
          families = lists.filter (family: (entry.${family} or null) != null) [
            "ipv4"
            "ipv6"
          ];
        in
        map (family: {
          inherit name family;
          inherit (entry) provider input;
          inherit (entry.${family}) address prefixLength;
        }) families
      ) addresses;
      flat = lists.concatMap (value: value) entries;
      describe =
        entry:
        "${entry.name} (${entry.provider}${if entry.input == null then "" else ".${entry.input}"}, ${entry.family} ${entry.address})";
    in
    if wantedName == null && wantedTags == [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} has a next hop with neither an address name nor tags"
    else if candidates == [ ] then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} matches no address${
        if wantedName != null then " named '${wantedName}'" else ""
      }${
        if wantedTags == [ ] then "" else " tagged ${lib.concatStringsSep "+" wantedTags}"
      }. Available addresses: ${
        if flat == [ ] then "none" else lib.concatStringsSep ", " (map describe flat)
      }"
    else if builtins.length candidates > 1 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} matches ${toString (builtins.length candidates)} addresses (${
        lib.concatStringsSep ", " (map describe candidates)
      }); disambiguate with a device or use nexthops"
    else
      candidates;

  # Resolve one `via`/`nexthops` entry into a concrete next hop.
  #
  # Returns { address, family, device, onlink }.
  resolveNextHop =
    {
      entry,
      routeName,
      scopeLabel,
      ownAddresses,
      clusterAddresses,
      ownCluster,
    }:
    let
      selector = asAttrs entry;
      device = selector.device or null;
      # `or` only falls back when the attribute is missing, so a declared
      # `cluster = null` must be handled explicitly.
      clusterName =
        let
          declared = selector.cluster or null;
        in
        if declared == null then ownCluster else declared;
      addresses =
        if clusterName == ownCluster then
          ownAddresses
        else
          clusterAddresses clusterName;
      # A literal next hop is a plain string. Its family comes from the address
      # itself, and the kernel resolves the device.
      literal =
        if builtins.isString entry then
          let
            family = if lib.hasInfix ":" entry then "ipv6" else "ipv4";
          in
          {
            address = entry;
            inherit family;
          }
        else
          null;
      # A link-scope route states a device and no next hop (D50).
      linkScope = literal == null && device != null && (selector.address or null) == null && (selector.tags or [ ]) == [ ];
      selected =
        if literal != null || linkScope then
          [ ]
        else
          selectAddresses {
            inherit addresses routeName scopeLabel;
            selector = selector;
          };
      chosen =
        if literal != null then
          literal
        else if linkScope then
          # A link-scope route has no next hop, so its family comes from the
          # destination.
          { address = null; family = null; }
        else
          builtins.head selected;
      # `onlink` is derived: a stated device whose prefixes do not contain the
      # next hop needs it (D42).
      devicePrefixesFlat = lists.concatMap (
        address:
        let
          families = lists.filter (family: (address.${family} or null) != null) [
            "ipv4"
            "ipv6"
          ];
        in
        map (family: {
          inherit family;
          inherit (address.${family}) address prefixLength;
        }) families
      ) (builtins.filter (address: (address.input or null) == device) (builtins.attrValues ownAddresses));
      onLink =
        device == null
        || linkScope
        || lists.any (
          prefix:
          prefix.family == chosen.family
          && cidr.contains (cidr.parse "${prefix.address}/${toString prefix.prefixLength}") chosen.family chosen.address
        ) devicePrefixesFlat;
    in
    {
      inherit (chosen) address family;
      inherit device;
      onlink = device != null && !onLink;
    };

  # ---------------------------------------------------------------------------
  # guards

  # D58: a route may not capture one of the node's own connected prefixes.
  checkOwnSubnet =
    { destination, ownAddresses, routeName, scopeLabel, allowConnected ? false }:
    let
      parsed = cidr.parse destination;
      connected = attrsets.mapAttrsToList (
        name: address:
        let
          families = lists.filter (family: (address.${family} or null) != null) [
            "ipv4"
            "ipv6"
          ];
        in
        map (family: {
          inherit name family;
          inherit (address.${family}) address prefixLength;
        }) families
      ) ownAddresses;
      flat = lists.concatMap (value: value) connected;
      # A route shadows a connected prefix only when it is at least as specific
      # as that prefix and covers it. A default route contains every prefix but
      # does not shadow any of them: the kernel prefers the more specific
      # connected route. Only a route that is equal to, or narrower than, a
      # connected prefix can take traffic away from it.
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
  # one route

  resolveRoute =
    {
      routeName,
      declaration,
      scopeLabel,
      ownAddresses,
      clusterAddresses,
      ownCluster,
      networks,
    }:
    let
      destinations = expandDestination {
        inherit (declaration) destination;
        inherit networks routeName scopeLabel;
      };
      hasVia = (declaration.via or null) != null;
      hasNexthops = (declaration.nexthops or null) != null;
      nexthopEntries =
        if hasNexthops then declaration.nexthops else [ declaration.via ];
      resolvedNexthops = map (
        entry:
        resolveNextHop {
          inherit entry routeName scopeLabel ownAddresses clusterAddresses ownCluster;
        }
      ) nexthopEntries;
      metric = declaration.metric or null;
      options = declaration.options or { };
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
    else if hasVia && hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares both `via` and `nexthops`"
    else if !hasVia && !hasNexthops then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} declares neither `via` nor `nexthops`"
    else
      lists.concatMap (
        destination:
        # A multipath route is one route with several next hops, so it yields a
        # single entry. Emitting one entry per next hop would look like duplicate
        # destinations to the duplicate guard (D59).
        if hasNexthops then
          [
            {
              inherit routeName destination metric;
              address = null;
              family = (builtins.head resolvedNexthops).family;
              device = null;
              onlink = false;
              inherit (declaration) type options;
              allowConnected = declaration.allowConnected or false;
              nexthops = resolvedNexthops;
              multipath = true;
            }
          ]
        else
          map (nexthop: {
            inherit routeName destination metric;
            inherit (nexthop) address device onlink;
            # A link-scope route has no next hop, so its family comes from the
            # destination.
            family =
              if nexthop.family == null then
                (cidr.parse destination).family
              else
                nexthop.family;
            inherit (declaration) type options;
            allowConnected = declaration.allowConnected or false;
            nexthops = resolvedNexthops;
            multipath = false;
          }) resolvedNexthops
      ) destinations;

in
{
  inherit
    checkOwnSubnet
    expandDestination
    matchAddresses
    resolveNextHop
    resolveRoute
    selectAddresses
    ;
}
