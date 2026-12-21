# Resolve exposed endpoints after service selection and before the service
# modules are injected into nodes. The resolved values live on the cluster
# network catalogue and on each service-local endpoint view.
{ lib, clusterlib }:

config:

let

  attrsets = lib.attrsets;
  lists = lib.lists;

  visibilityValues = [
    "loopback"
    "node"
    "cluster"
    "site"
    "public"
  ];

  sortedNames = names: lib.sort builtins.lessThan names;

  nodeNameOf = node: if builtins.isAttrs node then node.name else node;

  serviceView =
    service:
    service
    // {
      selectors = map nodeNameOf (service.selectors or [ ]);
      roles = builtins.mapAttrs (_: nodes: map nodeNameOf nodes) (service.roles or { });
    };

  endpointRegistration =
    config: serviceName: typeName: endpointName:
    let
      serviceRegistration = config.extensions.clusterServices.${serviceName}.endpoints or { };
    in
    serviceRegistration.exposes.${typeName}.${endpointName}
    or (throw "endpoint: service '${serviceName}' registers no '${typeName}' endpoint '${endpointName}'");

  userEndpoint =
    service: typeName: endpointName:
    let
      endpoints = service.endpoints or { };
      exposes = endpoints.exposes or { };
      typeEndpoints = exposes.${typeName} or { };
    in
    typeEndpoints.${endpointName} or null;

  servingNodeNames =
    { service, registration, serviceName, typeName, endpointName }:
    let
      roleNames = registration.servingRoles or [ ];
      unknownRoles = builtins.filter (role: !(service.roles ? ${role})) roleNames;
      roleNodeNames = lists.unique (
        lists.concatMap (role: service.roles.${role} or [ ]) roleNames
      );
      selected = service.selectors;
      unselected = builtins.filter (nodeName: !(builtins.elem nodeName selected)) roleNodeNames;
      names =
        if roleNames == [ ] then
          selected
        else
          roleNodeNames;
      uniqueNames = lists.unique names;
    in
    if unknownRoles != [ ] then
      throw "endpoint: ${serviceName}.${typeName}.${endpointName} references unknown service role(s): ${
        lib.concatStringsSep ", " unknownRoles
      }"
    else if builtins.length unselected > 0 then
      throw "endpoint: ${serviceName}.${typeName}.${endpointName} serving role contains node(s) not selected by the service: ${
        lib.concatStringsSep ", " unselected
      }"
    else if uniqueNames == [ ] then
      throw "endpoint: ${serviceName}.${typeName}.${endpointName} has no serving nodes"
    else
      sortedNames uniqueNames;

  validateResolverResult =
    { result, typeName, serviceName, endpointName, servingNames }:
    if !(builtins.isAttrs result) then
      throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver must return an attribute set"
    else
      let
        allowedKeys = [
          "targets"
          "names"
          "nodeData"
          "visibility"
        ];
        unknownKeys = builtins.filter (name: !(builtins.elem name allowedKeys)) (builtins.attrNames result);
        targets = result.targets or [ ];
        names = result.names or { };
        nodeData = result.nodeData or { };
        visibility = result.visibility or null;
        badDataKeys = builtins.filter (name: !(builtins.elem name servingNames)) (builtins.attrNames (
          if builtins.isAttrs nodeData then nodeData else { }
        ));
        badNameTypes = builtins.filter (
          nameType: !(builtins.isAttrs names.${nameType})
        ) (builtins.attrNames (if builtins.isAttrs names then names else { }));
        badNameEntries = lib.concatMap (
          nameType:
          builtins.filter (
            entryName: !(builtins.isAttrs names.${nameType}.${entryName})
          ) (builtins.attrNames names.${nameType})
        ) (builtins.attrNames (if builtins.isAttrs names then names else { }));
      in
      if unknownKeys != [ ] then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver returned unknown field(s): ${
          lib.concatStringsSep ", " unknownKeys
        }"
      else if !(builtins.isList targets) then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver targets must be a list"
      else if targets == [ ] then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver produced no targets"
      else if !(builtins.isAttrs names) then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver names must be an attribute set"
      else if badNameTypes != [ ] then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver names entries must be attribute sets: ${
          lib.concatStringsSep ", " badNameTypes
        }"
      else if badNameEntries != [ ] then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver name entries must be attribute sets: ${
          lib.concatStringsSep ", " badNameEntries
        }"
      else if !(builtins.isAttrs nodeData) then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver nodeData must be an attribute set"
      else if badDataKeys != [ ] then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver returned nodeData for non-serving node(s): ${
          lib.concatStringsSep ", " badDataKeys
        }"
      else if !(lib.all (value: builtins.isAttrs value) (builtins.attrValues nodeData)) then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver nodeData entries must be attribute sets"
      else if visibility != null && !(builtins.elem visibility visibilityValues) then
        throw "endpoint: ${serviceName}.${typeName}.${endpointName} resolver returned invalid visibility '${visibility}'"
      else
        {
          inherit targets names nodeData visibility;
        };


  targetAddresses =
    targets:
    lib.concatMap (
      target:
      if builtins.isAttrs target && builtins.isAttrs (target.addresses or null) then
        lib.concatMap (
          typeName:
          let
            address = target.addresses.${typeName} or null;
          in
          if address == null then [ ] else [ (address // { addressType = typeName; }) ]
        ) (builtins.attrNames target.addresses)
      else
        [ ]
    ) targets;

  resolveEndpoint =
    {
      config,
      cluster,
      clusterConfig,
      serviceName,
      service,
      typeName,
      endpointName,
    }:
    let
      endpointTypes = config.extensions.endpointTypes;
      typeDefinition =
        endpointTypes.${typeName}
        or (throw "endpoint: ${serviceName}.${typeName}.${endpointName} uses unregistered endpoint type '${typeName}'");
      registration = endpointRegistration config serviceName typeName endpointName;
      user = userEndpoint service typeName endpointName;
      servingNames = servingNodeNames {
        inherit
          service
          registration
          serviceName
          typeName
          endpointName
          ;
      };
      servingNodes = builtins.listToAttrs (
        map (nodeName: {
          name = nodeName;
          value =
            cluster.nodes.${nodeName}
            or (throw "endpoint: ${serviceName}.${typeName}.${endpointName} references missing node '${nodeName}'");
        }) servingNames
      );
      endpoint = registration // user // {
        service = serviceName;
        type = typeName;
        endpointName = endpointName;
      };
      resolve = typeDefinition.expose.resolve or null;
      rawResult =
        if resolve == null then
          throw "endpoint: endpoint type '${typeName}' has no resolver"
        else
          resolve {
            inherit
              endpoint
              servingNodes
              cluster
              clusterConfig
              ;
            service = service;
          };
      result = validateResolverResult {
        result = rawResult;
        inherit
          typeName
          serviceName
          endpointName
          servingNames
          ;
      };
      explicitVisibility = (endpoint.intents or { }).visibility or null;
      effectiveVisibility =
        if explicitVisibility != null then
          explicitVisibility
        else if result.visibility != null then
          result.visibility
        else
          "cluster";
      servingNodeData = builtins.listToAttrs (
        map (nodeName: {
          name = nodeName;
          value = result.nodeData.${nodeName} or { };
        }) servingNames
      );
      managed = (typeDefinition.expose.names or { }).managed or true;
      endpointAddresses = targetAddresses result.targets;
      # Framework-owned name metadata is injected here. Endpoint resolvers
      # supply only type-specific fields; any copied framework fields are
      # discarded so a resolver cannot override `managed`, visibility, or the
      # target-address view.
      names = attrsets.mapAttrs (
        _nameType: entries:
        attrsets.mapAttrs (
          _name: entry:
          removeAttrs entry [
            "managed"
            "visibility"
            "addresses"
            "endpoints"
          ]
          // {
            inherit managed;
            visibility = effectiveVisibility;
            addresses = endpointAddresses;
          }
        ) entries
      ) result.names;
    in
    attrsets.recursiveUpdate (removeAttrs endpoint [ "endpointName" ]) {
      service = serviceName;
      type = typeName;
      name = endpointName;
      servingNodes = servingNodeData;
      intents = (endpoint.intents or { }) // {
        visibility = effectiveVisibility;
      };
      inherit (result) targets;
      inherit names;
    };


  externalIpTarget =
    { external, label }:
    let
      hasName = external.name != null;
      hasAddress = external.address != null;
    in
    if hasName && hasAddress then
      throw "endpoint: ${label} external binding must set exactly one of name or address"
    else if !hasName && !hasAddress then
      throw "endpoint: ${label} external binding requires name or address"
    else if hasName then
      {
        hostname = external.name;
        port = external.port;
      }
    else
      {
        address = external.address;
        port = external.port;
      };

  externalTarget =
    { typeName, external, label }:
    if typeName == "ip" then externalIpTarget { inherit external label; } else external;

  resolveDependency =
    {
      kind,
      service,
      registration,
      catalogue,
      cluster,
      clusterConfig,
      requirementName,
    }:
    let
      requirement = registration.${kind}.${requirementName} or (
        throw "endpoint: service '${service.name}' uses undeclared ${kind} '${requirementName}'"
      );
      bindings = service.endpoints.${kind} or { };
      binding = bindings.${requirementName} or null;
      label = "${service.name}.${kind}.${requirementName}";
      branchNames = if builtins.isAttrs binding then builtins.attrNames binding else [ ];
      selectedBranches = builtins.filter (name: binding.${name} != null) branchNames;
      branchName =
        if builtins.length selectedBranches == 1 then
          builtins.head selectedBranches
        else
          null;
      branch = if branchName == null then null else binding.${branchName};
      knownType = branchName != null && builtins.elem branchName requirement.types;
    in
    if binding == null then
      if kind == "requires" then
        throw "endpoint: ${label} is required but unbound"
      else
        null
    else if branchName == null then
      throw "endpoint: ${label} must select exactly one endpoint type branch; selected: ${
        lib.concatStringsSep ", " selectedBranches
      }"
    else if !knownType then
      throw "endpoint: ${label} selected unlisted endpoint type '${branchName}'"
    else if branch.external != null && (branch.service != null || branch.endpoint != null) then
      throw "endpoint: ${label} cannot combine external and internal bindings"
    else if branch.external != null then
      if !(requirement.external or false) then
        throw "endpoint: ${label} does not allow external bindings"
      else
        {
          source = {
            external = branch.external;
          };
          endpoint = null;
          targets = [ (externalTarget { typeName = branchName; external = branch.external; label = label; }) ];
        }
    else if branch.service != null || branch.endpoint != null then
      let
        producerService = branch.service;
        producerEndpoint = branch.endpoint;
        producer =
          if producerService == null || producerEndpoint == null then
            throw "endpoint: ${label} internal binding requires both service and endpoint"
          else
            catalogue.${producerService}.${branchName}.${producerEndpoint} or null;
      in
      if producer == null then
        if kind == "wants" then
          null
        else
          throw "endpoint: ${label} references missing endpoint ${producerService}.${branchName}.${producerEndpoint}"
      else if producer.type != branchName then
        throw "endpoint: ${label} selected type '${branchName}' but producer endpoint has type '${producer.type}'"
      else
        {
          source = {
            service = producerService;
            type = branchName;
            endpoint = producerEndpoint;
          };
          endpoint = producer;
          targets = producer.targets;
        }
    else
      throw "endpoint: ${label} must set an internal service/endpoint pair or an external binding";

  resolveRequirements =
    {
      kind,
      service,
      registration,
      catalogue,
      cluster,
      clusterConfig,
    }:
    let
      requirements = registration.${kind} or { };
    in
    builtins.listToAttrs (
      map (requirementName: {
        name = requirementName;
        value = resolveDependency {
          inherit
            kind
            service
            registration
            catalogue
            cluster
            clusterConfig
            requirementName
            ;
        };
      }) (builtins.attrNames requirements)
    );


  validateServingRoles =
    { service, registration, serviceName, typeName, endpointName }:
    let
      roleNames = registration.servingRoles or [ ];
      unknownRoles = builtins.filter (role: !(service.roles ? ${role})) roleNames;
    in
    if unknownRoles != [ ] then
      throw "endpoint: ${serviceName}.${typeName}.${endpointName} references unknown service role(s): ${
        lib.concatStringsSep ", " unknownRoles
      }"
    else
      true;

  resolveCatalogue =
    {
      config,
      cluster,
      clusterConfig,
      serviceName,
      service,
    }:
    let
      registration = config.extensions.clusterServices.${serviceName}.endpoints or { };
      exposes = registration.exposes or { };
      types = builtins.attrNames exposes;
    in
    builtins.listToAttrs (
      map (
        typeName:
        let
          endpointRegistrations = exposes.${typeName} or { };
          allEndpointNames = builtins.attrNames endpointRegistrations;
          roleChecks = map (
            endpointName:
            validateServingRoles {
              inherit
                service
                serviceName
                typeName
                endpointName
                ;
              registration = endpointRegistrations.${endpointName};
            }
          ) allEndpointNames;
          endpointNames = builtins.filter (
            endpointName:
            let
              registrationForEndpoint = endpointRegistrations.${endpointName};
              user = userEndpoint service typeName endpointName;
            in
            registrationForEndpoint.required || user != null
          ) allEndpointNames;
        in
        {
          name = typeName;
          value = builtins.deepSeq roleChecks (
            builtins.listToAttrs (
              map (
                endpointName:
                let
                  user = userEndpoint service typeName endpointName;
                in
                if user == null then
                  throw "endpoint: ${serviceName}.${typeName}.${endpointName} is required but has no cluster declaration"
                else
                  {
                    name = endpointName;
                    value = resolveEndpoint {
                      inherit
                        config
                        cluster
                        clusterConfig
                        serviceName
                        service
                        typeName
                        endpointName
                        ;
                    };
                  }
              ) endpointNames
            )
          );
        }
      ) types
    );


  resolveCluster =
    config: clusterName:
    let
      clusterConfig = clusterlib.eval.clusterConfig config { inherit clusterName; };
      cluster = clusterConfig.clusters.this;
      clusterServices = cluster.services or { };
      registrations = config.extensions.clusterServices;
      catalogue = builtins.listToAttrs (
        map (serviceName: {
          name = serviceName;
          value = resolveCatalogue {
            inherit
              config
              cluster
              clusterConfig
              serviceName
              ;
            service = serviceView clusterServices.${serviceName};
          };
        }) (builtins.attrNames clusterServices)
      );
      resolvedServiceEndpoints = builtins.listToAttrs (
        map (
          serviceName:
          let
            service = serviceView clusterServices.${serviceName};
            registration = registrations.${serviceName}.endpoints or { };
          in
          {
            name = serviceName;
            value = {
              exposes = catalogue.${serviceName} or { };
              requires = resolveRequirements {
                kind = "requires";
                inherit
                  service
                  registration
                  catalogue
                  cluster
                  clusterConfig
                  ;
              };
              wants = resolveRequirements {
                kind = "wants";
                inherit
                  service
                  registration
                  catalogue
                  cluster
                  clusterConfig
                  ;
              };
            };
          }
        ) (builtins.attrNames clusterServices)
      );
      publicCatalogue = builtins.listToAttrs (
        builtins.filter (entry: entry.value != { }) (
          map (serviceName: {
            name = serviceName;
            value = catalogue.${serviceName} or { };
          }) (builtins.attrNames clusterServices)
        )
      );
      rawCluster = config.domain.clusters.${clusterName};
    in
    {
      network = (rawCluster.network or { }) // {
        endpoints = publicCatalogue;
      };
      services = builtins.mapAttrs (
        serviceName: service: service // {
          endpoints = resolvedServiceEndpoints.${serviceName} or {
            exposes = { };
            requires = { };
            wants = { };
          };
        }
      ) (rawCluster.services or { });
    };

in
clusterlib.update.clusters config (clusterName: _cluster: resolveCluster config clusterName)

