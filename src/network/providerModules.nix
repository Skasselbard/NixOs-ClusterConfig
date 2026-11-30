# Injects provider node modules before the first node evaluation.
#
# This runs as a cluster transformation because it needs the declaration tree,
# not the resolved node configuration. A provider contributes modules only for
# inputs the node actually declares.
{ lib, clusterlib }:

let

  add = clusterlib.add;
  eval = clusterlib.eval;

  modulesOf =
    {
      clusterConfig,
      nodeName,
      providerConfig,
      input,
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

        providerModules =
          providerName:
          let
            provider = config.extensions.addressProviders.${providerName};
            branch = provider.node or null;
            providerConfig = network.${providerName} or { };
            inputs =
              if branch == null then
                [ ]
              else if branch.inputOptions == null then
                if (providerConfig.addresses or { }) == { } then
                  [ ]
                else
                  [ { input = null; } ]
              else if builtins.attrNames providerConfig == [ ] then
                [ ]
              else
                map (input: { inherit input; }) (builtins.attrNames providerConfig);
          in
          if branch == null then
            [ ]
          else
            lib.concatMap (
              inputInfo:
              modulesOf {
                inherit clusterConfig nodeName providerConfig;
                inherit (inputInfo) input;
                inherit (branch) modules;
              }
            ) inputs;
      in
      lib.concatMap providerModules (builtins.attrNames config.extensions.addressProviders)
    );
}
