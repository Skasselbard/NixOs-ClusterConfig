# Shared helpers for built-in endpoint types. Endpoint types own their target,
# bind, and name semantics; these functions only implement the selector and
# visibility rules documented in ServiceEndpoints.md.
{ lib }:

let

  visibilityOrder = {
    loopback = 0;
    node = 1;
    cluster = 2;
    site = 3;
    public = 4;
  };

  visibilityValue = visibility: visibilityOrder.${visibility};

  minVisibility =
    left: right:
    if visibilityValue left <= visibilityValue right then left else right;

  minVisibilityOf = visibilities: lib.foldl' minVisibility "public" visibilities;

  isLocalVisibility = visibility: visibility == "loopback" || visibility == "node";

  # Flatten the resolved address view (type -> name -> entry) into entries with
  # their type and name attached.
  addressEntries =
    addresses:
    lib.concatMap (
      typeName:
      lib.mapAttrsToList (name: value: {
        inherit typeName name value;
      }) (addresses.${typeName} or { })
    ) (builtins.attrNames addresses);

  selectorTags =
    selector: label:
    if builtins.isString selector then
      null
    else if !(builtins.isAttrs selector) then
      throw "endpoint: ${label} selector must be an address name or a tag selector"
    else
      let
        unknown = builtins.filter (name: name != "tags") (builtins.attrNames selector);
      in
      if unknown != [ ] then
        throw "endpoint: ${label} selector has unknown field(s): ${lib.concatStringsSep ", " unknown}"
      else if !(selector ? tags) then
        throw "endpoint: ${label} selector requires tags when it is an attribute set"
      else if !(builtins.isList selector.tags) || selector.tags == [ ] then
        throw "endpoint: ${label} tag selector requires a non-empty tag list"
      else
        selector.tags;

  matchesSelector =
    selector: entry:
    if builtins.isString selector then
      entry.name == selector
    else
      let
        tags = selectorTags selector "address";
      in
      lib.all (tag: builtins.elem tag (entry.value.tags or [ ])) tags;

  describeEntries = entries: if entries == [ ] then "none" else lib.concatMapStringsSep ", " (entry: entry.name) entries;

  resolveAddress =
    { addresses, selector, label }:
    let
      entries = addressEntries addresses;
      selected = builtins.filter (matchesSelector selector) entries;
    in
    if builtins.length selected == 1 then
      builtins.head selected
    else if builtins.length selected == 0 then
      throw "endpoint: ${label} selector matched no address; available addresses: ${describeEntries entries}"
    else
      throw "endpoint: ${label} selector matched multiple addresses: ${lib.concatMapStringsSep ", " (entry: entry.name) selected}";

  # An `ip` endpoint target must select an `ip` address; the resolved payload
  # shape is consumed directly by targets and bind entries.
  resolveIpAddress =
    { addresses, selector, label }:
    let
      entry = resolveAddress { inherit addresses selector label; };
    in
    if entry.typeName == "ip" then
      entry
    else
      throw "endpoint: ${label} selector matched address '${entry.name}' of type '${entry.typeName}', but an ip endpoint requires an ip address";

  resolveBind =
    { addresses, bind, label }:
    if bind == "any" || bind == "loopback" then
      bind
    else if builtins.isAttrs bind then
      let
        unknown = builtins.filter (name: name != "address" && name != "tags") (builtins.attrNames bind);
        hasAddress = (bind.address or null) != null;
        hasTags = (bind.tags or null) != null;
        selector =
          if hasAddress then bind.address else if hasTags then { inherit (bind) tags; } else bind;
      in
      if unknown != [ ] then
        throw "endpoint: ${label} bind has unknown field(s): ${lib.concatStringsSep ", " unknown}"
      else if hasAddress && hasTags then
        throw "endpoint: ${label} bind must set exactly one of address or tags"
      else if !hasAddress && !hasTags then
        throw "endpoint: ${label} bind must set exactly one of address or tags"
      else
        (resolveIpAddress {
          inherit addresses selector;
          label = "${label} bind";
        }).value
    else
      throw "endpoint: ${label} bind must be \"any\", \"loopback\", or an address selector";

  # Normalize a resolved bind selection into the listener view service
  # implementations consume. "any" and "loopback" are declaration sentinels;
  # each family gets its literal bind address. Explicit addresses keep only
  # their address payload, not routing prefixes.
  normalizeBind =
    bind:
    if builtins.isString bind && bind == "any" then
      {
        mode = "any";
        ipv4 = { address = "0.0.0.0"; };
        ipv6 = { address = "::"; };
      }
    else if builtins.isString bind && bind == "loopback" then
      {
        mode = "loopback";
        ipv4 = { address = "127.0.0.1"; };
        ipv6 = { address = "::1"; };
      }
    else if builtins.isAttrs bind then
      {
        mode = "address";
        ipv4 = if (bind.ipv4 or null) != null then { inherit (bind.ipv4) address; } else null;
        ipv6 = if (bind.ipv6 or null) != null then { inherit (bind.ipv6) address; } else null;
      }
    else
      throw "endpoint: resolved bind must be \"any\", \"loopback\", or a resolved address";

  dnsLabelPattern = "[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?";

  validateDnsName =
    name:
    let
      labels = lib.splitString "." name;
    in
    if name == "" || lib.hasPrefix "." name || lib.hasSuffix "." name then
      throw "endpoint: invalid DNS name '${name}'"
    else if lib.any (label: builtins.match dnsLabelPattern label == null) labels then
      throw "endpoint: invalid DNS name '${name}'"
    else
      name;

  canonicalName =
    { cluster, endpoint, service }:
    let
      nameConfig = endpoint.name or { };
      prefix = nameConfig.prefix or null;
      suffix = cluster.fqdn or "";
      base = if prefix == null then "${service.name}.${suffix}" else "${prefix}.${service.name}.${suffix}";
    in
    if !(nameConfig.canonical or true) then null else validateDnsName base;

  dnsNames =
    { cluster, endpoint, service }:
    let
      nameConfig = endpoint.name or { };
      canonical = if nameConfig.canonical or true then canonicalName { inherit cluster endpoint service; } else null;
      aliases = nameConfig.aliases or [ ];
      canonicalEntries =
        if canonical == null then
          { }
        else
          {
            ${canonical} = {
              canonical = true;
              aliases = aliases;
              aliasOf = null;
            };
          };
      aliasEntries = builtins.listToAttrs (
        map (alias: {
          name = validateDnsName alias;
          value = {
            canonical = false;
            aliases = [ ];
            aliasOf = canonical;
          };
        }) aliases
      );
    in
    canonicalEntries // aliasEntries;

  targetName =
    { cluster, endpoint, service }:
    let
      nameConfig = endpoint.name or { };
    in
    if nameConfig.canonical or true then canonicalName { inherit cluster endpoint service; } else null;

in
{
  inherit
    addressEntries
    canonicalName
    dnsNames
    isLocalVisibility
    matchesSelector
    minVisibility
    minVisibilityOf
    normalizeBind
    resolveAddress
    resolveBind
    resolveIpAddress
    targetName
    validateDnsName
    visibilityOrder
    ;
}
