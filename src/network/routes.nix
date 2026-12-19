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

  # Cheap syntactic test used only for error hints.
  looksLikeIp = value: builtins.match "^[0-9.]+$" value != null || lib.hasInfix ":" value;

  # A literal next hop must be a host address, not a prefix. `cidr.parse`
  # requires a prefix length, so validate by parsing with a full-width prefix
  # and rejecting anything that already carries a `/`.
  parseHostAddress =
    { value, routeName, scopeLabel }:
    let
      family = if lib.hasInfix ":" value then "ipv6" else "ipv4";
      width = if family == "ipv6" then 128 else 32;
      # `cidr.parse` returns a lazy attrset, so force the bits to make the
      # parse error observable to `tryEval`.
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
        # A name written into `ip` is the mirror mistake.
        if builtins.match "^[A-Za-z_][A-Za-z0-9_.-]*$" value != null then
          "; if '${value}' is an address entry name, use `address = \"${value}\";`"
        else ""
      }"
    else
      family;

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

  # Flatten resolved address views into searchable entries. Each view is one
  # resolved `network.addresses.ip` scope. An entry carries tags directly so a
  # selector can search several scopes without name collisions overwriting data.
  addressEntries =
    views:
    lists.flatten (
      lists.concatMap (
        addresses:
        attrsets.mapAttrsToList (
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
            tags = entry.tags or [ ];
          }) families
        ) addresses
      ) views
    );

  # Resolve one selector against resolved address views. Returns matching
  # entries as { name, provider, input, family, address, prefixLength, tags }.
  # Non-throwing matcher. Returns the matching entries; an empty list means the
  # selector matched nothing, which is inert at cluster scope (D43).
  matchAddresses =
    { addressViews, selector }:
    let
      wantedName = selector.address or null;
      wantedTags = selector.tags or [ ];
      flat = addressEntries addressViews;
      byName = builtins.filter (entry: entry.name == wantedName) flat;
      byTags = builtins.filter (
        entry: lists.all (tag: builtins.elem tag entry.tags) wantedTags
      ) flat;
      candidates = if wantedName != null then byName else byTags;
    in
    candidates;

  # Throwing wrapper used where a match is required.
  selectAddresses =
    { addressViews, selector, routeName, scopeLabel }:
    let
      candidates = matchAddresses { inherit addressViews selector; };
      wantedName = selector.address or null;
      wantedTags = selector.tags or [ ];
      flat = addressEntries addressViews;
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
      }${
        # A literal IP written into `address` is the most common mistake.
        if wantedName != null && looksLikeIp wantedName then
          ". '${wantedName}' looks like an IP address; use `ip = \"${wantedName}\";` for a literal next hop"
        else ""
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
      ownClusterAddresses,
      clusterAddressViewsFor,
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
      # A next hop can be a node address or a cluster-scope address. The node
      # view and the current cluster's shared view are both eligible; a foreign
      # cluster's shared and node views are eligible for cross-cluster hops.
      addressViews =
        if clusterName == ownCluster then
          [ ownAddresses ownClusterAddresses ]
        else
          clusterAddressViewsFor clusterName;
      # Exactly one of `ip`, `address`, `tags` identifies the next hop. A
      # literal has no cluster to resolve in, so `cluster` is rejected with it.
      declaredIp = selector.ip or null;
      declaredAddress = selector.address or null;
      declaredTags = selector.tags or [ ];
      declaredCluster = selector.cluster or null;
      selectorCount =
        (if declaredIp == null then 0 else 1)
        + (if declaredAddress == null then 0 else 1)
        + (if declaredTags == [ ] then 0 else 1);
      # A literal next hop is either a plain string (shorthand) or the `ip`
      # field. Its family comes from the address itself, and the kernel
      # resolves the device unless one is stated.
      literalValue =
        if builtins.isString entry then
          entry
        else
          declaredIp;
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
      # A link-scope route states a device and no next hop (D50).
      linkScope =
        literal == null
        && device != null
        && (selector.address or null) == null
        && (selector.tags or [ ]) == [ ];
      selected =
        if literal != null || linkScope then
          [ ]
        else
          selectAddresses {
            inherit addressViews routeName scopeLabel;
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
    if selectorCount > 1 then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} sets more than one of `ip`, `address`, and `tags` on one next hop; they are alternatives"
    else if declaredIp != null && declaredCluster != null then
      throw "clusterConfig: route '${routeName}' in ${scopeLabel} sets `cluster` together with `ip`. A literal next hop has no cluster to resolve in; use `address` to reference a named address in another cluster"
    else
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
      ownClusterAddresses,
      clusterAddressViewsFor,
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
          inherit
            entry
            routeName
            scopeLabel
            ownAddresses
            ownClusterAddresses
            clusterAddressViewsFor
            ownCluster
            ;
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
