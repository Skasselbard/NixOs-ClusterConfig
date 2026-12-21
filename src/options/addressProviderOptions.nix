{ lib, optionTreeValueWorkaround, packageType }:

let

  mkOption = lib.mkOption;

  attrsOf = lib.types.attrsOf;
  nullOr = lib.types.nullOr;
  raw = lib.types.raw;
  str = lib.types.str;
  submodule = lib.types.submodule;

  scopeType = submodule {
    options = {
      inputOptions = mkOption {
        description = ''
          Options for one provider input. The default is an input level with
          no provider-specific options. Set this to null to make the scope
          inputless; its addresses then live directly under
          network.<provider>.addresses.
        '';
        type = nullOr (attrsOf optionTreeValueWorkaround);
        default = null;
      };

      addressOptions = mkOption {
        description = "Options specific to one address leaf.";
        type = attrsOf optionTreeValueWorkaround;
        default = { };
      };

      includeAddressTypeOptions = mkOption {
        description = ''
          Whether address leaves include the address type's declaration payload
          options (for example IP address/prefixLength). Providers that resolve
          their own payload from existing configuration set this to false.
        '';
        type = lib.types.bool;
        default = true;
      };

      modules = mkOption {
        description = ''
          NixOS modules, or a function returning NixOS modules, for nodes that
          declare this provider. The function receives
          { clusterConfig, nodeName, providerConfig, input }.
        '';
        type = raw;
        default = [ ];
      };

      resolve = mkOption {
        description = ''
          Resolver function for one provider input. It returns
          { addresses = { <name> = <payload>; }; }.
        '';
        type = raw;
        default = null;
      };
    };
  };

  providerSubmodule = submodule {
    options = {
      addressTypes = mkOption {
        description = ''
          Registered address types this concrete provider supports. Null marks an
          alias provider, which inherits the target address's type.
        '';
        type = nullOr (lib.types.listOf str);
        default = null;
      };

      validateDeclaration = mkOption {
        description = ''
          Optional provider hook validating one placement-enriched address
          declaration before provider modules or resolvers run. It receives
          { providerName, scope, placement, addressType, network,
            networkDefinition, input, declaration } and returns true or throws.
        '';
        type = raw;
        default = null;
      };

      mergeInput = mkOption {
        description = ''
          Optional provider hook called with the merged input declarations for
          one provider/input/scope. It receives
          { providerName, scope, input, definitions, merged, addressContexts }
          and returns the final merged input.
        '';
        type = raw;
        default = null;
      };

      node = mkOption {
        description = "Node-scope provider options and resolvers.";
        type = nullOr scopeType;
        default = null;
      };

      cluster = mkOption {
        description = "Cluster-scope provider options and resolvers.";
        type = nullOr scopeType;
        default = null;
      };

      packages = mkOption {
        description = ''
          Provider packages. They use the same declaration contract as service
          packages and are exposed under <cluster>.<provider>.<package>.
        '';
        type = attrsOf packageType;
        default = { };
      };
    };
  };

  # A provider is registered exactly once. The module system normally merges
  # multiple definitions of the same attrset path; that is not wanted here
  # because a second provider definition with the same name is ambiguous.
  providerType = lib.types.mkOptionType {
    name = "addressProvider";
    description = "address provider definition";
    check = _: true;
    merge =
      loc: defs:
      if builtins.length defs != 1 then
        throw "clusterConfig: address provider '${lib.last loc}' is registered more than once"
      else
        providerSubmodule.merge loc defs;
  };

in
{
  addressProviders = mkOption {
    description = ''
      Address providers registered by the deployment or by built-in provider
      modules. The provider name is also the declaration path under network.
    '';
    type = attrsOf providerType;
    default = { };
  };
}
