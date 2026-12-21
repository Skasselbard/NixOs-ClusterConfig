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
      staticInterfaces = configurations.staticInterfaces;

      # --- The service module ---
      #
      # `webModule` below is ordinary NixOS module code. The cluster service is
      # the ClusterConfig registration under `extensions.clusterServices` (see
      # below): it can target multiple machines and resolves endpoint data across
      # them. That is why the NixOS module it applies can read the resolved
      # endpoint through `config.clusterConfig`.
      #
      # Here the module reads the endpoint it serves and binds a tiny HTTP
      # server to the address the cluster resolved for it. The address is never
      # written down twice: it comes from the endpoint.
      webModule =
        { config, pkgs, ... }:
        let
          # `clusters.this` is the cluster the current node belongs to.
          endpoint = config.clusterConfig.clusters.this.services.web.endpoints.exposes.ip.http;

          # The endpoint resolved one normalized bind per serving node.
          # `bind.ipv4.address` is the literal IPv4 listener address; an IPv6
          # service would use `bind.ipv6.address`.
          bind = endpoint.servingNodes.${config.networking.hostName}.bind;
          address = bind.ipv4.address;
          port = endpoint.port;
        in
        {
          systemd.services.web = {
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

          # Register the `web` cluster service.
          #
          # This module is in `buildCluster`'s `modules` list. It defines the
          # service type; the cluster selects and binds it under
          # `domain.clusters.example.services.web` below.
          #
          # `defaultModule` is the NixOS module every selected node receives.
          # `roles` are the roles a node can be assigned to.
          # `endpoints.exposes` is the service's endpoint catalogue: what it
          # offers, on which port, and under which name.
          ({ ... }: {
            extensions.clusterServices.web = {
              defaultModule = webModule;
              roles = [ "server" ];

              endpoints.exposes.ip.http = {
                required = true;
                servingRoles = [ "server" ];

                # The canonical name is derived from the service name and the
                # cluster FQDN: web.example.com. `aliases` adds literal names.
                name = {
                  canonical = true;
                  prefix = null;
                  aliases = [ "web.internal" ];
                };

                protocol = "tcp";
                port = 8080;
              };
            };
          })
        ];

        domain = {
          suffix = "com";

          clusters = {

            example = {

              services = {

                dns = {
                  selectors = [ filters.clusterMachines ];
                };

                # Select the nodes that run the service, and assign roles.
                web = {
                  selectors = [ filters.clusterMachines ];
                  roles.server = [ filters.clusterMachines ];

                  # Bind the endpoint to an address. `node = "primary"` selects
                  # the address named `primary` on each serving node.
                  endpoints.exposes.ip.http = {
                    address = { node = "primary"; };

                    # `bind` is what the local service listens on; it is separate
                    # from the endpoint address consumers use. Leave it unset for
                    # the default: listen only on the selected endpoint address.
                    # The resolver turns each declaration into a normalized bind:
                    # `{ mode; ipv4 = { address; }; ipv6 = { address; }; }`.
                    #
                    # Extra exercise: choose one bind mode at a time by
                    # uncommenting exactly one line, then redeploy all VMs.
                    #
                    # bind = "any";                    # 0.0.0.0: all IPv4 interfaces, including loopback
                    # bind = "loopback";               # 127.0.0.1: loopback only
                    # bind = { address = "primary"; }; # named local address (same as default here)
                    # bind = { tags = [ "web" ]; };    # the single local address tagged "web"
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
                    staticInterfaces.vm0
                    inputs.disko.nixosModules.default
                  ];

                  # The address is still plain NixOS configuration (see
                  # staticInterfaces.vm0). `inference` reads it so the cluster
                  # knows about it without duplicating it.
                  #
                  # The entry is deliberately named `primary`. The endpoint binding
                  # of the cluster service above uses
                  # `address = { node = "primary"; }`, so
                  # both names must match.
                  network = {
                    ipv4.inference.eth0.addresses.primary = {
                      cidr = "192.168.122.0/24";
                      tags = [ "web" ];
                    };
                    name.dns.aliases = [ "vm0" ];
                  };

                  deployment = {
                    targetHost = "192.168.122.200";
                  };
                };

                vm1 = {
                  inherit system;
                  nixosModules = [
                    machines.vm1
                    staticInterfaces.vm1
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    ipv4.inference.eth0.addresses.primary = {
                      cidr = "192.168.122.0/24";
                      tags = [ "web" ];
                    };
                    name.dns.aliases = [ "vm1" ];
                  };

                  deployment = {
                    targetHost = "192.168.122.201";
                  };
                };

                vm2 = {
                  inherit system;
                  nixosModules = [
                    machines.vm2
                    staticInterfaces.vm2
                    inputs.disko.nixosModules.default
                  ];

                  network = {
                    ipv4.inference.eth0.addresses.primary = {
                      cidr = "192.168.122.0/24";
                      tags = [ "web" ];
                    };
                    name.dns.aliases = [ "vm2" ];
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
