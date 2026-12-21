{
  description = "A very basic flake"; # TODO:

  inputs = {

    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    disko = {
      url = "github:nix-community/disko/v1.13.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nixos-anywhere = {
      url = "github:nix-community/nixos-anywhere/1.13.0";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.disko.follows = "disko";
    };

    nixos-generators = {
      url = "github:nix-community/nixos-generators/1.8.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    home-manager = {
      url = "github:nix-community/home-manager/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    colmena = {
      url = "github:zhaofengli/colmena/v0.4.0";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    flake-utils.url = "github:numtide/flake-utils";

    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    microvm = {
      url = "github:microvm-nix/microvm.nix/main"; # TODO: use a tag after v0.5.0 whare the options are fixed.
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # kubernetes
    nix-kube-generators = {
      url = "github:farcaller/nix-kube-generators";
    };

    nixhelm = {
      url = "github:nix-community/nixhelm";
      inputs.nixpkgs.follows = "nixpkgs";
    };

  };

  outputs =
    {
      self,
      microvm,
      nixpkgs,
      nixos-anywhere,
      nixos-generators,
      nixhelm,
      nix-kube-generators,
      home-manager,
      colmena,
      flake-utils,
      ...
    }@inputs:

    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      lib = pkgs.lib;
    in
    {

      lib =
        (import "${self}/src" {
          flakeInputs = inputs;
        })
        // (import "${self}/src/lib.nix" { inherit lib nixpkgs flake-utils; });

      packages.${system} = {
        clusterConfig = import ./src/tooling {
          inherit pkgs lib;
        };
        clcli = self.packages.${system}.clusterConfig;
      };

      checks.x86_64-linux.evaluation =
        let
          tests = (import ./tests/eval.nix {
            clusterLib = self.lib;
            modules = self.clusterConfigModules;
            inherit lib pkgs;
          }).tests;
          failures = builtins.filter (name: !tests.${name}) (builtins.attrNames tests);
        in
        assert lib.assertMsg (failures == [ ]) "ClusterConfig evaluation tests failed: ${builtins.concatStringsSep ", " failures}";
        pkgs.runCommand "clusterconfig-evaluation-tests" { } "touch $out";

      clusterConfigModules = {

        # Built-in endpoint types. The endpoint registry is separate from address
        # types; each type owns its registration/declaration option trees and
        # resolver.
        endpointTypes = {
          default = {
            imports = [
              self.clusterConfigModules.endpointTypes.ip
              self.clusterConfigModules.endpointTypes.hostname
              self.clusterConfigModules.endpointTypes.unix
            ];
          };

          ip.imports = [ "${self}/src/modules/endpointTypes/ip.nix" ];
          hostname.imports = [ "${self}/src/modules/endpointTypes/hostname.nix" ];
          unix.imports = [ "${self}/src/modules/endpointTypes/unix.nix" ];
        };

        # Built-in name types. Name types own only the type-specific flat
        # fields of a resolved name entry.
        nameTypes = {
          default = {
            imports = [ self.clusterConfigModules.nameTypes.dns ];
          };

          dns.imports = [ "${self}/src/modules/nameTypes/dns.nix" ];
        };

        # Built-in address types. Providers reference these type names and the
        # resolved network view is generated from this registry.
        addressTypes = {
          default = {
            imports = [
              self.clusterConfigModules.addressTypes.ipv4
              self.clusterConfigModules.addressTypes.ipv6
            ];
          };

          ipv4.imports = [ "${self}/src/modules/addressTypes/ipv4.nix" ];
          ipv6.imports = [ "${self}/src/modules/addressTypes/ipv6.nix" ];
        };

        # Built-in network types. Network types own network declarations,
        # memberships, validation and network-specific routes/gateways.
        networkTypes = {
          default = {
            imports = [ self.clusterConfigModules.networkTypes.subnet ];
          };

          subnet.imports = [ "${self}/src/modules/networkTypes/subnet.nix" ];
        };

        # Built-in address providers. Import individual providers or replace
        # this bundle when a deployment needs a different provider catalogue.
        addressProviders = {
          default = {
            imports = [
              self.clusterConfigModules.addressTypes.default
              self.clusterConfigModules.networkTypes.default
              self.clusterConfigModules.addressProviders.interface
              self.clusterConfigModules.addressProviders.match
              self.clusterConfigModules.addressProviders.bridge
              self.clusterConfigModules.addressProviders.inference
              self.clusterConfigModules.addressProviders.known
              self.clusterConfigModules.addressProviders.reference
              self.clusterConfigModules.addressProviders.nodeAddress
              self.clusterConfigModules.addressProviders.keepalived
            ];
          };

          interface.imports = [ "${self}/src/modules/addressProviders/interface.nix" ];
          match.imports = [ "${self}/src/modules/addressProviders/match.nix" ];
          bridge.imports = [ "${self}/src/modules/addressProviders/bridge.nix" ];
          inference.imports = [ "${self}/src/modules/addressProviders/inference.nix" ];
          known.imports = [ "${self}/src/modules/addressProviders/known.nix" ];
          reference.imports = [ "${self}/src/modules/addressProviders/reference.nix" ];
          nodeAddress.imports = [ "${self}/src/modules/addressProviders/nodeAddress.nix" ];
          keepalived.imports = [ "${self}/src/modules/addressProviders/keepalived.nix" ];
        };

        # Imports a selection of useful deployment modules
        default = {
          imports = [
            self.clusterConfigModules.endpointTypes.default
            self.clusterConfigModules.nameTypes.default
            self.clusterConfigModules.addressProviders.default
            self.clusterConfigModules.home-manager
            self.clusterConfigModules.nixos-anywhere
            self.clusterConfigModules.colmena
            self.clusterConfigModules.vms
          ];
        };

        # definitions and scripts to generate tls certificates
        certificates = {
          imports = [ "${self}/src/modules/certificates/clusterModule.nix" ];
        };

        # Makes a colmena hive definition available under 'clusterConfig.colmena'.
        # Also adds an app definition for colmena that makes colmena available in your flake by running
        # 'nix run .#colmena [colmena-sub-cmd] -- [colmenaOptions]'
        colmena = {
          imports = [ "${self}/src/modules/colmena.nix" ];
        };

        # A module that populates the /etc/hosts file of each machine with selected machines in the cluster
        simple-dns = {
          imports = [ "${self}/src/services/dns/clusterModule.nix" ];
        };

        # Makes a list of 'homeManagerModules' available for the user configurations.
        # The home-manager modules in that list will be added to the user configuration.
        # Each home-manager module should set '_class = "homeManager";' to be evaluated by home-manager
        # since this commit https://github.com/nix-community/home-manager/commit/26e72d85e6fbda36bf2266f1447215501ec376fd
        home-manager = {
          imports = [ "${self}/src/modules/homeManager.nix" ];
        };

        kubernetes.imports = [ "${self}/src/services/kubernetes/kubernetesClusterModule.nix" ];

        secret-service.imports = [ "${self}/src/services/secret-service/clusterModule.nix" ];

        # Makes a deployment script available (currently) for each machine
        # under 'clusterConfig.packages.{system}.{machineName}.setup'.
        # The script remotely deploys the machines system (build from the machine nixosConfiguration) to
        # a running linux machine reachable under '...{machineConfig}.deployment.targetHost'.
        # The currently running system will be overwritten.
        nixos-anywhere = {
          imports = [ "${self}/src/modules/nixosAnywhere.nix" ];
        };

        # Vault is unfinished and archived under archive/unfinished/vault/.

        # First-class virtual machine definitions.
        vms.imports = [ "${self}/src/modules/vms/clusterModule.nix" ];
      };
    };
}
