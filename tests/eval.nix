{
  clusterLib,
  modules,
  lib,
  pkgs,
}:
let
  inherit (clusterLib) buildCluster filters;
  node = {
    system = "x86_64-linux";
    nixosModules = [
      {
        system.stateVersion = "25.05";
        fileSystems."/" = {
          device = "/dev/disk/by-label/nixos";
          fsType = "ext4";
        };
        boot.loader.grub.device = "nodev";
      }
    ];
  };
  build = domain: buildCluster { inherit domain; };
  failed = value: !(builtins.tryEval (builtins.deepSeq value true)).success;
  baseDomain = {
    suffix = "example.com";
  };
  duplicate = build (
    baseDomain
    // {
      clusters.lab = {
        machines.same = node;
        vms.same = node // {
          host = "same.lab.example.com";
        };
      };
    }
  );
  dotted = build (baseDomain // { clusters."prod.us".machines.node = node; });
  dottedNode = build (baseDomain // { clusters.lab.machines."web.1" = node; });
  collision = build (
    baseDomain
    // {
      clusters = {
        "prod-west".machines.web = node;
        prod.machines."west-web" = node;
      };
    }
  );
  missingSelector = buildCluster {
    modules = [ modules.simple-dns modules.nameTypes.default ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.dns = {
          selectors = [ (filters.machineName "missing") ];
        };
      };
    };
  };
  cluster = buildCluster {
    modules = [
      modules.vms
      modules.simple-dns
      modules.nameTypes.default
      modules.nixos-anywhere
      ({ pkgs, clusterlib, ... }: {
        extensions.nodes.packages.shared = {
          description = "Shared test package";
          package =
            { clusterConfig }:
            pkgs.writeShellScriptBin "shared" "echo ${clusterConfig.clusters.this.name}";
        };
        extensions.machines.packages.machineOnly = {
          description = "Machine-only test package";
          action = "build";
          destructive = true;
          package =
            { clusterConfig }:
            pkgs.writeShellScriptBin "machineOnly" "echo ${clusterConfig.clusters.this.nodes.this.name}";
        };
        extensions.vms.packages.vmOnly = {
          description = "VM-only test package";
          package =
            { clusterConfig }:
            pkgs.writeShellScriptBin "vmOnly" "echo ${clusterConfig.clusters.this.nodes.this.name}";
        };
        extensions.nodes.packages.legacy =
          { clusterConfig }:
          clusterlib.describe "Legacy test package" (
            pkgs.writeShellScriptBin "legacy" "echo ${clusterConfig.clusters.this.name}"
          );
      })
    ];
    domain = baseDomain // {
      clusters = {
        alpha = {
          users.alphaUser.systemConfig.isNormalUser = true;
          machines.host = node // {
            deployment = {
              targetHost = "192.0.2.1";
              targetUser = "admin";
              targetPort = 2222;
              formatScript = pkgs.writeShellScript "format" "exit 0";
            };
          };
        };
        beta = {
          users.betaUser.systemConfig.isNormalUser = true;
          services.dns = {
            selectors = [ filters.clusterNodes ];
          };
          machines.other = node;
          vms.guest = node // {
            host = "host.alpha.example.com";
            backend.microvm = {
              vcpu = 2;
              mem = 1024;
              interfaces = [ { type = "user"; id = "test"; mac = "02:00:00:00:00:01"; } ];
            };
          };
        };
      };
    };
  };
  mountOnlyCluster = buildCluster {
    modules = [ modules.nixos-anywhere ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        deployment.targetHost = "192.0.2.1";
        nixosModules = node.nixosModules ++ [
          ({ lib, pkgs, ... }: {
            options.disko.devices = lib.mkOption {
              type = lib.types.attrsOf lib.types.raw;
              default = { };
            };
            config = {
              disko.devices.disk = { };
              system.build.mountScript = pkgs.writeScript "mount" "echo mount-existing";
            };
          })
        ];
      };
    };
  };
  noMountScriptCluster = buildCluster {
    modules = [ modules.nixos-anywhere ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        deployment.targetHost = "192.0.2.1";
      };
    };
  };

  guest = cluster.nixosConfigurations.beta-guest.config;
  hosted = cluster.nixosConfigurations.alpha-host.config.microvm.vms.guest.evaluatedConfig.config;
  duplicateHost = buildCluster {
    modules = [ modules.vms ];
    domain = baseDomain // {
      clusters = {
        alpha.machines.host = node;
        beta.vms.guest = node // {
          host = "host.alpha.example.com";
        };
        gamma.vms.guest = node // {
          host = "host.alpha.example.com";
        };
      };
    };
  };
  arm = buildCluster {
    packageSystem = "aarch64-linux";
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };
  conflictingPackages = buildCluster {
    modules = [
      ({ pkgs, ... }: {
        extensions.nodes.packages.same = { clusterConfig }: pkgs.hello;
        extensions.machines.packages.same = { clusterConfig }: pkgs.hello;
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };
  noForceIndex = buildCluster {
    modules = [
      ({ pkgs, ... }: {
        extensions.machines.packages.broken = {
          description = "Broken test package";
          package = throw "the package body must not be forced by the index";
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };
  repeatNames = build (
    baseDomain
    // {
      clusters = {
        alpha.machines.node = node;
        beta.machines.node = node;
      };
    }
  );
  armTarget = build (
    baseDomain
    // {
      clusters.lab.machines.node = node // {
        system = "aarch64-linux";
      };
    }
  );
  sameCluster = buildCluster {
    modules = [
      modules.vms
      modules.simple-dns
      modules.nameTypes.default
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.host = node;
        vms.guest = node // {
          host = "host.lab.example.com";
        };
        services.dns = {
          selectors = [ filters.clusterNodes ];
        };
      };
    };
  };
  # A cluster that classifies its nodes with tags and labels and uses them for
  # service selection.
  taggedCluster = buildCluster {
    modules = [
      modules.vms
      {
        extensions.nodes.options.priority = lib.mkOption {
          description = "Test option used to select nodes by node option.";
          type = lib.types.int;
          default = 0;
        };
        extensions.clusterServices.demo = {
          defaultModule = { ... }: { };
          options = { };
          roles = [ "primary" ];
        };
      }
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines = {
          web = node // {
            tags = [
              "prod"
              "web"
              "prod"
            ];
            labels.tier = "edge";
          };
          db = node // {
            tags = [
              "prod"
              "db"
            ];
            labels = {
              tier = "core";
              zone = "eu-west-1a";
            };
            priority = 10;
          };
          stage = node // {
            tags = [ "staging" ];
          };
        };
        vms.guest = node // {
          host = "web.lab.example.com";
          tags = [
            "prod"
            "web"
          ];
          labels.tier = "edge";
        };
        services.demo = {
          selectors = [ (filters.tagsAny "prod") ];
          roles.primary = [ (filters.tagsAll [ "prod" "db" ]) ];
        };
      };
    };
  };
  taggedView = taggedCluster.domain.clusters.lab;
  # Node names selected by a filter, sorted for stable comparisons.
  filterNames =
    filter:
    builtins.sort builtins.lessThan (
      map (path: lib.last (lib.splitString "." path)) (filter "lab" taggedCluster)
    );
  # A cluster whose service selectors query evaluated machine options.
  machineOptionCluster = buildCluster {
    modules = [
      {
        extensions.clusterServices.machineOnly = {
          defaultModule = { ... }: { };
          options = { };
        };
      }
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines = {
          first = node;
          second = node;
        };
        services.machineOnly.selectors = [ (filters.machineOption [ "networking" "hostName" ] "second") ];
      };
    };
  };
  machineOptionView = machineOptionCluster.domain.clusters.lab;
  badTagCluster = build (
    baseDomain
    // {
      clusters.lab.machines.node = node // {
        tags = [ "bad tag" ];
      };
    }
  );
  badLabelKeyCluster = build (
    baseDomain
    // {
      clusters.lab.machines.node = node // {
        labels."bad key" = "value";
      };
    }
  );
  badLabelValueCluster = build (
    baseDomain
    // {
      clusters.lab.machines.node = node // {
        labels.tier = "edge/";
      };
    }
  );
  secretCluster = buildCluster {
    modules = [ modules.secret-service ];
    domain = baseDomain // {
      clusters.lab = {
        services.secrets = {
          selectors = [ filters.clusterMachines ];
          sopsRoot = ../examples/04-secretDeployment/secrets;
          adminKeySource.type = "native";
        };
        machines = {
          remote = node // {
            deployment = {
              targetHost = "192.0.2.50";
              targetUser = null;
              targetPort = 2222;
              secrets.keySource = { type = "age"; age.sourceKeyFile = "/tmp/test-age-key"; };
            };
          };
          local = node // {
            deployment = {
              targetHost = null;
              secrets.keySource = { type = "age"; age.sourceKeyFile = "/tmp/test-age-key"; };
            };
          };
        };
      };
    };
  };
  remoteKeyScript = secretCluster.packages.x86_64-linux.lab.remote.secretsInstallKey.text;
  localKeyScript = secretCluster.packages.x86_64-linux.lab.local.secretsInstallKey.text;
  remoteCheckScript = secretCluster.packages.x86_64-linux.lab.remote.secretsCheck.text;
  syncKeyHoldersScript = secretCluster.packages.x86_64-linux.lab.secrets.secretsSyncKeyHolders.text;
  keyGenerateAllScript = secretCluster.packages.x86_64-linux.lab.secrets.secretsKeyGenerateAll.text;
  emptySelector = buildCluster {
    modules = [ modules.simple-dns modules.nameTypes.default ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.dns = {
          selectors = [ ];
        };
      };
    };
  };
  extensionCluster = buildCluster {
    modules = [
      ({ lib, ... }: {
        extensions.cluster.options.shared.deep.first = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "cluster-first" ];
        };
        extensions.nodes.options.shared.deep.first = lib.mkOption {
          type = lib.types.attrsOf lib.types.str;
          default = { name = "node-first"; };
        };
        extensions.clusterServices.demo = {
          defaultModule = { ... }: { };
          options.shared.deep.first = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = "service-first";
          };
        };
      })
      ({ lib, ... }: {
        extensions.cluster.options.shared.deep.second = lib.mkOption {
          type = lib.types.str;
          default = "cluster-second";
        };
        extensions.nodes.options.shared.deep.second = lib.mkOption {
          type = lib.types.str;
          default = "node-second";
        };
        extensions.clusterServices.demo.options.shared.deep.second = lib.mkOption {
          type = lib.types.str;
          default = "service-second";
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // { shared.deep.second = "configured-node"; };
        shared.deep.second = "configured-cluster";
        services.demo = {
          selectors = [ filters.clusterNodes ];
          shared.deep.second = "configured-service";
        };
      };
    };
  };
  extensionView = extensionCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this;
  optionDeclarations = declarations: (lib.evalModules {
    modules = [ ../src/options/extensionOptions.nix ] ++ declarations;
  }).config.extensions.nodes.options;
  duplicateOptionModules = [
    { _file = "first-extension.nix"; extensions.nodes.options.shared.value = lib.mkOption { type = lib.types.str; default = "a"; }; }
    { _file = "second-extension.nix"; extensions.nodes.options.shared.value = lib.mkOption { type = lib.types.str; default = "b"; }; }
  ];
  optionNamespaceModules = [
    { extensions.nodes.options.shared.value = lib.mkOption { type = lib.types.str; default = "a"; }; }
    { extensions.nodes.options.shared.value.child = lib.mkOption { type = lib.types.str; default = "b"; }; }
  ];
  optionDeclarationsIn = path: declarations: lib.attrByPath path null ((lib.evalModules {
    modules = [ ../src/options/extensionOptions.nix ] ++ declarations;
  }).config.extensions);
  # ── address providers ──
  # Shared node fixture with an evaluated static address for inference.
  addressNode = node // {
    nixosModules = node.nixosModules ++ [
      {
        systemd.network.enable = true;
        networking.interfaces.eth0.ipv4.addresses = [
          {
            address = "10.0.0.7";
            prefixLength = 24;
          }
        ];
      }
    ];
  };

  # Covers interface, bridge, match, inference, known, and scope isolation.
  addressCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.0.0.0/24";

          known.addresses.clusterVip = {
            address = "10.0.0.100";
            tags = [ "vip" ];
          };
        };

        machines.node = addressNode // {
          network = {
            networks.lan = {
              interface.eth3.addresses.main = {
                address = "10.0.0.200";
                tags = [ "web" ];
              };

              interface.eth1.addresses.kubeapi = {
                address = "10.0.0.5";
                tags = [ "kube-api" ];
              };

              bridge.br0 = {
                members = [ "eth0" ];
                addresses.podman = {
                  address = "10.0.0.20";
                  tags = [ "podman" ];
                };
              };

              match.uplink = {
                match.mac = "52:54:00:12:34:56";
                addresses.primary = {
                  address = "10.0.0.6";
                };
              };

              inference.eth0.addresses.inferred = { };

              known.addresses.reserved = {
                address = "10.0.0.50";
              };
            };

            # standalone address with no network membership
            ipv4.known.addresses.management = {
              address = "203.0.113.10";
              tags = [ "management" ];
            };
          };
        };

        vms.vm = addressNode // {
          host = "node.lab.example.com";
          network.networks.lan.interface.eth2.addresses.vmApi = {
            address = "10.0.0.30";
          };
        };
      };
    };
  };

  addressConfig = addressCluster.nixosConfigurations.lab-node.config;
  addressVmConfig = addressCluster.nixosConfigurations.lab-vm.config;
  addressClusterConfig = addressConfig.clusterConfig;
  addressClusterView = addressClusterConfig.clusters.lab;
  addressNodeView = addressClusterConfig.clusters.this.machines.this;

  # Failure fixtures assert the address resolver/validation error. Deep-forcing
  # a whole NixOS configuration also walks derivations and the recursive cluster
  # view, which can overflow the evaluator stack before reaching the address
  # error, so force the node address view instead.
  failedAddress =
    cluster:
    failed cluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this.machines.this.network.addresses;

  failedClusterAddress =
    cluster: nodeName:
    failed cluster.nixosConfigurations."lab-${nodeName}".config.clusterConfig.clusters.lab.network.addresses;

  failedNodeKeepalived =
    cluster: nodeName:
    failed cluster.nixosConfigurations."lab-${nodeName}".config.services.keepalived.vrrpInstances.api.priority;

  # Phase 8: deployment target selectors, bridge input merging, and standalone/
  # network-link validation.
  selectorTargetCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.20.0.0/24";
          known.addresses.vip = { address = "10.20.0.100"; };
        };
        machines.node = node // {
          network.networks.lan.interface.eth0.addresses.primary = {
            address = "10.20.0.10";
            tags = [ "deploy" ];
          };
          deployment.targetHost = { address = "primary"; };
        };
        machines.tagged = node // {
          network.networks.lan.interface.eth0.addresses.primary = {
            address = "10.20.0.11";
            tags = [ "deploy" ];
          };
          deployment.targetHost = { tags = [ "deploy" ]; };
        };
        machines.disabled = node // {
          network.networks.lan.interface.eth0.addresses.primary = {
            address = "10.20.0.12";
          };
          deployment.targetHost = null;
        };
      };
    };
  };

  selectorTargetSentinel = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.networks.lan.interface.eth0.addresses.primary = {
          address = "10.20.0.10";
        };
        deployment.targetHost = "{hostname}";
      };
      clusters.lab.network.networks.subnet.lan = {
        addressType = "ipv4";
        cidr = "10.20.0.0/24";
      };
    };
  };

  selectorTargetClusterAddress = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.20.0.0/24";
          known.addresses.vip = { address = "10.20.0.100"; };
        };
        machines.node = node // {
          network.networks.lan.interface.eth0.addresses.primary = {
            address = "10.20.0.10";
          };
          deployment.targetHost = { address = "vip"; };
        };
      };
    };
  };

  selectorTargetAmbiguous = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.20.0.0/24";
        };
        machines.node = node // {
          network.networks.lan = {
            interface.eth0.addresses.primary = {
              address = "10.20.0.10";
              tags = [ "shared" ];
            };
            interface.eth1.addresses.secondary = {
              address = "10.20.0.11";
              tags = [ "shared" ];
            };
          };
          deployment.targetHost = { tags = [ "shared" ]; };
        };
      };
    };
  };

  bridgeMergeCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet = {
          lan4 = {
            addressType = "ipv4";
            cidr = "10.30.4.0/24";
          };
          lan6 = {
            addressType = "ipv6";
            cidr = "fd00:30::/64";
          };
        };
        machines.node = node // {
          network.networks = {
            lan4.bridge.br0 = {
              members = [ "eth0" ];
              addresses.a4 = { address = "10.30.4.10"; };
            };
            lan6.bridge.br0 = {
              members = [ "eth0" ];
              addresses.a6 = { address = "fd00:30::10"; };
            };
          };
        };
      };
    };
  };

  standalonePrefixFailureCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.interface.lo.addresses.loopback = {
          address = "127.0.0.1";
        };
      };
    };
  };

  networkLinkedFailureCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.40.0.0/24";
        };
        machines.node = node // {
          network.networks.lan.interface.eth0.addresses.primary = {
            address = "10.40.0.10";
            prefixLength = 24;
          };
        };
      };
    };
  };

  customNetworkTypeTagsCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ lib, ... }: {
        extensions.networkTypes.dummy = {
          addressTypes = [ "ipv4" ];
          declarationOptions.id = lib.mkOption { type = lib.types.str; };
          resolvedOptions.id = lib.mkOption { type = lib.types.str; };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.dummy.x = {
          id = "x";
          tags = [ "custom" ];
        };
        machines.node = node;
      };
    };
  };

  badNetworkTypeTagsCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ lib, ... }: {
        extensions.networkTypes.bad = {
          addressTypes = [ "ipv4" ];
          declarationOptions.tags = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };

  providerValidateHookCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ lib, ... }: {
        extensions.addressProviders.hooked = {
          addressTypes = [ "ipv4" ];
          validateDeclaration =
            { placement, declaration, ... }:
            if placement == "standalone" && !(declaration.marker or false) then
              throw "hooked provider requires marker = true for standalone addresses"
            else
              true;
          node = {
            inputOptions = null;
            addressOptions.marker = lib.mkOption {
              type = lib.types.bool;
              default = false;
            };
            resolve =
              { providerConfig, ... }:
              {
                addresses = lib.mapAttrs
                  (_: address: {
                    inherit (address) address;
                    prefixLength = address.prefixLength or null;
                  })
                  providerConfig.addresses;
              };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.hooked.addresses.bad = {
          address = "203.0.113.1";
        };
      };
    };
  };

  dualStackEndpointCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints = {
            exposes.ip.api = {
              required = true;
              port = 443;
            };
            exposes.ip.api4 = {
              required = true;
              port = 444;
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet = {
          lan4 = {
            addressType = "ipv4";
            cidr = "10.50.0.0/24";
          };
          lan6 = {
            addressType = "ipv6";
            cidr = "fd00:50::/64";
          };
        };
        machines.node = node // {
          network.networks = {
            lan4.interface.eth0.addresses.primary = {
              address = "10.50.0.10";
              tags = [ "web" ];
            };
            lan6.interface.eth0.addresses.primary6 = {
              address = "fd00:50::10";
              tags = [ "web" ];
            };
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = { tags = [ "web" ]; }; };
          };
          endpoints.exposes.ip.api4 = {
            address = { node = { tags = [ "web" ]; }; };
            ipFamily = "ipv4";
          };
        };
      };
    };
  };

  dualStackAmbiguousCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 443;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet = {
          lan4 = {
            addressType = "ipv4";
            cidr = "10.50.0.0/24";
          };
          lan6 = {
            addressType = "ipv6";
            cidr = "fd00:50::/64";
          };
        };
        machines.node = node // {
          network.networks = {
            lan4.interface.eth0.addresses.primary = {
              address = "10.50.0.10";
              tags = [ "web" ];
            };
            lan4.interface.eth1.addresses.secondary = {
              address = "10.50.0.11";
              tags = [ "web" ];
            };
            lan6.interface.eth0.addresses.primary6 = {
              address = "fd00:50::10";
              tags = [ "web" ];
            };
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = { tags = [ "web" ]; }; };
          };
        };
      };
    };
  };

  # Phase 2: aliases, nodeAddress, and keepalived in one cluster. The fixture
  # deliberately covers a machine target, a VM target, and a non-participating
  # node.
  # ── endpoints ──
  phase3EndpointCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          roles = [ "server" ];

          endpoints = {
            exposes.ip.api = {
              required = true;
              servingRoles = [ "server" ];
              name = {
                canonical = true;
                prefix = "api";
                aliases = [ "api-alias.example.com" ];
              };
              protocol = "tcp";
              scheme = "https";
              port = 8443;
            };

            exposes.hostname.db = {
              required = false;
              aliases = [ "db-read.example.com" ];
              port = 5432;
            };

            exposes.unix.admin = {
              required = false;
              path = "/run/demo/admin.sock";
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.0.10";
            prefixLength = 24;
            tags = [ "api" ];
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          roles.server = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
          endpoints.exposes.hostname.db = {
            hostname = "db.example.com";
          };
        };
      };
    };
  };

  phase3Config = phase3EndpointCluster.nixosConfigurations.lab-node.config;
  phase3ClusterView = phase3Config.clusterConfig.clusters.lab;
  phase3Endpoint = phase3ClusterView.network.endpoints.demo.ip.api;
  phase3ServiceEndpoint = phase3ClusterView.services.demo.endpoints.exposes.ip.api;


  phase2Node = node // {
    network.ipv4.interface.eth0.addresses.primary = {
      address = "10.0.1.5";
      prefixLength = 24;
      tags = [ "primary-target" ];
    };
  };

  phase2Cluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4 = {
          known.addresses.clusterTarget = {
            address = "10.0.1.10";
            prefixLength = 24;
            tags = [ "cluster-target" ];
          };

          reference.clusterTarget.addresses.clusterAlias = {
            tags = [ "cluster-alias" ];
            intents.visibility = "site";
          };

          nodeAddress.cp1.addresses.promoted = {
            address = "primary";
            tags = [ "promoted" ];
          };

          nodeAddress.vm.addresses.vmPromoted = {
            address = "vmApi";
          };

          keepalived.api = {
            authPass = "secret";
            advertInterval = 2;
            addresses.vip = {
              address = "10.0.1.100";
              prefixLength = 24;
              tags = [ "vip" ];
            };
          };
        };

        machines.cp1 = phase2Node // {
          network.ipv4 = {
            interface.eth0.addresses.primary = {
              address = "10.0.1.5";
              prefixLength = 24;
              tags = [ "primary-target" ];
            };

            reference.primary.addresses.public = {
              tags = [ "public-alias" ];
              intents.visibility = "public";
            };

            keepalived.api = {
              interface = "eth0";
              priority = 200;
            };
          };
        };

        machines.cp2 = node // {
          network.ipv4.keepalived.api = {
            interface = "eth0";
          };
        };

        machines.plain = node;

        vms.vm = node // {
          host = "cp1.lab.example.com";
          network.ipv4.interface.vmEth.addresses.vmApi = {
            address = "10.0.1.30";
            prefixLength = 24;
          };
        };
      };
    };
  };

  # ── Phase 3 endpoint fixtures ──
  phase3RoleCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          roles = [ "server" "worker" ];
          endpoints.exposes.ip.api = {
            required = true;
            servingRoles = [ "server" ];
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.cp1 = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.1.11";
            prefixLength = 24;
          };
        };
        machines.cp2 = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.1.12";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.clusterNodes) ];
          roles.server = [ (filters.machineName "cp1") ];
          roles.worker = [ (filters.machineName "cp2") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
        };
      };
    };
  };

  phase3RoleEndpoint =
    phase3RoleCluster.nixosConfigurations.lab-cp1.config.clusterConfig.clusters.lab.network.endpoints.demo.ip.api;

  phase3ClusterAddressCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.shared = {
            required = true;
            port = 443;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4.known.addresses.vip = {
          address = "10.0.2.100";
          prefixLength = 24;
          tags = [ "shared" ];
        };
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.2.10";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.shared = {
            address = { cluster = "vip"; };
            bind = "any";
          };
        };
      };
    };

  };

  phase3ClusterAddressEndpoint =
    phase3ClusterAddressCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints.demo.ip.shared;

  phase3ExtensionCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ lib, ... }: {
        extensions.endpointTypes.metrics = {
          expose = {
            options = {
              registration = { };
              declaration = { };
              shared = {
                path = lib.mkOption {
                  type = lib.types.str;
                  default = "/metrics";
                };
                format = lib.mkOption {
                  type = lib.types.str;
                  default = "prometheus";
                };
              };
            };

            resolve =
              { endpoint, servingNodes, ... }:
              let
                nodeNames = lib.sort builtins.lessThan (builtins.attrNames servingNodes);
              in
              {
                targets = map (nodeName: {
                  node = nodeName;
                  path = endpoint.path;
                  format = endpoint.format;
                }) nodeNames;
                names = { };
                nodeData = {
                  ${builtins.head nodeNames} = { custom = true; };
                };
                visibility = "site";
              };
          };

          dependency = {
            options = { };
            external.options = { };
          };
        };

        extensions.clusterServices.extdemo = {
          defaultModule = { };
          endpoints.exposes.metrics.metrics = {
            required = true;
            path = "/metrics";
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.extdemo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.metrics.metrics = { };
        };
      };
    };
  };

  phase3ExtensionEndpoint =
    phase3ExtensionCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints.extdemo.metrics.metrics;



  phase2Config = phase2Cluster.nixosConfigurations.lab-cp1.config;
  phase2ClusterConfig = phase2Config.clusterConfig;
  phase2ClusterView = phase2ClusterConfig.clusters.lab;
  phase2NodeView = phase2ClusterConfig.clusters.this.machines.this.network.addresses;
  phase2KeepalivedConfig = phase2Cluster.nixosConfigurations.lab-cp1.config.services.keepalived;
  phase2FirewallConfig = phase2Config.networking.firewall;
  phase3DependencyCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.producer = {
          defaultModule = { };
          endpoints.exposes.ip.db = {
            required = true;
            protocol = "tcp";
            port = 5432;
          };
        };

        extensions.clusterServices.consumer = {
          defaultModule = { };
          endpoints = {
            requires.database = {
              types = [ "ip" "hostname" ];
              external = true;
            };
            wants.cache = {
              types = [ "ip" ];
              external = true;
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.3.10";
            prefixLength = 24;
          };
        };
        services = {
          producer = {
            selectors = [ (filters.machineName "node") ];
            endpoints.exposes.ip.db = {
              address = { node = "primary"; };
            };
          };
          consumer = {
            selectors = [ (filters.machineName "node") ];
            endpoints.requires.database.ip = {
              service = "producer";
              endpoint = "db";
            };
            endpoints.wants.cache.ip.external = {
              name = "cache.example.com";
              port = 6379;
            };
          };
        };
      };
    };
  };

  phase3DependencyView =
    phase3DependencyCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.services.consumer.endpoints;
  phase3MissingProducerCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.consumer = {
          defaultModule = { };
          endpoints.requires.database = {
            types = [ "ip" ];
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.consumer = {
          selectors = [ (filters.machineName "node") ];
          endpoints.requires.database.ip = {
            service = "missing";
            endpoint = "db";
          };
        };
      };
    };
  };

  phase3WantsMissingProducerCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.consumer = {
          defaultModule = { };
          endpoints.wants.cache = {
            types = [ "ip" ];
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.consumer = {
          selectors = [ (filters.machineName "node") ];
          endpoints.wants.cache.ip = {
            service = "missing";
            endpoint = "cache";
          };
        };
      };
    };
  };

  phase3WantsMissingView =
    phase3WantsMissingProducerCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.services.consumer.endpoints;



  phase3MissingHostnameCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.hostname.db = {
            required = true;
            port = 5432;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.hostname.db = { };
        };
      };
    };
  };


  phase3RequiredMissingCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
      clusters.lab.services.demo = {
        selectors = [ (filters.machineName "node") ];
      };
    };
  };

  phase3UnknownRoleCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          roles = [ "server" ];
          endpoints.exposes.ip.api = {
            required = false;
            servingRoles = [ "missing" ];
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
      clusters.lab.services.demo = {
        selectors = [ (filters.machineName "node") ];
      };
    };
  };

  phase3UnselectedRoleCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          roles = [ "server" ];
          endpoints.exposes.ip.api = {
            required = true;
            servingRoles = [ "server" ];
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.cp1 = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.4.11";
            prefixLength = 24;
          };
        };
        machines.cp2 = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.4.12";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "cp1") ];
          roles.server = [ (filters.machineName "cp2") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
        };
      };
    };
  };

  phase3LocalBindCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.known.addresses.loop = {
            address = "127.0.0.1";
            prefixLength = 8;
            intents.visibility = "loopback";
            tags = [ "loop" ];
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "loop"; };
            bind = { tags = [ "loop" ]; };
          };
        };
      };
    };
  };

  phase3LocalBindEndpoint =
    phase3LocalBindCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints.demo.ip.api;

  phase3LoopbackBindCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.4.20";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
            bind = "loopback";
          };
        };
      };
    };
  };

  phase3LoopbackBindEndpoint =
    phase3LoopbackBindCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints.demo.ip.api;

  # Phase 4: name aggregation and a minimal name-provider view. The demo
  # service contributes a managed DNS endpoint and an unmanaged hostname
  # endpoint; the hosts service filters managed names with addresses.
  phase4ProviderCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ lib, ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints = {
            exposes.ip.api = {
              required = true;
              name = {
                canonical = true;
                prefix = "api";
                aliases = [ "api-alias.example.com" ];
              };
              port = 8443;
            };
            exposes.hostname.db = {
              required = false;
              port = 5432;
            };
          };
        };

        extensions.clusterServices.hosts = {
          defaultModule = { };
          options = {
            includeNodeNames = lib.mkOption {
              type = lib.types.bool;
              default = true;
            };
          };
          names.provide.dns =
            { name, entry, settings, clusterConfig }:
            entry.addresses != [ ]
            && settings.includeNodeNames
            && !(clusterConfig.clusters.this.network ? names)
            && !(clusterConfig.clusters.this.network ? nameProviders);
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.5.10";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
          endpoints.exposes.hostname.db = {
            hostname = "db.example.com";
          };
        };
        services.hosts = {
          selectors = [ (filters.machineName "node") ];
        };
      };
    };
  };

  phase4ClusterView =
    phase4ProviderCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab;

  phase4Names = phase4ClusterView.network.names;

  phase4ProviderView = phase4ClusterView.network.nameProviders.hosts;
  phase5Cluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      modules.simple-dns
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints = {
            exposes.ip.api = {
              required = true;
              name = {
                canonical = true;
                prefix = "api";
                aliases = [ "api-alias.example.com" ];
              };
              port = 8443;
            };
            exposes.hostname.db = {
              required = false;
              port = 5432;
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          nixosModules = node.nixosModules ++ [
            { networking.extraHosts = "192.0.2.10 existing.example.com"; }
          ];
          network.ipv4.interface.eth0.addresses = {
            primary = {
              address = "10.0.10.10";
              prefixLength = 24;
            };
            secondary = {
              address = "10.0.10.11";
              prefixLength = 24;
              intents.visibility = "public";
            };
            local = {
              address = "127.0.0.1";
              prefixLength = 8;
              intents.visibility = "loopback";
            };
          };
          network.name.dns = {
            aliases = [ "node-alias.example.com" ];
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
          endpoints.exposes.hostname.db = {
            hostname = "db.example.com";
          };
        };
        services.dns = {
          selectors = [ (filters.machineName "node") ];
          records = {
            "custom.example.com" = {
              addresses = [ "192.0.2.50" ];
              aliases = [ "custom-alias.example.com" ];
            };
          };
        };
      };
    };
  };

  phase5ClusterView = phase5Cluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab;

  phase5Names = phase5ClusterView.network.names;
  phase5ProviderView = phase5ClusterView.network.nameProviders.dns;
  phase5Hosts = phase5Cluster.nixosConfigurations.lab-node.config.networking.extraHosts;

  phase5NoNodeNamesCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      modules.simple-dns
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            name = {
              canonical = true;
              prefix = "api";
            };
            port = 8443;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.11.10";
            prefixLength = 24;
          };
          network.ipv4.interface.eth0.addresses.secondary = {
            address = "10.0.11.11";
            prefixLength = 24;
          };
          network.name.dns = {
            addresses = [ "primary" ];
            managed = false;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
        };
        services.dns = {
          selectors = [ (filters.machineName "node") ];
        };
      };
    };
  };

  phase5NoNodeNamesView =
    phase5NoNodeNamesCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab;
  phase5NoNodeNamesHosts =
    phase5NoNodeNamesCluster.nixosConfigurations.lab-node.config.networking.extraHosts;



  phase4NonBooleanProviderCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
        extensions.clusterServices.hosts = {
          defaultModule = { };
          names.provide.dns = _: "not-a-boolean";
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.6.10";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
        };
        services.hosts = {
          selectors = [ (filters.machineName "node") ];
        };
      };
    };
  };

  phase4ConflictCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints = {
            exposes.ip.api = {
              required = true;
              name = {
                canonical = true;
                prefix = "db";
              };
              port = 80;
            };
            exposes.hostname.db = {
              required = true;
              port = 5432;
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "10.0.7.10";
            prefixLength = 24;
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "primary"; };
          };
          endpoints.exposes.hostname.db = {
            hostname = "db.demo.lab.example.com";
          };
        };
      };
    };
  };

  phase4ExtensionNameCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ lib, ... }: {
        extensions.nameTypes.custom = {
          entry.options = {
            label = lib.mkOption {
              type = lib.types.str;
            };
          };
        };

        extensions.endpointTypes.custom = {
          expose = {
            options = {
              registration = { };
              declaration = { };
              shared = { };
            };
            resolve =
              { servingNodes, ... }:
              {
                targets = map (nodeName: { node = nodeName; }) (
                  lib.sort builtins.lessThan (builtins.attrNames servingNodes)
                );
                names = {
                  custom = {
                    "custom-name" = {
                      label = "ok";
                    };
                  };
                };
              };
          };
          dependency = {
            options = { };
            external.options = { };
          };
        };

        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.custom.thing = {
            required = true;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node;
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.custom.thing = { };
        };
      };
    };
  };

  phase4ExtensionName =
    phase4ExtensionNameCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.names.custom."custom-name";

  phase3InvalidLocalBindCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.node = node // {
          network.ipv4.known.addresses.loop = {
            address = "127.0.0.1";
            prefixLength = 8;
            intents.visibility = "loopback";
          };
        };
        services.demo = {
          selectors = [ (filters.machineName "node") ];
          endpoints.exposes.ip.api = {
            address = { node = "loop"; };
            bind = "any";
          };
        };
      };



    };
  };
  phase3NoServingCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      modules.endpointTypes.default
      modules.nameTypes.default
      ({ ... }: {
        extensions.clusterServices.demo = {
          defaultModule = { };
          endpoints.exposes.ip.api = {
            required = true;
            port = 80;
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
      clusters.lab.services.demo = {
        selectors = [ ];
      };
    };
  };



  phase2MissingAliasCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.reference.missing.addresses.alias = { };
      };
    };
  };

  phase2AliasChainCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4 = {
          interface.eth0.addresses.primary = {
            address = "10.0.1.5";
            prefixLength = 24;
          };
          reference.primary.addresses.first = { };
          reference.first.addresses.second = { };
        };
      };
    };
  };

  phase2MissingNodeAddressCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4.nodeAddress.cp1.addresses.api = {
          address = "missing";
        };
        machines.cp1 = phase2Node;
      };
    };
  };

  phase2MissingNodeTargetCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4.nodeAddress.missing.addresses.api = {
          address = "primary";
        };
        machines.node = phase2Node;
      };
    };
  };

  phase2AmbiguousAliasCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4 = {
          interface.eth0.addresses.dup = {
            address = "10.0.1.5";
            prefixLength = 24;
          };
          known.addresses.dup = {
            address = "10.0.1.6";
            prefixLength = 24;
          };
          reference.dup.addresses.alias = { };
        };
      };
    };
  };

  phase2KeepalivedNoParticipantsCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4.keepalived.api.addresses.vip = {
          address = "10.0.1.100";
          prefixLength = 24;
        };
        machines.node = node;
      };
    };
  };

  phase2KeepalivedNoClusterCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.keepalived.api = {
          interface = "eth0";
        };
      };
    };
  };

  phase2PriorityCollisionCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4.keepalived.api.addresses.vip = {
          address = "10.0.1.100";
          prefixLength = 24;
        };
        machines.cp1 = node // {
          network.ipv4.keepalived.api = {
            interface = "eth0";
            priority = 200;
          };
        };
        machines.cp2 = node // {
          network.ipv4.keepalived.api = {
            interface = "eth0";
            priority = 200;
          };
        };
      };
    };
  };

  phase2VridCollisionCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.ipv4 = {
          keepalived.api = {
            virtualRouterId = 10;
            addresses.vip = {
              address = "10.0.1.100";
              prefixLength = 24;
            };
          };
          keepalived.other = {
            virtualRouterId = 10;
            addresses.other = {
              address = "10.0.1.101";
              prefixLength = 24;
            };
          };
        };
        machines.cp1 = node // {
          network.ipv4 = {
            keepalived.api = {
              interface = "eth0";
            };
            keepalived.other = {
              interface = "eth0";
            };
          };
        };
      };
    };
  };

  # External alias providers are allowed under the same null-type contract.
  externalAliasCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ lib, ... }: {
        extensions.addressProviders.externalReference = {
          addressTypes = null;

          node = {
            inputOptions = { };
            addressOptions = { };

            resolve =
              { nodeName, providerConfig, input, resolveAddress, ... }:
              {
                addresses = lib.mapAttrs (
                  _: _:
                  resolveAddress {
                    scope = "node";
                    inherit nodeName;
                    addressName = input;
                  }
                ) providerConfig.${input}.addresses;
              };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4 = {
          interface.eth0.addresses.primary = {
            address = "10.0.1.5";
            prefixLength = 24;
            tags = [ "external-target" ];
          };
          externalReference.primary.addresses.alias = {
            tags = [ "external-alias" ];
          };
        };
      };
    };
  };

  externalAliasView =
    externalAliasCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this.machines.this.network.addresses;

  # A null-type provider that returns concrete payloads rather than alias
  # wrappers must fail instead of becoming an untyped concrete provider.
  invalidNullProviderCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ ... }: {
        extensions.addressProviders.notAlias = {
          addressTypes = null;

          node = {
            inputOptions = null;
            addressOptions = { };

            resolve =
              { ... }:
              {
                addresses = {
                  bad = {
                    address = "10.0.1.5";
                    prefixLength = 24;
                  };
                };
              };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.notAlias.addresses.bad = { };
      };
    };
  };

  # IPv4 and IPv6 candidates for CIDR-prefix and index selection tests.
  cidrNode = node // {
    nixosModules = node.nixosModules ++ [
      {
        networking.interfaces.eth2 = {
          ipv4.addresses = [
            {
              address = "10.0.5.7";
              prefixLength = 24;
            }
            {
              address = "10.1.0.1";
              prefixLength = 20;
            }
          ];
          ipv6.addresses = [
            {
              address = "fd00:1234::5";
              prefixLength = 64;
            }
            {
              address = "fd00:5678::1";
              prefixLength = 56;
            }
          ];
        };
      }
    ];
  };

  cidrCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet = {
          net4 = { addressType = "ipv4"; cidr = "10.0.0.0/20"; };
          host4 = { addressType = "ipv4"; cidr = "10.0.5.7/32"; };
          any4 = { addressType = "ipv4"; cidr = "0.0.0.0/0"; };
          net6 = { addressType = "ipv6"; cidr = "fd00:5678::/56"; };
          host6 = { addressType = "ipv6"; cidr = "fd00:1234::5/127"; };
        };
        machines.node = cidrNode // {
          network.networks = {
            net4.inference.eth2.addresses.within20 = { };
            host4.inference.eth2.addresses.prefix32 = { };
            any4.inference.eth2.addresses.zeroIndex = { index = 0; };
            net6.inference.eth2.addresses.v6 = { };
            host6.inference.eth2.addresses.prefix127 = { };
          };
        };
      };
    };
  };

  cidrView =
    cidrCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this.machines.this.network.addresses;

  cidrMultipleCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.wide = {
          addressType = "ipv4";
          cidr = "10.0.0.0/8";
        };
        machines.node = cidrNode // {
          network.networks.wide.inference.eth2.addresses.multiple = { };
        };
      };
    };
  };

  dhcpCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.wide = {
          addressType = "ipv4";
          cidr = "10.0.0.0/8";
        };
        machines.node = node // {
          nixosModules = node.nixosModules ++ [
            {
              networking.interfaces.eth9.useDHCP = true;
            }
          ];
          network.networks.wide.inference.eth9.addresses.dynamic = { };
        };
      };
    };
  };

  standaloneInferenceCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = addressNode // {
        network.ipv4.inference.eth0.addresses.primary = {
          cidr = "10.0.0.0/24";
          tags = [ "inferred" ];
        };
      };
    };
  };

  standaloneInferenceView =
    standaloneInferenceCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this.machines.this.network.addresses;

  standaloneInferenceNoCidrCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = cidrNode // {
        network.ipv4.inference.eth2.addresses.indexed = {
          index = 1;
        };
      };
    };
  };

  standaloneInferenceNoCidrView =
    standaloneInferenceNoCidrCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.this.machines.this.network.addresses;

  standaloneInferenceFamilyMismatchCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = addressNode // {
        network.ipv4.inference.eth0.addresses.primary = {
          cidr = "fd00::/64";
        };
      };
    };
  };

  networkInferenceCidrCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab = {
        network.networks.subnet.lan = {
          addressType = "ipv4";
          cidr = "10.0.0.0/24";
        };
        machines.node = addressNode // {
          network.networks.lan.inference.eth0.addresses.primary = {
            cidr = "10.0.0.0/24";
          };
        };
      };
    };
  };

  inferenceAddressFieldCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = addressNode // {
        network.ipv4.inference.eth0.addresses.primary = {
          address = "10.0.0.7";
        };
      };
    };
  };

  standaloneProviderCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        nixosModules = node.nixosModules ++ [
          {
            systemd.network.enable = true;
          }
        ];
        network.ipv4 = {
          known.addresses.known = {
            address = "10.60.0.9";
          };
          interface.eth0.addresses.iface = {
            address = "10.60.0.10";
            prefixLength = 24;
          };
          match.uplink = {
            match.mac = "52:54:00:12:34:56";
            addresses.matched = {
              address = "10.60.0.11";
              prefixLength = 24;
            };
          };
          bridge.br0 = {
            members = [ "eth1" ];
            addresses.bridged = {
              address = "10.60.0.12";
              prefixLength = 24;
            };
          };
        };
      };
    };
  };

  duplicateAddressCluster = buildCluster {
    modules = [ modules.addressProviders.default ];
    domain = baseDomain // {
      clusters.lab.machines.node = addressNode // {
        network.ipv4 = {
          interface.eth1.addresses.duplicate = {
            address = "10.0.0.5";
            prefixLength = 24;
          };
          known.addresses.duplicate = {
            address = "10.0.0.6";
            prefixLength = 24;
          };
        };
      };
    };
  };

  strictResolveCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ config, ... }: {
        extensions.addressProviders.broken = {
          addressTypes = [ "ipv4" ];
          node = {
            inputOptions = { };
            addressOptions = { };
            resolve = _: {
              addresses.extra = {
                address = "10.0.0.9";
                prefixLength = 24;
              };
            };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node // {
        network.ipv4.broken.eth0.addresses.declared = {
          address = "10.0.0.8";
          prefixLength = 24;
        };
      };
    };
  };

  providerModuleCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ lib, config, ... }: {
        extensions.addressProviders.demo = {
          addressTypes = [ "ipv4" ];
          node = {
            inputOptions = { };
            addressOptions = { };
            modules =
              { providerConfig, input, ... }:
              [
                {
                  environment.etc."demo-${input}".text = "yes";
                }
              ];
            resolve =
              { providerConfig, input, ... }:
              {
                addresses = lib.mapAttrs (
                  _: address:
                  {
                    inherit (address) address prefixLength;
                  }
                ) providerConfig.${input}.addresses;
              };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab = {
        machines.first = node // {
          network.ipv4.demo.eth0.addresses.demo = {
            address = "10.0.0.10";
            prefixLength = 24;
          };
        };
        machines.second = node;
      };
    };
  };

  providerPackageCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ pkgs, ... }: {
        extensions.addressProviders.demo = {
          node = {
            inputOptions = null;
            resolve = _: { addresses = { }; };
          };
          packages.check = {
            description = "Demo provider check";
            package =
              { clusterConfig }:
              pkgs.writeShellScriptBin "demo-check" "echo ${clusterConfig.clusters.this.name}";
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };

  # A provider that names an address type nobody registered must fail.
  unregisteredTypeCluster = buildCluster {
    modules = [
      modules.addressProviders.default
      ({ ... }: {
        extensions.addressProviders.bad = {
          addressTypes = [ "not-registered" ];
          node = {
            inputOptions = { };
          };
        };
      })
    ];
    domain = baseDomain // {
      clusters.lab.machines.node = node;
    };
  };

  # ── routes ──
  defaultGateways = {
    default = { ip = "192.168.122.1"; };
    alt = { ip = "192.168.122.2"; };
    router = { address = "router"; };
    tagged = { tags = [ "uplink-router" ]; };
  };

  routeHostCluster =
    routes:
    buildCluster {
      modules = [ modules.addressProviders.default ];
      domain = baseDomain // {
        clusters.lab.machines.node = node // {
          network.ipv4.interface.eth0.addresses.primary = {
            address = "192.0.2.10";
            prefixLength = 24;
            tags = [ "uplink" ];
          };
          network.hostRoutes = routes;
        };
      };
    };

  routeSubnetCluster =
    {
      routes ? { },
      gateways ? { },
      networks ? { },
      membershipOverrides ? { },
      knownAddresses ? { },
      nodeHostRoutes ? { },
    }:
    buildCluster {
      modules = [ modules.addressProviders.default ];
      domain = baseDomain // {
        clusters.lab = {
          network.networks.subnet = {
            lan =
              {
                addressType = "ipv4";
                cidr = "192.168.122.0/24";
                tags = [ "lan" ];
                gateways = defaultGateways // gateways;
                routes = routes;
              }
              // lib.optionalAttrs (knownAddresses != { }) {
                known.addresses = knownAddresses;
              };
          }
          // networks;
          machines.node = node // {
            network = {
              networks.lan = {
                interface.eth0.addresses.primary = {
                  address = "192.168.122.10";
                  tags = [ "uplink" ];
                };
              }
              // membershipOverrides;
              hostRoutes = nodeHostRoutes;
            };
          };
        };
      };
    };

  # A node that also sets a NixOS default gateway, for the F1 guard.
  routeClusterWithGateway =
    { gateway ? null, gateway6 ? null, routes ? { }, nodeHostRoutes ? { } }:
    buildCluster {
      modules = [ modules.addressProviders.default ];
      domain = baseDomain // {
        clusters.lab = {
          network.networks.subnet.lan = {
            addressType = "ipv4";
            cidr = "192.168.122.0/24";
            gateways.default = { ip = "192.168.122.1"; };
            inherit routes;
          };
          machines.node = node // {
            network = {
              networks.lan.interface.eth0.addresses.primary = {
                address = "192.168.122.10";
              };
              hostRoutes = nodeHostRoutes;
            };
            nixosModules = node.nixosModules ++ [
              ({ lib, ... }: {
                networking.defaultGateway = lib.mkIf (gateway != null) gateway;
                networking.defaultGateway6 = lib.mkIf (gateway6 != null) gateway6;
              })
            ];
          };
        };
      };
    };

  # Failed assertions on a node, as messages.
  failedAssertions =
    cluster: nodeName:
    map (assertion: assertion.message) (
      builtins.filter (assertion: !assertion.assertion) (
        cluster.nixosConfigurations."lab-${nodeName}".config.assertions or [ ]
      )
    );

  routeScript =
    cluster: nodeName:
    cluster.nixosConfigurations."lab-${nodeName}".config.systemd.services.clusterconfig-routes.script
      or "";

  routeCommands =
    cluster: nodeName:
    builtins.filter (line: lib.hasInfix "ip route replace" line || lib.hasInfix "ip -6 route replace" line) (
      lib.splitString "\n" (routeScript cluster nodeName)
    );

  # Deep-forcing a whole NixOS configuration can overflow the evaluator stack
  # before reaching a route error, so force the route unit instead.
  failedRoute =
    cluster: nodeName:
    failed (routeScript cluster nodeName);

in
{
  tests = {
    qualifiedNames =
      builtins.attrNames repeatNames.nixosConfigurations == [
        "alpha-node"
        "beta-node"
      ];
    duplicateMachineVm = failed duplicate.nixosConfigurations;
    qualifiedCollision = failed collision.nixosConfigurations;
    dottedCluster = failed dotted.nixosConfigurations;
    dottedNode = failed dottedNode.nixosConfigurations;
    invalidSelector = failed missingSelector.nixosConfigurations;
    missingFilterPath = failed (filters.resolve [ (filters.machineName "missing") ] "lab" { domain.clusters.lab.machines = { }; });
    duplicateHostVm = failed duplicateHost.nixosConfigurations;
    crossClusterHosting = hosted.networking.extraHosts == guest.networking.extraHosts
      && builtins.elem "dns" guest.clusterConfig.clusters.this.nodes.this.services;
    sameClusterHosting =
      sameCluster.nixosConfigurations.lab-host.config.microvm.vms.guest.evaluatedConfig.config.networking.extraHosts
      == sameCluster.nixosConfigurations.lab-guest.config.networking.extraHosts;
    emptySelectorAllowed = builtins.attrNames emptySelector.nixosConfigurations == [ "lab-node" ];
    guestClusterUsers = hosted.users.users ? betaUser && !(hosted.users.users ? alphaUser);
    guestClusterDomain = hosted.networking.domain == "beta.example.com";
    configuredVmOptions =
      guest.microvm.vcpu == 2 && guest.microvm.mem == 1024
      && (builtins.head guest.microvm.interfaces).id == "test"
      && hosted.microvm.vcpu == guest.microvm.vcpu
      && (builtins.head hosted.microvm.interfaces).mac == "02:00:00:00:00:01";
    guestServiceSelected = builtins.length guest.clusterConfig.clusters.this.services.dns.selectors == 2;
    hostHasNoGuestService = !(cluster.domain.clusters.alpha.machines.host.services ? dns);
    scopesMachine =
      cluster.packages.x86_64-linux.alpha.host ? shared
      && cluster.packages.x86_64-linux.alpha.host ? machineOnly
      && !(cluster.packages.x86_64-linux.alpha.host ? vmOnly);
    scopesVm =
      cluster.packages.x86_64-linux.beta.guest ? shared
      && cluster.packages.x86_64-linux.beta.guest ? vmOnly
      && !(cluster.packages.x86_64-linux.beta.guest ? machineOnly);
    noMachineDeployOnVm = !(cluster.packages.x86_64-linux.beta.guest ? deploy);
    qualifiedColmenaNames =
      let
        c = buildCluster {
          modules = [ modules.colmena ];
          domain = baseDomain // { clusters = { alpha.machines.node = node; beta.machines.node = node; }; };
        };
      in builtins.attrNames c.colmena == [ "alpha-node" "beta-node" "meta" ]
        && c.colmena.alpha-node.deployment.targetHost == null;
    deployCommand =
      lib.hasInfix "--flake '.#alpha-host'" cluster.packages.x86_64-linux.alpha.host.deploy.text
      && lib.hasInfix "-p 2222" cluster.packages.x86_64-linux.alpha.host.deploy.text
      && lib.hasInfix "admin@192.0.2.1" cluster.packages.x86_64-linux.alpha.host.deploy.text;
    hardwareCommand = lib.hasInfix "ssh -p 2222 -t admin@192.0.2.1" cluster.packages.x86_64-linux.alpha.host.hardware-configuration.text;
    formatCommand =
      lib.hasInfix "ssh://admin@192.0.2.1:2222" cluster.packages.x86_64-linux.alpha.host.format.text
      && lib.hasInfix "ssh -p 2222 -t admin@192.0.2.1" cluster.packages.x86_64-linux.alpha.host.format.text;
    createCommand =
      lib.hasInfix "--ssh-port 2222" cluster.packages.x86_64-linux.alpha.host.create.text
      && lib.hasInfix "admin@192.0.2.1" cluster.packages.x86_64-linux.alpha.host.create.text
      && builtins.match ".* -s /nix/store/[^ ]+ /nix/store/[^ ]+ --ssh-port 2222 .*" (lib.replaceStrings [ "\n" ] [ " " ] cluster.packages.x86_64-linux.alpha.host.create.text) != null;
    mountOnlyCreate =
      let
        create = lib.replaceStrings [ "\n" ] [ " " ] mountOnlyCluster.packages.x86_64-linux.lab.node.create.text;
        mountScript = builtins.unsafeDiscardStringContext (
          toString mountOnlyCluster.nixosConfigurations.lab-node.config.system.build.mountScript
        );
      in
      lib.hasInfix "-s ${mountScript}" create && !(lib.hasInfix "skip formatting" create);
    nullFormatWithoutMountScriptRejected = failed noMountScriptCluster.packages.x86_64-linux.lab.node.create;
    nullFormatCommandStillSkips =
      lib.hasInfix "no format script configured" noMountScriptCluster.packages.x86_64-linux.lab.node.format.text;
    helperBinaryNames =
      map (name: cluster.packages.x86_64-linux.alpha.host.${name}.name) [
        "build"
        "deploy"
        "hardware-configuration"
        "create"
        "format"
      ] == [
        "build"
        "deploy"
        "hardware-configuration"
        "create"
        "format"
      ];
    packageDescriptions =
      cluster.packages.x86_64-linux.alpha.host.shared.meta.description == "Shared test package"
      && cluster.packages.x86_64-linux.alpha.host.machineOnly.meta.description == "Machine-only test package"
      && cluster.packages.x86_64-linux.beta.guest.vmOnly.meta.description == "VM-only test package"
      && cluster.packages.x86_64-linux.alpha.host.build.meta.description == "Build the machine configuration locally with nixos-rebuild build";
    derivationMetadata =
      cluster.packages.x86_64-linux.alpha.host.iso.meta.clusterConfig.action == "build"
      && cluster.packages.x86_64-linux.alpha.host.create.meta.clusterConfig.destructive == true
      && cluster.packages.x86_64-linux.alpha.host.format.meta.clusterConfig.destructive == true
      && cluster.packages.x86_64-linux.alpha.host.machineOnly.meta.clusterConfig.action == "build"
      && cluster.packages.x86_64-linux.alpha.host.machineOnly.meta.clusterConfig.destructive == true;
    packageIndex =
      let
        entries = cluster.packageIndex.packages;
        find = path: builtins.head (builtins.filter (entry: entry.attrPath == path) entries);
      in
      (find "alpha.host.iso").action == "build"
      && (find "alpha.host.create").destructive == true
      && (find "alpha.host.shared").description == "Shared test package"
      && (find "alpha.host.legacy").description == ""
      && (find "clusterConfig").kind == "tool";
    appClusterConfig =
      cluster.apps ? x86_64-linux
      && cluster.apps.x86_64-linux ? clusterConfig
      && cluster.apps.x86_64-linux ? clcli
      && cluster.apps.x86_64-linux ? default
      && lib.hasInfix "/bin/clusterConfig" cluster.apps.x86_64-linux.default.program;
    flakeInfoOverview =
      cluster.flakeInfo.clusters.alpha.machines.host.type == "machine"
      && cluster.flakeInfo.clusters.beta.vms.guest.type == "vm"
      && cluster.flakeInfo.clusters.beta.services ? dns
      && builtins.any (
        entry: entry.name == "alpha-host" && entry.clusterName == "alpha" && entry.type == "machine"
      ) cluster.flakeInfo.nixosConfigurations;
    secretSshTarget = lib.hasInfix "-p 2222 192.0.2.50" remoteKeyScript && !(lib.hasInfix "root@192.0.2.50" remoteKeyScript);
    secretLocalInstall = lib.hasInfix "mkdir -p \"$(dirname /var/lib/sops-nix/key.txt)\"" localKeyScript && !(lib.hasInfix "StrictHostKeyChecking=accept-new" localKeyScript);
    # Helper scripts must carry path context for the evaluated sops root; a
    # plain toString() path is not materialized by lazy Git source trees.
    secretScriptKeepsSopsRootContext =
      let
        context = builtins.getContext syncKeyHoldersScript;
      in
      builtins.any (entry: entry.path or false) (builtins.attrValues context);
    secretKeyGenerateAllGuard = lib.hasInfix "refusing to regenerate all keys" keyGenerateAllScript;
    secretSyncWarnsOnEmpty = lib.hasInfix "managed sops file(s) are still empty" syncKeyHoldersScript;
    secretCheckRejectsEmptySops = lib.hasInfix "sops file is empty" remoteCheckScript;
    packageSystem =
      arm.packages.aarch64-linux.lab.node.build.system == "aarch64-linux"
      && !(arm.packages ? x86_64-linux);
    isoTarget = armTarget.packages.x86_64-linux.lab.node.iso.system == "aarch64-linux";
    # The installation ISO must keep a usable root login shell. Copying the
    # node's users with a whole-user mkForce used to drop `shell`/`home`, so
    # root fell back to /bin/nologin and nixos-anywhere could not log in.
    isoRootLogin =
      let
        isoConfig = cluster.packages.x86_64-linux.alpha.host.iso.passthru.isoConfig;
        root = isoConfig.users.users.root;
      in
      (root.shell.shellPath or root.shell) != "/bin/nologin"
      && root.home == "/root"
      && root.description == "System administrator";
    packageConflict = failed conflictingPackages.nixosConfigurations;
    packageIndexDoesNotForce =
      (builtins.head (
        builtins.filter (entry: entry.attrPath == "lab.node.broken") noForceIndex.packageIndex.packages
      )).description == "Broken test package";
    nestedClusterOptions =
      extensionView.shared.deep.first == [ "cluster-first" ]
      && extensionView.shared.deep.second == "configured-cluster";
    nestedNodeOptions =
      extensionView.nodes.this.shared.deep.first.name == "node-first"
      && extensionView.nodes.this.shared.deep.second == "configured-node";
    nestedServiceOptions =
      extensionView.services.demo.shared.deep.first == "service-first"
      && extensionView.services.demo.shared.deep.second == "configured-service";
    duplicateExtensionOption = failed (optionDeclarations duplicateOptionModules).shared.value;
    duplicateIdenticalExtensionOption = failed (optionDeclarations [
      { extensions.nodes.options.value = lib.mkOption { type = lib.types.str; default = "same"; }; }
      { extensions.nodes.options.value = lib.mkOption { type = lib.types.str; default = "same"; }; }
    ]).value;
    duplicateClusterExtensionOption = failed (optionDeclarationsIn [ "cluster" "options" "value" ] [
      { extensions.cluster.options.value = lib.mkOption { type = lib.types.str; default = "a"; }; }
      { extensions.cluster.options.value = lib.mkOption { type = lib.types.str; default = "b"; }; }
    ]);
    duplicateServiceExtensionOption = failed (optionDeclarationsIn [ "clusterServices" "demo" "options" "value" ] [
      { extensions.clusterServices.demo.options.value = lib.mkOption { type = lib.types.str; default = "a"; }; }
      { extensions.clusterServices.demo.options.value = lib.mkOption { type = lib.types.str; default = "b"; }; }
    ]);
    optionNamespaceConflict = failed (optionDeclarations optionNamespaceModules).shared.value;
    optionNamespaceConflictReversed = failed (optionDeclarations (lib.reverseList optionNamespaceModules)).shared.value;
    extensionOptionPriority =
      ((optionDeclarations [
        { extensions.nodes.options.shared.value = lib.mkDefault (lib.mkOption { type = lib.types.str; default = "default"; }); }
        { extensions.nodes.options.shared.value = lib.mkOption { type = lib.types.str; default = "override"; }; }
      ]).shared.value.default) == "override";

    # ── node tags, labels and node option filters ──
    tagsMergedAsSet = taggedView.machines.web.tags == [ "prod" "web" ];
    tagsAnySingle = filterNames (filters.tagsAny "prod") == [ "db" "guest" "web" ];
    tagsAnyListOne = filterNames (filters.tagsAny [ "prod" ]) == [ "db" "guest" "web" ];
    tagsAnyListMulti = filterNames (filters.tagsAny [ "prod" "staging" ]) == [ "db" "guest" "stage" "web" ];
    tagsAnySingleTag = filterNames (filters.tagsAny "staging") == [ "stage" ];
    tagsAllSingle = filterNames (filters.tagsAll "prod") == [ "db" "guest" "web" ];
    tagsAllList = filterNames (filters.tagsAll [ "prod" "db" ]) == [ "db" ];
    tagsAllListNoMatch = filterNames (filters.tagsAll [ "prod" "staging" ]) == [ ];
    tagsAnyEmpty = failed (filters.tagsAny [ ] "lab" taggedCluster);
    tagsAllEmpty = failed (filters.tagsAll [ ] "lab" taggedCluster);
    tagsAnyWrongType = failed (filters.tagsAny 5 "lab" taggedCluster);
    labelsAllSingle = filterNames (filters.labelsAll { tier = "edge"; }) == [ "guest" "web" ];
    labelsAllMultiple = filterNames (filters.labelsAll { tier = "core"; zone = "eu-west-1a"; }) == [ "db" ];
    labelsAllPartialMatch = filterNames (filters.labelsAll { tier = "edge"; zone = "eu-west-1a"; }) == [ ];
    labelsAnyMultiple = filterNames (filters.labelsAny { tier = "edge"; zone = "eu-west-1a"; }) == [ "db" "guest" "web" ];
    labelsAnyNoMatch = filterNames (filters.labelsAny { tier = "nowhere"; }) == [ ];
    labelsAnyEmpty = failed (filters.labelsAny { } "lab" taggedCluster);
    labelsAllWrongType = failed (filters.labelsAll "tier" "lab" taggedCluster);
    hasLabelFilter = filterNames (filters.hasLabel "zone") == [ "db" ];
    hasLabelFilterMissing = filterNames (filters.hasLabel "missing") == [ ];
    # A list of filters is a union without duplicates, first mention wins.
    filterUnionDeduplicated =
      map (path: lib.last (lib.splitString "." path)) (filters.filtersToPaths [ filters.clusterVms filters.clusterNodes ] "lab" taggedCluster)
      == [ "guest" "db" "stage" "web" ];
    nodeOptionCoreFilter = filterNames (filters.nodeOption [ "system" ] "x86_64-linux") == [ "db" "guest" "stage" "web" ];
    nodeOptionExtensionFilter = filterNames (filters.nodeOption [ "priority" ] 10) == [ "db" ];
    nodeOptionMissingPath = failed (filters.nodeOption [ "missing" ] 1 "lab" taggedCluster);
    taggedServiceSelection =
      builtins.attrNames taggedView.machines.web.services == [ "demo" ]
      && builtins.attrNames taggedView.vms.guest.services == [ "demo" ]
      && taggedView.machines.stage.services == { };
    taggedServiceResolution =
      let
        view = taggedCluster.nixosConfigurations.lab-web.config.clusterConfig.clusters.this.services.demo;
        names = selected: builtins.sort builtins.lessThan (map (node: node.name) selected);
      in
      names view.selectors == [ "db" "guest" "web" ]
      && names view.roles.primary == [ "db" ];
    tagsInClusterView =
      taggedCluster.nixosConfigurations.lab-web.config.clusterConfig.clusters.this.nodes.this.tags == [ "prod" "web" ]
      && taggedCluster.nixosConfigurations.lab-guest.config.clusterConfig.clusters.this.nodes.this.tags == [ "prod" "web" ];
    labelsInClusterView =
      taggedCluster.nixosConfigurations.lab-db.config.clusterConfig.clusters.this.nodes.this.labels == {
        tier = "core";
        zone = "eu-west-1a";
      };
    invalidTag = failed badTagCluster.nixosConfigurations;
    invalidLabelKey = failed badLabelKeyCluster.nixosConfigurations;
    invalidLabelValue = failed badLabelValueCluster.nixosConfigurations;

    # ── evaluated machine option filters ──
    machineOptionSelection =
      builtins.attrNames machineOptionView.machines.second.services == [ "machineOnly" ]
      && machineOptionView.machines.first.services == { };
    machineOptionMissingPath = failed (filters.machineOption [ "missing" ] 1 "lab" machineOptionCluster);
    machineOptionBeforeEvaluation = failed (
      filters.machineOption [ "networking" "hostName" ] "second" "lab" {
        domain.clusters.lab.machines.first = node;
      }
    );

    # ── address providers ──
    addressResolution =
      addressClusterView.network.addresses.ipv4.clusterVip.provider == "known"
      && addressClusterView.network.addresses.ipv4.clusterVip.input == null
      && addressClusterView.network.addresses.ipv4.clusterVip.network == "lan"
      && addressClusterView.network.addresses.ipv4.clusterVip.prefixLength == 24
      && !(addressClusterView.network.addresses.ipv4 ? kubeapi)
      && addressNodeView.network.addresses.ipv4.kubeapi.provider == "interface"
      && addressNodeView.network.addresses.ipv4.kubeapi.input == "eth1"
      && addressNodeView.network.addresses.ipv4.kubeapi.tags == [ "kube-api" ]
      && addressNodeView.network.addresses.ipv4.kubeapi.intents.visibility == "cluster"
      && addressNodeView.network.addresses.ipv4.podman.address == "10.0.0.20"
      && addressNodeView.network.addresses.ipv4.primary.provider == "match"
      && addressNodeView.network.addresses.ipv4.reserved.provider == "known"
      && addressNodeView.network.addresses.ipv4.reserved.input == null
      && addressNodeView.network.addresses.ipv4.inferred.address == "10.0.0.7"
      && addressNodeView.network.addresses.ipv4.management.provider == "known"
      && addressNodeView.network.addresses.ipv4.management.network == null
      && addressNodeView.network.addresses.ipv4.management.prefixLength == null
      && addressClusterConfig.clusters.lab.vms.vm.network.addresses.ipv4.vmApi.provider == "interface"
      && addressClusterConfig.clusters.lab.vms.vm.network.addresses.ipv4.vmApi.input == "eth2"
      && addressClusterConfig.clusters.lab.vms.vm.network.addresses.ipv4.vmApi.address == "10.0.0.30"
      && addressClusterView.network.networks.lan.type == "subnet"
      && addressClusterView.network.networks.lan.members == [ "node" "vm" ]
      && addressClusterView.network.networks.lan.addresses.cluster.clusterVip.address == "10.0.0.100"
      && addressClusterView.network.networks.lan.addresses.nodes.node.main.address == "10.0.0.200";
    addressViewsDeclarationFree =
      builtins.attrNames addressClusterView.network == [ "addresses" "endpoints" "nameProviders" "names" "networks" ]
      && builtins.attrNames addressNodeView.network == [ "addresses" "endpoints" "nameProviders" "names" ]
      && builtins.attrNames addressClusterConfig.clusters.lab.vms.vm.network == [ "addresses" "endpoints" "nameProviders" "names" ]
      && !(addressClusterView.network ? interface)
      && !(addressNodeView.network ? interface);
    addressWrites =
      (builtins.head addressConfig.networking.interfaces.eth1.ipv4.addresses).address == "10.0.0.5"
      && addressConfig.networking.bridges.br0.interfaces == [ "eth0" ]
      && (builtins.head addressConfig.networking.interfaces.br0.ipv4.addresses).address == "10.0.0.20"
      && addressConfig.systemd.network.networks.uplink.matchConfig.MACAddress == "52:54:00:12:34:56"
      && addressConfig.systemd.network.networks.uplink.addresses == [
        { Address = "10.0.0.6/24"; }
      ]
      && (builtins.head addressVmConfig.networking.interfaces.eth2.ipv4.addresses).address == "10.0.0.30";
    cidrInference =
      cidrView.ipv4.within20.address == "10.0.5.7"
      && cidrView.ipv6.v6.address == "fd00:5678::1"
      && cidrView.ipv4.zeroIndex.address == "10.0.5.7"
      && cidrView.ipv4.prefix32.address == "10.0.5.7"
      && cidrView.ipv6.prefix127.address == "fd00:1234::5";
    cidrMultiple = failedAddress cidrMultipleCluster;
    cidrDhcpOnly = failedAddress dhcpCluster;
    standaloneInference =
      let
        address = standaloneInferenceView.ipv4.primary;
      in
      address.provider == "inference"
      && address.input == "eth0"
      && address.network == null
      && address.address == "10.0.0.7"
      && address.prefixLength == 24
      && address.tags == [ "inferred" ];
    standaloneInferenceNoCidr =
      let
        address = standaloneInferenceNoCidrView.ipv4.indexed;
      in
      address.network == null
      && address.address == "10.1.0.1"
      && address.prefixLength == 20;
    standaloneInferenceFamilyMismatch = failedAddress standaloneInferenceFamilyMismatchCluster;
    networkInferenceCidrRejected = failedAddress networkInferenceCidrCluster;
    inferenceAddressFieldRejected = failedAddress inferenceAddressFieldCluster;
    standaloneProviders =
      let
        config = standaloneProviderCluster.nixosConfigurations.lab-node.config;
        view = config.clusterConfig.clusters.this.machines.this.network.addresses;
      in
      view.ipv4.known.provider == "known"
      && view.ipv4.known.network == null
      && view.ipv4.iface.provider == "interface"
      && view.ipv4.iface.network == null
      && view.ipv4.iface.prefixLength == 24
      && view.ipv4.matched.provider == "match"
      && view.ipv4.matched.network == null
      && view.ipv4.bridged.provider == "bridge"
      && view.ipv4.bridged.network == null
      && (builtins.head config.networking.interfaces.eth0.ipv4.addresses).address == "10.60.0.10"
      && config.networking.bridges.br0.interfaces == [ "eth1" ]
      && (builtins.head config.systemd.network.networks.uplink.addresses).Address == "10.60.0.11/24";
    duplicateAddress = failedAddress duplicateAddressCluster;
    strictAddressResolution = failedAddress strictResolveCluster;
    providerModulesOnlyDeclared =
      providerModuleCluster.nixosConfigurations.lab-first.config.environment.etc ? "demo-eth0"
      && !(providerModuleCluster.nixosConfigurations.lab-second.config.environment.etc ? "demo-eth0");
    providerPackageOutput =
      providerPackageCluster.packages.x86_64-linux.lab.demo ? check
      && builtins.any (
        entry: entry.attrPath == "lab.demo.check" && entry.kind == "addressProvider"
      ) providerPackageCluster.packageIndex.packages;
    addressTypeRegistry =
      addressCluster.extensions.addressTypes ? ipv4
      && addressCluster.extensions.addressTypes ? ipv6
      && !(addressCluster.extensions.addressTypes ? ip)
      && addressCluster.extensions.addressTypes.ipv4.resolvedOptions ? address
      && addressCluster.extensions.addressTypes.ipv6.resolvedOptions ? prefixLength;
    unregisteredAddressType = failed unregisteredTypeCluster.nixosConfigurations;
    deploymentTargetSelectors =
      lib.hasInfix "10.20.0.10" selectorTargetCluster.packages.x86_64-linux.lab.node.deploy.text
      && lib.hasInfix "10.20.0.11" selectorTargetCluster.packages.x86_64-linux.lab.tagged.deploy.text;
    deploymentTargetNull = failed selectorTargetCluster.packages.x86_64-linux.lab.disabled.deploy;
    deploymentTargetSentinelRejected = failed selectorTargetSentinel.packages.x86_64-linux.lab.node.deploy;
    deploymentTargetClusterAddressRejected = failed selectorTargetClusterAddress.packages.x86_64-linux.lab.node.deploy;
    deploymentTargetAmbiguousRejected = failed selectorTargetAmbiguous.packages.x86_64-linux.lab.node.deploy;
    bridgeInputMerge =
      bridgeMergeCluster.nixosConfigurations.lab-node.config.networking.bridges.br0.interfaces == [ "eth0" ]
      && (builtins.head bridgeMergeCluster.nixosConfigurations.lab-node.config.networking.interfaces.br0.ipv4.addresses).address
      == "10.30.4.10"
      && (builtins.head bridgeMergeCluster.nixosConfigurations.lab-node.config.networking.interfaces.br0.ipv6.addresses).address
      == "fd00:30::10"
      && bridgeMergeCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.nodes.node.network.addresses.ipv4.a4.prefixLength
      == 24
      && bridgeMergeCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.nodes.node.network.addresses.ipv6.a6.prefixLength
      == 64;
    standalonePrefixRequired = failedAddress standalonePrefixFailureCluster;
    networkLinkedFieldRejected = failedAddress networkLinkedFailureCluster;
    dualStackEndpoint =
      let
        clusterView = dualStackEndpointCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab;
        api = clusterView.network.endpoints.demo.ip.api;
        api4 = clusterView.network.endpoints.demo.ip.api4;
        target = builtins.head api.targets;
        target4 = builtins.head api4.targets;
        bind = api.servingNodes.node.bind;
        nameEntry = clusterView.network.names.dns."demo.lab.example.com";
      in
      target.addresses.ipv4.address == "10.50.0.10"
      && target.addresses.ipv6.address == "fd00:50::10"
      && bind.mode == "address"
      && bind.ipv4.address == "10.50.0.10"
      && bind.ipv6.address == "fd00:50::10"
      && api.intents.visibility == "cluster"
      && builtins.length nameEntry.addresses == 2
      && target4.addresses.ipv4.address == "10.50.0.10"
      && target4.addresses.ipv6 == null
      && api4.servingNodes.node.bind.ipv4.address == "10.50.0.10"
      && api4.servingNodes.node.bind.ipv6 == null
      && api4.ipFamily == "ipv4";
    dualStackAmbiguousRejected = failed dualStackAmbiguousCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints;
    networkTypeFrameworkTags =
      let
        net = customNetworkTypeTagsCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.networks.x;
      in
      net.type == "dummy" && net.id == "x" && net.tags == [ "custom" ];
    networkTypeTagsReserved = failed badNetworkTypeTagsCluster.nixosConfigurations;
    providerValidateDeclarationHook = failedAddress providerValidateHookCluster;
    phase3Basics =
      phase3Endpoint.service == "demo"
      && phase3Endpoint.type == "ip"
      && phase3Endpoint.name == "api"
      && phase3Endpoint.required
      && phase3Endpoint.servingRoles == [ "server" ]
      && builtins.attrNames phase3Endpoint.servingNodes == [ "node" ]
      && phase3Endpoint.servingNodes.node.bind.mode == "address"
      && phase3Endpoint.servingNodes.node.bind.ipv4.address == "10.0.0.10"
      && phase3Endpoint.servingNodes.node.bind.ipv6 == null
      && phase3Endpoint.intents.visibility == "cluster"
      && builtins.length phase3Endpoint.targets == 1
      && (builtins.head phase3Endpoint.targets).node == "node"
      && (builtins.head phase3Endpoint.targets).addresses.ipv4.address == "10.0.0.10"
      && (builtins.head phase3Endpoint.targets).addresses.ipv6 == null
      && (builtins.head phase3Endpoint.targets).name == "api.demo.lab.example.com"
      && (builtins.head phase3Endpoint.targets).port == 8443
      && phase3Endpoint.names.dns."api.demo.lab.example.com".canonical
      && phase3Endpoint.names.dns."api.demo.lab.example.com".managed
      && phase3Endpoint.names.dns."api-alias.example.com".aliasOf == "api.demo.lab.example.com"
      && phase3ServiceEndpoint.name == "api"
      && phase3ClusterView.network.endpoints.demo.hostname.db.targets == [
        {
          hostname = "db.example.com";
          port = 5432;
        }
      ]
      && phase3ClusterView.network.endpoints.demo.hostname.db.servingNodes.node.bind.mode == "any"
      && phase3ClusterView.network.endpoints.demo.hostname.db.servingNodes.node.bind.ipv4.address == "0.0.0.0"
      && phase3ClusterView.network.endpoints.demo.hostname.db.servingNodes.node.bind.ipv6.address == "::"
      && phase3ClusterView.network.endpoints.demo.hostname.db.names.dns."db.example.com".managed == false
      && !(phase3ClusterView.network.endpoints.demo.unix ? admin);
    phase3Roles =
      builtins.attrNames phase3RoleEndpoint.servingNodes == [ "cp1" ]
      && builtins.length phase3RoleEndpoint.targets == 1
      && (builtins.head phase3RoleEndpoint.targets).node == "cp1"
      && (builtins.head phase3RoleEndpoint.targets).addresses.ipv4.address == "10.0.1.11";
    phase3ClusterAddress =
      builtins.attrNames phase3ClusterAddressEndpoint.servingNodes == [ "node" ]
      && phase3ClusterAddressEndpoint.servingNodes.node.bind.mode == "any"
      && phase3ClusterAddressEndpoint.servingNodes.node.bind.ipv4.address == "0.0.0.0"
      && phase3ClusterAddressEndpoint.servingNodes.node.bind.ipv6.address == "::"
      && (builtins.head phase3ClusterAddressEndpoint.targets).addresses.ipv4.address == "10.0.2.100"
      && !((builtins.head phase3ClusterAddressEndpoint.targets) ? node);
    phase3Extension =
      phase3ExtensionEndpoint.service == "extdemo"
      && phase3ExtensionEndpoint.type == "metrics"
      && phase3ExtensionEndpoint.intents.visibility == "site"
      && phase3ExtensionEndpoint.servingNodes.node.custom
      && phase3ExtensionEndpoint.targets == [
        {
          node = "node";
          path = "/metrics";
          format = "prometheus";
        }
      ]
      && phase3ExtensionEndpoint.names == { };
    phase3Dependencies =
      phase3DependencyView.requires.database.source == {
        service = "producer";
        type = "ip";
        endpoint = "db";
      }
      && phase3DependencyView.requires.database.endpoint.name == "db"
      && (builtins.head phase3DependencyView.requires.database.targets).addresses.ipv4.address == "10.0.3.10"
      && phase3DependencyView.wants.cache.source.external.name == "cache.example.com"
      && phase3DependencyView.wants.cache.source.external.port == 6379
      && phase3DependencyView.wants.cache.endpoint == null
      && phase3DependencyView.wants.cache.targets == [
        {
          hostname = "cache.example.com";
          port = 6379;
        }
      ];
    phase3Failures =
      failed phase3RequiredMissingCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3UnknownRoleCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3UnselectedRoleCluster.nixosConfigurations.lab-cp1.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3InvalidLocalBindCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3NoServingCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3MissingHostnameCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.endpoints
      && failed phase3MissingProducerCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.services.consumer.endpoints;
    phase3WantsMissing = phase3WantsMissingView.wants.cache == null;
    phase3LocalBind =
      phase3LocalBindEndpoint.servingNodes.node.bind.mode == "address"
      && phase3LocalBindEndpoint.servingNodes.node.bind.ipv4.address == "127.0.0.1"
      && phase3LocalBindEndpoint.servingNodes.node.bind.ipv6 == null
      && phase3ClusterView.network.names ? dns;
    phase3LoopbackBind =
      phase3LoopbackBindEndpoint.servingNodes.node.bind.mode == "loopback"
      && phase3LoopbackBindEndpoint.servingNodes.node.bind.ipv4.address == "127.0.0.1"
      && phase3LoopbackBindEndpoint.servingNodes.node.bind.ipv6.address == "::1";
    phase4Names =
      let
        api = phase4Names.dns."api.demo.lab.example.com";
        alias = phase4Names.dns."api-alias.example.com";
        db = phase4Names.dns."db.example.com";
      in
      api.canonical
      && api.managed
      && api.visibility == "cluster"
      && builtins.length api.addresses == 1
      && (builtins.head api.addresses).address == "10.0.5.10"
      && (builtins.head api.addresses).addressType == "ipv4"
      && builtins.length api.endpoints == 1
      && (builtins.head api.endpoints).service == "demo"
      && (builtins.head api.endpoints).type == "ip"
      && (builtins.head api.endpoints).name == "api"
      && alias.canonical == false
      && alias.aliasOf == "api.demo.lab.example.com"
      && alias.managed
      && db.managed == false
      && db.addresses == [ ]
      && builtins.length db.endpoints == 1
      && (builtins.head db.endpoints).name == "db";
    phase4Provider =
      builtins.attrNames phase4ProviderView.names == [ "dns" ]
      && phase4ProviderView.names.dns ? "api.demo.lab.example.com"
      && phase4ProviderView.names.dns ? "api-alias.example.com"
      && !(phase4ProviderView.names.dns ? "db.example.com")
      && phase4ProviderView.service.name == "hosts"
      && phase4ProviderView.service.includeNodeNames
      && builtins.length phase4ProviderView.service.selectors == 1;
    phase4Failures =
      failed phase4NonBooleanProviderCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.nameProviders.hosts.names
      && failed phase4ConflictCluster.nixosConfigurations.lab-node.config.clusterConfig.clusters.lab.network.names;
    phase4DeepForce = (builtins.tryEval (builtins.deepSeq phase4Names true)).success;
    phase4ExtensionName =
      phase4ExtensionName.label == "ok"
      && phase4ExtensionName.managed
      && phase4ExtensionName.visibility == "cluster"
      && phase4ExtensionName.addresses == [ ]
      && builtins.length phase4ExtensionName.endpoints == 1
      && (builtins.head phase4ExtensionName.endpoints).type == "custom"
      && !(phase4ExtensionNameCluster.domain.clusters.lab.machines.node.network.name ? custom);
    phase5Names =
      let
        nodeName = phase5Names.dns."node.lab.example.com";
        nodeAlias = phase5Names.dns."node-alias.example.com";
        api = phase5Names.dns."api.demo.lab.example.com";
      in
      nodeName.cluster == "lab"
      && nodeName.canonical
      && nodeName.managed
      && nodeName.visibility == "cluster"
      && nodeName.nodes == [ "node" ]
      && nodeName.endpoints == [ ]
      && builtins.length nodeName.addresses == 2
      && (builtins.head nodeName.addresses).address == "10.0.10.10"
      && (builtins.head nodeName.addresses).addressType == "ipv4"
      && (builtins.elemAt nodeName.addresses 1).address == "10.0.10.11"
      && nodeAlias.cluster == "lab"
      && nodeAlias.canonical == false
      && nodeAlias.aliasOf == "node.lab.example.com"
      && nodeAlias.nodes == [ "node" ]
      && builtins.length nodeAlias.addresses == 2
      && api.cluster == "lab"
      && api.nodes == [ ]
      && builtins.length api.endpoints == 1;
    phase5Provider =
      builtins.attrNames phase5ProviderView.names == [ "dns" ]
      && phase5ProviderView.names.dns ? "node.lab.example.com"
      && phase5ProviderView.names.dns ? "node-alias.example.com"
      && phase5ProviderView.names.dns ? "api.demo.lab.example.com"
      && phase5ProviderView.names.dns ? "api-alias.example.com"
      && !(phase5ProviderView.names.dns ? "db.example.com")
      && phase5ProviderView.service.name == "dns";
    phase5ProviderParity = lib.all (
      name: lib.hasInfix " ${name}" phase5Hosts
    ) (builtins.attrNames phase5ProviderView.names.dns);
    phase5Hosts =
      lib.hasInfix "10.0.10.10 node.lab.example.com" phase5Hosts
      && lib.hasInfix "10.0.10.11 node.lab.example.com" phase5Hosts
      && lib.hasInfix "10.0.10.10 node-alias.example.com" phase5Hosts
      && lib.hasInfix "10.0.10.10 api.demo.lab.example.com" phase5Hosts
      && lib.hasInfix "10.0.10.10 api-alias.example.com" phase5Hosts
      && lib.hasInfix "192.0.2.10 existing.example.com" phase5Hosts
      && lib.hasInfix "192.0.2.50 custom.example.com" phase5Hosts
      && lib.hasInfix "192.0.2.50 custom-alias.example.com" phase5Hosts
      && !(lib.hasInfix "127.0.0.1" phase5Hosts)
      && !(lib.hasInfix "db.example.com" phase5Hosts);
    phase5NoNodeNames =
      builtins.length phase5NoNodeNamesView.network.names.dns."node.lab.example.com".addresses == 1
      && phase5NoNodeNamesView.network.names.dns."node.lab.example.com".managed == false
      && (builtins.head phase5NoNodeNamesView.network.names.dns."node.lab.example.com".addresses).address
      == "10.0.11.10"
      && !(phase5NoNodeNamesView.network.nameProviders.dns.names.dns ? "node.lab.example.com")
      && lib.hasInfix "10.0.11.10 api.demo.lab.example.com" phase5NoNodeNamesHosts
      && !(lib.hasInfix "node.lab.example.com" phase5NoNodeNamesHosts);
    phase2Aliases =
      phase2ClusterView.network.addresses.ipv4.clusterAlias.provider == "reference"
      && phase2ClusterView.network.addresses.ipv4.clusterAlias.input == "clusterTarget"
      && phase2ClusterView.network.addresses.ipv4.clusterAlias.tags == [ "cluster-alias" ]
      && phase2ClusterView.network.addresses.ipv4.clusterAlias.intents.visibility == "site"
      && phase2ClusterView.network.addresses.ipv4.clusterAlias.address == "10.0.1.10"
      && phase2NodeView.ipv4.public.provider == "reference"
      && phase2NodeView.ipv4.public.input == "primary"
      && phase2NodeView.ipv4.public.tags == [ "public-alias" ]
      && phase2NodeView.ipv4.public.intents.visibility == "public"
      && phase2NodeView.ipv4.public.address == "10.0.1.5";
    phase2NodeAddress =
      phase2ClusterView.network.addresses.ipv4.promoted.provider == "nodeAddress"
      && phase2ClusterView.network.addresses.ipv4.promoted.input == "cp1"
      && phase2ClusterView.network.addresses.ipv4.promoted.tags == [ "promoted" ]
      && phase2ClusterView.network.addresses.ipv4.promoted.intents.visibility == "cluster"
      && phase2ClusterView.network.addresses.ipv4.promoted.address == "10.0.1.5"
      && phase2ClusterView.network.addresses.ipv4.vmPromoted.provider == "nodeAddress"
      && phase2ClusterView.network.addresses.ipv4.vmPromoted.input == "vm"
      && phase2ClusterView.network.addresses.ipv4.vmPromoted.address == "10.0.1.30";
    phase2Keepalived =
      phase2ClusterView.network.addresses.ipv4.vip.provider == "keepalived"
      && phase2ClusterView.network.addresses.ipv4.vip.input == "api"
      && phase2ClusterView.network.addresses.ipv4.vip.tags == [ "vip" ]
      && phase2ClusterView.network.addresses.ipv4.vip.address == "10.0.1.100"
      && phase2KeepalivedConfig.enable
      && !phase2KeepalivedConfig.openFirewall
      && lib.hasInfix "-p vrrp" phase2FirewallConfig.extraCommands
      && lib.hasInfix "-p ah" phase2FirewallConfig.extraCommands
      && lib.hasInfix "-p vrrp" phase2FirewallConfig.extraStopCommands
      && lib.hasInfix "-p ah" phase2FirewallConfig.extraStopCommands
      && lib.hasInfix "|| true" phase2FirewallConfig.extraStopCommands
      && phase2KeepalivedConfig.vrrpInstances.api.interface == "eth0"
      && phase2KeepalivedConfig.vrrpInstances.api.priority == 200
      && phase2KeepalivedConfig.vrrpInstances.api.virtualRouterId == 1
      && phase2KeepalivedConfig.vrrpInstances.api.trackInterfaces == [ "eth0" ]
      && phase2KeepalivedConfig.vrrpInstances.api.noPreempt == false
      && builtins.length phase2KeepalivedConfig.vrrpInstances.api.virtualIps == 1
      && (builtins.head phase2KeepalivedConfig.vrrpInstances.api.virtualIps).addr == "10.0.1.100/24"
      && lib.hasInfix "advert_int 2" phase2KeepalivedConfig.vrrpInstances.api.extraConfig
      && lib.hasInfix "auth_pass secret" phase2KeepalivedConfig.vrrpInstances.api.extraConfig
      && phase2Cluster.nixosConfigurations.lab-cp2.config.services.keepalived.vrrpInstances.api.priority == 255
      && phase2Cluster.nixosConfigurations.lab-cp2.config.services.keepalived.vrrpInstances.api.virtualRouterId == 1
      && !phase2Cluster.nixosConfigurations.lab-plain.config.services.keepalived.enable;
    phase2AliasMissing = failedAddress phase2MissingAliasCluster;
    phase2AliasChain = failedAddress phase2AliasChainCluster;
    phase2NodeAddressMissing = failedClusterAddress phase2MissingNodeAddressCluster "cp1";
    phase2NodeAddressMissingNode = failedClusterAddress phase2MissingNodeTargetCluster "node";
    phase2AmbiguousAlias = failedAddress phase2AmbiguousAliasCluster;
    phase2KeepalivedNoParticipants = failedClusterAddress phase2KeepalivedNoParticipantsCluster "node";
    phase2KeepalivedNoCluster = failedNodeKeepalived phase2KeepalivedNoClusterCluster "node";
    phase2PriorityCollision = failedNodeKeepalived phase2PriorityCollisionCluster "cp1";
    phase2VridCollision = failedClusterAddress phase2VridCollisionCluster "cp1";
    phase2ExternalAlias =
      externalAliasView.ipv4.alias.provider == "externalReference"
      && externalAliasView.ipv4.alias.input == "primary"
      && externalAliasView.ipv4.alias.tags == [ "external-alias" ]
      && externalAliasView.ipv4.alias.address == "10.0.1.5";
    phase2InvalidNullProvider = failedAddress invalidNullProviderCluster;
    networkHelpers =
      (clusterLib.network.ip.payload {
        address = "10.0.0.7";
        prefixLength = 24;
      }).address
      == "10.0.0.7"
      && (clusterLib.network.ip.nixosInterfaceAddresses {
        first = {
          addressType = "ipv4";
          address = "10.0.0.7";
          prefixLength = 24;
        };
        second = {
          addressType = "ipv6";
          address = "fd00::7";
          prefixLength = 64;
        };
      }).ipv4.addresses
      == [
        {
          address = "10.0.0.7";
          prefixLength = 24;
        }
      ]
      && clusterLib.network.ip.networkdAddresses {
        first = {
          addressType = "ipv4";
          address = "10.0.0.7";
          prefixLength = 24;
        };
        second = {
          addressType = "ipv6";
          address = "fd00::7";
          prefixLength = 64;
        };
      }
      == [
        { Address = "10.0.0.7/24"; }
        { Address = "fd00::7/64"; }
      ]
      && clusterLib.network.cidr.contains
        (clusterLib.network.cidr.parse "10.0.0.0/24")
        "ipv4"
        "10.0.0.7"
      && clusterLib.network.cidr.widthOf "ipv6" == 128
      && clusterLib.network.cidr.familyOfAddressType "ipv6" == "ipv6"
      && clusterLib.network.cidr.format {
        address = "10.0.0.7";
        prefixLength = 24;
      } == "10.0.0.7/24"
      && !(clusterLib.network.cidr.tryParse "not-a-cidr").success
      && (clusterLib.network.cidr.tryParseAddress {
        family = "ipv4";
        value = "10.0.0.7";
      }).success;

    # ── routes: hostRoutes escape hatch ──
    routeLiteral =
      routeCommands (routeHostCluster {
        default = {
          destination = "0.0.0.0/0";
          via = "192.0.2.1";
        };
      }) "node"
      == [ "  if ip route replace 0.0.0.0/0 via 192.0.2.1 proto 240; then" ];
    routeLinkScope =
      routeCommands (routeHostCluster {
        local = {
          destination = "10.60.0.0/16";
          via = { device = "eth1"; };
        };
      }) "node"
      == [ "  if ip route replace 10.60.0.0/16 dev eth1 proto 240; then" ];
    routeMultipath =
      routeCommands (routeHostCluster {
        storage = {
          destination = "10.70.0.0/16";
          nexthops = [ "192.0.2.1" "192.0.2.2" ];
        };
      }) "node"
      == [ "  if ip route replace 10.70.0.0/16 nexthop via 192.0.2.1 nexthop via 192.0.2.2 proto 240; then" ];
    routeMetricAndOptions =
      routeCommands (routeHostCluster {
        lab = {
          destination = "10.80.0.0/16";
          via = "192.0.2.1";
          metric = 100;
          options = {
            scope = "global";
            mtu = "1400";
          };
        };
      }) "node"
      == [ "  if ip route replace 10.80.0.0/16 via 192.0.2.1 mtu 1400 scope global metric 100 proto 240; then" ];
    routeIpv6 =
      routeCommands (routeHostCluster {
        v6 = {
          destination = "2001:db8::/32";
          via = "fd00::1";
        };
      }) "node"
      == [ "  if ip -6 route replace 2001:db8::/32 via fd00::1 proto 240; then" ];

    # ── routes: subnet-owned routes and gateways ──
    routeSubnetLiteral =
      routeCommands (routeSubnetCluster {
        routes.default = {
          destination = "0.0.0.0/0";
          gateway = "default";
        };
      }) "node"
      == [ "  if ip route replace 0.0.0.0/0 via 192.168.122.1 proto 240; then" ];
    routeSubnetNamed =
      routeCommands (routeSubnetCluster {
        knownAddresses.router = {
          address = "192.168.122.20";
          tags = [ "router" ];
        };
        routes.named = {
          destination = "10.50.0.0/16";
          gateway = "router";
        };
      }) "node"
      == [ "  if ip route replace 10.50.0.0/16 via 192.168.122.20 proto 240; then" ];
    routeSubnetTagged =
      routeCommands (routeSubnetCluster {
        knownAddresses.router = {
          address = "192.168.122.21";
          tags = [ "uplink-router" ];
        };
        routes.tagged = {
          destination = "10.50.0.0/16";
          gateway = "tagged";
        };
      }) "node"
      == [ "  if ip route replace 10.50.0.0/16 via 192.168.122.21 proto 240; then" ];
    routeSubnetMultipath =
      routeCommands (routeSubnetCluster {
        routes.storage = {
          destination = "10.70.0.0/16";
          nexthops = [ "default" "alt" ];
        };
      }) "node"
      == [ "  if ip route replace 10.70.0.0/16 nexthop via 192.168.122.1 nexthop via 192.168.122.2 proto 240; then" ];
    routeSubnetMetricAndOptions =
      routeCommands (routeSubnetCluster {
        routes.lab = {
          destination = "10.80.0.0/16";
          gateway = "default";
          metric = 100;
          options = {
            scope = "global";
            mtu = "1400";
          };
        };
      }) "node"
      == [ "  if ip route replace 10.80.0.0/16 via 192.168.122.1 mtu 1400 scope global metric 100 proto 240; then" ];
    routeNetworkDestination =
      routeCommands
        (routeSubnetCluster {
          networks.storage = {
            addressType = "ipv4";
            cidr = "10.50.0.0/16";
            tags = [ "storage" ];
          };
          networks.backup = {
            addressType = "ipv4";
            cidr = "10.51.0.0/16";
            tags = [ "storage" ];
          };
          routes.storage = {
            destination = { network = { tags = [ "storage" ]; }; };
            gateway = "default";
          };
        })
        "node"
      == [
        "  if ip route replace 10.51.0.0/16 via 192.168.122.1 proto 240; then"
        "  if ip route replace 10.50.0.0/16 via 192.168.122.1 proto 240; then"
      ];
    routeMembershipDisable =
      let
        c = routeSubnetCluster {
          routes.default = {
            destination = "0.0.0.0/0";
            gateway = "default";
          };
          membershipOverrides.routes.default = null;
        };
      in
      routeScript c "node" == "";
    routeMembershipPatch =
      routeCommands (routeSubnetCluster {
        routes.default = {
          destination = "0.0.0.0/0";
          gateway = "default";
          metric = 100;
        };
        membershipOverrides.routes.default = { metric = 300; };
      }) "node"
      == [ "  if ip route replace 0.0.0.0/0 via 192.168.122.1 metric 300 proto 240; then" ];
    routeUnitStartsOnSwitch =
      let
        unit =
          (routeSubnetCluster {
            routes.default = {
              destination = "0.0.0.0/0";
              gateway = "default";
            };
          }).nixosConfigurations.lab-node.config.systemd.services.clusterconfig-routes;
      in
      builtins.elem "multi-user.target" unit.wantedBy
      && builtins.elem "network.target" unit.before
      && builtins.elem "network-pre.target" unit.after;

    routeRejectsBothGatewayAndNexthops = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "10.1.0.0/16";
        gateway = "default";
        nexthops = [ "alt" ];
      };
    }) "node";
    routeRejectsNeither = failedRoute (routeSubnetCluster {
      routes.bad = { destination = "10.1.0.0/16"; };
    }) "node";
    routeRejectsDuplicateDestination = failedRoute (routeSubnetCluster {
      routes.a = {
        destination = "10.1.0.0/16";
        gateway = "default";
      };
      routes.b = {
        destination = "10.1.0.0/16";
        gateway = "alt";
      };
    }) "node";
    routeAllowsDuplicateWithDistinctMetric =
      routeCommands (routeSubnetCluster {
        routes.a = {
          destination = "10.1.0.0/16";
          gateway = "default";
          metric = 100;
        };
        routes.b = {
          destination = "10.1.0.0/16";
          gateway = "alt";
          metric = 200;
        };
      }) "node"
      == [
        "  if ip route replace 10.1.0.0/16 via 192.168.122.1 metric 100 proto 240; then"
        "  if ip route replace 10.1.0.0/16 via 192.168.122.2 metric 200 proto 240; then"
      ];
    routeRejectsOwnSubnet = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "192.168.122.0/24";
        gateway = "default";
      };
    }) "node";
    routeAllowsOwnSubnetWhenIntentional =
      routeCommands (routeSubnetCluster {
        routes.ok = {
          destination = "192.168.122.0/24";
          gateway = "default";
          allowConnected = true;
        };
      }) "node"
      == [ "  if ip route replace 192.168.122.0/24 via 192.168.122.1 proto 240; then" ];
    routeRejectsReservedOption = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "10.2.0.0/16";
        gateway = "default";
        options.table = "100";
      };
    }) "node";
    routeRejectsUnknownOption = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "10.2.0.0/16";
        gateway = "default";
        options.nonsense = "1";
      };
    }) "node";
    routeRejectsUnknownNetwork = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = { network = "absent"; };
        gateway = "default";
      };
    }) "node";
    routeRejectsUnknownGateway = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "10.3.0.0/16";
        gateway = "missing";
      };
    }) "node";
    routeRejectsAmbiguousGatewayTag = failedRoute (routeSubnetCluster {
      knownAddresses.a = {
        address = "192.168.122.30";
        tags = [ "amb" ];
      };
      knownAddresses.b = {
        address = "192.168.122.31";
        tags = [ "amb" ];
      };
      routes.bad = {
        destination = "10.3.0.0/16";
        gateway = "tagged";
      };
    }) "node";
    routeRejectsGatewayOutsideSubnet = failedRoute (routeSubnetCluster {
      gateways.outside.ip = "10.9.9.1";
      routes.bad = {
        destination = "10.3.0.0/16";
        gateway = "outside";
      };
    }) "node";
    routeRejectsDestinationFamily = failedRoute (routeSubnetCluster {
      routes.bad = {
        destination = "::/0";
        gateway = "default";
      };
    }) "node";
    routeGatewayNotResolvedFails = failedRoute (routeSubnetCluster {
      gateways.selector.address = "missing-router";
      routes.bad = {
        destination = "10.3.0.0/16";
        gateway = "selector";
      };
    }) "node";

    # ── route security and realization ──
    routeRejectsShellMetacharacters = failedRoute (routeHostCluster {
      bad = {
        destination = "10.5.0.0/16";
        via = "192.0.2.1";
        options.scope = "global; touch /tmp/pwned";
      };
    }) "node";
    routeQuotesOptionValue =
      let
        script = routeScript (routeSubnetCluster {
          routes.ok = {
            destination = "10.5.0.0/16";
            gateway = "default";
            options.scope = "global";
          };
        }) "node";
      in
      lib.hasInfix "scope global" script;
    routeRejectsInjectedDevice = failedRoute (routeHostCluster {
      bad = {
        destination = "10.5.0.0/16";
        via = {
          ip = "192.0.2.1";
          device = "eth0; touch /tmp/pwned";
        };
      };
    }) "node";
    routeOwnershipProto =
      lib.hasInfix "proto 240" (routeScript (routeSubnetCluster {
        routes.default = {
          destination = "0.0.0.0/0";
          gateway = "default";
        };
      }) "node");
    routeScopedFlush =
      lib.hasInfix "ip route flush proto 240" (routeScript (routeSubnetCluster {
        routes.default = {
          destination = "0.0.0.0/0";
          gateway = "default";
        };
      }) "node");
    routeFailureIsolation =
      let
        script = routeScript (routeSubnetCluster {
          routes.a = {
            destination = "10.1.0.0/16";
            gateway = "default";
          };
          routes.b = {
            destination = "10.2.0.0/16";
            gateway = "alt";
          };
        }) "node";
      in
      !(lib.hasInfix "set -e" script)
      && lib.hasInfix "failed=1" script
      && lib.hasInfix "exit 1" script;
    routeReadinessGate =
      let
        script = routeScript (routeSubnetCluster {
          routes.default = {
            destination = "0.0.0.0/0";
            gateway = "default";
          };
        }) "node";
      in
      lib.hasInfix "wait_for_onlink" script
      && lib.hasInfix "\" via \"" script
      && lib.hasInfix "while [ \"$i\" -lt \"$tries\" ]" script;
    routeDeviceGate =
      let
        script = routeScript (routeHostCluster {
          offlink = {
            destination = "10.9.0.0/16";
            via = {
              ip = "203.0.113.9";
              device = "eth1";
            };
          };
        }) "node";
      in
      lib.hasInfix "wait_for_device eth1" script
      && !(lib.hasInfix "wait_for_onlink ipv4" script);
    routeIpField =
      routeCommands (routeHostCluster {
        offlink = {
          destination = "10.9.0.0/16";
          via = {
            ip = "203.0.113.9";
            device = "eth1";
          };
        };
      }) "node"
      == [ "  if ip route replace 10.9.0.0/16 dev eth1 via 203.0.113.9 onlink proto 240; then" ];
    routeIpFieldNoDevice =
      routeCommands (routeHostCluster {
        lab = {
          destination = "10.50.0.0/16";
          via = { ip = "192.0.2.1"; };
        };
      }) "node"
      == [ "  if ip route replace 10.50.0.0/16 via 192.0.2.1 proto 240; then" ];
    routeIpFieldIpv6 =
      routeCommands (routeHostCluster {
        lab = {
          destination = "fd00::/8";
          via = { ip = "fd00::1"; };
        };
      }) "node"
      == [ "  if ip -6 route replace fd00::/8 via fd00::1 proto 240; then" ];
    routeIpFieldRejectsPrefix = failedRoute (routeHostCluster {
      lab = {
        destination = "10.50.0.0/16";
        via = { ip = "203.0.113.0/24"; };
      };
    }) "node";
    routeIpFieldRejectsInvalid = failedRoute (routeHostCluster {
      lab = {
        destination = "10.50.0.0/16";
        via = { ip = "not-an-ip"; };
      };
    }) "node";
    routeIpFieldRejectsCluster = failedRoute (routeHostCluster {
      lab = {
        destination = "10.50.0.0/16";
        via = {
          ip = "203.0.113.9";
          cluster = "other";
        };
      };
    }) "node";
    routeIpFieldRejectsBoth = failedRoute (routeHostCluster {
      lab = {
        destination = "10.50.0.0/16";
        via = {
          ip = "203.0.113.9";
          address = "gw";
        };
      };
    }) "node";
    routeDefaultConflictsWithGateway =
      let
        messages = failedAssertions (routeClusterWithGateway {
          gateway = "192.168.122.1";
          routes.default = {
            destination = "0.0.0.0/0";
            gateway = "default";
          };
        }) "node";
      in
      builtins.any (message: lib.hasInfix "networking.defaultGateway" message) messages;
    routeDefaultConflictsWithGateway6 =
      let
        messages = failedAssertions (routeClusterWithGateway {
          gateway6 = "fd00::1";
          nodeHostRoutes.default = {
            destination = "::/0";
            via = { ip = "fd00::1"; };
          };
        }) "node";
      in
      builtins.any (message: lib.hasInfix "networking.defaultGateway6" message) messages;
    routeNonDefaultWithGatewayIsAllowed =
      let
        messages = failedAssertions (routeClusterWithGateway {
          gateway = "192.168.122.1";
          routes.lab = {
            destination = "10.50.0.0/16";
            gateway = "default";
          };
        }) "node";
      in
      !(builtins.any (message: lib.hasInfix "framework default route" message) messages);
    routeDefaultWithoutGatewayIsAllowed =
      let
        messages = failedAssertions (routeClusterWithGateway {
          routes.default = {
            destination = "0.0.0.0/0";
            gateway = "default";
          };
        }) "node";
      in
      !(builtins.any (message: lib.hasInfix "framework default route" message) messages);
  };
}
