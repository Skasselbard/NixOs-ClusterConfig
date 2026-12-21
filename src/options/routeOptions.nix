# Route option schemas.
#
# Routes belong to the built-in `subnet` network type; `hostRoutes` is the
# low-level node-scope escape hatch. Both share the route-realization engine
# and its safety guards (D39-D67, D78).
{ lib }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  either = lib.types.either;
  enum = lib.types.enum;
  int = lib.types.int;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  str = lib.types.str;
  strMatching = lib.types.strMatching;
  submodule = lib.types.submodule;

  devicePattern = "[A-Za-z0-9_.:@-]+";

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

  deviceOption = mkOption {
    description = "Optional kernel device carrying this next hop.";
    type = nullOr (strMatching devicePattern);
    default = null;
  };

  hostSelectorOptions = {
    ip = mkOption {
      description = "Literal next-hop host address (IPv4 or IPv6).";
      type = nullOr str;
      default = null;
    };
    device = deviceOption;
  };

  hostViaType = either str (submodule { options = hostSelectorOptions; });

  hostNexthopType = either str (submodule {
    options = hostSelectorOptions // {
      weight = mkOption {
        description = "Relative weight in a multipath route.";
        type = nullOr int;
        default = null;
      };
    };
  });

  commonRouteOptions = {
    metric = mkOption {
      description = "Route preference. Default routes may differ by metric.";
      type = nullOr int;
      default = null;
    };

    type = mkOption {
      description = "Route type. Only unicast is supported.";
      type = enum [ "unicast" ];
      default = "unicast";
    };

    options = mkOption {
      description = "Allowlisted route options passed to `ip route`.";
      type = attrsOf str;
      default = { };
    };

    allowConnected = mkOption {
      description = "Permit the route to capture one of the node's connected prefixes.";
      type = lib.types.bool;
      default = false;
    };
  };

  hostRouteType = submodule {
    options = {
      destination = mkOption {
        description = "Destination CIDR prefix.";
        type = str;
      };
      via = mkOption {
        description = "One literal/device next hop; mutually exclusive with nexthops.";
        type = nullOr hostViaType;
        default = null;
      };
      nexthops = mkOption {
        description = "Several literal/device next hops realized as one multipath route.";
        type = nullOr (listOf hostNexthopType);
        default = null;
      };
    } // commonRouteOptions;
  };

  hostRoutesOption = mkOption {
    description = "Node-local routes outside the network-type model.";
    type = attrsOf hostRouteType;
    default = { };
  };

  gatewayType = submodule {
    options = {
      ip = mkOption {
        description = "Literal gateway IP on the subnet.";
        type = nullOr str;
        default = null;
      };
      address = mkOption {
        description = "Address name in the same network.";
        type = nullOr str;
        default = null;
      };
      tags = mkOption {
        description = "Tags selecting one address in the same network.";
        type = listOf str;
        default = [ ];
      };
    };
  };

  subnetGatewayNexthopType = either str (submodule {
    options = {
      gateway = mkOption {
        description = "Named subnet gateway.";
        type = str;
      };
      weight = mkOption {
        description = "Relative weight in the multipath route.";
        type = nullOr int;
        default = null;
      };
    };
  });

  subnetDestinationType = either str (submodule {
    options = {
      network = mkOption {
        description = "Subnet network name or tag selector; expands to its CIDR.";
        type = either str (submodule {
          options = {
            tags = mkOption {
              description = "Tags the target network must all carry.";
              type = listOf str;
              default = [ ];
            };
          };
        });
      };
    };
  });

  subnetRouteType = submodule {
    options = {
      destination = mkOption {
        description = "Destination CIDR or subnet network selector.";
        type = subnetDestinationType;
      };
      gateway = mkOption {
        description = "Named subnet gateway; mutually exclusive with nexthops.";
        type = nullOr str;
        default = null;
      };
      nexthops = mkOption {
        description = "Named subnet gateways forming one multipath route.";
        type = nullOr (listOf subnetGatewayNexthopType);
        default = null;
      };
    } // commonRouteOptions;
  };

  routePatchType = submodule {
    options = {
      destination = mkOption {
        description = "Override destination CIDR or subnet selector.";
        type = nullOr subnetDestinationType;
        default = null;
      };
      gateway = mkOption {
        description = "Override gateway name.";
        type = nullOr str;
        default = null;
      };
      nexthops = mkOption {
        description = "Override nexthop list.";
        type = nullOr (listOf subnetGatewayNexthopType);
        default = null;
      };
      metric = mkOption {
        description = "Override route metric.";
        type = nullOr int;
        default = null;
      };
      type = mkOption {
        description = "Override route type.";
        type = nullOr (enum [ "unicast" ]);
        default = null;
      };
      options = mkOption {
        description = "Override allowlisted route options.";
        type = nullOr (attrsOf str);
        default = null;
      };
      allowConnected = mkOption {
        description = "Override allowConnected.";
        type = nullOr lib.types.bool;
        default = null;
      };
    };
  };

in
{
  inherit
    allowedOptionKeys
    commonRouteOptions
    devicePattern
    gatewayType
    hostRouteType
    hostRoutesOption
    reservedOptionKeys
    routePatchType
    subnetGatewayNexthopType
    subnetRouteType
    ;
}
