# VRRP participation and cluster VIPs.
#
# Cluster VIP declarations live in cluster network declarations or standalone
# cluster address-type roots. Node participation lives in matching node network
# memberships or standalone node roots. Inputs with the same name merge across
# placements, while each VIP keeps its network-derived or explicit prefix.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
  networkLib = import ../../network/lib.nix { inherit lib; };
  placements = import ../../network/providerPlacements.nix { inherit lib; };
  mkOption = lib.mkOption;

  str = lib.types.str;
  bool = lib.types.bool;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  lines = lib.types.lines;
  enum = lib.types.enum;
  ints = lib.types.ints;

  inherit (networkLib.get) sortedNames;

  clusterDefinition =
    clusterName:
    networkLib.get.cluster {
      inherit config clusterName;
      errorPrefix = "keepalived";
    };

  nodeDefinitions = clusterName:
    let
      cluster = clusterDefinition clusterName;
    in
    (cluster.machines or { }) // (cluster.vms or { });

  groupsFor =
    { clusterName, scope, nodeName ? null, network }:
    lib.filter (
      group: group.providerName == "keepalived"
    ) (placements.groupPlacements {
      inherit config clusterName scope nodeName network;
    });

  clusterGroupsFor =
    clusterName:
    let
      clusterNetwork = (clusterDefinition clusterName).network or { };
    in
    builtins.listToAttrs (
      map (group: { name = group.input; value = group; }) (
        lib.filter (group: group.input != null) (groupsFor {
          inherit clusterName;
          scope = "cluster";
          network = clusterNetwork;
        })
      )
    );

  nodeGroupsForNode =
    clusterName: nodeName:
    let
      nodeNetwork = (nodeDefinitions clusterName).${nodeName}.network or { };
    in
    builtins.listToAttrs (
      map (group: { name = group.input; value = group; }) (
        lib.filter (group: group.input != null) (groupsFor {
          inherit clusterName nodeName;
          scope = "node";
          network = nodeNetwork;
        })
      )
    );

  nodeGroupMaps = clusterName:
    lib.mapAttrs (_: _: true) (nodeDefinitions clusterName) // { };

  participantData =
    { clusterName, input }:
    let
      nodes = nodeDefinitions clusterName;
      entries = lib.concatMap (
        nodeName:
        let
          groups = nodeGroupsForNode clusterName nodeName;
        in
        if groups ? ${input} then
          [ { inherit nodeName; group = groups.${input}; } ]
        else
          [ ]
      ) (sortedNames (builtins.attrNames nodes));
    in
    entries;

  participants = clusterName: input: map (entry: entry.nodeName) (participantData { inherit clusterName input; });

  participantInputFor =
    { clusterName, input, nodeName }:
    let
      groups = nodeGroupsForNode clusterName nodeName;
    in
    if groups ? ${input} then
      groups.${input}.mergedInput
    else
      throw "keepalived.${input}: node '${nodeName}' is not a participant";

  # Explicit priorities are reserved; omitted participants get free values in
  # descending order. The same sorted node list is used on every node.
  priorityMapFor =
    clusterName: input:
    let
      names = participants clusterName input;
      explicitMap = lib.listToAttrs (
        map (
          name:
          {
            name = name;
            value = (participantInputFor { inherit clusterName input; nodeName = name; }).priority or null;
          }
        ) names
      );
      explicitValues = lib.filter (value: value != null) (lib.attrValues explicitMap);
      duplicateValues = networkLib.get.duplicates explicitValues;
      omitted = lib.filter (name: explicitMap.${name} == null) names;
      free = lib.filter (value: !(builtins.elem value explicitValues)) (
        lib.reverseList (lib.range 0 255)
      );
      explicitEntries = lib.filter (name: explicitMap.${name} != null) names;
    in
    if duplicateValues != [ ] then
      throw "keepalived.${input}: duplicate explicit priorities: ${
        lib.concatMapStringsSep ", " toString duplicateValues
      }"
    else if builtins.length free < builtins.length omitted then
      throw "keepalived.${input}: not enough free priorities for ${toString (builtins.length omitted)} node(s)"
    else
      lib.listToAttrs (
        map (name: { inherit name; value = explicitMap.${name}; }) explicitEntries
        ++ lib.imap0 (index: name: { inherit name; value = builtins.elemAt free index; }) omitted
      );

  virtualRouterIdMapFor =
    clusterName:
    let
      declarations = clusterGroupsFor clusterName;
      inputs = sortedNames (builtins.attrNames declarations);
      explicitMap = lib.listToAttrs (
        map (
          input:
          {
            name = input;
            value = declarations.${input}.mergedInput.virtualRouterId or null;
          }
        ) inputs
      );
      explicitValues = lib.filter (value: value != null) (lib.attrValues explicitMap);
      duplicateValues = networkLib.get.duplicates explicitValues;
      omitted = lib.filter (input: explicitMap.${input} == null) inputs;
      free = lib.filter (value: !(builtins.elem value explicitValues)) (lib.range 1 255);
      explicitEntries = lib.filter (input: explicitMap.${input} != null) inputs;
    in
    if duplicateValues != [ ] then
      throw "keepalived: duplicate explicit virtualRouterId values: ${
        lib.concatMapStringsSep ", " toString duplicateValues
      }"
    else if builtins.length free < builtins.length omitted then
      throw "keepalived: not enough free virtualRouterId values for ${toString (builtins.length omitted)} input(s)"
    else
      lib.listToAttrs (
        map (input: { name = input; value = explicitMap.${input}; }) explicitEntries
        ++ lib.imap0 (index: input: { name = input; value = builtins.elemAt free index; }) omitted
      );

  virtualRouterIdFor =
    clusterName: input:
    let
      ids = virtualRouterIdMapFor clusterName;
    in
    ids.${input} or (throw "keepalived.${input}: no virtualRouterId could be assigned");

  clusterGroupFor =
    clusterName: input:
    let
      groups = clusterGroupsFor clusterName;
    in
    groups.${input}
    or (throw "keepalived.${input}: no matching cluster keepalived input in cluster '${clusterName}'");

  vipAddresses =
    addresses:
    lib.concatMap (
      address:
      if (address.address or null) == null || (address.prefixLength or null) == null then
        [ ]
      else
        [ { addr = networkLib.cidr.format { inherit (address) address prefixLength; }; } ]
    ) (lib.attrValues addresses);

  extraConfigFor =
    { clusterInput, nodeConfig }:
    lib.concatStringsSep "\n" (
      [ "advert_int ${toString clusterInput.advertInterval}" ]
      ++ lib.optional (clusterInput.authPass != null) ''
        authentication {
          auth_type PASS
          auth_pass ${clusterInput.authPass}
        }
      ''
      ++ lib.optional (clusterInput.extraConfig != "") clusterInput.extraConfig
      ++ lib.optional (nodeConfig.extraConfig != "") nodeConfig.extraConfig
    );

  nodeModuleFor =
    { clusterConfig, nodeName, providerConfig, input, ... }:
    let
      clusterName = clusterConfig.clusters.this.name or (throw "keepalived: clusterConfig has no clusters.this.name");
      clusterGroup = clusterGroupFor clusterName input;
      clusterInput = clusterGroup.mergedInput;
      nodeConfig = providerConfig.${input};
      priorities = priorityMapFor clusterName input;
      priority = priorities.${nodeName} or (throw "keepalived.${input}: node '${nodeName}' is not a participant");
      addresses = clusterGroup.addresses;
      addressValues = lib.attrValues addresses;
      missingPrefixes = builtins.filter (address: (address.prefixLength or null) == null) addressValues;
      instance =
        {
          interface = nodeConfig.interface;
          priority = priority;
          virtualRouterId = virtualRouterIdFor clusterName input;
          trackInterfaces =
            if nodeConfig.trackInterfaces == null then [ nodeConfig.interface ] else nodeConfig.trackInterfaces;
          noPreempt = nodeConfig.nopreempt;
          useVmac = nodeConfig.useVmac;
          vmacInterface = nodeConfig.vmacInterface;
          vmacXmitBase = nodeConfig.vmacXmitBase;
          unicastSrcIp = nodeConfig.unicastSrcIp;
          unicastPeers = nodeConfig.unicastPeers;
          trackScripts = nodeConfig.trackScripts;
          virtualIps = vipAddresses addresses;
          extraConfig = extraConfigFor { inherit clusterInput nodeConfig; };
        }
        // lib.optionalAttrs (nodeConfig.state != null) { state = nodeConfig.state; };
    in
    if nodeConfig.interface == "" then
      throw "keepalived.${input}: node '${nodeName}' requires a non-empty interface"
    else if addresses == { } then
      throw "keepalived.${input}: cluster scope requires at least one VIP address"
    else if missingPrefixes != [ ] then
      throw "keepalived.${input}: VIP address '${builtins.head missingPrefixes}.address' requires prefixLength (network-derived or explicit)"
    else
      [
        {
          services.keepalived = {
            enable = true;
            # `services.keepalived.openFirewall` adds matching
            # `extraStopCommands` without error suppression. NixOS runs those
            # deletes during firewall reload, so enabling keepalived for the
            # first time from a configuration without its rules aborts the
            # switch with `iptables: Bad rule`. Manage the same rules here with
            # guarded cleanup so reloads are idempotent.
            openFirewall = false;
            vrrpInstances.${input} = instance;
          };

          networking.firewall = {
            extraCommands = ''
              # Allow VRRP and AH packets for keepalived.
              ip46tables -A nixos-fw -p vrrp -m comment --comment "clusterconfig.keepalived.openFirewall" -j ACCEPT
              ip46tables -A nixos-fw -p ah -m comment --comment "clusterconfig.keepalived.openFirewall" -j ACCEPT
            '';

            extraStopCommands = ''
              ip46tables -D nixos-fw -p vrrp -m comment --comment "clusterconfig.keepalived.openFirewall" -j ACCEPT 2>/dev/null || true
              ip46tables -D nixos-fw -p ah -m comment --comment "clusterconfig.keepalived.openFirewall" -j ACCEPT 2>/dev/null || true
            '';
          };
        }
      ];

  clusterResolve =
    { clusterConfig, providerConfig, input, ... }:
    let
      clusterName = clusterConfig.clusters.this.name or (throw "keepalived: clusterConfig has no clusters.this.name");
      clusterInput = providerConfig.${input} or { };
      addresses = clusterInput.addresses or { };
      nodes = participants clusterName input;
    in
    if nodes == [ ] then
      throw "keepalived.${input}: cluster input has no participating nodes in cluster '${clusterName}'"
    else if addresses == { } then
      throw "keepalived.${input}: cluster input requires at least one VIP address"
    else
      builtins.seq (priorityMapFor clusterName input) (
        builtins.seq (virtualRouterIdFor clusterName input) {
          addresses = lib.mapAttrs (_: address: ip.payload address) addresses;
        }
      );

  inputOptions = {
    interface = mkOption {
      description = "Interface used for VRRP on this node.";
      type = str;
      example = "eth0";
    };

    priority = mkOption {
      description = "VRRP priority; omitted values are assigned deterministically.";
      type = nullOr (ints.between 0 255);
      default = null;
    };

    state = mkOption {
      description = "Initial VRRP state; omitted uses the NixOS keepalived default.";
      type = nullOr (enum [ "MASTER" "BACKUP" ]);
      default = null;
    };

    trackInterfaces = mkOption {
      description = "Interfaces tracked for failure; null defaults to [interface].";
      type = nullOr (listOf str);
      default = null;
    };

    nopreempt = mkOption {
      description = "Keep the current master even when a higher-priority peer returns.";
      type = bool;
      default = false;
    };

    useVmac = mkOption {
      description = "Use the VRRP virtual MAC.";
      type = bool;
      default = false;
    };

    vmacInterface = mkOption {
      description = "Optional VRRP virtual MAC interface name.";
      type = nullOr str;
      default = null;
    };

    vmacXmitBase = mkOption {
      description = "Send and receive VRRP messages through the base interface.";
      type = bool;
      default = false;
    };

    unicastSrcIp = mkOption {
      description = "Optional source address for unicast VRRP.";
      type = nullOr str;
      default = null;
    };

    unicastPeers = mkOption {
      description = "Unicast VRRP peers.";
      type = listOf str;
      default = [ ];
    };

    trackScripts = mkOption {
      description = "VRRP scripts tracked for this instance.";
      type = listOf str;
      default = [ ];
    };

    extraConfig = mkOption {
      description = "Additional keepalived configuration for this node instance.";
      type = lines;
      default = "";
    };
  };

  clusterInputOptions = {
    virtualRouterId = mkOption {
      description = "VRRP virtual-router ID; omitted values are assigned deterministically.";
      type = nullOr (ints.between 1 255);
      default = null;
    };

    authPass = mkOption {
      description = "Optional VRRP authentication password.";
      type = nullOr str;
      default = null;
    };

    advertInterval = mkOption {
      description = "VRRP advertisement interval in seconds.";
      type = ints.between 1 65535;
      default = 1;
    };

    extraConfig = mkOption {
      description = "Additional keepalived configuration shared by this virtual router.";
      type = lines;
      default = "";
    };
  };

in
{
  config.extensions.addressProviders.keepalived = {
    addressTypes = [ "ipv4" "ipv6" ];
    validateDeclaration = ip.requireStandalonePrefix "keepalived";

    node = {
      inputOptions = inputOptions;
      addressOptions = { };
      modules = nodeModuleFor;

      resolve =
        { providerConfig, input, ... }:
        if (providerConfig.${input}.addresses or { }) != { } then
          throw "keepalived.${input}: node scope does not accept VIP address leaves; declare them at cluster scope"
        else
          { addresses = { }; };
    };

    cluster = {
      inputOptions = clusterInputOptions;
      addressOptions = { };
      resolve = clusterResolve;
    };
  };
}
