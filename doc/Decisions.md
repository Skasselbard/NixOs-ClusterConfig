# Decisions

This document records design decisions that are not obvious from the code, in particular decisions *against* a feature, so that they are not re-litigated every few months.

## D1: Service-level tags are not supported

**Decision:** services are not tagged. Node tags and labels exist, service definitions do not.

**Context:** tags on nodes answer "which nodes are part of this group", which is the selection direction ClusterConfig uses everywhere: a service declares `selectors`/`roles`, and the pipeline resolves those filters to nodes. Extending tags to services suggests the inverse query ("which services run on / relate to this node or this other service"), and that was considered and rejected.

**Reasoning:**

- **Evaluation order.** `node.services` is produced by the service selection transformation. A `filters.tagsAny "service:vault"` would have to read `node.services` while `node.services` is being computed. Selection and reverse-selection cannot both exist without a fixed point in the pipeline.
- **No independent consumer.** A service that needs the nodes of another service declares its own `selectors` with the same filter vocabulary. A service that needs another service's *metadata* reads its declared options. Both already work and neither needs a registry.
- **Coupling.** Services are independent modules with `definition` and `extraConfig` closures. Cross-service tag queries introduce a dependency graph that the design deliberately avoids.
- **Dead vocabulary.** A tag nobody reads looks like an API while silently matching the empty set. Because there is no concrete consumer, the vocabulary would rot.

**Consequences:**

- If a real capability-contract use case appears (for example "every service tagged `stateful` must have a backup provider", or an observability module collecting scrape targets from providers), it is an additive change: a `tags` option in the service definition type, plus a consumer that reads it. Nothing in the current design blocks that.
- Until then, the cheapest way to attach meaning to a service is an option declared under `extensions.clusterServices.<name>.options`.

## D2: Tags and labels are declared, not derived

**Decision:** `tags` and `labels` hold exactly what the cluster definition declares. ClusterConfig does not derive tags such as `type:vm`, `system:x86_64-linux`, `backend:microvm` or `vm-host:host-a`, and there is no tag module computing them.

**Context:** default tags for facts that are already options were considered, so that a `filters.tagsAny "vm"` could replace a `filters.nodeOption [ … ]` query.

**Reasoning:**

- Every such fact is already a declared option, and the generic `filters.nodeOption` can query it without a second vocabulary that could drift from the option it mirrors.
- Derived tags need a stage at which they can be computed. Declared facts and evaluated facts (`system.nixos.release`, service-added settings) live in different pipeline stages, so the same tag prefix would have worked in some stages and not in others — the kind of asymmetry that produces silently empty selections.
- A derivation layer plus a module for configuring it is more machinery than the problem justifies.

**Consequences:** selecting on a fact that is an option uses `filters.nodeOption` (or `clusterMachines`/`clusterVms` for the node type). Tags are reserved for classification that no option encodes, such as `prod`, `gpu`, `tenant-a` or `public`.

## D3: Selectors may query the first-pass machine configuration

**Decision:** service selection runs as an internal pipeline step *after* the first node evaluation, so `service.selectors` and `roles` can use `filters.machineOption` to match evaluated NixOS options. The step is not exposed as a transformation hook, and no additional `evalMachines` round was added.

**Context:** node `nixosConfiguration`s only exist after the first evaluation, but service selection used to run before it (as a `clusterTransformation`). That made every evaluated fact — release, kernel, anything a node's own modules set — invisible to selectors, even though declared options are one `filters.nodeOption` query away.

**Reasoning:**

- The restriction came from the *registration* of the selection step as a cluster transformation, not from a property of the pipeline. Moving the step one stage later removes it without extra evaluation work.
- An additional `evalMachines` round, or a second per-node attribute (`earlyNixosConfiguration`), was rejected: both add a full module-system evaluation round or a second source of truth for the same data, and the existing `nixosConfiguration` attribute is already written more than once by design.
- Not a transformation hook: the ordering relative to the node evaluation is part of the pipeline contract. Exposing it would let modules move selection around and silently change what selectors can see.
- Selector validation had to move with it (it resolves the same filters), so an invalid selector is now reported after the first node evaluation instead of before it. The error messages are unchanged.

**Consequences:**

- `machineOption` reads the **initial** configuration. Options that are only added later — by service modules, or by the `clusterConfig` injected for the final evaluation — are not visible to selectors. This is inherent to the staged build: a service cannot select nodes based on its own effects.
- `clusterTransformations` no longer populate `node.services`; `moduleTransformations` do. See [Extensions](Extensions.md#9-transformations-extensionstransformations).
- Prefer `filters.nodeOption` for declared data: it has no stage restrictions and does not need a node evaluation. `machineOption` forces every node's initial configuration up to the queried path, which costs a few hundred milliseconds per node.
- Selection stays a single-direction relation: nodes are selected for services, never services for nodes. See [D1](#d1-service-level-tags-are-not-supported).


## D4: Package metadata belongs to the package declaration; derivation meta is derived from it

**Decision:** package declarations carry `description`, `longDescription`, `action`, `destructive`, and the `package` closure. The framework mirrors that metadata onto the generated derivation with `lib.meta.addMetaAttrs` and exposes it through the `packageIndex` flake output. There is no metadata sidecar.

**Context:** the package index needs descriptions for Tab completion, the picker, and the flake overview, but forcing every package value during index generation is expensive and unsafe. Some package closures evaluate the full node configuration and recurse when forced.

**Reasoning:**

- Metadata is available from the declaration without evaluating the package closure. `tryEval` cannot catch infinite recursion, so a metadata expression that forces packages is not reliable.
- The same data can still be mirrored onto `meta` for normal Nix tooling. `lib.meta.addMetaAttrs` leaves the derivation hash unchanged, so this adds no rebuild.
- Keeping metadata in the declaration removes the duplicate sidecar API and the risk of the two sources drifting apart.
- Legacy closure-style packages remain accepted; their index entries use generic metadata.

**Consequences:**

- `packageIndex` contains every framework package, including the `clusterConfig` tool, without forcing derivations.
- `clusterConfig`/`clcli`, `nix flake show`, and direct `meta` inspection see consistent descriptions and flags.
- A future cache can be built from `packageIndex` without evaluating packages.

## D5: Shared endpoints promise no mechanism

**Decision:** endpoints describe targets. They do not provision load balancing, virtual addresses, DNS, routing, or failover. A shared endpoint is backed by a cluster address that a provider makes exist; a member endpoint is backed by node addresses. Neither declares how the targets stay reachable.

**Context:** `serviceAddresses` mixed address assignment, firewall opening, and a per-machine config fragment. Separating addresses from endpoints raised the question whether a cluster-level endpoint should imply a VIP or a load balancer.

**Reasoning:**

- A declaration that promises redundancy must either provision it or lie. Provisioning needs a provider, credentials, health checks, and failure semantics — each a separate decision.
- The same endpoint shape has to cover peer lists, single listeners, and shared addresses. Encoding a mechanism would make the shape wrong for the other two.
- Explicit mechanisms already exist (keepalived, HAProxy) and fit the provider and service model without special cases.

**Consequences:**

- An endpoint with `address = { cluster = …; }` requires a cluster address. If none exists, resolution fails.
- Consumers cannot infer redundancy from the address selector.
- A service that wants failover configures it explicitly and documents it.

## D6: Visibility is intent, not reachability

**Decision:** `intents.visibility` — `loopback`, `node`, `cluster`, `site`, `public` — is a structured semantic input that states who an address or endpoint is intended for. Consumers use it for selection and validation. It does not by itself configure firewalls, routes, or names, and it never asserts reachability.

**Context:** provider-declared defaults and per-address overrides were considered. The earlier name for the field was `scope`, which was also being used to mean routing domain.

**Reasoning:**

- Reachability depends on runtime state, firewalls, routing, and health. Configuration cannot prove it.
- One value with provisioning side effects would conflate "who may connect" with "whether they can".
- Consumers still need a structured filter, so a typed intent beats a magic tag. Tags remain the free-form channel.

**Consequences:**

- Consumers may filter on visibility but must not treat a match as proof.
- Endpoint visibility and backing-address visibility may differ. A public endpoint backed by a cluster-only address through a proxy, NAT, or load balancer is valid; the model does not error or shrink the endpoint.
- A new intent requires a consumer that reads it, the same rule D1 applies to service tags.
- D29 adds one narrow validation exception: local target visibility constrains endpoint bind.
  It still creates no reachability.

## D7: Address providers produce only evaluable addresses

**Decision:** an address provider returns addresses that exist at evaluation time. Runtime facts such as DHCP leases or discovered peers are not addresses. A lease is a runtime name/address binding, not an evaluable address; see D30.

**Context:** a DHCP address provider was considered. `clusterlib.get.ips` reports a `dhcp` marker instead of an address for such interfaces, and every current consumer filters that marker out.

**Reasoning:**

- Endpoint targets and bind addresses must be available before node evaluation completes. A runtime lease is not.
- A resolved view that depends on runtime state would not be reproducible.
- A name can represent a runtime-addressed node without pretending its address is known.

**Consequences:**

- Inference errors on DHCP interfaces instead of returning nothing.
- A node reachable only by name must be consumed by name.
- Name realization is a separate concern; see [Name Providers](NameProviders.md).

## D8: Optional endpoints are enabled by presence

**Decision:** a service declares required and optional endpoints. Required endpoints are always resolved. Optional endpoints are unset unless configured for the cluster; configuring one, even as `{}`, enables it, and setting it to `null` disables it explicitly. No `null` default is generated, there is no `enable` flag, and an unknown endpoint name is an error.

**Context:** endpoint existence may depend on per-cluster features such as a UI, TLS, or high availability. A condition closure, an `active` flag, and a late endpoint phase were considered.

**Reasoning:**

- Presence is one bit. An `enable` flag creates a second source of truth that can disagree with the configuration.
- A condition closure cannot be inspected statically and adds a closure per endpoint per cluster.
- A late phase would hide endpoints from the service modules that consume them, creating two classes of endpoint.
- Generated typed options keep the catalogue discoverable in `nix repl`.

**Consequences:**

- Endpoint options are unset by default. Configuring enables, explicit `null` disables, and no null default exists.
- Required endpoints cannot be disabled, and a resolution failure is an error.
- An enabled optional endpoint that cannot resolve is an error, distinct from being absent.

## D9: Endpoints are authoritative and resolved before final evaluation

**Decision:** endpoints are resolved in one phase after service selection and before module transformations. Endpoints are authoritative for transport details; service modules configure listeners from the endpoint instead of the endpoint reading the finished configuration.

**Context:** some services read ports from evaluated NixOS options, for example `config.services.kubernetes.apiserver.securePort` and the kubelet port, which would force endpoints into a late phase.

**Reasoning:**

- Service modules need endpoints during final evaluation. Endpoints resolved later cannot be consumed by them.
- A single phase keeps one class of endpoint and keeps `requires`/`wants` cycle-free, because exposes never read dependencies.
- Inverting the dependency is possible because the service owns both its listener and its endpoint.

**Consequences:**

- `port` and per-cluster overrides are the source of truth. The service applies them to its listener.
- Endpoints may read declared options, roles, addresses, and the initial node configuration, but not the final configuration.
- A direct NixOS override of a port diverges from the endpoint. The service must either reject it or let the merge conflict surface.
- No condition closure and no late endpoint additions. A genuine late need belongs to `late.config` as tooling data, not to endpoints.

## D10: Addresses are declared provider-first and named per node or cluster

**Decision:** addresses are declared as `network.<provider>.<input>.addresses.<name>`, or as `network.<provider>.addresses.<name>` when the provider is inputless. Provider options live at the input level or at the address leaf, while `tags` and `intents` are framework-owned. Resolved addresses are grouped by type under `network.addresses.<type>.<name>` without repeating the type or the name. `type` is a registered address type; `ip` is the only current built-in value. A node address name is unique within its node; a cluster address name is unique within its cluster. The same name may exist on other nodes, and node and cluster names are independent. `primary` is a naming convention, not an inferred default.

**Context:** an address-first shape required addresses to reference interfaces; a flat shape could not express device configuration shared by several addresses. Virtual providers such as `inference` and `reference` have no natural interface.

**Reasoning:**

- Treating the second level as the provider **input**, not as an interface, gives virtual providers the same shape.
- Nesting addresses under their input removes the interface reference and lets one device declaration share configuration across addresses.
- A uniform resolved leaf means consumers never see declaration variance.
- An inferred primary needs selection rules that cannot be precise. A convention plus explicit references is simpler and fails loudly.
- Reusing a name across nodes lets `address = { node = "primary"; }` mean the same role on every selected node. It is correlation, not proof that the links are connected.

**Consequences:**

- Name collisions within one node, or within one cluster, across providers or types are evaluation errors. The same name on another node is allowed and expected.
- Declarations omit the type because the provider determines it.
- `ipv4` and `ipv6` are provider options in the declaration; in the resolved view they are the `ip` address payload. `reference` takes no literal address.
- The resolved object carries framework metadata (`provider`, `input`, `tags`, `intents`) plus the type-defined payload (`ipv4`, `ipv6`); type and name come from the path. It has no `interface` field.
- An inputless provider (`inputOptions = null`) has no input level; its addresses are flat and its resolved `input` is `null`.
- `addresses`, `endpoints`, `names`, and `nameProviders` are framework-owned paths under `network`; a provider name colliding with one is rejected as a path collision, not a built-in reservation.
- Alias providers inherit the target type and copy only its payload, never its `provider`, `input`, `tags`, or `intents`.
- Services never fall back to `primary` implicitly.
- The resolved cluster and node views are declaration-free and scope-isolated: the cluster view never contains node configuration or node-scope addresses, and neither view contains provider declaration subtrees.
- Resolved addresses are type-grouped; provider information is carried inside each address as `provider` and `input`, not in a provider-keyed resolved view.

## D11: Endpoint targets are lists and selection never falls back

**Decision:** every exposed endpoint resolves `targets` as a list. `ip` with a cluster `address` selector and `hostname` produce one target; `ip` with a node `address` selector and `unix` produce one target per serving node. A selector that could match several values where one is required is an error; no consumer or resolver picks a first or arbitrary match. A service that requires exactly one target asserts that in its implementation.

**Context:** a cardinality field was considered so a service maintainer could declare “one” or “many”. The target count is determined by the cluster-specific address selector and the serving-node set, so a registration-only field predicted topology instead of describing the resolved endpoint.

**Reasoning:**

- Nix attribute order is sorted, not meaningful. Picking the first match makes behaviour depend on naming and hides configuration mistakes.
- The number of targets is already derivable from the endpoint type, address selector, and serving-node set.
- Keeping a separate cardinality field duplicates that derivation and spreads into requirements, endpoint types, and extension types.
- A service with a genuine single-target requirement can validate its own resolved target list and produce a service-specific error.

**Consequences:**

- `targets` is always a list; list order is not semantic.
- `requires` and `wants` do not constrain producer target count.
- `hostname` is one target by construction; a cluster-address `ip` endpoint is one target by construction.
- A disabled optional endpoint has no targets.
- Tag and inference selectors that match several values are still errors where one value is required.
- A service-specific single-target check runs in the service implementation, not in the framework.

## D12: No compatibility layer for serviceAddresses

**Decision:** there is no compatibility layer for `serviceAddresses` or `clusterlib.ip.*`. The address and endpoint model replaces them directly.

**Context:** the project is an alpha without users. `serviceAddresses`, the `clusterlib.ip.*` helpers, and per-service address handling still exist in the codebase.

**Reasoning:**

- A compatibility layer would duplicate the address model and preserve the conflation the new model removes.
- Deprecation warnings would require maintaining both paths indefinitely, for no user benefit.
- The migration surface is small and the replacement modules are written against the new specification, not ported from the old one.

**Consequences:**

- `serviceAddresses` and `clusterlib.ip.*` are removed when their last consumer is replaced.
- No shim and no migration mapping are documented; the new specification stands on its own.
- Kubernetes and Vault are reworked after the address and endpoint spec is settled. They are out of scope here.
- `node.ips` remains for raw evaluated addresses.

## D13: Address providers are active when used

**Decision:** address providers have no cluster-level enable flag. Loading the provider module registers it; using it in a declaration activates it. Built-in providers are ordinary registrations under `extensions.addressProviders`, not a privileged registry.

**Context:** an earlier proposal enabled providers explicitly under `clusters.<c>.network.providers`.

**Reasoning:**

- An unused provider contributes nothing. A flag adds a second state that can disagree with the declarations.
- Some providers are inherently no-ops when unused: the `interface` provider has nothing to configure without an address.
- A provider that must act while unused can declare its own option. That is provider policy, not framework policy.

**Consequences:**

- No generated `enable` option and no provider section under `clusters.<c>.network.providers`.
- Providers contribute only where declarations exist.
- Provider-specific enablement remains possible without a framework flag.
- A deployment can omit a built-in module and load a replacement provider with the same name; registering the same provider name twice is an error.
- Built-in providers are normal cluster-config modules registered under `clusterConfigModules`; the default module includes them, and users can omit the default module and import the providers they want.

## D14: Addresses resolve from the current stage

**Decision:** address providers are evaluated by `eval.clusterConfig` from the configuration of the **current stage**. Provider node configuration is still contributed during cluster transformations, before the first node evaluation. The first address view after initial evaluation is what endpoints and service modules consume; later `eval.clusterConfig` calls may observe addresses added by later stages. This stage drift is intentional configuration build-up, not a second address model. Address providers never read service roles, selectors, endpoints, `network.endpoints`, `network.names`, or `network.addresses`.

**Context:** a separate address phase, an initial-config snapshot, and a role-driven keepalived configuration were considered.

**Reasoning:**

- `inference` reads the node configuration available at the stage where the address view is built; that is the initial configuration for the endpoint/service-consumed view.
- Provider-configured interfaces must be present before that view, so node modules still run during cluster transformations.
- Services consume addresses and must not influence them through **service selection**. Later stages may add NixOS configuration; the resulting stage view is allowed to grow.
- Recomputing in `eval.clusterConfig` avoids an extra pipeline phase and keeps address resolution a pure function of the current configuration.
- References resolve their target through `resolveAddress`, which accepts only concrete providers, so one-level aliases cannot cycle.

**Consequences:**

- keepalived participation is declared per node, not derived from roles.
- There is no selection hook in the provider contract.
- Endpoints resolve after service selection and consume the first address view after initial evaluation.
- Later tooling/config views may include addresses added by later stages.
- Resolvers must not read `clusterConfig.network.addresses`; that would make resolution depend on its own output.
- There is no initial-config snapshot or separate address phase.

## D15: Address providers are the only provider concept

**Decision:** there are no device providers. A bridge, bond, or VLAN is a side effect of an address provider realizing its addresses, not a separate provider kind.

**Context:** the bridge provider needs shared device configuration for several addresses, which suggested a device-provider abstraction.

**Reasoning:**

- Devices exist without ClusterConfig: hardware interfaces are simply connected.
- The provider contract is about producing evaluable addresses. Splitting device creation into a second registry adds surface without a second consumer.
- A single provider can hold input-level device options and address-level payloads.

**Consequences:**

- `bridge`, and later `bond`, `vlan`, and `tap`, are ordinary address providers.
- Name providers are services that consume `network.names`; they are not address providers.

## D16: Inference selects exactly one address

> **Updated by D83:** The concrete address type/family is supplied by the network or the
> standalone address-type root; `inference` has no `family` option. Standalone inference accepts
> an optional `cidr`; when omitted all addresses of that concrete type are candidates and
> `index` is the tiebreaker.

**Decision:** `inference` adopts exactly one static address from an interface. `family` selects the address family, `cidr` narrows candidates by containment, and `index` is the zero-based explicit tiebreaker. `family` is required when `cidr` is absent; if both are absent, resolution is an error. There is no first-match rule, and a DHCP-only interface is an error.

**Context:** interfaces can have several addresses, and IPv6 commonly does. A simple “the address of this interface” rule is not precise.

**Reasoning:**

- Taking the first match makes behaviour depend on configuration order and hides mistakes.
- Listing the exact address would duplicate the value inference exists to avoid.
- A CIDR is a stable handle across host changes and selects the right prefix among link-local, ULA, and global IPv6 addresses.
- Runtime-only addresses (SLAAC, privacy IPv6, DHCP) cannot be selected at evaluation time; names cover them.

**Consequences:**

- Errors list candidates with zero-based indices.
- Out-of-range `index` is an error.
- Arbitrary prefix lengths are supported for both families, including non-hextet-aligned IPv6 prefixes.
- Inference reads the node configuration of the current stage; the first view after initial evaluation is what endpoints consume.
- DHCP-only interfaces use `known` for a stable reservation or a name for a dynamic lease.

## D17: nodeAddress promotes one node address

**Decision:** `nodeAddress` is a cluster-scope address provider that copies one named address of one node to cluster scope. It adds no grouping, load balancing, or failover.

**Context:** endpoints that target a cluster address need one. The single-node case should not have to configure keepalived or pretend a VIP exists.

**Reasoning:**

- It keeps endpoint address scopes at two: member and shared.
- A single-node cluster address is a real deployment shape, especially for small services.
- Making the choice explicit avoids a third endpoint source and avoids implying redundancy.

**Consequences:**

- Resolution reads the concrete node address from the current stage; no ordered sub-pass is required.
- The copy follows inference or another concrete provider, but not a `reference` or another `nodeAddress`.
- The promoted address copies the target's type and payload only; `provider`, `input`, `tags`, and `intents` come from the `nodeAddress` declaration.
- The cluster address has its own tags and intents; visibility defaults to `"cluster"` like every address leaf.
- If the node is down, the address is down, and the documentation says so.
- On a node, `reference` is the equivalent.

## D18: keepalived is service independent

**Decision:** keepalived participation is declared per node. VIPs are cluster addresses. Priorities are explicit or assigned deterministically among declaring nodes. Services consume the resulting cluster address and never drive the provider.

**Context:** the current implementation derives the control-plane nodes from the kubernetes service roles and configures keepalived from the service module.

**Reasoning:**

- Address providers must not read services; services read addresses.
- Declared participation is inspectable and does not tie the provider to one service.
- Deterministic priority assignment removes the need for service selection.

**Consequences:**

- `node.modules` runs before the first node evaluation.
- No role or selector is consulted.
- A cluster VIP requires at least one participating machine or VM; a node input requires a matching cluster input with addresses. An externally realized VIP uses `known`.
- Kubernetes and keepalived are reworked independently; no migration mapping is documented.

## D19: Endpoints are type-first

**Decision:** an endpoint is declared as `exposes.<type>.<name>`. The type is part of the attribute path, not a field. Built-in and extension endpoint types are registered under `extensions.endpointTypes.<type>`; an unregistered type has no path and fails during evaluation. The framework contributes common registration fields (`required`, `description`, `servingRoles`) and a shared `intents.visibility`; the endpoint type contributes `expose.options.registration`, `expose.options.declaration`, `expose.options.shared`, and an optional resolver `visibility` fallback. An explicit `intents.visibility` wins; otherwise the resolver fallback applies; if omitted, the framework uses `"cluster"`.

**Context:** a discriminator field and a two-level `options`/`userOnly` split both obscured who may set what. The type path plus three option namespaces makes registration and cluster declaration explicit.

**Reasoning:**

- The path names the type without a second source of truth.
- Extension types and built-ins use the same mechanism; a custom endpoint is just another type.
- `registration`, `declaration`, and `shared` match the three real audiences.
- `required`, `description`, and `servingRoles` are service-implementation decisions and never user options.
- `intents.visibility` is shared: the registration supplies the default, the cluster user may override it, and a null value lets the endpoint type supply the effective fallback.

**Consequences:**

- `custom` is not a built-in endpoint type; it is documented as an extension example.
- An endpoint type that is not loaded has no `exposes.<type>` option.
- `ip.address` and `ip.bind` live in `expose.options.declaration`; an IP endpoint cannot be enabled with `{}`.
- `hostname` resolves one target from its literal hostname.
- Effective visibility is type-owned: `ip` uses the minimum target address visibility, `hostname` uses `"cluster"`, `unix` uses `"node"`, and an extension type defaults to `"cluster"` unless it returns a fallback.

## D20: Bind and targets are independent

**Decision:** endpoint targets are derived by the endpoint type resolver from its declaration: `address` for `ip`, `hostname` for `hostname`, `path` for `unix`, and type-specific data for extension types. `bind` describes only what each serving node configures and never creates targets. For `ip`, the endpoint-level `bind` is the declaration; the built-in resolver resolves it per serving node into `servingNodes.<node>.bind`. Bind defaults to the selected node address for `ip`, is required when the address is a cluster address, and is absent for `unix`. A `hostname` endpoint allows only `"any"` or `"loopback"`, is declaration-only, and defaults to `"any"`. Extension types own their per-node data and any bind semantics; they return arbitrary entries under `nodeData.<nodeName>`.

**Context:** an earlier model let bind and target drift into one another and left `bind = "any"` endpoints without a target. A cluster address or a hostname has one target but may have several local binds, so a single global target cannot carry bind.

**Reasoning:**

- Serving and advertising are different questions.
- Defaulting to the resolved target address is less specific and security relevant; defaulting to the selected address is the least-privilege choice.
- A cluster VIP exists only on one node, so it cannot be a bind default.
- A per-node map gives each service module the concrete local bind without duplicating targets.
- Endpoint-level firewall behavior is removed; services own firewall policy.

**Consequences:**

- `source` is removed.
- An endpoint without a resolvable target is an error.
- Bind and address may differ for proxies, NAT, or VIPs.
- Resolved `servingNodes` is an attrset keyed by node name; each entry is type-defined `nodeData`. The built-in `ip` and `hostname` entries carry `bind`.
- A name or tag bind selector must match exactly one local address on every serving node; the built-in `ip` resolver enforces this.
- `hostname` bind is a cluster declaration with default `"any"`; its resolver enforces the allowed values.
- `unix` has no bind and uses empty entries.
- D29 constrains bind for local target visibility in the built-in `ip` resolver.
- `openFirewall` is not part of the endpoint schema.

## D21: Endpoints carry no tags

**Decision:** endpoints have no `tags`. `intents.visibility` is the only endpoint structured intent; classification tags belong to address selection (`address`, `bind`).

**Context:** endpoint tags were considered for discovery; binding needs tags on addresses.

**Reasoning:**

- An endpoint is identified by service, type, and name; consumers do not search by tag.
- Tags on endpoints would duplicate the address selectors.
- `visibility` already covers the structured intent consumers filter on.

**Consequences:**

- No endpoint tags in declarations or resolved endpoints.
- Address selectors carry tag filters for node and cluster addresses.
- Endpoint tags are additive later, only with a consumer.

## D22: References are one level

**Decision:** `reference` and `nodeAddress` target concrete addresses produced by `interface`, `bridge`, `inference`, `known`, or `keepalived`. Aliases use the framework-provided `resolveAddress` helper, which accepts only providers with a registered `type`. Chains are not allowed, so cycles cannot form.

**Context:** chains have limited value and cycle detection is difficult in lazy evaluation. `reference` and `nodeAddress` should still use the normal provider contract rather than a separate framework post-pass.

**Reasoning:**

- Alias-of-alias adds indirection without a use case.
- One concrete target check removes a class of errors and makes resolution order irrelevant.
- `resolveAddress` lets aliases be ordinary providers without exposing a special second resolver.
- No detection claim is needed.

**Consequences:**

- `reference` and `nodeAddress` have `type = null`; concrete providers have a registered type.
  `type = null` is reserved for alias/reference providers; it is not a general-purpose untyped
  provider marker.
- External modules may implement alias providers under the same null-type contract.
- No cycle handling is required.
- A missing or alias target is an error.
- An alias inherits the target’s type and payload only; `provider`, `input`, `tags`, and `intents` come from the alias declaration.
- Two names for one address are expressed as two references to the same concrete address.

## D23: Endpoint names are derived, typed, and optional

**Decision:** endpoint types return `names` keyed by name type and FQDN. Built-in `ip` and `hostname` produce `dns` names; built-in `unix` produces no names. `ip` exposes a canonical name by default: `<prefix>.<service>.<cluster>.<suffix>`, with the prefix defaulting to the endpoint name. `prefix = null` gives the service FQDN, and `canonical = false` removes the canonical name. `aliases` may exist independently.

**Context:** a name-only endpoint was briefly considered as a keyword on `ip`; TLS, clients, and runtime-addressed nodes need names. Typing names leaves room for non-DNS names.

**Reasoning:**

- A name type is not an endpoint type; `dns` is the current name type.
- For `ip` endpoints, names always have the endpoint's addresses behind them.
- One model covers name exposure for address-backed endpoints; name-only endpoints use `hostname`.
- `canonical` names exactly the derived name; aliases are independent entries with the same targets.

**Consequences:**

- `network.names.<nameType>.<fqdn>` is the aggregate path.
- Duplicate canonical names within a service aggregate addresses; disjoint address sets warn.
- Invalid DNS names are evaluation errors.
- A disabled canonical name leaves aliases, or no names if none are defined.
- Alias entries are complete and have `aliasOf`.

## D24: Requirements use explicit endpoint types

**Decision:** `requires` and `wants` declare `types` and an optional `external` flag. They do not name a service, endpoint, address, or port, and they do not use capability names or maintainer-side option maps. The cluster user binds a requirement type-first: the selected type branch contains the framework `service`/`endpoint` fields plus that type's `dependency.options`; an external binding uses the selected type's `dependency.external.options`. `requires` must be bound; `wants` may be `null`.

**Context:** a fixed `network`/`unix`/`custom` requirement kind cannot describe extension endpoint types. An options map at registration would force the maintainer to choose binding details that belong to the cluster user.

**Reasoning:**

- The service author knows which endpoint types it can consume; the cluster user knows the producer and its binding details.
- A list such as `[ "ip" "hostname" ]` makes accepted types explicit and validates the binding type directly.
- Type-first bindings keep type-specific options flat and avoid an extra `options` attrset.
- `external` is a requirement property because an external target has no endpoint type.
- A common dependency envelope gives consumers the same `.targets` shape.

**Consequences:**

- A binding type branch not in `types` is an error.
- Every type in `types` must be registered.
- Type-specific binding options come from the endpoint type's `dependency.options` and `dependency.external.options`.
- External bindings are allowed only when `external = true`.
- External bindings resolve to one external target, are never published, and never warn.
- A binding does not constrain producer target count; a service validates the target list it needs.
- `wants` degrades to `null` only when unbound or absent; a bound but broken endpoint is an error.
- External bindings do not appear in `network.names`.

## D25: Names are enabled by service providers

**Decision:** name providers are normal cluster services with `extensions.clusterServices.<svc>.names.provide.<nameType>`. `names.provide` defaults to `null`; a non-null filter makes the service a name provider for that name type. Filters are invoked only for managed entries. The framework generates `network.nameProviders.<svc>` as a read-only view with the service’s selectors, roles, and filtered `names.<nameType>`. There is no separate name-provider registry and no `node.nameProviders`.

**Context:** hosts and DNS providers need the full service interface: selectors, roles, modules, packages, and late config. A second registry would duplicate all of it.

**Reasoning:**

- Reusing services makes the pipeline and extension surface smaller.
- `names.provide.<type>` makes the name type explicit and avoids a global filter.
- `network.nameProviders` restores the association with the cluster network.
- Nix lazy evaluation supports the name-to-filter-to-node dependency chain; no fixpoint is required.

**Consequences:**

- `names.provide` is registration-only; service options remain under `options`.
- Name providers appear in `node.services` and reuse service selection, modules, packages, and late config.
- A provider that only writes artifacts uses `selectors = [ ]`.
- A filter must not read its own `network.nameProviders` view.
- Unmanaged `hostname` names remain in the aggregate but are never passed to a filter or exposed through `network.nameProviders`; they are never warned about.


## D26: Known addresses are declared facts

**Decision:** the `known` address provider declares a stable address that exists on a node or in a cluster without configuring it. It is inputless, supports node and cluster scope, writes nothing, and cannot verify the declaration. It has no `interface` metadata; `input` is always `null` for a known address.

**Context:** a DHCP reservation, a cloud-assigned address, an external VIP, or an address set by another tool is stable but absent from the evaluated configuration, so `inference` cannot see it.

**Reasoning:**

- `inference` covers addresses in the evaluated configuration; `known` covers facts outside it.
- A device, interface, or VRRP instance would be a fake input. The provider has nothing to group by, so it is inputless.
- A stable address is enough to select endpoints; the declaration is an assertion, not configuration.

**Consequences:**

- Declarations live at `network.known.addresses.<name>`; resolved `input = null`.
- Both `node.resolve` and `cluster.resolve` apply; there is no `node.modules`.
- Only stable addresses; dynamic leases use names.
- The address exists only in the resolved view at the current stage, not as an interface address in the node configuration.
- A stale declaration is a runtime failure, not an evaluation error.

## D27: Hostname endpoints are name-backed and unmanaged

**Decision:** `hostname` is a name-backed exposed endpoint. It requires a literal `hostname` and `port`, permits optional literal `aliases`, forbids `address`, the derived `name` submodule, and `path`, allows only `bind = "any" | "loopback"` as a cluster declaration, and resolves one literal target. Its serving nodes are the service-selected nodes, optionally restricted by `servingRoles`. Its bind defaults to `"any"` and is resolved per serving node. Its names are aggregated as unmanaged `dns` names.

**Context:** some services are reachable only by name; no evaluable address exists. Overloading `address` with `"none"`/`"dynamic"`/`"external"` would make the type-first `ip` path inaccurate and mix three semantics.

**Reasoning:**

- The target shape being similar to an ip target is fine: the type governs declaration and guarantees, not structural uniqueness.
- A literal hostname is honest: we cannot realize a name if it cannot be backed with an address.
- A literal hostname resolves one target; no count field is needed.
- Service-selected nodes give `bind` a meaning; the name is still provided externally.
- Visible unmanaged entries help users and tooling see all endpoint names.

**Consequences:**

- The endpoint resolves to `hostname`, `aliases`, `port`, `bind`, `targets`, per-node `servingNodes` entries, and unmanaged `dns` names.
- `bind` is cluster-declaration-only, defaults to `"any"`, and is resolved into `servingNodes.<node>.bind`.
- Name providers do not realize it and do not warn.
- The service implementation owns firewall behavior.
- Dynamic, Hive-managed names are deferred (D28).


## D28: Dynamic name-backed endpoints are deferred

**Decision:** there is no dynamic or Hive-managed name-only endpoint yet. `hostname` endpoints are literal and externally managed. A future type may derive a name and rely on a DNS provider fed by DHCP/DDNS once name providers can associate endpoints with serving nodes and runtime addresses.

**Context:** a service on DHCP or SLAAC nodes has no evaluable address; name providers currently cannot publish a name without an address, and neither a DNS/DDNS integration nor the endpoint-to-node association for runtime DNS is implemented.

**Reasoning:**

- Publishing a managed name requires either an address or a DNS/DDNS integration.
- Promising a managed name now would create silent, unresolvable endpoints.
- The serving-node association and the name-provider contract leave room for a later type.

**Consequences:**

- No `address = "dynamic"` or dynamic endpoint type in this iteration.
- `hostname` endpoints produce no unrealized-name warnings.
- Runtime-backed names are recorded as an open issue.

## D29: Local target visibility constrains bind

**Decision:** after targets and bind resolve, a local target requires a local bind that covers it, per serving node:

- `loopback` target: bind must be the loopback address or `"loopback"`.
- `node` target: bind must be the same node address (the default), not `"any"`, `"loopback"`, or another address.
- `cluster`, `site`, and `public` targets keep the existing bind freedom.

Mixed local and non-local targets on one node are an error because one bind cannot satisfy both.

**Context:** visibility is intent, and `bind` is actual listener configuration. A loopback or node target with `bind = "any"` listens beyond the declared audience.

**Reasoning:**

- The default bind for a node target is the target address, so the rule does not break the common case.
- Requiring loopback for a `node` target would break defaults and advertise an unreachable target.
- Proxy and NAT divergence remains allowed for non-local targets.

**Consequences:**

- This is a narrow validation exception to D6 and D20; it creates no routes or firewall rules.
- The check runs once per serving node after resolution in the built-in `ip` resolver.
- `hostname` endpoints are unaffected: they have no address target and allow only `any`/`loopback`.
- Endpoint visibility may exceed target visibility for non-local targets; the model does not shrink or reject it. Proxy/NAT/LB divergence is valid, and the user is responsible for reachability.

## D30: DHCP is a runtime lease source, not a name provider

**Decision:** DHCP servers assign addresses at runtime. A DHCP server may feed a DNS server through DDNS, and a combined DHCP/DNS server acts as a DNS name provider through its DNS capability. DHCP itself does not consume `network.names` and is not a config-time name provider.

**Context:** the first name-provider sketch listed hosts, DNS, and DHCP as peers. DHCP assigns addresses and can register node hostnames from leases, but it does not resolve service endpoint names.

**Reasoning:**

- A name provider consumes `network.names` and has addresses to publish; DHCP has leases, not endpoint addresses.
- DDNS updates are accepted by DNS; the DNS server is the resolver.
- Combining DHCP and DNS in one product does not merge the two roles.
- Node names learned from leases are a runtime source, not service endpoint names.

**Consequences:**

- `NameProviders.md` lists hosts and DNS only.
- DHCP reservation addresses can be `known`; dynamic leases remain names.
- Dynamic service names need a DNS/DDNS integration and endpoint-to-node association (D28).
- Node-level runtime names remain future work.


## D31: Endpoint types are extension types

**Decision:** endpoint types are registered under `extensions.endpointTypes.<type>`. Built-in `ip`, `hostname`, and `unix` use the same mechanism. A type definition provides `expose` options and resolver plus a `dependency` schema; there is no built-in `custom` type. A missing endpoint type removes its `exposes.<type>` path and fails during evaluation. Every resolver receives the serving-node set as an attrset keyed by node name and must generate node-scoped targets from it. Each resolver returns arbitrary type-defined data under `nodeData.<nodeName>`, may return an optional `visibility` fallback, and validates its own target, node-data, and fallback semantics.

**Context:** the earlier fixed `custom` type made one escape hatch special and could not support new dependencies or name types.

**Reasoning:**

- A registry makes the built-in types a proof of concept for external extensions.
- A missing type is a normal option-path error.
- Type-specific dependencies, names, and targets become possible without framework changes.
- Serving-role affinity must be part of the resolver contract, not something each extension rediscovers.

**Consequences:**

- Custom endpoint documentation is an extension example, not a built-in type.
- Endpoint type definitions are evaluated before service endpoint options are generated.
- Endpoint types can return targets, names, arbitrary per-node `nodeData`, and an optional `visibility` fallback.
- Endpoint types declare whether returned names are managed through `expose.names.managed`.
- The framework validates `nodeData` keys and entry completeness; endpoint types own target, bind, and visibility-fallback validation.
- The resolved endpoint exposes the effective visibility as `intents.visibility`.

## D32: Endpoint type options are split by audience

**Decision:** an endpoint type declares `expose.options.registration`, `expose.options.declaration`, and `expose.options.shared`. `registration` is service-maintainer-only, `declaration` is cluster-user-only, and `shared` is set by registration as defaults and overridable by the cluster user. Framework common fields add `required`, `description`, and `servingRoles` as registration-only; `intents.visibility` is shared and user-overridable. An explicit visibility wins; a null value lets the endpoint type supply the effective fallback.

**Context:** a two-way `options`/`userOnly` split could not cleanly express fields that are neither global nor user-only, and it mixed registration and declaration.

**Reasoning:**

- The namespaces match the real audiences.
- `ip.address` and `ip.bind` are naturally declaration-only.
- `ip.port`, `ip.name`, `ip.protocol`, and `ip.scheme` are shared with registration defaults.
- `required`, `description`, and `servingRoles` remain service-implementation decisions.
- Role membership is cluster-specific, but the endpoint's affinity to a role is part of the service contract.

**Consequences:**

- The user cannot set `required`, `description`, or `servingRoles`.
- The user can override visibility and shared settings.
- A null visibility is resolved by the endpoint type; the framework fallback is `"cluster"`.
- An IP endpoint cannot be enabled with `{}` because `address` is declaration-only.

## D33: Name aggregates are typed and complete

**Decision:** names are aggregated as `network.names.<nameType>.<fqdn>`. Name types are registered under `extensions.nameTypes.<type>` and define type-specific flat fields for endpoint names and, optionally, node-name declarations. Endpoint resolution adds `managed`, `visibility`, and `addresses` to endpoint-level name entries; the aggregate merges those fields and adds `cluster`, `endpoints` containing full resolved endpoint objects, and `nodes` for intrinsic node names. The aggregate is a complete flat list of canonical names, aliases, and standalone aliases. Canonical entries keep `aliases` as navigation references; alias entries carry `aliasOf`. Name providers process the managed flat list and ignore the `aliases` field, so each FQDN is realized once.

**Context:** a canonical-only list hid aliases, while expanding aliases from canonical entries duplicated realization and made provider filters inconsistent. Name-specific fields differ by type; a Unix socket name need not have aliases.

**Reasoning:**

- A complete flat list is the simplest provider input.
- `aliases` remains useful for consumers without duplicating provider work.
- Name type options keep DNS-specific fields out of the common envelope.
- Visibility is the minimum across contributing endpoints.

**Consequences:**

- `network.names.dns` is the current aggregate.
- Name entries are flat; name type `entry.options` define the final type-specific fields.
- `managed` is a framework field; `visibility` and `addresses` are endpoint-name framework fields; `endpoints` and `nodes` are aggregate-only.
- Endpoint-level name entries carry type-specific fields plus `managed`, `visibility`, and `addresses`; they do not carry `endpoints`. The aggregate adds `endpoints` as full resolved endpoint objects, so consumers do not have to resolve a path.
- `visibility` is derived from the effective endpoint visibility: an explicit endpoint `intents.visibility` wins, otherwise the endpoint type supplies the fallback (`ip` minimum target address visibility, `hostname` `"cluster"`, `unix` `"node"`, extension default `"cluster"`).
- `addresses` contains target addresses, never per-node bind values.
- Name providers receive alias entries and the complete **managed** aggregate entry directly; unmanaged entries are excluded before filtering.
- `hostname` names are unmanaged entries.
- Alias-only names have `canonical = false` and `aliasOf = null`.

## D34: Address-provider resolution is per provider input

**Decision:** address-provider callbacks run once per declared provider input, not once per address. An inputless scope runs exactly once with `input = null`; a scope with no branch is not invoked. They receive the complete `network.<provider>` root as `providerConfig`, plus the current `input` key. `providerConfig` contains every input and its options and `addresses`; no per-input providerConfig merge is needed. `node.modules` and `node.resolve` receive the same provider root and input. `node.resolve` receives the node configuration of the current stage; `cluster.resolve` receives the pre-address cluster configuration. Each resolver returns an `addresses` attrset keyed by address name.

**Context:** providers often need all addresses of an input, and some need cross-input context. Per-input calls preserve flat address output and let the framework add `input`; passing only one input would hide the rest of the provider root.

**Reasoning:**

- Providers often need all addresses of an input to configure one device or service.
- Passing the whole provider root gives cross-input context without merging or copying.
- Per-input calls keep the output keyed by address name and let the framework own `input`.
- Node and cluster branches can have different option schemas.
- The framework can still own type, names, tags, intents, and uniqueness.

**Consequences:**

- `providerConfig` is the whole provider root; `input` is separate.
- Inputless scopes have exactly one callback invocation with `input = null`; scopes with no branch are not invoked.
- Scope is implicit in the selected `node` or `cluster` branch; no `scope` input is passed.
- `node.inputOptions` and `cluster.inputOptions` are separate; either may be `null` for an inputless scope.
- `node.addressOptions` and `cluster.addressOptions` are separate.
- `node.modules`, `node.resolve`, and `cluster.resolve` are optional; defaults are `[ ]`, `{ addresses = { }; }`, and `{ addresses = { }; }`.
- `reference` and `nodeAddress` use `resolveAddress` and remain one level only.
- `resolve` must return exactly the declared address names for the input; missing and extra names are errors.
- `ip` payloads are closed: `ipv4` and `ipv6` are present, at least one is non-null, every non-null family has `address` and `prefixLength`, and unknown payload fields are errors.

## D35: Name types are extension types

**Decision:** name types are registered under `extensions.nameTypes.<type>`. A name type defines the required final flat `entry.options` schema, optional `endpoints.options` and `node.options` declaration schemas, and an optional FQDN validator. A `null` endpoint schema does not disable endpoint names; a `null` node schema disables the node declaration path. Built-in `dns` defines `canonical`, `aliases`, and `aliasOf` for entries and endpoints, and `canonical` plus `aliases` for node declarations. Endpoint types declare whether their names are managed through `expose.names.managed`; the framework adds `managed` to entries, and the name aggregate adds `cluster`, `visibility`, `endpoints`, `nodes`, and `addresses`. All entries are normalized against `entry.options`, so a wrong source shape fails during evaluation. `network.names.<nameType>` exists for every registered name type; `network.name.<nameType>` exists only for node-name support; `names.provide.<nameType>` exists only for registered name types.

**Context:** names are not only a string: DNS names need canonical/alias semantics, while other name types may need service/protocol data or no aliases at all.

**Reasoning:**

- Name type definitions keep DNS-specific fields out of the common name envelope.
- Generated name paths prevent typos and unknown name types.
- Endpoint types can return new name types without changing DNS providers.
- A name provider selects the types it handles explicitly.

**Consequences:**

- Resolved name entries are flat; name type `entry.options` define the final type-specific fields, and an optional `validateName` validates the FQDN key.
- `managed` is a framework name-entry field, not a name-type option. Endpoint types declare it through `expose.names.managed`.
- `visibility`, `endpoints`, and `addresses` are added by the name aggregate; `endpoints` contains full resolved endpoint objects and is absent from endpoint-level name entries.
- Unknown name types are evaluation errors.
- Name providers receive complete **managed** flat entries for each registered type; unmanaged entries are excluded before filtering.

## D36: Endpoint serving roles are optional and maintainer-owned

**Decision:** a service maintainer may set `servingRoles` on an exposed endpoint. It is a list of service-declared role names and defaults to `[ ]`. The framework validates that every node in those roles is service-selected, then computes `servingNodes` as the union of the role node sets; empty `servingRoles` means every service-selected node serves the endpoint. The resolved `servingNodes` is an attrset keyed by node name; its entries are type-defined, with built-in `ip`/`hostname` carrying `bind`. The cluster user controls role membership through role filters but cannot override `servingRoles`. A disabled optional endpoint skips all of this.

**Context:** complex services have roles, and an endpoint often belongs to only some of them. Kubernetes must expose its API on control-plane nodes, not workers. Simple services have no roles and still need endpoints, so role affinity must be optional. Filtering only the bind would advertise node addresses on nodes that do not listen.

**Reasoning:**

- One serving-node set keeps address targets and binds consistent.
- The service maintainer knows which role an endpoint belongs to.
- The cluster user still controls placement by assigning nodes to roles.
- Empty `servingRoles` preserves the simple-service case without special-casing.
- Union semantics are enough; a narrower role expresses an intersection.
- A strict error for role nodes outside the service selectors prevents silently configuring nodes that do not receive the service.
- Names are cluster-scoped, so roles must not filter name aggregation or name providers.

**Consequences:**

- `servingRoles` is a framework common registration field; the user cannot set it.
- Every node in a serving role must be service-selected; otherwise the endpoint errors.
- Unknown role names are static registration errors.
- Every enabled endpoint must have at least one serving node.
- A disabled optional endpoint produces no `servingNodes`, targets, binds, or names.
- The resolved serving-node set is passed to type resolvers as an attrset of node objects keyed by node name; the final endpoint exposes it as the `servingNodes` attrset.
- Extension resolvers receive the serving nodes and return arbitrary `nodeData`; the framework validates keys and entry completeness, while the endpoint type owns target and bind semantics.
- For node-backed endpoints, roles restrict both address targets and binds.
- For cluster-address endpoints, roles restrict bind but not the single cluster target.
- `hostname` listener placement can be role-restricted, but its name remains global.
- `network.names` is not partitioned by roles, and role membership is not an automatic name-provider filter.
- `servingRoles` does not influence address providers; keepalived/VRRP participation remains independent (D18).

## D37: Interface matching is a separate provider

**Decision:** the `interface` provider remains name-based: its input is the kernel interface name and it writes `networking.interfaces.<input>`. Interface selection by MAC address, permanent MAC address, path, driver, type, or kind is a separate node-scope `match` provider. `match` takes a logical input name and match criteria, writes `systemd.network.networks.<input>`, and requires systemd-networkd. The actual matched kernel interface name is not known at evaluation time and is not part of the resolved object.

**Context:** MAC addresses and hardware paths cannot be discovered at evaluation time; they must be user input. NixOS `networking.interfaces` is keyed by the kernel interface name and has no MAC/path selector. Those selectors belong to `systemd.network` `[Match]`.

**Reasoning:**

- A name-based provider and a match-based provider use different NixOS realizations and have different backend requirements.
- Overloading `interface` would make its write target depend on which input form was used.
- A separate provider keeps `interface` simple and backend-neutral while still supporting stable hardware identity.
- The logical input name gives the match unit a stable address-provider name.

**Consequences:**

- `interface` is name-only and writes `networking.interfaces.<input>`.
- `match` is node-scope and writes `systemd.network.networks.<input>`.
- `match` requires systemd-networkd and does not silently enable it.
- Match criteria are declaration-only and are never copied into the resolved payload.
- The resolved `input` for `match` is the logical input name, not the matched kernel name.
- A match that finds no interface is a runtime failure, not an evaluation error.
- Do not configure the same interface through both `interface` and `match`.

## D38: Address types are extension types

**Decision:** address types are registered under `extensions.addressTypes.<type>`. An address
type owns the closed resolved payload schema (`resolvedOptions`) and a `validate` function that
normalizes one provider payload. It may also expose `declarationOptions` for providers that let
users write the payload literally. Built-in `ip` is registered through the same mechanism. The
framework owns `provider`, `input`, `tags`, and `intents`. A typed provider must reference a
registered address type, and the resolved `network.addresses.<type>` path exists only for
registered types. Address types are distinct from endpoint types.

**Context:** D10 and D34 refer to the address type as the owner of the payload schema, but the
original design did not define an extension point for it. Hard-coding `ip` in the resolved view
would prevent other address types and would leave the docs’ “schema defined by the address
type” statement without an implementation.

**Reasoning:**

- Endpoint types and name types are already extension types; address types need the same
  ownership boundary.
- Providers and the framework should not duplicate payload validation.
- Generating `network.addresses.<type>` from the registry rejects unknown types at evaluation
  time instead of discovering them only in a resolver.
- A type-level `validate` function keeps payload schemas closed without teaching the resolver
  every built-in shape.
- `declarationOptions` lets providers reuse type payload options without making them mandatory
  for providers such as `inference`, which resolves from existing configuration.

**Consequences:**

- `extensions.addressTypes.ip` is a normal built-in registration.
- A provider `type` must be registered; providers with an unknown type fail evaluation.
- The resolved address option tree is generated from the registry, one option path per type.
- `ip` declares `ipv4` and `ipv6`, and its validator rejects unknown payload fields and empty
  payloads.
- Address type `resolvedOptions` may not redeclare `provider`, `input`, `tags`, or `intents`.
- Address types and endpoint types are separate registries even when a provider says its type
  backs an endpoint type.

## D39: Routes are framework-owned, not an address provider

> **Phase 8 refinement:** The framework still owns route realization and safety, but the **route
> declaration schema** is owned by network types such as `subnet`; there is no global
> `network.routes` config surface. See D69-D75.

**Decision:** routes are declared at `network.routes.<name>` at node and cluster scope. They are
not an address provider, not a provider input, and not a second provider registry. A gateway is
not a separate concept; it is the next hop of a default route (`0.0.0.0/0` or `::/0`).

**Context:** the address, endpoint, and name model had no way to express forwarding. Every
example had to fall back to hand-written NixOS configuration, and `src/deployment.nix` carried a
`# TODO: nameservers and gateway!`. The obvious alternatives were a `network.gateway` option, a
route address provider, or plain NixOS configuration.

**Reasoning:**

- A route has no name in the address namespace, no address type, no visibility, and no
  uniqueness rule. It is a property of the node's forwarding table, not of one address.
- A provider would duplicate the concept into all eight providers, because a route is not tied
  to how an address was produced.
- A provider would let `known` or `keepalived` imply forwarding. `known` records an address and
  configures nothing; a VIP does not create a route.
- A single `gateway` option cannot express several default routes with different metrics, routes
  to other networks, or policy routing. Routes cover all of them with one concept.
- Plain `networking.defaultGateway` requires `.interface` on networkd and generates a
  `40-<iface>` unit matched by kernel name, which `match` deliberately does not know.

**Consequences:**

- `routes` is a framework-owned path under `network` and is rejected as a provider name.
- A route does not create an address, a name, an endpoint, or a firewall rule.
- An address intent does not create a route.
- See [Routes](Routes.md).

## D40: The device belongs to the next hop, so it is `via.device`

**Decision:** the device is stated as `via.device`, not as a top-level `dev` sibling of `via`.
`via` has one form per next hop, and the device is an optional field on that form.

**Context:** a route needs a device only sometimes. Modelling the device as a sibling of the next
hop allowed states that mean different things depending on which field is set, and allowed a
device that contradicts the next hop.

**Reasoning:**

- The device says *how to reach this hop*, so it belongs to the hop.
- One object cannot contradict itself.
- "device without a next hop" becomes an honest link-scope route instead of a route whose meaning
  depends on which sibling is set.
- The off-link pairing (device plus `onlink`) becomes impossible to half-satisfy.

**Consequences:**

- `network.routes.<name>.dev` does not exist.
- `via = { device = <name>; };` with no next hop is a link-scope route.
- See [Routes](Routes.md#node-local-route-escape-hatch).

## D41: Devices are named, never tagged and never inferred

**Decision:** `via.device` accepts a plain device name only. There is no device tag selector, no
device registry, and no inference of the device from an address or from a provider input.

**Context:** two earlier drafts coupled the device to the address model. One inferred the device
from the address provider input via a provider `device` field; the other resolved `device` from
address tags. Both were reviewed and rejected.

**Reasoning:**

- The framework has no device definitions, and inventing them inside the address-provider
  contract re-creates the address/device coupling the model is trying to avoid.
- A next hop can arrive over a link that has no address at all, so the device cannot be derived
  from addresses in general.
- Inferring a device by subnet matching inside a node module recurses infinitely when the module
  also writes `networking.interfaces`; it is not a viable mechanism.
- The kernel already infers the device for an on-link next hop. Doing it again in Nix duplicates
  and can disagree with the kernel.
- Device names cannot be reliably validated: `match` has no kernel name, plain NixOS
  configuration can own a device, and a route may target a device no provider declares. A wrong
  name fails loudly at activation, which is the right place.

**Consequences:**

- No address provider gains a `device` field. See [D45](#d45-routes-add-no-field-to-the-address-provider-contract).
- The user must know device names.
- The device is stated only for an off-link next hop, an ambiguous prefix, or a link-scope route.
- See [Routes](Routes.md#node-local-route-escape-hatch).

## D42: `onlink` is derived, never declared

**Decision:** there is no `onlink` field. The framework emits `onlink` exactly when it states a
device whose prefixes do not contain the next hop.

**Context:** the kernel requires `onlink` when a device is stated and the next hop is outside that
device's prefixes, and rejects `onlink` without a device. Verified: `via` plus a device without
`onlink` fails with "Nexthop has invalid gateway"; `onlink` without a device fails with "Nexthop
device required for onlink".

**Reasoning:**

- Exposing it would duplicate one fact in two fields that are only ever set together.
- `onlink` is the only nexthop attribute that takes no value (`onlink 1` and `onlink true` are
  rejected), so it cannot travel through `options` the way `scope` or `src` can. Deriving it is
  the only way to support off-link gateways.
- Deriving it from prefix containment states the relationship once.

**Consequences:**

- No `onlink` option exists at any scope.
- The framework reads the device's prefixes from the resolved address view or from
  `config.networking.interfaces`; the latter is safe because the realization writes a unit, not
  the option.
- See [Routes](Routes.md#node-local-route-escape-hatch).

## D43: Cluster routes are inherited by the nodes that can realize them

> **Superseded by Phase 8:** Routes are network-type properties; binding is by network
> membership and per-membership overrides, not by a cluster route whose `via` selector happens
> to resolve. See D72.

**Decision:** a cluster-scope route is inherited by every node whose `via` selector resolves. A
node without a matching address does not get the route and does not fail. A cluster-scope route
must have a next hop, so a literal `via` and a link-scope route are node-scope only.

**Context:** a route declared once for a cluster should not have to be repeated per node, but not
every node can reach every next hop.

**Reasoning:**

- "Can realize" is exactly "the `via` selector resolves on this node", which is already computed.
- Silent skipping is the intended loose coupling.
- A literal `via` and a device-only route cannot filter nodes, so at cluster scope they would
  silently apply everywhere.

**Consequences:**

- A cluster route with a literal `via` is an error.
- A cluster route whose selector matches no node is inert, not an error.
- Node and cluster route names are independent.

## D44: Duplicate destinations are a metric decision, never an expansion

**Decision:** a `via` selector that matches several addresses is an error. Load sharing is
expressed explicitly with `nexthops`, which realizes one multipath route. An automatic "one route
per matched address" rule is not offered.

**Context:** the natural reading of "a tag matches several gateways" is one route per gateway. It
does not work: two routes for the same destination with the same metric are refused by the kernel.

**Reasoning:**

- Verified: the second `ip route add` for the same destination returns `RTNETLINK answers: File
  exists`, so the extra routes are silently lost.
- Making it work would require inventing metrics, which changes selection behaviour the user did
  not ask for.
- Multipath is the honest representation of "several equivalent next hops", and it is a single
  route with a nexthop list. Verified to work, including for a default route.
- Active/backup is already expressible as two routes with different metrics, and that distinction
  should stay explicit.

**Consequences:**

- An ambiguous tag selector is an error listing the candidates, suggesting `device`.
- `via` and `nexthops` are mutually exclusive.
- `nexthops` entries accept the same `via` forms plus `metric` and `weight`.
- See [Routes](Routes.md#subnet-gateways-and-routes).

## D45: Routes add no field to the address-provider contract

**Decision:** `AddressProviders.md` gains no route-related field. The previously drafted `device`
and `routes` provider hooks are withdrawn.

**Context:** an earlier draft added two optional provider fields so the framework could learn
whether a provider input is a device and let a provider realize routes natively.

**Reasoning:**

- Once realization is device-independent, neither field is needed.
- `routes` existed only to work around a `40-<dev>` unit colliding with a `match` provider's
  `.network` unit. Realizing through a systemd oneshot removes the collision, so the hook loses
  its purpose.
- A provider hook would put a third responsibility on the address contract for no gain.
- [D15](#d15-address-providers-are-the-only-provider-concept) is preserved trivially: routes are
  not a provider at all.

**Consequences:**

- No provider documents which routes it realizes.
- The framework owns realization for every provider and every backend.
- See [D46](#d46-routes-are-realized-by-a-systemd-oneshot).

## D46: Routes are realized by a systemd oneshot

**Decision:** routes are realized by one framework-owned systemd service that runs `ip route
replace`, ordered like `networking.localCommands`. The framework never writes
`networking.interfaces` or `systemd.network.networks` for routes.

**Context:** the natural NixOS realization is `networking.interfaces.<dev>.ipv{4,6}.routes`, with
`systemd.network.networks.<input>.routes` for a matched device.

**Reasoning:**

- **`networking.interfaces` can disable a provider.** Verified: with a `match` unit `lan` and a
  route written through `networking.interfaces.eth0`, nixpkgs emits both `40-eth0` and `lan`.
  networkd applies the first matching file alphanumerically, so `40-eth0` wins and `lan`'s
  addresses are never applied. A route must never be able to disable addressing.
- `networking.interfaces` needs a kernel device name, so it cannot express a device-independent
  route.
- The nixpkgs option breaks `metric` on networkd (`Metric = "100"` is a string and is rejected).
- `ip route` supports every attribute the model exposes, on both backends, including `onlink`.
- `networking.localCommands` already realizes commands this way on both backends, so the pattern
  is proven.
- Writing a unit rather than the option makes it safe for the route module to *read*
  `config.networking.interfaces` for `onlink` derivation; reading and writing the same option
  recurses.

**Consequences:**

- Routes no longer reach the installation ISO automatically; the unit is copied explicitly.
- On networkd the framework sets `ManageForeignRoutes = false`, because networkd otherwise
  removes routes it did not configure.
- `metric` works on networkd here, unlike the nixpkgs option.
- See [Routes](Routes.md#realization-and-safety).

## D47: A cluster name is not a route destination, a cluster network is

> **Superseded by Phase 8:** The minimal prefix-set `network.networks` model is replaced by the
> `extensions.networkTypes`/`subnet` model. A route destination is a subnet network reference or
> CIDR of the same address type. See D69-D72.

**Decision:** `destination` is a CIDR or `{ network = <name|{tags}>; }` naming a **cluster
network**. A bare cluster name is not a destination. A cluster network is a named set of prefixes
with tags and nothing more.

**Context:** the natural shorthand for "route to the other cluster" is the cluster name. Cluster
networks were a deferred concept, and a minimal form was needed for routes to reference prefixes
by name.

**Reasoning:**

- A cluster name does not determine a prefix. One cluster can be reachable over several prefixes,
  and the same cluster can be reached over different prefixes from different nodes, so a cluster
  name is ambiguous exactly where precision is needed.
- A cluster network is a named set of prefixes, which is what a destination needs.
- Restricting the implementation to a name, a CIDR list, and tags promises nothing that
  [Cluster Networks](ClusterNetworks.md) forbids: no overlay, no address generation, no DNS, no
  routing protocol. Its open questions stay open.
- Keeping the CIDR form valid means no route needs a network declaration.

**Consequences:**

- `clusters.<c>.network.networks.<name> = { cidrs; tags; }` exists at cluster scope.
- A network destination expands to one route per CIDR.
- A network without `cidrs` is an error.
- `ClusterNetworks.md` remains deferred and is not superseded.

## D48: Cross-cluster next hops are supported

> **Superseded for Phase 8:** The subnet network route model uses gateways declared in the
> same network; arbitrary cross-cluster `via.cluster` selectors are not part of this phase. A
> cross-cluster next hop must be declared as a gateway/address in the relevant network.

**Decision:** `via` accepts an optional `cluster` qualifier on `{ address }` and `{ tags }`.
`cluster` defaults to the node's own cluster.

**Context:** an earlier draft recorded a cross-cluster next hop as a limitation requiring a
literal address, on the assumption that address resolution is per cluster.

**Reasoning:**

- Verified: a node in cluster `lab` can read
  `clusters.other.machines.gw.network.addresses.ip` through `config.clusterConfig`.
- Verified: two clusters reading each other's views does not recurse.
- A gateway for another cluster is a normal topology, so modelling it as a literal would push a
  maintained fact back into hand-written configuration.

**Consequences:**

- No literal is needed for a cross-cluster next hop.
- Selector rules are unchanged: exactly one match, no fallback.
- See [Routes](Routes.md#subnet-gateways-and-routes).

## D49: A route does not provide internet access

**Decision:** a route alone does not make internet access work. NAT and DNS resolvers are out of
scope for the routes phase, and no documentation may claim otherwise.

**Context:** "can I reach the internet with this?" was an explicit review question. A default
route, an off-link gateway, active/backup uplinks, and load sharing are all expressible, so it is
tempting to call internet routing solved.

**Reasoning:**

- A default route does not let a private network out; that needs NAT.
- A route does not provide resolvers, and `src/deployment.nix` still has an outstanding
  `# TODO: nameservers and gateway!`.
- Multipath routing usually needs `networking.firewall.checkReversePath` adjusted.
- The project has already been bitten by a documentation overclaim: the examples promised
  `ping vm1` while DNS was a no-op.

**Consequences:**

- `Routes.md` states the limitation in "what routes do not do".
- The routes phase does not close the `# TODO` on nameservers.
- NAT and resolvers need their own phase or decision.

## D50: A link-scope route is local reachability, not a gateway

**Decision:** `via = { device = <name>; };` with no next hop declares a link-scope route: the
destination prefix is directly attached to that device. It is documented as local reachability,
not as a way to reach the internet.

**Context:** the form reads like "send this out that device", which suggests an uplink.

**Reasoning:**

- Verified: `ip route add <cidr> dev d1` stores as `dev d1 scope link`, meaning the prefix is on
  that wire. No router is consulted.
- It is genuinely useful for local topologies: a prefix behind a bridge, a tunnel's remote side,
  a directly attached segment.
- Presenting it as a gateway would make users expect it to reach a router, which it cannot.

**Consequences:**

- It is valid and useful, and documented for what it does.
- It is node-scope only, because it has no next hop to select nodes by.
- See [Routes](Routes.md#node-local-route-escape-hatch).

## D51: A faulty route must not cost a node its connectivity

**Decision:** route realization is per-route isolated. The unit waits for next-hop readiness,
pre-flushes only its own routes, applies every route independently, and exits non-zero if any
route failed. It never aborts at the first failure.

**Context:** the first draft ran `ip route replace` for every route in one `set -e` script.
Probing `ip route` showed that this is dangerous in two ways: the script aborts at the first
failure, so every later route — including a default route — is never applied; and a pre-flush
followed by a failure can leave the node with **no** default route at all.

**Reasoning:**

- Verified: under `set -e`, route A is applied, route B fails, and route C is never attempted.
- Losing internet access because one unrelated route was mistyped is unacceptable.
- A bounded readiness wait separates "addresses are not up yet" from "the configuration is wrong".
  Verified: `ip route get <next-hop>` reports `Network is unreachable` before the on-link address
  exists and succeeds after, and a bounded retry loop converges.
- Exiting non-zero after applying everything gives both outcomes: maximum working configuration
  and a loud failure in `systemctl --failed`.
- A multipath route is atomic on its own. Verified: one unreachable member installs no nexthop
  and leaves the existing route untouched.

**Consequences:**

- A next hop that never becomes reachable is reported as unreachable, not as a config error.
- The unit's exit status reflects "some route failed", not "the unit is broken".
- Tests must cover: one bad route does not prevent the default route or later routes.
- See [Routes](Routes.md#realization-and-safety).

## D52: The framework owns exactly its own routes, marked by a private `proto`

**Decision:** framework-realized routes carry a dedicated `proto` value as an ownership marker.
The pre-flush deletes only routes with that marker, scoped by `(proto, table)`. The marker is
internal and not user-configurable.

**Context:** a declaration changes and old routes must disappear, but a route must not delete
routes it does not own.

**Reasoning:**

- Verified: `ip route replace` does **not** remove a route whose declaration was renamed, because
  it matches on destination and metric, not on the declaration name. Without a pre-flush, removed
  or renamed declarations leave stale routes forever.
- Verified: a route with a different `proto` survives a `flush proto <ours>`, so an operator's,
  `keepalived`'s, a routing daemon's, or another tool's routes are safe.
- Verified: `proto` can be combined with `table`, and a flush scoped to both leaves unrelated
  tables alone.
- Verified: an unscoped `ip route show proto` filter is unreliable, so every query and flush must
  be scoped to `(proto, table)`.
- Verified: `ip route del` on an absent route exits non-zero, so teardown must ignore it to stay
  idempotent.

**Consequences:**

- Routes are created, updated, replaced, and deleted precisely.
- A renamed declaration is cleaned up on the next activation.
- The marker never appears in user-facing configuration.
- See [Routes](Routes.md#realization-and-safety).

## D53: `nexthops` entries are `via` forms directly

**Decision:** entries in `nexthops` are the same forms `via` accepts, not objects with a nested
`via` key. Each entry additionally accepts `weight` and `metric`.

**Context:** the first draft wrote `nexthops = [ { via = "…"; } … ]`, which nests the same concept
twice.

**Reasoning:**

- `nexthops` is a list *of next hops*, so each element already is a next hop. Repeating `via`
  inside adds a level that carries no meaning.
- The forms stay identical to `via`, so there is one vocabulary to learn.
- It removes a special case from validation and resolution.

**Consequences:**

- `nexthops = [ "192.168.122.1" { address = "gw2"; } ]`.
- Each entry follows the same rules as `via`, including the optional `device`.
- See [Routes](Routes.md#subnet-gateways-and-routes).

## D54: A cluster route may not state a device

> **Superseded by Phase 8:** Network routes use subnet gateways and are node-independent by
> construction; device/off-link/link-scope routes are confined to the node-local `hostRoutes`
> escape hatch. See D72.

**Decision:** a cluster-scope route must not use `via.device`. A route that needs a device is
declared at node scope.

**Context:** a kernel device name is a node-local fact, and cluster routes are inherited by many
nodes.

**Reasoning:**

- The same address may live on `eth0` on one node and `ens3` on another, so a cluster-wide device
  name is a promise the model cannot keep.
- Node-scope declaration is already the escape hatch for node-local facts, and the rule is the
  same one that makes a literal `via` and a link-scope route node-scope only.
- Failing at evaluation is better than failing at activation on one node out of many.

**Consequences:**

- `via.device` at cluster scope is a validation error.
- This completes the list of node-scope-only forms: literal `via`, link-scope route, `via.device`.
- See [Routes](Routes.md#network-membership-binding).

## D55: `table` ships with `rules` in a later policy-routing phase

**Decision:** `table` is not part of the routes phase. It is deferred to a policy-routing phase
that also adds `ip rule` support.

**Context:** `table` was drafted as a simple field. Probing showed it is not a simple field.

**Reasoning:**

- Verified: a route in a non-main table is **invisible** to ordinary lookups. Adding
  `10.60.0.0/16 table 100` and then looking up a destination inside it returns `Network is
  unreachable` until an `ip rule … lookup 100` exists.
- Shipping `table` alone would let users write configuration that looks valid and silently does
  nothing, which is worse than not offering it.
- Policy routing needs three things together: routes in a table, rules selecting it, and
  `ManageForeignRoutingPolicyRules = false` on systemd-networkd, which otherwise removes foreign
  rules just as `ManageForeignRoutes` removes foreign routes.
- Deferring keeps this phase's failure and ownership model simple, because the pre-flush stays
  scoped to the main table.

**Consequences:**

- `table` is rejected in this phase and documented as deferred.
- A later phase must add `rules` and disable `ManageForeignRoutingPolicyRules`.
- See [Routes](Routes.md#what-routes-do-not-do).

## D56: Route values are never spliced into the realization script

**Decision:** every value that reaches the route realization script is rendered as a separate
argument and quoted with `lib.escapeShellArgs`. Nothing is string-concatenated into a command
line. Values are additionally constrained by pattern, and the ownership `proto` is a numeric
literal the framework controls.

**Context:** the realization is a shell script that runs as root, built from resolved values. A
device name is a plain Nix string, so `device = "eth0; touch /x";` is a valid declaration.

**Reasoning:**

- Verified: an unquoted value containing `;` executes the following command. A device name or an
  `options` value is therefore a root code-execution vector.
- Verified: single-quoting each argument prevents it. Quoted values do not undergo command
  substitution, and the single-quote escape cannot be used to break out.
- Pattern constraints are defence in depth: they reject the characters that would matter even if
  quoting were later lost in a refactor.
- The ownership marker must not be configurable, or a user could make the framework delete
  another tool's routes.

**Consequences:**

- `device` matches `[A-Za-z0-9_.:@-]+`; `options` keys match `[A-Za-z][A-Za-z0-9-]*`; `options`
  values match `[A-Za-z0-9_.:/@%+-]*`.
- Whitespace, quotes, `;`, `&`, `|`, `` ` ``, `$`, `<`, and `>` are rejected.
- A test must prove that an injected device name or option value cannot execute a command.
- See [Routes](Routes.md#realization-and-safety).

## D57: The readiness gate tests on-link resolvability, not resolvability

**Decision:** the readiness gate accepts a next hop only when `ip route get` resolves it **without**
traversing a gateway. A next hop that resolves only through a gateway is off-link and requires
`via.device`.

**Context:** the previous draft waited until `ip route get <next-hop>` succeeded.

**Reasoning:**

- Verified: that check is defeated by the default route it is meant to protect. With no default
  route, an off-link next hop reports `Network is unreachable`; as soon as any `/0` exists, the
  same next hop resolves through it and the gate passes.
- Verified: `ip route get` prints ` via <gateway>` only when the lookup traverses a gateway, so
  the absence of ` via ` is a reliable on-link test.
- The corrected rule matches the model: an off-link next hop must state a device anyway, so
  treating it as "not ready" is consistent rather than a special case.

**Consequences:**

- A next hop that never becomes on-link is reported as unreachable, not as a config error.
- The gate no longer depends on whether a default route happens to exist.
- See [Routes](Routes.md#realization-and-safety).

## D58: A route may not capture the node's own connected prefixes

**Decision:** a route whose destination equals or contains one of the node's own connected
prefixes is rejected unless explicitly marked intentional.

**Context:** a declaration is just a destination and a next hop, and `ip route replace` will
happily overwrite a kernel connected route.

**Reasoning:**

- Verified: declaring `10.99.0.0/24` replaces the kernel's connected route for that subnet, after
  which an on-link peer is reached through the declared gateway instead of directly.
- That can lock a node out of its own management network, which is a self-inflicted outage with no
  warning.
- The kernel will not protect the user here, so the framework must.

**Consequences:**

- The error names the connected prefix that would be shadowed.
- An explicit opt-in exists for the rare intentional case.
- See [Routes](Routes.md#realization-and-safety).

## D59: Two routes for the same destination and metric are rejected

**Decision:** two realized routes for the same `(destination, metric)` on one node are rejected,
naming both declarations.

**Context:** route names are unique per scope, but uniqueness is per name, not per destination.

**Reasoning:**

- Verified: `ip route replace` of the same destination and metric overwrites without error, so the
  winner is decided by Nix attribute order.
- Silent last-writer-wins is the worst possible outcome: the configuration looks correct and the
  behaviour is arbitrary.
- The kernel cannot detect this for the framework, because each `replace` is individually valid.

**Consequences:**

- The error names both declarations and the shared destination.
- Distinct metrics remain the supported way to express preference.
- See [Routes](Routes.md#realization-and-safety).

## D60: `options` is an allowlist, not free-form

**Decision:** `options` accepts a fixed set of keys with validated values. `table`, `onlink`,
`via`, `dev`, `nexthop`, and `proto` are rejected outright.

**Context:** `options` was documented as free-form `key value` passed to `ip route`.

**Reasoning:**

- Verified: `ip route` accepts `table 100` and `src …` through the same mechanism, so a free-form
  `options` makes every other rule optional.
- Without an allowlist, the deferral of `table` ([D55](#d55-table-ships-with-rules-in-a-later-policy-routing-phase))
  would be a documentation promise rather than an enforced rule.
- An allowlist also closes the injection surface described in
  [D56](#d56-route-values-are-never-spliced-into-the-realization-script).

**Consequences:**

- Allowed keys: `scope`, `src`, `mtu`, `advmss`, `initcwnd`, `initrwnd`, `hoplimit`, `congctl`,
  `quickack`.
- An unknown key is rejected by name, and the error points at the phase that will add it.
- See [Routes](Routes.md#route-fields-and-validation).

## D61: `type` is restricted to `unicast`

**Decision:** `type` accepts only `unicast` in this phase.

**Context:** `ip route` offers `unicast`, `local`, `broadcast`, `multicast`, and the
blackhole/unreachable/prohibit families.

**Reasoning:**

- Verified: `type = "local"` makes a remote prefix resolve as a **local** address on the node, so a
  declaration can impersonate the node's own addresses.
- `broadcast` and `multicast` change how the prefix is treated for those traffic classes, which is
  not what a route declaration is for.
- `unicast` is the default and the only value this model needs.

**Consequences:**

- Any other value is rejected.
- The remaining types are deferred until there is a concrete use case and a documented warning.
- See [Routes](Routes.md#route-fields-and-validation).

## D62: IPv6 is unverified until the off-link path is proven

> Superseded by [D67](#d67-ipv6-off-link-is-verified).

**Decision:** IPv6 support is documented as unverified. The realization selects the family from the
parsed destination (`ip route` versus `ip -6 route`), and the off-link `via.device` plus derived
`onlink` path must be verified for IPv6 before it is claimed.

**Context:** the design was verified against IPv4 only, and symmetry was assumed.

**Reasoning:**

- Verified: plain `ip route` does not select a family; `ip -6 route` is required.
- The IPv6 off-link probe failed with `Nexthop has invalid gateway or device mismatch` under a
  device carrying a different prefix, so the derivation rule is not confirmed for IPv6.
- Assuming symmetry and being wrong would produce a documented feature that does not work, which
  is the failure mode this project has already been bitten by.

**Consequences:**

- The family is selected explicitly from the destination.
- IPv6 is marked unverified in the backend table until a probe proves the off-link path.
- See [Routes](Routes.md#realization-and-safety).

## D63: The readiness gate branches on whether a route states a device

**Decision:** a route that states a device is gated on the device existing (`ip link show dev`),
not on on-link resolvability. A route that omits a device is gated on on-link resolvability.

**Context:** the first implementation applied the on-link test to every route. `via.device` plus
derived `onlink` is the documented way to express an off-link next hop, so the gate rejected the
one form the model exists to express.

**Reasoning:**

- Verified in a network namespace: with a default route present, `ip route get 203.0.113.9`
  reports ` via 192.168.122.1`, the gate saw ` via ` and set `failed=1`, and the route was never
  applied — while `ip route replace 10.9.0.0/16 dev d0 via 203.0.113.9 onlink proto 240` applied
  fine.
- A stated device means the next hop is *meant* to be off-link, so on-link resolvability is the
  wrong question. The right question is whether the device exists yet.
- Verified: `ip link show dev d0` succeeds for a present device and fails for a missing one.

**Consequences:**

- The off-link feature is usable again.
- A route gated out now sets `failed=1`, so the unit reports the failure instead of exiting 0.
- See [Routes](Routes.md#realization-and-safety).

## D64: The readiness gate retries within a bounded window

**Decision:** the gate retries a bounded number of times (50 attempts, 0.2 s apart) before
reporting a next hop as unreachable. An off-link result fails immediately rather than retrying.

**Context:** `Routes.md` and D57 promised a bounded window, but the implementation did one
`ip route get` with no retry. The route unit is ordered before `network.target` and does not order
against the per-interface address units, so it can run before the address exists.

**Reasoning:**

- Verified ordering in the built system: `clusterconfig-routes` has `after = [ network-pre.target ]`
  and `before = [ network.target ]`; `network-addresses-eth0` has
  `after = [ network-pre.target sys-subsystem-net-devices-eth0.device ]`. The route unit does not
  order against the address unit. The original `wantedBy = [ network.target ]` was later changed
  to `multi-user.target` by D84 because `network.target` refuses manual starts and therefore did
  not pull a newly enabled route unit in during `nixos-rebuild switch`.
- Verified in a network namespace: with no address configured, `ip route get 192.168.122.1` returns
  `Network is unreachable`, the gate saw no ` via ` and passed, and the apply failed with
  `Nexthop has invalid gateway`. The route was never installed.
- With `networking.defaultGateway` present this is masked, because NixOS installs the gateway
  during address configuration. It becomes a boot-time outage the moment a node relies on the
  route unit for its default route.
- Verified: a loop that retries while `ip route get` fails, fails immediately on ` via `, and
  succeeds on a device-only result converges when the address arrives late.

**Consequences:**

- A node can rely on the route unit for its default route.
- A next hop that never becomes reachable is reported as unreachable, not as a configuration
  error.
- See [Routes](Routes.md#realization-and-safety).

## D65: A literal next hop is the `ip` field on `via`

**Decision:** a literal next-hop address is written as `via = { ip = "<address>"; };`. The bare
string `via = "<address>";` stays as shorthand for it. `address` keeps its meaning as an address
entry name under `network.addresses.ip`.

**Context:** the documented off-link example was
`via = { address = "203.0.113.9"; device = "eth1"; };`, which throws because `address` is a name
selector. There was no way to write "literal IP + device", and the off-link next hop is the one
case that needs a device.

**Reasoning:**

- The framework's `bind = { address = "primary"; }` means a name reference, so `address` cannot
  also mean a literal.
- NixOS `networking.defaultGateway = { address = "131.211.84.1"; interface = "enp3s0"; }` means a
  literal, which is the familiar form for a NixOS user. The two precedents conflict; one meaning
  had to win.
- `ip` reads like the command it produces (`ip route ... via 203.0.113.9 dev eth1`).
- Alternatives considered: `literal` (keeps `address` = name, but a programmer's word),
  `addressName` (flips the meaning, breaks `bind`), `named`/`literal`/`tags` (cleanest symmetry,
  breaks `bind`). Rejected: `gateway`, `nexthop`, `static`, `host`, `target`, and implicit
  disambiguation.
- The namespace overlap with `network.addresses.ip` is handled in the docs and in error hints.

**Consequences:**

- Exactly one of `ip`, `address`, and `tags` identifies a next hop.
- `ip` must parse as a host address, not a prefix; `cluster` is rejected with `ip`.
- A literal IP written into `address` errors with a hint pointing at `ip`; a name written into `ip`
  errors with a hint pointing at `address`.
- `nexthops` entries accept the same forms.
- See [Routes](Routes.md#node-local-route-escape-hatch).

## D66: A framework default route may not coexist with a NixOS default gateway

**Decision:** a `network.routes` route whose destination is `0.0.0.0/0` or `::/0` while
`networking.defaultGateway` or `networking.defaultGateway6` is set for the same family fails an
assertion naming both mechanisms.

**Context:** `ip route replace` matches on destination and metric, not on `proto`, so a framework
default route silently replaces a NixOS `networking.defaultGateway`.

**Reasoning:**

- Verified in a network namespace: the NixOS-managed default (`proto static`) is gone after the
  route unit runs `replace`, and a framework route with a different gateway silently moves
  traffic.
- The scoped pre-flush does not help: it removes only `proto 240`, and the takeover happens in the
  `replace`.
- Refusing the combination is strictly safer than the status quo, where the route silently wins.

**Consequences:**

- Keep one mechanism per destination: remove the NixOS gateway, or declare a non-default route.
- The guard runs as a node assertion so it can read the NixOS gateway options; reading them does
  not recurse because the route module writes only `systemd.services`.
- See [Routes](Routes.md#realization-and-safety).

## D67: IPv6 off-link is verified

**Decision:** IPv6 is no longer documented as unverified. The off-link `via.device` plus derived
`onlink` path is verified for IPv6.

**Context:** D62 marked IPv6 unverified because the off-link probe failed.

**Reasoning:**

- Verified in an unprivileged network namespace:
  `ip -6 route replace fd00:9::/48 dev eth0 via fd00:1::9 onlink proto 240` installs
  `fd00:9::/48 via fd00:1::9 dev eth0 proto 240 metric 1024 onlink pref medium`.
- The earlier probe failed because the device carried a different prefix, not because the
  derivation rule was wrong.

**Consequences:**

- D62 is superseded.
- See [Routes](Routes.md#realization-and-safety).

## D68: Resolved binds normalize wildcard and loopback to family addresses

> **Extended by Phase 8:** Bind still normalizes to a family map, but address types are now
> concrete `ipv4`/`ipv6` types, `ipFamily` constrains both target and bind, and explicit tag
> selection returns at most one address per allowed address type. See D73.

**Decision:** built-in `ip` and `hostname` endpoints resolve the per-node bind to:

```nix
{
  mode = "any" | "loopback" | "address";
  ipv4 = { address = "..."; } | null;
  ipv6 = { address = "..."; } | null;
}
```

`"any"` resolves to `0.0.0.0` / `::`, `"loopback"` to `127.0.0.1` / `::1`, and an address
selector copies its configured IPv4 and IPv6 families. The endpoint-level `bind` remains the
declaration; the normalized value lives at `servingNodes.<node>.bind`.

**Context:** the resolved view previously exposed `"any"` and `"loopback"` strings directly,
forcing every service module to branch on declaration syntax and convert them to listener
addresses. A service should consume resolved listener data, not the endpoint declaration
vocabulary.

**Reasoning:**

- `0.0.0.0` and `127.0.0.1` are standard IPv4 listener realizations, but they are not
  universal: IPv6 and dual-stack services need `::` and `::1`, and some services use `*`, an
  empty host, multiple listeners, or socket activation instead.
- Keeping `mode` preserves the semantic declaration for services that need to translate it to
  their own configuration syntax, while `ipv4` and `ipv6` give literal addresses to services
  that can use them directly.
- A bind address is a listener property, not a node address. Adding synthetic wildcard or
  loopback entries to `network.addresses` would pollute selectors, names, and routes.
- D29 validation needs the selected source address and its visibility; it continues to use the
  declaration source before normalization.

**Consequences:**

- Services use `bind.ipv4.address` or `bind.ipv6.address` instead of parsing `"any"` and
  `"loopback"`.
- Bind family payloads are `{ address = "..."; }`; routing prefix length is not part of a
  listener bind.
- Wildcard and loopback are resolved per family, not represented by one address string.
- Extension endpoint types own their `nodeData`; built-in types use the normalized shape, and
  extension types that expose a bind should follow the same convention.
- The declaration `bind` is still present in the resolved endpoint for inspection; per-node
  values are authoritative under `servingNodes`.

## D69: Address types are split into `ipv4` and `ipv6` with placements

> **Updated by D79:** Standalone IP addresses may set `prefixLength` manually; network placements
> link it from the network instead of accepting a manual prefix.

**Decision:** The single built-in `ip` address type is replaced by separate `ipv4` and `ipv6`
address types. Each address declaration is single-family and has no declaration-level
`ipv4`/`ipv6` wrapper or `prefixLength`; network membership supplies family/prefix validation.
Address types declare allowed declaration locations with `placements = [ "network" "standalone" ]`
(IP types allow both; `placements = [ "standalone" ]` covers node-local/network-independent types
such as Unix sockets; a future type may allow only `network`).

**Reasoning:**

- One IP address belongs to one subnet and one address family; carrying both families in one
  address leaf duplicated the subnet model and allowed family/prefix contradictions.
- A split type keeps address payloads closed, makes provider concrete-type validation explicit,
  and is consistent with one-address-type-per-network.
- `placements` expresses the two declaration locations structurally and avoids mixed
  booleans/three-state naming.

**Consequences:**

- Dual-stack nodes declare separate addresses in separate networks (for example `lan4` and
  `lan6`) and separate names/addresses.
- Endpoint types declare which concrete address types they accept; the built-in `ip` endpoint
  accepts `ipv4`/`ipv6`.
- Standalone addresses live under `network.<addressType>...` and are external/network-independent.
- References and `nodeAddress` preserve the concrete address type/network.
- Declarations cannot express a v6 payload in a v4 subnet or a conflicting prefix length.

## D70: Network types are extensions; one address type per network instance

**Decision:** Add `extensions.networkTypes` alongside the other extension registries. A network
type declares an `addressTypes` list of registered address-type names, its declaration/resolved
schema, membership/payload validation, and optional capabilities such as gateways/routes. Each
network instance chooses exactly one `addressType` from that list. Built-in `subnet` is a
network type with one CIDR; `network.networks.<type>.<name>` declares cluster networks and
`network.networks.<name>` declares node membership. Network names are cluster-unique across
types.

**Reasoning:**

- A subnet is the L3 prefix/address-family unit; mixing address families in one network makes
  prefix, gateway and route-family validation ambiguous. Dual-stack is two networks.
- Network types consuming address types (one-way) avoids circular dependencies; address types
  only declare `placements`, not a particular network type.
- The network type owns its payload and capability; not all networks need routes or gateways.

**Consequences:**

- An unloaded/invalid address type in `networkTypes.<type>.addressTypes` is an error naming the
  missing type and loaded types.
- Network route/gateway schema is owned by the network type (`subnet`), not by a framework-global
  route config.
- A node membership block contains provider declarations and route overrides; membership exists
  even without an address for DHCP/SLAAC/route-only nodes.

## D71: Address providers live in network memberships or standalone address-type roots

**Decision:** Network-bound address-provider declarations live inside the node membership block
`network.networks.<name>.<provider>...`; address type/family/prefix are inferred from the
network's type. Standalone addresses live under `network.<addressType>.<provider>...` and have no
network membership. Provider declarations from multiple memberships/standalone roots are
flattened and merged per node/provider/input; shared input options must agree and address names
remain unique per node across all placements.

**Consequences:**

- The node membership block is the attachment point for interfaces/addresses and route policy.
- Provider names no longer collide at the network root; they live inside memberships or address
  type roots. Address type names are reserved at the network root and validated against
  framework namespaces.
- Network-bound host-interface addresses derive their prefix from the subnet network; standalone
  configured interface addresses supply an explicit prefix; external known/VIP/endpoint addresses
  may be standalone without one.
- `reference` stays in the same network; `nodeAddress` preserves the source network/type.

## D72: Routes are network-type properties; node host routes are a separate escape hatch

**Decision:** The framework does not define a global `network.routes` cluster/node config. The
built-in `subnet` network type owns `gateways` and `routes`, resolves them per node, and realizes
them on member nodes. The framework owns a reusable route-realization engine and safety guards.
Node memberships can disable (`null`) or shallow-patch inherited routes. Genuinely host-local
special routes use a separate node-only `network.hostRoutes` escape hatch with literal/device/
off-link/link-scope forms.

**Reasoning:**

- Routes and gateways depend on local subnet reachability; the subnet/network type is the right
owner.
- Membership binding is explicit and avoids selector-based cluster-route inheritance.
- Host-local exceptions remain possible without leaking device/off-link concepts into the
  cluster network abstraction.
- The Phase 7 realization engine, ownership marker, readiness gate, failure isolation, and guards
  remain reusable unchanged in substance.

**Consequences:**

- Network gateways can be literal IPs or same-network address/tag selectors; keepalived VIPs can
  be gateways when a router service forwards traffic.
- Gateway resolution is per node; missing gateway/route/gateway family/type errors are explicit.
- A node in multiple networks with default routes must disable/patch one; duplicate guards run
  across inherited and host routes.
- Old cluster/node `network.routes`, selector inheritance, and cross-cluster `via.cluster`
  surface are removed.

## D73: `ip` endpoints select typed addresses and use family-map targets/binds

**Decision:** The built-in `ip` endpoint accepts `ipv4`/`ipv6` address types and exposes
`ipFamily = "any" | "ipv4" | "ipv6"` (default `any`) affecting both target and bind resolution.
Name selectors resolve one address/type; tag selectors resolve at most one address per accepted
address type and at least one overall. One logical target per serving node/cluster carries
`addresses = { ipv4 = <resolved address> | null; ipv6 = ... }` (Option A). Bind normalizes to the
same family map, with `mode = "any" | "loopback" | "address"`; defaults for node targets bind all
selected target addresses. D29 local constraints are applied per selected target address/type.

**Consequences:**

- Dual-stack endpoints remain one endpoint/target/name; services read `target.addresses.ipv4` and
  `bind.ipv4.address` with `ipv6` symmetric/null when absent.
- Tag selection adding a new family can expand an endpoint to dual-stack; `ipFamily` restricts it
  explicitly.
- Every local target address must be covered by a matching bind type; `"any"` is invalid for
  local node/loopback targets; mixed local/non-local selection is rejected.
- `bind = "any"` with `ipFamily = "ipv4"` emits only `ipv4`.

## D74: Names aggregate typed addresses; DNS emits A/AAAA

**Decision:** Name entries carry `addresses` as a list of typed single-family resolved addresses.
A name may aggregate both `ipv4` and `ipv6`. DNS emits A for `ipv4` and AAAA for `ipv6`; dual-
stack names emit both. Name providers declare/filter supported address types explicitly; no
provider may fabricate a different type, and an entry with no supported address type is omitted/
not provided.

**Consequences:**

- Dual-stack endpoint names resolve to both A and AAAA records (or hosts lines for `simple-dns`).
- Same-name contributions across address types are additive; same-type conflicts remain errors.
- Node-name selection uses all eligible typed node addresses excluding `loopback`/`node`
  visibility.

## D75: External addresses are standalone; aliases stay in the same network

> **Updated by D79:** Standalone configured interface addresses are allowed when they supply an
> explicit `prefixLength`; they are not restricted to subnet networks.

**Decision:** There is no reserved `"external"` network string in the structural model.
Addresses declared outside network memberships are standalone/external under the address-type
root `network.<addressType>...`. A configured interface address that needs a prefix must belong
to a subnet network instead. `reference` aliases must stay in the same network (or both
standalone), inherit the target network when omitted, and target concrete providers one level
deep. `nodeAddress` preserves the source network and concrete type.

**Consequences:**

- External VIP/cloud/load-balancer/endpoint-only addresses can exist without a cluster subnet.
- Addresses cannot silently join a network via a reference or alias.
- Standalone addresses have no derived prefix and no network route membership.

## D76: Gateways may reference same-network addresses, including router VIPs

**Decision:** A `subnet` gateway may be a literal host IP inside the subnet CIDR, a named address
in the same network, or a tag selector over addresses in the same network. Address/tag selectors
resolve per node against node and cluster addresses of that network, requiring exactly one
matching address; a missing match is an error on a member using the route unless overridden.
Gateway references cannot point to standalone/external addresses or another network. A keepalived
VIP can be referenced as a gateway when a router service actually forwards traffic.

**Consequences:**

- Per-node router addresses and shared HA router VIPs are both expressible without making a
  gateway a service cluster address.
- The framework does not enable forwarding/NAT/firewall or verify gateway health; forwarding is
  the router service's responsibility.
- Route family must match the subnet address type; IPv4 gateways/routes live on IPv4 subnets,
  IPv6 on IPv6 subnets.


## D77: Deployment targets use literals or node address selectors; no `{hostname}` sentinel

**Decision:** `deployment.targetHost` accepts a literal hostname/IP, `null` (no remote target),
or a node-scope address selector `{ address = "name"; }` / `{ tags = [ ... ]; }` resolved
against that node's own addresses, requiring exactly one match. Cluster addresses and other
nodes' addresses are not valid machine deployment targets. The literal string `"{hostname}"`
special case is removed.

**Context:** `{hostname}` was a ClusterConfig-internal placeholder passed as Colmena's default
`name`; it was undocumented and resolved inconsistently (`networking.hostName` in Colmena,
node name in deploy/nixosAnywhere/secret-service).

**Reasoning:**

- A deployment target identifies one node; address selectors should resolve node-scope addresses
  like other selectors.
- A cluster/VIP address can move, making create/format/deploy destructive-to-wrong-node risk;
  literal hostname/IP covers a deliberate bastion alias.
- Future VM/container backends need explicit host/proxy deployment semantics, not loose
  cross-node address selection in `targetHost`.
- Removing the magic string avoids leaks from the Colmena option default and prepares a future
  split from Colmena.

**Consequences:**

- Node deployment target selectors have exactly-one-node-address semantics.
- `targetHost` defaults to `null`; remote deployment requires explicit configuration.
- `{hostname}` special cases are removed from deploy/create/format, Colmena, and secret-service
  tooling.

## D78: Cluster addresses use network placement; resolved networks group addresses

**Decision:** Cluster-scope address providers follow the same placement rules as node
providers: network-bound cluster providers are declared inside the cluster network declaration
and standalone cluster providers under `network.<addressType>...`. Resolved network views expose
`members` and grouped resolved `addresses` (`cluster` plus per-member `nodes`), while names are
not duplicated into network views initially.

**Consequences:**

- Cluster `keepalived`/`known`/`reference`/`nodeAddress` addresses can be network-bound or
  standalone; configured standalone addresses supply prefixes manually.
- `nodeAddress` preserves the source network/type and must match the network when network-bound.
- Same provider/input declarations across networks merge provider options while VIP addresses
  retain their network context.
- Network resolved views are derived from the cluster/node address views; future name references
  can be added without duplicating name entries.

## D79: Network-linked address fields and standalone prefixes

**Decision:** Address types may declare `networkLinkedFields` and network types may provide
`deriveAddress` for those fields. In a network placement linked fields are forbidden on the
address declaration and provided by the network type (for subnet: `prefixLength` from CIDR). In
standalone placement no network derivation occurs; configured interface providers require an
explicit `prefixLength`, while unconfigured known/VIP/endpoint addresses may omit it.

**Reasoning:**

- Prefix/family shared with a network should have one source of truth and no invalid state.
- Standalone/local interface addresses still need a manually supplied prefix (for example
  loopback or a non-cluster interface).
- The link is generic through extension hooks rather than hard-coded subnet-only fields.

**Consequences:**

- Network address declarations contain only provider/address values; linked fields are rejected.
- Provider modules receive derived prefix metadata in network placements or manual standalone
  prefixes where provided.
- Future network types can link other shared address fields using the same contract.

## D80: Provider input declarations merge using provider option semantics

**Decision:** Same provider/input declarations across memberships, networks, and standalone roots
are merged by evaluating the provider's declared Nix input option tree with normal module merge
semantics (attrsets recurse, list types follow their merge, conflicting scalars error). Providers
may provide an optional merge-validation/customization hook. Address leaves remain distinct with
network context; address names stay unique per scope. One merged provider resolve/module
invocation receives the merged input and all context-aware address entries.

**Consequences:**

- Providers such as `bridge` can declare unique/custom list merges so repeated members across
  memberships do not duplicate entries.
- Providers wanting differing definitions to error can enforce that through option types/hooks.
- Arbitrary provider input configs are not silently merged by a framework guess; the provider
  owns its option contract.


## D81: Network metadata is framework-owned

**Decision:** Every network declaration has a framework-managed `tags` set, and every resolved
network view has framework fields `type`, `tags`, `members`, and `addresses`. Network types own
only their type-specific declaration/resolved payload and may not redeclare framework fields.

**Consequences:**

- Network tags and destination tag selectors work uniformly for every network type.
- The built-in `subnet` type no longer declares `tags` in its payload.
- Validation rejects network-type declarations or resolved options that collide with framework
  network fields.

## D82: Provider declaration validation is a generic hook

**Decision:** Address providers may declare `validateDeclaration` receiving provider/scope,
placement, address type/network context, input, and the placement-enriched declaration. The hook
runs before input merging, provider modules, and resolvers. IP-specific standalone prefix
requirements are implemented by individual providers through this hook, not by an IP-specific
field in the generic provider schema.

**Consequences:**

- The framework provider schema stays address-type agnostic.
- Provider-specific placement rules can validate before provider modules are injected.
- `requiresPrefix` is removed; configured-interface providers use `validateDeclaration`.


## D83: Standalone inference uses framework-supplied address types

**Decision:** `inference` supports standalone declarations under
`network.<addressType>.inference...` without a cluster network. The framework supplies the
concrete address type/family from the network's `addressType` or the standalone
`network.ipv4`/`network.ipv6` root; inference has no `family` option and never infers family
from `cidr`. Standalone `cidr` is an optional candidate filter; a network membership uses the
network CIDR and rejects a leaf `cidr`. Exactly one candidate is required or `index` chooses
one. Standalone resolved `prefixLength` comes from the selected evaluated interface address;
network-bound resolved `prefixLength` comes from the network-derived field. Inference leaves
expose selection fields (`cidr`, `index`) and framework metadata, not IP payload declaration
options (`address`, `prefixLength`).

**Reasoning:**

- Family is already structural: a subnet network declares one `addressType`, and a standalone
  address lives under `network.<addressType>`. Repeating or inferring family in the provider
  creates a second source of truth.
- Inference exists to adopt addresses written in plain NixOS configuration; requiring a subnet
  network for that duplicates configuration when no network membership is needed.
- Network-bound inference should still use the network CIDR; allowing a leaf override would let
  the declared network and the selection filter disagree.
- Selection-only leaves match what inference declares: which existing address to read, not an
  address payload.

**Consequences:**

- Examples 01–05 use standalone inference and introduce cluster networks only in example 06.
- Provider scopes can set `includeAddressTypeOptions = false` so address-type payload options
  are not merged into leaves that resolve their own payload.
- Standalone inference without `cidr` considers every evaluated interface address of the
  concrete family; ambiguity is still an error unless `index` is supplied.
- CIDR family mismatch against the framework-supplied address type is an error.

## D84: The route unit is wanted by `multi-user.target`

**Decision:** `clusterconfig-routes.service` uses `wantedBy = [ "multi-user.target" ]` while
keeping `after = [ "network-pre.target" ]` and `before = [ "network.target" ]`.

**Context:** `network.target` has `RefuseManualStart=yes`. `switch-to-configuration` skips
active targets that refuse manual starts, so a newly enabled unit wanted only by
`network.target` was not started during `nixos-rebuild switch`. The unit remained inactive until
the next boot, leaving the node without its declared routes.

**Reasoning:**

- `multi-user.target` is manually startable, so `switch-to-configuration` starts it and pulls in
  newly enabled dependencies such as the route unit.
- Keeping `before = [ "network.target" ]` preserves the boot ordering that lets the route
  readiness gate run before network services need the routes.
- The route unit still runs after `network-pre.target`, matching the original boot contract.

**Consequences:**

- Newly declared routes are realized immediately on `nixos-rebuild switch`, not only after a
  reboot.
- Boot ordering is unchanged.
