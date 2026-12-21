{
  pkgs,
  lib,
  clusterlib,
  flakeInputs,
  ...
}:
let
  attrsets = lib.attrsets;
  strings = lib.strings;

  forEachAttrIn = clusterlib.forEachAttrIn;
  get = clusterlib.get;

  colmena = flakeInputs.colmena;
  nixos-generators = flakeInputs.nixos-generators;

  targetResolver = import ./network/deploymentTarget.nix { inherit lib; };

  targetHostOption = lib.mkOption {
    description = ''
      SSH target for deployment: null (disabled), a literal hostname/IP, or a
      node-scope address selector { address = "name"; } / { tags = [...]; }.
    '';
    type = lib.types.nullOr (
      lib.types.either lib.types.str (
        lib.types.submodule {
          options = {
            address = lib.mkOption {
              description = "Node address name to use as the deployment target.";
              type = lib.types.nullOr lib.types.str;
              default = null;
            };
            tags = lib.mkOption {
              description = "Tags selecting exactly one node address as the deployment target.";
              type = lib.types.nullOr (lib.types.listOf lib.types.str);
              default = null;
            };
          };
        }
      )
    );
    default = null;
  };

in

let
  colmenaOptions = (import "${colmena.outPath}/src/nix/hive/options.nix");

  # build a bootable iso image from a node configuration with nixos-generators
  bootImageNixosConfiguration =
    nodeConfig:
    let
      nixosConfig = nodeConfig.config;

      interfaces = forEachAttrIn nixosConfig.networking.interfaces (
        interfaceName: interfaceDefinition:
        attrsets.getAttrs [
          "useDHCP"
          "ipv4"
          "ipv6"
        ] interfaceDefinition
      );

      wireless = # filter old options that are deprecated or cause conflicts
        attrsets.filterAttrs (
          optionName: optionDefinition:
          !(builtins.elem optionName [
            "autoDetectInterfaces"
            "enable"
            "environmentFile"
            "userControlled"
          ])
        ) nixosConfig.networking.wireless;

      users =
        let
          # filter some users that get created by default
          filteredUsers = attrsets.filterAttrs (
            userName: userDefinition:
            !(
              (strings.hasPrefix "nix" userName)
              || (strings.hasPrefix "systemd" userName)
              || builtins.elem userName [
                "backup"
                "messagebus"
                "nobody"
                "node-exporter"
                # "root"
                "sshd"
              ]
            )
          ) nixosConfig.users.users;
        in
        # only apply basic configuration and ignore complex or custom options.
        # Force each copied field individually so fields the node does not set
        # (shell, home, description, ...) keep the ISO's own defaults instead of
        # falling back to the option defaults (shell = nologin, home = /var/empty).
        forEachAttrIn filteredUsers (
          userName: userConfig:
          lib.mapAttrs (_: lib.mkForce) (
            with userConfig;
            {
              inherit
                enable
                expires
                extraGroups
                group
                hashedPassword
                hashedPasswordFile
                initialHashedPassword
                initialPassword
                isNormalUser
                isSystemUser
                name
                openssh
                packages
                password
                subGidRanges
                uid
                ;
            }
          )
        );

      groups = # filter some groups that get created by default
        attrsets.filterAttrs (
          groupName: userDefinition:
          !(
            (strings.hasPrefix "nix" groupName)
            || (strings.hasPrefix "systemd" groupName)
            || builtins.elem groupName [
              "backup"
              "cdrom"
              "dialout"
              "disk"
              "floppy"
              "input"
              "keys"
              "kmem"
              "log"
              "messagebus"
              "node-exporter"
              "nogroup"
              # "root"
              "shadow"
              "sshd"
              "tape"
              "tty"
              "users"
              "wheel"
            ]
          )
        ) nixosConfig.users.groups;

    in
    {
      system = nodeConfig.system;
      modules = [

        "${flakeInputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"

        # overwrite iso root with node root to reuse passwords and ssh keys
        { users.users.root = users.root; }

        # useful settings to inherit from the node configuration
        ({ pkgs, ... }: {
          environment.systemPackages = [
            pkgs.jq # needed for disko formatting
          ];

          # copy some useful locale settings
          console.font = nixosConfig.console.font;
          console.keyMap = nixosConfig.console.keyMap;
          i18n.defaultLocale = nixosConfig.i18n.defaultLocale;
          time.timeZone = nixosConfig.time.timeZone;

          # copy all interfaces
          networking.interfaces = interfaces;
          # Routes are realized by a unit rather than through
          # `networking.interfaces`, so the unit is copied explicitly (D46).
          # Only the fields the unit needs are copied: the evaluated service
          # attrset is a partially-applied option set and cannot be reused
          # wholesale.
          systemd.services = lib.optionalAttrs (nixosConfig.systemd.services ? clusterconfig-routes) {
            clusterconfig-routes = {
              inherit (nixosConfig.systemd.services.clusterconfig-routes)
                description
                wantedBy
                after
                before
                unitConfig
                path
                script
                preStop
                ;
              serviceConfig = {
                inherit (nixosConfig.systemd.services.clusterconfig-routes.serviceConfig)
                  Type
                  RemainAfterExit
                  ;
              };
            };
          };
          # TODO: nameservers. The gateway is covered by routes; NAT and
          # resolvers remain out of scope (D49).
          networking.wireless = wireless;

          # copy a selection of users
          users.users = users;
          users.groups = groups;

          # Maybe some scripts could be copied for custom stuff?
          # isoImage.contents https://github.com/NixOS/nixpkgs/blob/27c13997bf450a01219899f5a83bd6ffbfc70d3c/nixos/modules/installer/cd-dvd/iso-image.nix#L543C5-L543C22
        })
      ];
    };

  # Build the deployment scripts and functions including
  # - nixosConfigurations for each node
  deploymentAnnotation =
    config:

    attrsets.recursiveUpdate config {
      # add nixos configurations to flake structure
      # otherwise the build commands have no target
      nixosConfigurations = builtins.listToAttrs (
        lib.concatMap (
          clusterName:
          let
            cluster = config.domain.clusters.${clusterName};
          in
          lib.mapAttrsToList (nodeName: nodeConfig: {
            name = "${clusterName}-${nodeName}";
            value = nodeConfig.nixosConfiguration;
          }) (cluster.machines // cluster.vms)
        ) (builtins.attrNames config.domain.clusters)
      );

    };

in
{
  config.extensions = {
    transformations.deploymentTransformations = [ deploymentAnnotation ];

    nodes = {
      options.deployment =
        # We import and reuse the colmena options
        attrsets.recursiveUpdate
          # import colmena deployment options
          (colmenaOptions.deploymentOptions {
            inherit lib;
            name = "unset";
          }).options.deployment
          # overwrite colmena defaults
          {
            targetHost = targetHostOption;
            extraFiles = lib.mkOption {
              type = lib.types.attrsOf (
                lib.types.submodule {
                  options = {
                    source = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                      description = "Runtime source path copied to the target path. Use a string, not a Nix path.";
                    };
                    command = lib.mkOption {
                      type = lib.types.nullOr lib.types.str;
                      default = null;
                      description = "Runtime command whose stdout is written to the target path.";
                    };
                    mode = lib.mkOption {
                      type = lib.types.str;
                      default = "0400";
                      description = "File mode in octal.";
                    };
                  };
                }
              );
              default = { };
              description = "Additional files injected into a fresh installation through nixos-anywhere --extra-files.";
            };
          };

    };
    machines.packages = {
      build = {
        description = "Build the machine configuration locally with nixos-rebuild build";
        package =
          { clusterConfig }:
          let
            nodeName = clusterConfig.clusters.this.nodes.this.name;
            configName = "${clusterConfig.clusters.this.name}-${nodeName}";
          in
          pkgs.writeShellScriptBin "build" "${pkgs.nixos-rebuild}/bin/nixos-rebuild --flake ${lib.escapeShellArg ".#${configName}"} build \"$@\"";
      };

      deploy = {
        description = "Deploy the machine configuration to the target host with nixos-rebuild switch";
        destructive = true;
        package =
          { clusterConfig }:
          let
            this = clusterConfig.clusters.this.nodes.this;
            nodeName = this.name;
            configName = "${clusterConfig.clusters.this.name}-${nodeName}";
            cfg = this.deployment;
            host =
              let
                resolved = targetResolver.resolve {
                  inherit clusterConfig;
                  clusterName = clusterConfig.clusters.this.name;
                  inherit nodeName;
                  targetHost = cfg.targetHost;
                };
              in
              if resolved == null then
                throw "clusterConfig: ${configName} has no remote targetHost"
              else
                resolved;
            user = lib.optionalString (cfg.targetUser != null) "${cfg.targetUser}@";
            port = lib.optionalString (
              cfg.targetPort != null
            ) ''export NIX_SSHOPTS="-p ${toString cfg.targetPort} ''${NIX_SSHOPTS:-}"'';
          in
          pkgs.writeShellScriptBin "deploy" ''
            ${port}
            exec ${pkgs.nixos-rebuild}/bin/nixos-rebuild --flake ${lib.escapeShellArg ".#${configName}"} switch --target-host ${lib.escapeShellArg "${user}${host}"} "$@"
          '';
      };

      hardware-configuration = {
        description = "Fetch the hardware configuration from the target host";
        package =
          { clusterConfig }:
          let
            this = clusterConfig.clusters.this.nodes.this;
            nodeName = this.name;
            cfg = this.deployment;
            host =
              let
                resolved = targetResolver.resolve {
                  inherit clusterConfig;
                  clusterName = clusterConfig.clusters.this.name;
                  inherit nodeName;
                  targetHost = cfg.targetHost;
                };
              in
              if resolved == null then
                throw "clusterConfig: ${nodeName} has no remote targetHost"
              else
                resolved;
            user = lib.optionalString (cfg.targetUser != null) "${cfg.targetUser}@";
            port = lib.optionalString (cfg.targetPort != null) "-p ${toString cfg.targetPort}";
          in
          pkgs.writeShellScriptBin "hardware-configuration" "${pkgs.openssh}/bin/ssh ${port} -t ${lib.escapeShellArg "${user}${host}"} 'nixos-generate-config --show-hardware-config --no-filesystems'";
      };

      iso = {
        description = "Build the installation ISO for this machine";
        action = "build";
        package =
          { clusterConfig }:
          let
            this = clusterConfig.clusters.this.nodes.this;
            bootImage = bootImageNixosConfiguration this;
            iso = nixos-generators.nixosGenerate (bootImage // { format = "iso"; });
            # Expose the evaluated ISO configuration for tests (e.g. asserting
            # the root login shell is usable). `overrideAttrs` keeps the
            # derivation path unchanged.
            isoConfig = (lib.nixosSystem {
              system = bootImage.system;
              modules = [ nixos-generators.nixosModules.iso ] ++ bootImage.modules;
            }).config;
          in
          iso.overrideAttrs (old: {
            passthru = (old.passthru or { }) // { inherit isoConfig; };
          });
      };
    };
  };

}
