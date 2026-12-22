{
  inputs = {

    # Import nixpkgs - the NixOS package collection.
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Import the ClusterConfig flake.
    clusterConfigFlake = {
      inputs.nixpkgs.follows = "nixpkgs";
      url = "path:../..";
    };

    # Import disko for declarative disk partitioning.
    disko = {
      url = "github:nix-community/disko/v1.13.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      clusterConfigFlake,
      ...
    }:

    let # --- Imports and definitions ---

      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      filters = clusterConfigFlake.lib.filters;

      configurations = (import ../00-exampleConfigs) { inherit pkgs; };
      secrets = configurations.secrets;
      machines = configurations.machines;

      # NOTE: `staticInterfaces` is deliberately NOT imported here.
      #
      # Examples 01-05 added it next to `machines.vmN`, so the reader saw plain
      # NixOS networking. This example drops it: the addresses are declared with
      # the ClusterConfig network model instead, and the `interface` provider
      # writes `networking.interfaces.eth0` for us.

      # --- The service module ---
      #
      # `apiHttpModule` is a normal NixOS module (the same idea as example
      # 05's `webModule`). It is not the cluster service declaration itself:
      # the service type and its endpoint schema are registered below under
      # `extensions.clusterServices`.
      #
      # The module reads the *resolved* endpoint from `config.clusterConfig`.
      # Each serving node gets its own resolved bind map. The endpoint targets
      # a keepalived VIP, which is a virtual address managed by VRRP and can
      # move between nodes, so the service uses `bind = "any"`. The framework
      # normalizes that to `bind.ipv4.address = "0.0.0.0"`, letting the HTTP
      # server listen on all IPv4 interfaces and follow the VIP when its owner
      # changes. The module never hard-codes the address or port.
      apiHttpModule =
        { config, pkgs, ... }:
        let
          endpoint = config.clusterConfig.clusters.this.services.api.endpoints.exposes.ip.http;
          bind = endpoint.servingNodes.${config.networking.hostName}.bind;
          address = bind.ipv4.address;
          port = endpoint.port;
        in
        {
          systemd.services.api = {
            wantedBy = [ "multi-user.target" ];
            after = [ "network.target" ];
            serviceConfig = {
              ExecStart = "${pkgs.python3}/bin/python3 -m http.server ${toString port} --bind ${address}";
              DynamicUser = true;
            };
          };

          networking.firewall.allowedTCPPorts = [ port ];
        };

    in
    let

      clusterConfig = clusterConfigFlake.lib.buildCluster {

        modules = [
          # Framework defaults plus the simple DNS service used to publish
          # endpoint names such as `api.example.com`.
          clusterConfigFlake.clusterConfigModules.default
          clusterConfigFlake.clusterConfigModules.simple-dns

          # Register the `api` cluster service type. This is the service
          # catalogue side: it declares the endpoints, roles, names, and
          # ports the service offers. The cluster service instance below
          # supplies the concrete endpoint target and role assignments.
          ({ ... }: {
            extensions.clusterServices.api = {
              defaultModule = apiHttpModule;
              roles = [ "server" ];

              endpoints.exposes.ip.http = {
                # `required` and `servingRoles` control which nodes are asked
                # to serve this endpoint. The name block derives the
                # canonical DNS name and an alias; the service instance below
                # points it at the keepalived VIP.
                required = true;
                servingRoles = [ "server" ];
                name = {
                  canonical = true;
                  prefix = null;
                  aliases = [ "api.internal" ];
                };
                protocol = "tcp";
                port = 8443;
              };
            };
          })
        ];

        domain = {
          suffix = "com";

          clusters = {

            example = {

              # --- Cluster-scope network declarations ---
              #
              # The built-in `subnet` network type represents one L3 prefix in
              # one address family. It is declared once at cluster scope;
              # nodes join it by declaring a membership with the same name
              # (`machines.vm0.network.networks.lan = ...` below).
              #
              # Addresses declared inside this network are network-bound:
              # the network supplies their address type and prefix length,
              # and providers only declare what is specific to the address.
              network.networks.subnet = {
                lan = {
                  addressType = "ipv4";
                  cidr = "192.168.122.0/24";

                  # A gateway is the next-hop router used by routes on this
                  # subnet. It is a routing concept, not a service address:
                  #
                  # - `default` is a literal router IP on the LAN. It does
                  #   not need a corresponding cluster address, and
                  #   ClusterConfig neither configures nor health-checks the
                  #   router.
                  # - `backup` selects an address by tag instead. It is backed
                  #   by `known.addresses.gateway-backup` below, showing how a
                  #   gateway may reference an address owned by the cluster.
                  #
                  # `{ address = "name"; }` is also valid; literal IPs and
                  # selectors are interchangeable wherever a gateway is
                  # expected.
                  gateways = {
                    default = { ip = "192.168.122.1"; };
                    backup = { tags = [ "uplink-backup" ]; };
                  };

                  # Routes are declared once on the subnet and inherited by
                  # every node that joins `lan`. The framework realizes them
                  # through its route service rather than by setting NixOS
                  # `networking.defaultGateway`.
                  routes = {
                    # Primary IPv4 default route through the literal LAN
                    # router.
                    default = {
                      destination = "0.0.0.0/0";
                      gateway = "default";
                    };

                    # A second default route with a higher metric. The metric
                    # expresses route preference, not liveness-based failover;
                    # it does not automatically switch when a router fails.
                    default-backup = {
                      destination = "0.0.0.0/0";
                      gateway = "backup";
                      metric = 200;
                    };

                    # Destination selectors can name another subnet; this
                    # route realizes the CIDR of the `storage` network below.
                    storage = {
                      destination = { network = "storage"; };
                      gateway = "default";
                    };
                  };

                  # `known` is a address provider. It records a
                  # named address in `lan` without configuring an interface.
                  # Here it backs the tag selector used by the `backup`
                  # gateway above. `intents.visibility` is semantic metadata
                  # about the expected audience; it does not create firewall
                  # rules, routes, or reachability.
                  known.addresses.gateway-backup = {
                    address = "192.168.122.2";
                    tags = [ "uplink-backup" ];
                    intents.visibility = "node";
                  };

                  # keepalived runs VRRP to elect one active node for the
                  # virtual IP `vip`. The VIP can move when a node fails, so
                  # services bind a wildcard address instead of a fixed node
                  # address. `authPass` is a demo VRRP shared secret;
                  # production deployments should use a real secret.
                  #
                  # The VIP is a cluster address in `lan`, so any endpoint in
                  # this network can reference `{ cluster = "vip"; }`. Nodes
                  # opt into the VRRP instance through their `lan` membership
                  # below (`keepalived.api = { interface = "eth0"; };`).
                  keepalived.api = {
                    authPass = "example";
                    addresses.vip = {
                      address = "192.168.122.100";
                      tags = [ "api" ];
                    };
                  };
                };

                # A destination-only subnet: it has no members, gateways, or
                # routes of its own. It exists so the `storage` route above
                # can resolve `{ network = "storage"; }` to this CIDR.
                # Network `tags` are framework metadata used by destination
                # selectors.
                storage = {
                  addressType = "ipv4";
                  cidr = "10.50.0.0/16";
                  tags = [ "storage" ];
                };
              };

              # --- Cluster service instances ---
              #
              # Services assign roles to nodes and configure concrete
              # endpoints. `api` runs on every cluster machine, and every
              # machine is eligible for the `server` role.
              services = {

                # Small DNS service used to publish endpoint names.
                dns = {
                  selectors = [ filters.clusterMachines ];
                };

                api = {
                  selectors = [ filters.clusterMachines ];
                  roles.server = [ filters.clusterMachines ];

                  # The endpoint targets the keepalived VIP, not a fixed node
                  # address. `bind = "any"` makes the HTTP service listen on
                  # 0.0.0.0 so it follows the VIP to whichever node owns it
                  # (see `apiHttpModule` above).
                  endpoints.exposes.ip.http = {
                    address = { cluster = "vip"; };
                    bind = "any";
                  };
                };

              };

              users = {

                root = {
                  homeManagerModules = [ ];
                  systemConfig = {
                    extraGroups = [ "wheel" ];
                    hashedPassword = secrets.pswdHash.root;
                    openssh.authorizedKeys.keys = [ secrets.ssh.publicKey ];
                  };
                };

                admin = {
                  homeManagerModules = [ ];
                  systemConfig = {
                    isNormalUser = true;
                    extraGroups = [ "wheel" ];
                    hashedPassword = secrets.pswdHash.admin;
                    openssh.authorizedKeys.keys = [ secrets.ssh.publicKey ];
                  };
                };

              };

              # --- Machines and node memberships ---
              #
              # A machine joins a network by declaring a block under
              # `network.networks.<networkName>`. That block is its membership:
              # address providers, keepalived participation, and optional
              # route overrides all belong inside it.
              machines = {

                vm0 = {
                  inherit system;
                  nixosModules = [
                    machines.vm0
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    # Publish the short node name in /etc/hosts in addition to
                    # the canonical `<node>.example.com` name. The files NSS
                    # source wins over DNS for short names such as `vm2`.
                    name.dns.aliases = [ "vm0" ];

                    # Membership in the cluster-scope `lan` subnet.
                    networks.lan = {
                      # Node-scoped address provider. `interface` writes
                      # `networking.interfaces.eth0` on this machine; `lan`
                      # supplies addressType = ipv4 and prefixLength = 24.
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.200";
                      };

                      # Opt this node into the cluster-scope `keepalived.api`
                      # VRRP instance on eth0. One node owns the VIP at a time;
                      # the others remain ready to take over.
                      keepalived.api = {
                        interface = "eth0";
                      };
                    };

                    # `hostRoutes` is an advanced node-local escape hatch,
                    # outside the subnet route model. Use subnet routes for
                    # ordinary destinations reached through an on-link
                    # gateway. Use hostRoutes for literal off-link next hops,
                    # explicit devices, link-scope device-only routes, or
                    # intentionally host-specific routing. It is node-scoped
                    # and does not support address/tag gateway selectors.
                    hostRoutes = {
                      # Literal on-link next hop on the LAN for a prefix managed
                      # outside ClusterConfig.
                      lab = {
                        destination = "10.99.0.0/16";
                        via = { ip = "192.168.122.1"; };
                      };
                      # Off-link literal next hop plus device. The framework
                      # derives `onlink` because the next hop is outside the
                      # subnet connected to eth0.
                      offlink = {
                        destination = "10.9.0.0/16";
                        via = {
                          ip = "203.0.113.9";
                          device = "eth0";
                        };
                      };
                      # Link-scope route with no next hop: the destination is
                      # reachable directly through eth0, not through a gateway.
                      local = {
                        destination = "10.60.0.0/16";
                        via = { device = "eth0"; };
                      };
                    };
                  };

                  # `deployment.targetHost` tells the deploy app where to SSH.
                  # A selector resolves against this node's own resolved
                  # addresses and must match exactly one IP address. This form
                  # selects the primary address by name. Cluster/VIP addresses
                  # and other nodes' addresses are intentionally rejected
                  # because deployment must identify this node.
                  deployment = {
                    targetHost = { address = "primary"; };
                  };
                };

                vm1 = {
                  inherit system;
                  nixosModules = [
                    machines.vm1
                    inputs.disko.nixosModules.default
                  ];

                  # Same network membership and host routes as vm0; comments in
                  # vm0 explain each part. Only the node address and short-name
                  # alias differ.
                  network = {
                    name.dns.aliases = [ "vm1" ];

                    networks.lan = {
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.201";
                        tags = [ "deploy" ];
                      };

                      keepalived.api = {
                        interface = "eth0";
                      };
                    };

                    hostRoutes = {
                      lab = {
                        destination = "10.99.0.0/16";
                        via = { ip = "192.168.122.1"; };
                      };
                      offlink = {
                        destination = "10.9.0.0/16";
                        via = {
                          ip = "203.0.113.9";
                          device = "eth0";
                        };
                      };
                      local = {
                        destination = "10.60.0.0/16";
                        via = { device = "eth0"; };
                      };
                    };
                  };

                  # Address selectors can also match by tag. The address above
                  # is tagged `deploy`; this selector must resolve to exactly
                  # one node-scope address.
                  deployment = {
                    targetHost = { tags = [ "deploy" ]; };
                  };
                };

                vm2 = {
                  inherit system;
                  nixosModules = [
                    machines.vm2
                    inputs.disko.nixosModules.default
                  ];

                  # Same network membership and host routes as vm0, plus one
                  # membership-scoped route override below.
                  network = {
                    name.dns.aliases = [ "vm2" ];

                    networks.lan = {
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.202";
                      };

                      keepalived.api = {
                        interface = "eth0";
                      };

                      # Membership-scoped route overrides belong here, inside
                      # `machines.vm2.network.networks.lan.routes`, not at
                      # `network.routes`. `null` disables the inherited
                      # `default-backup` route on this node only.
                      routes.default-backup = null;
                    };

                    hostRoutes = {
                      lab = {
                        destination = "10.99.0.0/16";
                        via = { ip = "192.168.122.1"; };
                      };
                      offlink = {
                        destination = "10.9.0.0/16";
                        via = {
                          ip = "203.0.113.9";
                          device = "eth0";
                        };
                      };
                      local = {
                        destination = "10.60.0.0/16";
                        via = { device = "eth0"; };
                      };
                    };
                  };

                  # Literals remain useful for explicit hostnames/IPs or
                  # external/bastion aliases. A deployment target cannot select
                  # another node or a cluster/VIP address.
                  deployment = {
                    targetHost = "192.168.122.202";
                  };
                };

              };
            };

          };

        };
      };

    in
    clusterConfig;
}
