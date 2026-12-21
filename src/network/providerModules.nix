# Injects provider node modules before the first node evaluation.
#
# Runs as a cluster transformation because it needs the declaration tree, not
# the evaluated node configuration. A provider contributes modules once per
# merged provider/input group across all node memberships and standalone roots.
{ lib, clusterlib }:

let

  add = clusterlib.add;
  eval = clusterlib.eval;
  placements = import ./providerPlacements.nix { inherit lib; };

  modulesOf =
    {
      clusterConfig,
      nodeName,
      providerConfig,
      input,
      addressContexts,
      modules,
    }:
    if modules == null then
      [ ]
    else if builtins.isFunction modules then
      modules {
        inherit
          clusterConfig
          nodeName
          providerConfig
          input
          addressContexts
          ;
      }
    else
      modules;

in
{
  transformation =
    config:
    add.nixosModule config (
      clusterName: nodeName: nodeConfig:
      let
        clusterConfig = eval.clusterConfig config { inherit clusterName nodeName; };
        network = nodeConfig.network or { };
        groups = placements.groupPlacements {
          inherit config clusterName;
          scope = "node";
          inherit nodeName;
          network = network;
        };
        groupModules =
          group:
          let
            branch = group.provider.node or null;
          in
          if branch == null then
            [ ]
          else
            modulesOf {
              inherit clusterConfig nodeName;
              providerConfig = group.providerConfig;
              input = group.input;
              addressContexts = group.addressContexts;
              modules = branch.modules;
            };
      in
      lib.concatMap groupModules groups
    );
}
