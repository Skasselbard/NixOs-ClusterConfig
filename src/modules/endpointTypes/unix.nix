{ config, lib, ... }:

let

  mkOption = lib.mkOption;

  str = lib.types.str;

in
{
  config.extensions.endpointTypes.unix = {
    expose = {
      options = {
        registration = { };
        declaration = { };
        shared = {
          path = mkOption {
            description = "Socket path on each serving node.";
            type = str;
          };
        };
      };

      resolve =
        { endpoint, servingNodes, ... }:
        {
          targets = map (nodeName: {
            node = nodeName;
            path = endpoint.path;
          }) (lib.sort builtins.lessThan (builtins.attrNames servingNodes));
          nodeData = builtins.listToAttrs (
            map (nodeName: {
              name = nodeName;
              value = { };
            }) (lib.sort builtins.lessThan (builtins.attrNames servingNodes))
          );
          visibility = "node";
        };
    };

    dependency = {
      options = { };
      external.options = { };
    };
  };
}
