{
  lib,
  pkgs,
  clusterlib,
  flakeInputs,
  ...
}:
let
  get = clusterlib.get;
  eval = clusterlib.eval;

  attrsets = lib.attrsets;

  colmena = flakeInputs.colmena;
  targetResolver = import ../network/deploymentTarget.nix { inherit lib; };

  # Colmena options are already defined and used in the clusterConfig deployment
  # options. Filter the deployment attrset to only colmena-owned options when
  # building the hive.
  colmenaOptions =
    ((import "${colmena.outPath}/src/nix/hive/options.nix").deploymentOptions {
      inherit lib;
      name = "unset";
    }).options.deployment;

  colmenaConfigFrom =
    deploymentConfig:
    let
      colmenaNames = attrsets.attrNames colmenaOptions;
    in
    attrsets.filterAttrs (name: _: builtins.elem name colmenaNames) deploymentConfig;

  # Build the deployment scripts and functions including
  # - colmena hive definition for remote deployment
  # - colmena app import to run colmena from the flake with 'nix run .#colmena [colmena-sub-cmd] -- [colmenaOptions]'
  deploymentTransformation =
    config:
    let
      machineEntries = lib.concatMap (
        clusterName:
        let
          cluster = config.domain.clusters.${clusterName};
        in
        lib.mapAttrsToList (
          nodeName: machineConfig:
          let
            clusterConfig = eval.clusterConfig config { inherit clusterName nodeName; };
            resolvedTarget = targetResolver.resolve {
              inherit clusterConfig clusterName nodeName;
              targetHost = machineConfig.deployment.targetHost;
            };
          in
          {
            name = "${clusterName}-${nodeName}";
            value = {
              deployment = (colmenaConfigFrom machineConfig.deployment) // {
                targetHost = resolvedTarget;
              };
              imports = machineConfig.nixosModules;
            };
          }
        ) (cluster.machines or { })
      ) (builtins.attrNames config.domain.clusters);
    in
    attrsets.recursiveUpdate config {

      apps = lib.optionalAttrs (builtins.hasAttr config.packageSystem colmena.apps) {
        ${config.packageSystem} = colmena.apps.${config.packageSystem};
      };

      colmena = {
        meta.nixpkgs = pkgs;
      } // builtins.listToAttrs machineEntries;

    };
in
{
  imports = [
    ../deployment.nix # explicitly load colmena options from deployment definition
  ];
  config.extensions.transformations.deploymentTransformations = [ deploymentTransformation ];
}
