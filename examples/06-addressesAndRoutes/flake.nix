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
      # `apiHttpModule` is the same small HTTP-server module idea as example
      # 05's `webModule`. Each example is standalone, so the module is repeated
      # here with the `api` service and endpoint path. The API is served on the
      # keepalived VIP, so the endpoint uses `bind = "any"`; the resolver
      # normalizes that to `bind.ipv4.address = 0.0.0.0`, and VRRP decides
      # which node owns the VIP.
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
          clusterConfigFlake.clusterConfigModules.default
          clusterConfigFlake.clusterConfigModules.simple-dns

          ({ ... }: {
            extensions.clusterServices.api = {
              defaultModule = apiHttpModule;
              roles = [ "server" ];

              endpoints.exposes.ip.http = {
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
              network = {

                # A named prefix set. A route can use it as a destination
                # instead of repeating the CIDR.
                networks.storage = {
                  cidrs = [ "10.50.0.0/16" ];
                  tags = [ "storage" ];
                };

                # The gateway is an external router address shared by the
                # cluster, not a property of any one node. `known` records it
                # once at cluster scope; routes can name it from every node.
                # `visibility = "node"` keeps it out of DNS.
                known.addresses.gateway = {
                  ipv4 = {
                    address = "192.168.122.1";
                    prefixLength = 24;
                  };
                  tags = [ "uplink" ];
                  intents.visibility = "node";
                };

                known.addresses.gateway-backup = {
                  ipv4 = {
                    address = "192.168.122.2";
                    prefixLength = 24;
                  };
                  tags = [ "uplink-backup" ];
                  intents.visibility = "node";
                };

                # Default gateway routes: declared once for the cluster and
                # inherited by every node whose `via` selector resolves. The
                # shared gateway address resolves on every node.
                routes.default = {
                  destination = "0.0.0.0/0";
                  via = { address = "gateway"; };
                };

                routes.default-backup = {
                  destination = "0.0.0.0/0";
                  via = { tags = [ "uplink-backup" ]; };
                  metric = 200;
                };

                # A VRRP virtual router. The VIP is a cluster address; the
                # participating nodes are declared per node below.
                keepalived.api = {
                  authPass = "example";
                  addresses.vip = {
                    ipv4 = {
                      address = "192.168.122.100";
                      prefixLength = 24;
                    };
                    tags = [ "api" ];
                  };
                };

                # A cluster route: declared once, realized by every node whose
                # `via` selector resolves.
                routes.storage = {
                  destination = { network = "storage"; };
                  via = { address = "gateway"; };
                };

              };

              services = {

                dns = {
                  selectors = [ filters.clusterMachines ];
                };

                api = {
                  selectors = [ filters.clusterMachines ];
                  roles.server = [ filters.clusterMachines ];

                  # The endpoint is the VIP, not a node address. `bind = "any"`
                  # because the VIP moves between nodes.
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

              machines = {

                vm0 = {
                  inherit system;
                  nixosModules = [
                    machines.vm0
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    # The `interface` provider writes the address into
                    # `networking.interfaces.eth0` for us.
                    interface.eth0.addresses.primary = {
                      ipv4 = {
                        address = "192.168.122.200";
                        prefixLength = 24;
                      };
                    };

                    # Join the VRRP virtual router.
                    keepalived.api = {
                      interface = "eth0";
                    };

                    # --- Node-scope routes ---
                    #
                    # The default routes live at cluster scope above. Literal
                    # next hops and devices are node-local, so these routes stay
                    # on the node where their next hop/device is declared.
                    routes = {

                      # Node-only routes: a literal next hop and a device are
                      # node-local facts, so these cannot be cluster routes.
                      # The smallest possible step: a literal next hop, written
                      # as a bare string.
                      lab = {
                        destination = "10.99.0.0/16";
                        via = "192.168.122.1";
                      };

                      # An off-link next hop. The device must be stated, and
                      # `onlink` follows automatically.
                      offlink = {
                        destination = "10.9.0.0/16";
                        via = {
                          ip = "203.0.113.9";
                          device = "eth0";
                        };
                      };

                      # A link-scope route: no next hop, just a device. This is
                      # local reachability, not a gateway.
                      local = {
                        destination = "10.60.0.0/16";
                        via = { device = "eth0"; };
                      };

                    };
                  };

                  deployment = {
                    targetHost = "192.168.122.200";
                  };
                };

                vm1 = {
                  inherit system;
                  nixosModules = [
                    machines.vm1
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    interface.eth0.addresses.primary = {
                      ipv4 = {
                        address = "192.168.122.201";
                        prefixLength = 24;
                      };
                    };

                    keepalived.api = {
                      interface = "eth0";
                    };

                    routes = {
                      lab = {
                        destination = "10.99.0.0/16";
                        via = "192.168.122.1";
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

                  deployment = {
                    targetHost = "192.168.122.201";
                  };
                };

                vm2 = {
                  inherit system;
                  nixosModules = [
                    machines.vm2
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    interface.eth0.addresses.primary = {
                      ipv4 = {
                        address = "192.168.122.202";
                        prefixLength = 24;
                      };
                    };

                    keepalived.api = {
                      interface = "eth0";
                    };

                    routes = {
                      lab = {
                        destination = "10.99.0.0/16";
                        via = "192.168.122.1";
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
