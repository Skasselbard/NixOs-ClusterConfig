# Route and cluster-network declaration options.
#
# Routes are framework-owned (D39) and add no field to the address-provider
# contract (D45). The device belongs to the next hop (D40) and is a plain name
# (D41). `onlink` is derived, never declared (D42). `options` is an allowlist
# (D60) and `type` is restricted to unicast (D61).
{ lib }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  either = lib.types.either;
  int = lib.types.int;
  listOf = lib.types.listOf;
  nullOr = lib.types.nullOr;
  str = lib.types.str;
  strMatching = lib.types.strMatching;
  submodule = lib.types.submodule;

  # A device name is a plain kernel name. The pattern is defence in depth on
  # top of argument quoting (D56).
  devicePattern = "[A-Za-z0-9_.:@-]+";

  # `options` is an allowlist, not free-form (D60). Keys are validated by the
  # option type; values are validated by the resolver.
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

  # Rejected outright, with a message that points at the owning phase.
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
    description = ''
      The kernel device that must carry this next hop.

      A plain device name. There is no device registry and no tag selector
      (D41). The framework does not validate the name against the declared
      providers; a wrong name fails loudly at activation.
    '';
    type = nullOr (strMatching devicePattern);
    default = null;
  };

  selectorOptions = {
    ip = mkOption {
      description = ''
        A literal next-hop address (IPv4 or IPv6 host address, not a prefix).

        Use this when the next hop is a value you write down rather than a
        reference the framework resolves. It is the only form that can carry a
        `device`, which an off-link next hop requires.
      '';
      type = nullOr str;
      default = null;
    };

    address = mkOption {
      description = ''
        An address entry name under `network.addresses.ip`, in node scope or
        cluster scope. Not a DNS name and not a literal IP. Use `ip` for a
        literal next-hop address.
      '';
      type = nullOr str;
      default = null;
    };

    tags = mkOption {
      description = "Tags the next-hop address must all carry.";
      type = listOf str;
      default = [ ];
    };

    cluster = mkOption {
      description = ''
        Cluster to resolve the next hop in. Defaults to the node's own cluster,
        where node and cluster-scope addresses are eligible. A foreign cluster
        resolves its cluster-scope and node addresses.
      '';
      type = nullOr str;
      default = null;
    };

    device = deviceOption;
  };

  viaType = either str (submodule { options = selectorOptions; });

  nexthopType = either str (submodule {
    options = selectorOptions // {
      weight = mkOption {
        description = "Relative weight of this next hop in a multipath route.";
        type = nullOr int;
        default = null;
      };

      metric = mkOption {
        description = "Per-next-hop metric.";
        type = nullOr int;
        default = null;
      };
    };
  });

  destinationType = either str (submodule {
    options = {
      network = mkOption {
        description = ''
          A cluster network by name, or by tags. Expands to one route per CIDR.
        '';
        type = either str (submodule {
          options = {
            tags = mkOption {
              description = "Tags the cluster network must all carry.";
              type = listOf str;
              default = [ ];
            };
          };
        });
      };
    };
  });

  routeType = submodule {
    options = {
      destination = mkOption {
        description = ''
          A CIDR prefix, or a cluster network reference. `0.0.0.0/0` and `::/0`
          are default routes.
        '';
        type = destinationType;
      };

      via = mkOption {
        description = "One next hop. Mutually exclusive with `nexthops`.";
        type = nullOr viaType;
        default = null;
      };

      nexthops = mkOption {
        description = ''
          Several next hops realised as one multipath route. Mutually exclusive
          with `via`. Entries are the same forms `via` accepts.
        '';
        type = nullOr (listOf nexthopType);
        default = null;
      };

      metric = mkOption {
        description = "Route preference. Several default routes differ by metric.";
        type = nullOr int;
        default = null;
      };

      type = mkOption {
        description = ''
          Route type. Only `unicast` is supported in this phase (D61).
        '';
        type = lib.types.enum [ "unicast" ];
        default = "unicast";
      };

      options = mkOption {
        description = ''
          Allowlisted route options passed to `ip route` (D60). Unknown keys are
          rejected by name.
        '';
        type = attrsOf str;
        default = { };
      };

      allowConnected = mkOption {
        description = ''
          Permit this route to capture one of the node's own connected prefixes.

          Off by default: a route that shadows a connected prefix can lock a node
          out of its own management network (D58). Set this only when that is
          intentional.
        '';
        type = lib.types.bool;
        default = false;
      };
    };
  };

  routesOption = mkOption {
    description = "Route declarations.";
    type = attrsOf routeType;
    default = { };
  };

  networkType = submodule {
    options = {
      cidrs = mkOption {
        description = "The prefixes this cluster network names.";
        type = listOf str;
        default = [ ];
      };

      tags = mkOption {
        description = "Tags used to select this network as a route destination.";
        type = listOf str;
        default = [ ];
      };
    };
  };

  networksOption = mkOption {
    description = ''
      Named prefix sets that a route may use as a destination. A name, a list of
      prefixes, and tags only: no overlay, no address generation, no DNS, no
      routing protocol (D47).
    '';
    type = attrsOf networkType;
    default = { };
  };

in
{
  inherit
    allowedOptionKeys
    destinationType
    devicePattern
    networksOption
    nexthopType
    reservedOptionKeys
    routeType
    routesOption
    viaType
    ;
}
