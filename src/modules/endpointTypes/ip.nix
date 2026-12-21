{ config, lib, clusterlib, ... }:

let

  mkOption = lib.mkOption;

  bool = lib.types.bool;
  either = lib.types.either;
  enum = lib.types.enum;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  port = lib.types.port;
  str = lib.types.str;
  submodule = lib.types.submodule;

  helpers = import ../../network/endpointHelpers.nix { inherit lib; };

  tagSelector = submodule {
    options = {
      tags = mkOption {
        description = "Require all of these address tags.";
        type = listOf str;
      };
    };
  };

  addressSelectorValue = either str tagSelector;

  bindValue = either (enum [ "any" "loopback" ]) (
    submodule {
      options = {
        address = mkOption {
          description = "Local address name.";
          type = nullOr str;
          default = null;
        };
        tags = mkOption {
          description = "Local address tags.";
          type = nullOr (listOf str);
          default = null;
        };
      };
    }
  );

  addressSelector = submodule {
    options = {
      node = mkOption {
        description = "Select one address per serving node by name or tags.";
        type = nullOr addressSelectorValue;
        default = null;
      };
      cluster = mkOption {
        description = "Select addresses on cluster scope by name or tags.";
        type = nullOr addressSelectorValue;
        default = null;
      };
    };
  };

  nameOptionsTree = {
    canonical = mkOption {
      description = "Whether to derive a canonical DNS name.";
      type = bool;
      default = true;
    };
    prefix = mkOption {
      description = "Canonical-name prefix; null uses the service name.";
      type = nullOr str;
      default = null;
    };
    aliases = mkOption {
      description = "Additional literal DNS names.";
      type = listOf str;
      default = [ ];
    };
  };

  sharedOptions = {
    name = nameOptionsTree;
    ipFamily = mkOption {
      description = "Address types accepted by this endpoint: any, ipv4, or ipv6.";
      type = enum [ "any" "ipv4" "ipv6" ];
      default = "any";
    };
    protocol = mkOption {
      description = "Transport protocol.";
      type = enum [ "tcp" "udp" ];
      default = "tcp";
    };
    scheme = mkOption {
      description = "Optional URL scheme.";
      type = nullOr str;
      default = null;
    };
    port = mkOption {
      description = "Optional port; an ip endpoint may be address-only.";
      type = nullOr port;
      default = null;
    };
  };

  selectorValue =
    endpoint:
    if endpoint.address == null then
      throw "endpoint: ip endpoint '${endpoint.endpointName}' requires an address selector"
    else if endpoint.address.node != null && endpoint.address.cluster != null then
      throw "endpoint: ip endpoint '${endpoint.endpointName}' must set exactly one of address.node or address.cluster"
    else if endpoint.address.node == null && endpoint.address.cluster == null then
      throw "endpoint: ip endpoint '${endpoint.endpointName}' must set exactly one of address.node or address.cluster"
    else
      endpoint.address;

  sortedNodeNames = nodes: lib.sort builtins.lessThan (builtins.attrNames nodes);

  nodeEntries =
    { endpoint, servingNodes, service, cluster }:
    let
      targetName = helpers.targetName { inherit cluster endpoint service; };
      acceptedTypes = helpers.acceptedTypesFor endpoint.ipFamily;
    in
    map (
      nodeName:
      let
        node = servingNodes.${nodeName};
        addresses = node.network.addresses or { };
        label = "ip endpoint '${endpoint.endpointName}' on node '${nodeName}'";
        selectedMap = helpers.resolveIpAddressMap {
          inherit addresses acceptedTypes label;
          selector = (selectorValue endpoint).node;
        };
        bind =
          if endpoint.bind == null then
            helpers.normalizeSelectedBind { inherit selectedMap acceptedTypes; }
          else
            helpers.resolveBind {
              inherit addresses acceptedTypes label;
              bind = endpoint.bind;
            };
        targetMap = helpers.targetAddressesMap { inherit selectedMap acceptedTypes; };
        targetVisibility = helpers.targetVisibilityOf {
          inherit selectedMap acceptedTypes label;
        };
        localChecks = helpers.validateLocalBind {
          endpointName = endpoint.endpointName;
          inherit nodeName targetMap acceptedTypes;
          bindMap = bind;
        };
      in
      builtins.deepSeq localChecks {
        inherit
          nodeName
          bind
          targetVisibility
          ;
        target = {
          node = nodeName;
          addresses = targetMap;
          name = targetName;
          port = endpoint.port;
        };
      }
    ) (sortedNodeNames servingNodes);

in
{
  config.extensions.endpointTypes.ip = {
    addressTypes = [ "ipv4" "ipv6" ];

    expose = {
      options = {
        registration = { };
        declaration = {
          address = mkOption {
            description = "Address selector; exactly one node or cluster selector is required.";
            type = addressSelector;
          };
          bind = mkOption {
            description = "Local bind; defaults to the selected node addresses for node selectors.";
            type = nullOr bindValue;
            default = null;
          };
        };
        shared = sharedOptions;
      };

      resolve =
        { endpoint, servingNodes, service, cluster, ... }:
        let
          selector = selectorValue endpoint;
          acceptedTypes = helpers.acceptedTypesFor endpoint.ipFamily;
          names = {
            dns = helpers.dnsNames {
              inherit cluster endpoint service;
            };
          };
        in
        if selector.cluster != null then
          let
            addresses = cluster.network.addresses or { };
            label = "ip endpoint '${endpoint.endpointName}' cluster address";
            selectedMap = helpers.resolveIpAddressMap {
              inherit addresses acceptedTypes label;
              selector = selector.cluster;
            };
            targetMap = helpers.targetAddressesMap { inherit selectedMap acceptedTypes; };
            bindFor =
              nodeName:
              if endpoint.bind == null then
                throw "endpoint: ip endpoint '${endpoint.endpointName}' requires bind when address is a cluster selector"
              else
                let
                  nodeAddresses = servingNodes.${nodeName}.network.addresses or { };
                  bind = helpers.resolveBind {
                    addresses = nodeAddresses;
                    bind = endpoint.bind;
                    inherit acceptedTypes;
                    label = "ip endpoint '${endpoint.endpointName}' on node '${nodeName}'";
                  };
                  checks = helpers.validateLocalBind {
                    endpointName = endpoint.endpointName;
                    inherit nodeName targetMap acceptedTypes;
                    bindMap = bind;
                  };
                in
                builtins.deepSeq checks bind;
            nodeData = builtins.listToAttrs (
              map (
                nodeName:
                {
                  name = nodeName;
                  value = { bind = bindFor nodeName; };
                }
              ) (sortedNodeNames servingNodes)
            );
            targetName = helpers.targetName { inherit cluster endpoint service; };
            visibility = helpers.targetVisibilityOf {
              inherit selectedMap acceptedTypes label;
            };
          in
          {
            targets = [
              {
                addresses = targetMap;
                name = targetName;
                port = endpoint.port;
              }
            ];
            inherit nodeData names visibility;
          }
        else
          let
            entries = nodeEntries { inherit endpoint servingNodes service cluster; };
            visibilities = map (entry: entry.targetVisibility) entries;
          in
          {
            targets = map (entry: entry.target) entries;
            nodeData = builtins.listToAttrs (
              map (entry: {
                name = entry.nodeName;
                value = { inherit (entry) bind; };
              }) entries
            );
            inherit names;
            visibility = helpers.minVisibilityOf visibilities;
          };
    };

    dependency = {
      options = { };
      external.options = {
        name = mkOption {
          description = "Literal external hostname.";
          type = nullOr str;
          default = null;
        };
        address = mkOption {
          description = "Literal external address.";
          type = nullOr str;
          default = null;
        };
        port = mkOption {
          description = "External port.";
          type = port;
        };
      };
    };
  };
}
