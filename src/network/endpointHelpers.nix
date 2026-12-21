# Shared helpers for built-in endpoint types. Endpoint types own their target,
# bind, and name semantics; these functions implement typed IPv4/IPv6 address
# selection, family-map targets/binds, and local visibility validation.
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

  ipFamilies = [ "ipv4" "ipv6" ];

  acceptedTypesFor =
    ipFamily:
    if ipFamily == "ipv4" then
      [ "ipv4" ]
    else if ipFamily == "ipv6" then
      [ "ipv6" ]
    else
      ipFamilies;

  # Flatten the resolved address view (type -> name -> entry) into entries with
  # their concrete type and name attached.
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

  acceptedEntries =
    addresses: acceptedTypes: entry: builtins.elem entry.typeName acceptedTypes;

  resolveIpAddressMap =
    { addresses, selector, acceptedTypes, label }:
    let
      allEntries = addressEntries addresses;
      entries = builtins.filter (acceptedEntries addresses acceptedTypes) allEntries;
      selected = builtins.filter (matchesSelector selector) entries;
      byType = typeName: builtins.filter (entry: entry.typeName == typeName) selected;
      resultFor =
        typeName:
        let
          matches = byType typeName;
        in
        if matches == [ ] then null else builtins.head matches;
      typeMatches = lib.listToAttrs (
        map
          (typeName: {
            name = typeName;
            value = byType typeName;
          })
          acceptedTypes
      );
      duplicateTypes = builtins.filter (
        typeName: builtins.length typeMatches.${typeName} > 1
      ) acceptedTypes;
      otherMatches =
        if builtins.isString selector then
          builtins.filter (entry: entry.name == selector) allEntries
        else
          [ ];
      available = builtins.filter (acceptedEntries addresses acceptedTypes) allEntries;
      result = lib.listToAttrs (
        map
          (typeName: {
            name = typeName;
            value = resultFor typeName;
          })
          acceptedTypes
      );
    in
    if builtins.isString selector then
      if builtins.length selected == 1 then
        result
      else if builtins.length selected > 1 then
        throw "endpoint: ${label} selector '${selector}' matched multiple addresses: ${lib.concatMapStringsSep ", " (entry: entry.name) selected}"
      else if otherMatches != [ ] then
        throw "endpoint: ${label} selector '${selector}' matched address of type '${(builtins.head otherMatches).typeName}', which is not accepted by the endpoint's address types (${lib.concatStringsSep ", " acceptedTypes})"
      else
        throw "endpoint: ${label} selector matched no address; available addresses: ${describeEntries available}"
    else
      if selected == [ ] then
        throw "endpoint: ${label} tag selector matched no address; available addresses: ${describeEntries available}"
      else if duplicateTypes != [ ] then
        throw "endpoint: ${label} tag selector matched multiple addresses for type(s) ${lib.concatStringsSep ", " duplicateTypes}: ${
          lib.concatMapStringsSep ", " (entry: entry.name) selected
        }"
      else
        result;

  targetAddressesMap =
    { selectedMap, acceptedTypes }:
    builtins.listToAttrs (
      map
        (typeName: {
          name = typeName;
          value =
            if !(builtins.elem typeName acceptedTypes) then
              null
            else if selectedMap.${typeName} or null == null then
              null
            else
              selectedMap.${typeName}.value;
        })
        ipFamilies
    );

  # Default bind for a node endpoint: the same selected target addresses,
  # per permitted address type.
  normalizeSelectedBind =
    { selectedMap, acceptedTypes }:
    let
      familyBind =
        typeName:
        let
          selected = selectedMap.${typeName} or null;
        in
        if selected == null then
          null
        else
          { address = selected.value.address; };
    in
    {
      mode = "address";
      ipv4 = if builtins.elem "ipv4" acceptedTypes then familyBind "ipv4" else null;
      ipv6 = if builtins.elem "ipv6" acceptedTypes then familyBind "ipv6" else null;
    };

  normalizeBind =
    { bind, acceptedTypes }:
    let
      include = typeName: builtins.elem typeName acceptedTypes;
      anyBind = typeName: if include typeName then { address = if typeName == "ipv6" then "::" else "0.0.0.0"; } else null;
      loopbackBind = typeName: if include typeName then { address = if typeName == "ipv6" then "::1" else "127.0.0.1"; } else null;
      addressBind =
        typeName:
        let
          value = bind.${typeName} or null;
        in
        if !include typeName || value == null then
          null
        else if builtins.isAttrs value && (value.address or null) != null then
          { inherit (value) address; }
        else
          throw "endpoint: resolved bind ${typeName} must be null or { address = \"...\"; }";
    in
    if builtins.isString bind && bind == "any" then
      {
        mode = "any";
        ipv4 = anyBind "ipv4";
        ipv6 = anyBind "ipv6";
      }
    else if builtins.isString bind && bind == "loopback" then
      {
        mode = "loopback";
        ipv4 = loopbackBind "ipv4";
        ipv6 = loopbackBind "ipv6";
      }
    else if builtins.isAttrs bind then
      {
        mode = "address";
        ipv4 = addressBind "ipv4";
        ipv6 = addressBind "ipv6";
      }
    else
      throw "endpoint: resolved bind must be \"any\", \"loopback\", or a resolved address map";

  resolveBind =
    { addresses, bind, acceptedTypes, label }:
    if bind == "any" || bind == "loopback" then
      normalizeBind { inherit bind acceptedTypes; }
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
        let
          selectedMap = resolveIpAddressMap {
            inherit addresses selector acceptedTypes;
            label = "${label} bind";
          };
        in
        normalizeSelectedBind { inherit selectedMap acceptedTypes; }
    else
      throw "endpoint: ${label} bind must be \"any\", \"loopback\", or an address selector";

  targetVisibilityOf =
    { selectedMap, acceptedTypes, label }:
    let
      visibilities = lib.concatMap (
        typeName:
        let
          selected = selectedMap.${typeName} or null;
        in
        if selected == null then [ ] else [ (selected.value.intents.visibility or "cluster") ]
      ) acceptedTypes;
    in
    if visibilities == [ ] then
      throw "endpoint: ${label} selected no target addresses"
    else
      minVisibilityOf visibilities;

  validateLocalBind =
    { endpointName, nodeName, targetMap, bindMap, acceptedTypes }:
    let
      targets = lib.concatMap (
        typeName:
        let
          target = targetMap.${typeName} or null;
        in
        if target == null then
          [ ]
        else
          [
            {
              inherit typeName target;
              visibility = target.intents.visibility or "cluster";
            }
          ]
      ) acceptedTypes;
      localFlags = map (entry: isLocalVisibility entry.visibility) targets;
      mixed = builtins.any (flag: flag) localFlags && builtins.any (flag: !flag) localFlags;
      checkOne =
        entry:
        let
          bindValue = bindMap.${entry.typeName} or null;
          loopbackAddress = if entry.typeName == "ipv6" then "::1" else "127.0.0.1";
        in
        if bindValue == null then
          throw "endpoint: ip endpoint '${endpointName}' on node '${nodeName}' targets a ${entry.typeName} address and must provide a ${entry.typeName} bind"
        else if entry.visibility == "loopback" then
          if bindValue.address == loopbackAddress then
            true
          else
            throw "endpoint: ip endpoint '${endpointName}' on node '${nodeName}' targets a loopback ${entry.typeName} address and must bind the loopback ${entry.typeName} address"
        else if entry.visibility == "node" then
          if bindValue.address == entry.target.address then
            true
          else
            throw "endpoint: ip endpoint '${endpointName}' on node '${nodeName}' targets a node ${entry.typeName} address and must bind the same address"
        else
          true;
    in
    if targets == [ ] then
      throw "endpoint: ip endpoint '${endpointName}' on node '${nodeName}' has no target addresses"
    else if mixed then
      throw "endpoint: ip endpoint '${endpointName}' on node '${nodeName}' mixes local (loopback/node) and non-local target address visibility; select one visibility or declare separate endpoints"
    else
      map checkOne targets;

  flattenTargetAddresses =
    target:
    if builtins.isAttrs target && builtins.isAttrs (target.addresses or null) then
      lib.concatMap (
        typeName:
        let
          address = target.addresses.${typeName} or null;
        in
        if address == null then
          [ ]
        else
          [ (address // { addressType = typeName; }) ]
      ) (builtins.attrNames target.addresses)
    else
      [ ];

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
    acceptedTypesFor
    addressEntries
    canonicalName
    dnsNames
    flattenTargetAddresses
    ipFamilies
    isLocalVisibility
    matchesSelector
    minVisibility
    minVisibilityOf
    normalizeBind
    normalizeSelectedBind
    resolveBind
    resolveIpAddressMap
    targetAddressesMap
    targetName
    targetVisibilityOf
    validateDnsName
    validateLocalBind
    visibilityOrder
    ;
}
