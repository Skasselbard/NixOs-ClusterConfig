# VRRP participation and cluster VIPs.
#
# Keepalived is the complex built-in provider: cluster VIPs are declared at
# cluster scope, while participating nodes realize the same input as a NixOS
# keepalived instance. The callbacks keep the normal provider shapes; raw node
# declarations are read through the module-level `config.domain` escape hatch
# because the resolved address view is intentionally declaration-free.
{ config, lib, clusterlib, ... }:

let
  ip = clusterlib.network.ip;
  mkOption = lib.mkOption;

  str = lib.types.str;
  bool = lib.types.bool;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  lines = lib.types.lines;
  enum = lib.types.enum;
  ints = lib.types.ints;

  sortedNames = names: lib.sort builtins.lessThan names;

  clusterDefinition =
    clusterName:
    config.domain.clusters.${clusterName}
      or (throw "keepalived: cluster '${clusterName}' does not exist");

  clusterNetwork = clusterName: (clusterDefinition clusterName).network or { };
  clusterKeepalived = clusterName: (clusterNetwork clusterName).keepalived or { };

  nodeNetworks =
    clusterName:
    let
      cluster = clusterDefinition clusterName;
    in
    lib.mapAttrs (_: node: node.network or { }) ((cluster.machines or { }) // (cluster.vms or { }));

  sortedNodeNames = clusterName: sortedNames (builtins.attrNames (nodeNetworks clusterName));

  participates =
    clusterName: input: nodeName:
    let
      network = (nodeNetworks clusterName).${nodeName};
    in
    (network.keepalived or { }) ? ${input};

  participants = clusterName: input: lib.filter (participates clusterName input) (sortedNodeNames clusterName);

  # Explicit priorities are reserved; omitted participants get free values in
  # descending order. The same sorted node list is used on every node, so the
  # assignment is deterministic without relying on Nix attribute order.
  priorityMapFor =
    clusterName: input:
    let
      names = participants clusterName input;
      explicit =
        name:
        let
          network = (nodeNetworks clusterName).${name};
        in
        network.keepalived.${input}.priority or null;
      explicitMap = lib.listToAttrs (map (name: { inherit name; value = explicit name; }) names);
      explicitValues = lib.filter (value: value != null) (lib.attrValues explicitMap);
      duplicateValues = lib.filter (
        value: builtins.length (lib.filter (other: other == value) explicitValues) > 1
      ) (lib.unique explicitValues);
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

  # VRRP IDs are an instance property shared by every participant, so they are
  # declared and assigned at cluster scope. Explicit IDs are reserved and the
  # remaining inputs get the lowest free value, sorted by input name.
  virtualRouterIdMapFor =
    clusterName:
    let
      declarations = clusterKeepalived clusterName;
      inputs = sortedNames (builtins.attrNames declarations);
      explicitMap = lib.listToAttrs (
        map (input: { inherit input; value = declarations.${input}.virtualRouterId or null; }) inputs
      );
      explicitValues = lib.filter (value: value != null) (lib.attrValues explicitMap);
      duplicateValues = lib.filter (
        value: builtins.length (lib.filter (other: other == value) explicitValues) > 1
      ) (lib.unique explicitValues);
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
        map (input: { inherit input; value = explicitMap.${input}; }) explicitEntries
        ++ lib.imap0 (index: input: { inherit input; value = builtins.elemAt free index; }) omitted
      );

  virtualRouterIdFor =
    clusterName: input:
    let
      ids = virtualRouterIdMapFor clusterName;
    in
    ids.${input} or (throw "keepalived.${input}: no virtualRouterId could be assigned");

  clusterInputFor =
    clusterName: input:
    let
      declarations = clusterKeepalived clusterName;
    in
    declarations.${input} or (throw "keepalived.${input}: no matching cluster keepalived input in cluster '${clusterName}'");

  vipAddresses =
    addresses:
    lib.concatMap (
      address:
      lib.concatMap (
        family:
        let
          value = address.${family} or null;
        in
        if value == null then
          [ ]
        else
          [
            {
              addr = "${value.address}/${toString value.prefixLength}";
            }
          ]
      ) [ "ipv4" "ipv6" ]
    ) (lib.attrValues addresses);

  extraConfigFor =
    clusterName: input: nodeConfig:
    let
      clusterInput = clusterInputFor clusterName input;
    in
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
    { clusterConfig, nodeName, providerConfig, input }:
    let
      clusterName = clusterConfig.clusters.this.name or (throw "keepalived: clusterConfig has no clusters.this.name");
      clusterInput = clusterInputFor clusterName input;
      nodeConfig = providerConfig.${input};
      priorities = priorityMapFor clusterName input;
      priority = priorities.${nodeName} or (throw "keepalived.${input}: node '${nodeName}' is not a participant");
      addresses = clusterInput.addresses or { };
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
          extraConfig = extraConfigFor clusterName input nodeConfig;
        }
        // lib.optionalAttrs (nodeConfig.state != null) { state = nodeConfig.state; };
    in
    if nodeConfig.interface == "" then
      throw "keepalived.${input}: node '${nodeName}' requires a non-empty interface"
    else if addresses == { } then
      throw "keepalived.${input}: cluster scope requires at least one VIP address"
    else
      [
        {
          services.keepalived = {
            enable = true;
            openFirewall = true;
            vrrpInstances.${input} = instance;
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
    type = "ip";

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
      addressOptions = config.extensions.addressTypes.ip.declarationOptions;
      resolve = clusterResolve;
    };
  };
}
