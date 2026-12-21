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
              network.networks.subnet = {
                lan = {
                  addressType = "ipv4";
                  cidr = "192.168.122.0/24";

                  gateways = {
                    default = { address = "gateway"; };
                    backup = { tags = [ "uplink-backup" ]; };
                  };

                  routes = {
                    default = {
                      destination = "0.0.0.0/0";
                      gateway = "default";
                    };
                    default-backup = {
                      destination = "0.0.0.0/0";
                      gateway = "backup";
                      metric = 200;
                    };
                    storage = {
                      destination = { network = "storage"; };
                      gateway = "default";
                    };
                  };

                  known.addresses.gateway = {
                    address = "192.168.122.1";
                    tags = [ "uplink" ];
                    intents.visibility = "node";
                  };

                  known.addresses.gateway-backup = {
                    address = "192.168.122.2";
                    tags = [ "uplink-backup" ];
                    intents.visibility = "node";
                  };

                  keepalived.api = {
                    authPass = "example";
                    addresses.vip = {
                      address = "192.168.122.100";
                      tags = [ "api" ];
                    };
                  };
                };

                storage = {
                  addressType = "ipv4";
                  cidr = "10.50.0.0/16";
                  tags = [ "storage" ];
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
                    networks.lan = {
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.200";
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
                    networks.lan = {
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.201";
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
                    networks.lan = {
                      interface.eth0.addresses.primary = {
                        address = "192.168.122.202";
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
