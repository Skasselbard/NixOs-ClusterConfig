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
        description = "Select one address on each serving node by name or tags.";
        type = nullOr addressSelectorValue;
        default = null;
      };
      cluster = mkOption {
        description = "Select one cluster address by name or tags.";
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
    in
    map (
      nodeName:
      let
        node = servingNodes.${nodeName};
        selected = helpers.resolveIpAddress {
          addresses = node.network.addresses or { };
          selector = (selectorValue endpoint).node;
          label = "ip endpoint '${endpoint.endpointName}' on node '${nodeName}'";
        };
        bindSource =
          if endpoint.bind == null then
            selected.value
          else
            helpers.resolveBind {
              addresses = node.network.addresses or { };
              bind = endpoint.bind;
              label = "ip endpoint '${endpoint.endpointName}' on node '${nodeName}'";
            };
        bind = helpers.normalizeBind bindSource;
        targetVisibility = selected.value.intents.visibility or "cluster";
      in
      {
        inherit
          nodeName
          selected
          bind
          bindSource
          targetVisibility
          ;
        target = {
          node = nodeName;
          address = selected.value;
          name = targetName;
          port = endpoint.port;
        };
      }
    ) (sortedNodeNames servingNodes);

  localCheck =
    endpoint: entry:
    if entry.targetVisibility == "loopback" then
      if
        entry.bindSource == "loopback"
        || (builtins.isAttrs entry.bindSource && (entry.bindSource.intents.visibility or "cluster") == "loopback")
      then
        true
      else
        throw "endpoint: ip endpoint '${endpoint.endpointName}' on node '${entry.nodeName}' targets a loopback address and must bind loopback"
    else if entry.targetVisibility == "node" then
      if entry.bindSource == entry.target.address then
        true
      else
        throw "endpoint: ip endpoint '${endpoint.endpointName}' on node '${entry.nodeName}' targets a node address and must bind the same address"
    else
      true;


in
{
  config.extensions.endpointTypes.ip = {
    expose = {
      options = {
        registration = { };
        declaration = {
          address = mkOption {
            description = "Address selector; exactly one node or cluster selector is required.";
            type = addressSelector;
          };
          bind = mkOption {
            description = "Local bind; defaults to the selected node address for node selectors.";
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
          names = {
            dns = helpers.dnsNames {
              inherit cluster endpoint service;
            };
          };
        in
        if selector.cluster != null then
          let
            selected = helpers.resolveIpAddress {
              addresses = cluster.network.addresses or { };
              selector = selector.cluster;
              label = "ip endpoint '${endpoint.endpointName}' cluster address";
            };
            bindFor =
              nodeName:
              if endpoint.bind == null then
                throw "endpoint: ip endpoint '${endpoint.endpointName}' requires bind when address is a cluster selector"
              else
                helpers.normalizeBind (
                  helpers.resolveBind {
                    addresses = servingNodes.${nodeName}.network.addresses or { };
                    bind = endpoint.bind;
                    label = "ip endpoint '${endpoint.endpointName}' on node '${nodeName}'";
                  }
                );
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
          in
          {
            targets = [
              {
                address = selected.value;
                name = targetName;
                port = endpoint.port;
              }
            ];
            inherit nodeData names;
            visibility = selected.value.intents.visibility or "cluster";
          }
        else
          let
            entries = nodeEntries { inherit endpoint servingNodes service cluster; };
            checks = map (localCheck endpoint) entries;
            visibilities = map (entry: entry.targetVisibility) entries;
          in
          builtins.deepSeq checks {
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

