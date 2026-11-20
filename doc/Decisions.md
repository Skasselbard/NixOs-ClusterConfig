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
- `clusterTransformations` no longer populate `node.services`; `moduleTransformations` do. See [Extensions](Extensions.md#5-transformations-extensionstransformations).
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
- Consumers cannot infer redundancy from the address selector or `cardinality`.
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

- `defaultPort` and per-cluster overrides are the source of truth. The service applies them to its listener.
- Endpoints may read declared options, roles, addresses, and the initial node configuration, but not the final configuration.
- A direct NixOS override of a port diverges from the endpoint. The service must either reject it or let the merge conflict surface.
- No condition closure and no late endpoint additions. A genuine late need belongs to `late.config` as tooling data, not to endpoints.

## D10: Addresses are declared provider-first and named per node or cluster

**Decision:** addresses are declared as `network.<provider>.<input>.addresses.<name>`, or as `network.<provider>.addresses.<name>` when the provider is inputless. Provider options live at the input level or at the address leaf, while `tags` and `intents` are framework-owned. Resolved addresses are grouped by kind under `network.addresses.<kind>.<name>` without repeating the kind or the name. A node address name is unique within its node; a cluster address name is unique within its cluster. The same name may exist on other nodes, and node and cluster names are independent. `primary` is a naming convention, not an inferred default.

**Context:** an address-first shape required addresses to reference interfaces; a flat shape could not express device configuration shared by several addresses. Virtual providers such as `inference` and `reference` have no natural interface.

**Reasoning:**

- Treating the second level as the provider **input**, not as an interface, gives virtual providers the same shape.
- Nesting addresses under their input removes the interface reference and lets one device declaration share configuration across addresses.
- A uniform resolved leaf means consumers never see declaration variance.
- An inferred primary needs selection rules that cannot be precise. A convention plus explicit references is simpler and fails loudly.
- Reusing a name across nodes lets `address = { node = "primary"; }` mean the same role on every selected node. It is correlation, not proof that the links are connected.

**Consequences:**

- Name collisions within one node, or within one cluster, across providers or kinds are evaluation errors. The same name on another node is allowed and expected.
- Declarations omit the kind because the provider determines it.
- `ipv4` and `ipv6` are provider options, not framework fields: `reference` takes no literal address.
- The resolved object carries `provider`, `input`, `interface`, the family payloads, `tags`, and `intents`; kind and name come from the path.
- An inputless provider (`inputOptions = null`) has no input level; its addresses are flat and its resolved `input` is `null`.
- Services never fall back to `primary` implicitly.

## D11: Cardinality is required and selection never falls back

**Decision:** every exposed endpoint has a cardinality (`one` or `many`), validated after resolution. `ip`, `unix`, and `custom` declare it; `hostname` is fixed to `one`. A selector that matches several values where one is required is an error; no consumer or resolver picks a first or arbitrary match.

**Context:** tag selectors and inference can match several addresses. Consumers need a contract they can rely on without re-checking every producer.

**Reasoning:**

- Nix attribute order is sorted, not meaningful. Picking the first match makes behaviour depend on naming and hides configuration mistakes.
- A single required declaration keeps the contract in one place instead of in every consumer.
- Failing at resolution is cheaper than debugging a wrong address at runtime.

**Consequences:**

- Tag and inference selectors that match several values where one is required are errors.
- `wants` degrades to `null` only when the endpoint is absent; a cardinality violation is an error, and `requires` fails.
- `hostname` endpoints have no cardinality field; the resolved endpoint is always `one`.
- Consumers use a shared helper that mirrors the validator.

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

**Decision:** address providers have no cluster-level enable flag. Loading the provider module registers it; using it in a declaration activates it.

**Context:** an earlier proposal enabled providers explicitly under `clusters.<c>.network.providers`.

**Reasoning:**

- An unused provider contributes nothing. A flag adds a second state that can disagree with the declarations.
- Some providers are inherently no-ops when unused: the `interface` provider has nothing to configure without an address.
- A provider that must act while unused can declare its own option. That is provider policy, not framework policy.

**Consequences:**

- No generated `enable` option and no provider section under `clusters.<c>.network.providers`.
- Providers contribute only where declarations exist.
- Provider-specific enablement remains possible without a framework flag.

## D14: Addresses resolve in one phase after the initial evaluation

**Decision:** provider node configuration is contributed during cluster transformations, before the first node evaluation. All address resolution happens in one phase after the initial evaluation during the beginning of the resolution and assembly of the `clusterConfig`. There is no user-visible sub-phase order; a lazy, one-pass implementation is valid. Address providers never read service selection.

**Context:** a selection-stage hook and a role-driven keepalived configuration were considered.

**Reasoning:**

- `inference` needs the initial configuration, so resolution cannot be earlier.
- selectors, and `inference` need provider-configured interfaces, so node configuration must be earlier than resolution.
- Services consume addresses and must not influence them. A selection dependency would reverse the relationship and make providers service-specific.
- One phase avoids two classes of address and the debugging surprises that come with late removal.
- References copy their target's resolved value; they never chain. `nodeAddress` copies one node address. No ordered sub-pass is required.

**Consequences:**

- keepalived participation is declared per node, not derived from roles.
- There is no selection hook in the provider contract.
- Endpoints still resolve after service selection; addresses do not.
- Resolution is computed once per cluster and reused.

## D15: Address providers are the only provider concept

**Decision:** there are no device providers. A bridge, bond, or VLAN is a side effect of an address provider realizing its addresses, not a separate provider kind.

**Context:** the bridge provider needs shared device configuration for several addresses, which suggested a device-provider abstraction.

**Reasoning:**

- Devices exist without ClusterConfig: hardware interfaces are simply connected.
- The provider contract is about producing evaluable addresses. Splitting device creation into a second registry adds surface without a second consumer.
- A single provider can hold input-level device options and address-level payloads.

**Consequences:**

- `bridge`, and later `bond`, `vlan`, and `tap`, are ordinary address providers.
- Name providers remain a separate concept for a separate payload.

## D16: Inference selects exactly one address

**Decision:** `inference` adopts exactly one static address from an interface. `family` selects the address family, `cidr` narrows candidates by containment, and `index` is the explicit tiebreaker. There is no first-match rule, and a DHCP-only interface is an error.

**Context:** interfaces can have several addresses, and IPv6 commonly does. A simple “the address of this interface” rule is not precise.

**Reasoning:**

- Taking the first match makes behaviour depend on configuration order and hides mistakes.
- Listing the exact address would duplicate the value inference exists to avoid.
- A CIDR is a stable handle across host changes and selects the right prefix among link-local, ULA, and global IPv6 addresses.
- Runtime-only addresses (SLAAC, privacy IPv6, DHCP) cannot be selected at evaluation time; names cover them.

**Consequences:**

- Errors list candidates with indices.
- Arbitrary prefix lengths are supported for both families, including non-hextet-aligned IPv6 prefixes.
- Inference reads the initial node configuration, not service-added configuration.
- DHCP-only interfaces use `known` for a stable reservation or a name for a dynamic lease.

## D17: nodeAddress promotes one node address

**Decision:** `nodeAddress` is a cluster-scope address provider that copies one named address of one node to cluster scope. It adds no grouping, load balancing, or failover.

**Context:** endpoints that target a cluster address need one. The single-node case should not have to configure keepalived or pretend a VIP exists.

**Reasoning:**

- It keeps endpoint address scopes at two: member and shared.
- A single-node cluster address is a real deployment shape, especially for small services.
- Making the choice explicit avoids a third endpoint source and avoids implying redundancy.

**Consequences:**

- Resolution reads node-scope addresses in the same single resolution phase; there is no ordered sub-pass.
- The copy follows inference and node references.
- The cluster address has its own tags and intents; visibility defaults to the target's.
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
- Kubernetes and keepalived are reworked independently; no migration mapping is documented.

## D19: Endpoints are type-keyed

**Decision:** an exposed endpoint has exactly one type branch: `ip`, `hostname`, `unix`, or `custom`. There is no `type` field. Common fields (`description`, `required`, `cardinality`, `intents.visibility`) sit at the endpoint level; the branch contains only fields that type uses. `hostname` is fixed to cardinality `"one"` and forbids the field.

**Context:** a discriminator field allowed meaningless combinations and made every consumer switch on a string. Type-keyed branches let the option system enforce the shape.

**Reasoning:**

- The branch key is the type; no second source of truth exists.
- Common fields apply uniformly, while `address`, `bind`, `name`, `path`, and custom options stay type-specific.
- `custom` is an escape hatch, not a framework behavior.

**Consequences:**

- `name` and `external` are not endpoint types; `hostname` is a distinct name-backed type (D27).
- Consumers switch on the branch key, not a `type` string.
- Type-specific validation happens at registration.
- `custom` endpoints register an `options` tree and a `resolve` function; see D32.

## D20: Bind and targets are independent

**Decision:** endpoint targets are derived from explicit selectors: `address` for `ip`, `path` for `unix`, and a `custom` resolver for `custom`. `bind` describes only what the serving node configures and never creates targets. Bind defaults to the selected node address for `ip`, is required when the address is a cluster address, and is the path for `unix`. A `hostname` endpoint allows only `"any"` or `"loopback"`.

**Context:** an earlier `source` field overlapped with cardinality and left `bind = "any"` endpoints without a target.

**Reasoning:**

- Serving and advertising are different questions.
- Defaulting to `"any"` is less specific and security relevant; defaulting to the selected address is the least-privilege choice.
- A cluster VIP exists only on the master, so it cannot be a bind default.

**Consequences:**

- `source` is removed.
- An endpoint without a resolvable target is an error.
- Bind and address may differ for proxies, NAT, or VIPs.
- D29 constrains bind for local target visibility.

## D21: Endpoints carry no tags

**Decision:** endpoints have no `tags`. `intents.visibility` is the only endpoint structured intent; classification tags belong to address selection (`address`, `bind`).

**Context:** endpoint tags were considered for discovery; binding needs tags on addresses.

**Reasoning:**

- An endpoint is identified by service and name; consumers do not search by tag.
- Tags on endpoints would duplicate the address selectors.
- `visibility` already covers the structured intent consumers filter on.

**Consequences:**

- No endpoint tags in declarations or resolved endpoints.
- Address selectors carry tag filters.
- Endpoint tags are additive later, only with a consumer.

## D22: References are one level

**Decision:** `reference` and `nodeAddress` target concrete addresses produced by `interface`, `bridge`, `inference`, `known`, or `keepalived`. Chains are not allowed, so cycles cannot form.

**Context:** chains have limited value and cycle detection cannot be implemented reliably in lazy evaluation.

**Reasoning:**

- Alias-of-alias adds indirection without a use case.
- One level removes a class of errors and makes resolution order irrelevant.
- No detection claim is needed.

**Consequences:**

- No cycle handling.
- A missing target is an error.
- Two names for one address are expressed as two references to the same concrete address.

## D23: IP endpoint names are derived and optional

**Decision:** every `ip` endpoint exposes a canonical name by default: `<prefix>.<service>.<cluster>.<suffix>`, with the prefix defaulting to the endpoint name. `prefix = null` gives the service FQDN, and `canonical = false` removes the canonical name. `aliases` may exist independently, so `canonical = false` with aliases yields only those aliases.

**Context:** a name-only endpoint was briefly considered as a keyword on `ip`; TLS, clients, and runtime-addressed nodes need names. The original `enable` flag became ambiguous once aliases could outlive the canonical name.

**Reasoning:**

- For `ip` endpoints, a name always has the endpoint's addresses behind it, so name providers have data to realize.
- One model covers name exposure for address-backed endpoints; name-only endpoints use `hostname` (D27).
- `canonical` names exactly the derived name; aliases are independent names with the same targets.
- Opting out keeps address-only endpoints possible.

**Consequences:**

- `network.names` aggregates names cluster-wide.
- Duplicate names within a service aggregate addresses; disjoint address sets warn.
- Invalid DNS names are evaluation errors.
- A disabled canonical name leaves aliases, or no names if none are defined.
- Aliases are full FQDNs and have no chains (D33).

## D24: Requirements are typed declarations; clusters bind them

**Decision:** `requires` and `wants` declare only a requirement type: `network`, `unix`, or `custom`. They do not name a service, endpoint, address, name, or port. The cluster user binds each requirement to an internal exposed endpoint or, for `network`, an external `{ name; port; }` or `{ address; port; }`. `requires` must be bound; `wants` may be `null`.

**Context:** service authors need to consume endpoints, but the choice of producer is a cluster decision. Custom endpoints make the distinction necessary because only a producer can register `options` and `resolve`.

**Reasoning:**

- The service author knows what kind of dependency it can use; the cluster user knows which service provides it.
- `network` accepts both `ip` and `hostname`, so IP and name are interchangeable at the dependency boundary.
- External bindings keep dependencies on unmanaged services explicit.
- A common dependency envelope gives consumers the same `.targets` shape regardless of producer.

**Consequences:**

- `requires`/`wants` are markers, not endpoint definitions; only `exposes` defines `options`/`resolve` for custom.
- External bindings only satisfy `network`; `unix` and `custom` are internal-only.
- External bindings have cardinality one, are never published, and never warn.
- `wants` degrades to `null` only when unbound or absent; a bound but broken endpoint is an error.
- External bindings do not appear in `network.names`.

## D25: Name providers are part of the model

**Decision:** hosts and DNS are name providers. They consume `network.names` with full resolved endpoint and address objects. Managed and unmanaged entries are aggregated; providers realize only managed entries. A name’s aggregate visibility is the minimum across contributing endpoints. Providers declare filters, multiple providers may realize one name, and an unmatched managed name warns and stays inert.

**Context:** names need a realization mechanism; the current hosts-based static DNS is the first provider. DHCP may feed DNS through DDNS; broader cluster networks stay deferred.

**Reasoning:**

- Hosts and DNS are different realization systems; one provider cannot serve both.
- Full objects in the aggregate avoid a second lookup and keep provider data complete.
- The minimum visibility prevents a public name from publishing a cluster-only address.
- A warning distinguishes a configuration gap from an intentionally external name.

**Consequences:**

- `simple-dns` becomes the hosts provider.
- Unmanaged `hostname` endpoints are visible in `network.names` but do not warn.
- External dependency bindings are excluded from warnings.
- Name providers do not realize `hostname` endpoints; those names are literal and external (D27).
- Provider placement and contract are defined by D31.

## D26: Known addresses are declared facts

**Decision:** the `known` address provider declares a stable address that exists on a node or in a cluster without configuring it. It is inputless, supports node and cluster scope, writes nothing, and cannot verify the declaration. Node-scope addresses may carry an optional `interface`; cluster-scope addresses may not.

**Context:** a DHCP reservation, a cloud-assigned address, an external VIP, or an address set by another tool is stable but absent from the evaluated configuration, so `inference` cannot see it.

**Reasoning:**

- `inference` covers addresses in the evaluated configuration; `known` covers facts outside it.
- A device, interface, or VRRP instance would be a fake input. The provider has nothing to group by, so it is inputless.
- A stable address is enough to select endpoints; the declaration is an assertion, not configuration.

**Consequences:**

- Declarations live at `network.known.addresses.<name>`; resolved `input = null`.
- Both `node.resolve` and `cluster.resolve` apply; there is no `node.modules`.
- Only stable addresses; dynamic leases use names.
- The address exists only in the resolved view, not the initial node configuration.
- A stale declaration is a runtime failure, not an evaluation error.

## D27: Hostname endpoints are name-backed and unmanaged

**Decision:** `hostname` is a name-backed exposed endpoint. It requires a literal `hostname` and `defaultPort`, permits optional literal `aliases`, forbids `address`, the derived `name` submodule, and `path`, allows only `bind = "any" | "loopback"`, and is fixed to cardinality `one` without declaring it. Its serving nodes are the service-selected nodes. Its names are aggregated as unmanaged.

**Context:** some services are reachable only by name; no evaluable address exists. Overloading `address` with `"none"`/`"dynamic"`/`"external"` would make the type-keyed `ip` branch inaccurate and mix three semantics.

**Reasoning:**

- The target shape being similar to an ip target is fine: the type governs declaration and guarantees, not structural uniqueness.
- A literal hostname is honest: we cannot realize a name if it cannot be backed with an address.
- A fixed one cardinality should not be configurable.
- Service-selected nodes give `openFirewall` a meaning and are the hook for a future dynamic name provider.
- Visible unmanaged entries help users and tooling see all endpoint names.

**Consequences:**

- The branch resolves to `hostname`, optional `aliases`, `port`, `bind`, and `targets`; resolved `cardinality = "one"`.
- The names are added to `network.names` with `managed = false`.
- Name providers do not realize it and do not warn.
- `openFirewall` opens `port` on service-selected nodes; it is an error with `bind = "loopback"`.
- Dynamic, Hive-managed names are deferred (D28).

## D28: Dynamic name-backed endpoints are deferred

**Decision:** there is no dynamic or Hive-managed name-only endpoint yet. `hostname` endpoints are literal and externally managed. A future type may derive a name and rely on a DNS provider fed by DHCP/DDNS once name providers can associate endpoints with serving nodes and runtime addresses.

**Context:** a service on DHCP or SLAAC nodes has no evaluable address; name providers currently cannot publish a name without an address, and neither a DNS/DDNS integration nor the endpoint-to-node association for runtime DNS is implemented.

**Reasoning:**

- Publishing a managed name requires either an address or a DNS/DDNS integration.
- Promising a managed name now would create silent, unresolvable endpoints.
- The serving-node association and the name-provider contract leave room for a later type.

**Consequences:**

- No `address = "dynamic"` or dynamic branch in this iteration.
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
- The check runs once per serving node after resolution.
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

## D31: Name providers are service-like providers under `network.nameProviders`

**Decision:** name providers are configured at `clusters.<c>.network.nameProviders.<name>`, with a registration under `extensions.nameProviders.<name>`. They mirror cluster services where the two do not contradict: `defaultModule`, `roles`, `options`, `packages`, `late.config`, `selectors`, generated `roles`, `definition`, and `extraConfig`. They add a `filter` that selects the managed names they realize and a resolved `.names` view.

**Context:** name providers may need roles and node selection, like services, but their payload is names, not service endpoints.

**Reasoning:**

- Roles and selectors require the service option surface.
- A separate registry keeps name realization next to `network.names`.
- A filter and provider-local `.names` view are needed for realization and warnings.
- Provider-specific options belong in `options`, not in framework fields.

**Consequences:**

- Name providers are not registered under `extensions.clusterServices`.
- `selectors` is generated like a service.
- Presence of `network.nameProviders.<name>` activates the provider; there is no separate enable flag.
- Provider filters determine warnings for managed names (D25).

## D32: Custom endpoints use options and a resolver

**Decision:** an exposed `custom` endpoint registers an `options` tree and a `resolve` function. `options` defines what the cluster user may configure under `custom`; `resolve` returns an attrset containing a `targets` list. The framework wraps the result in the common resolved endpoint envelope and validates cardinality.

**Context:** custom endpoints need service-defined configuration and target data, but the framework cannot know their shape. A fixed `target` attrset was too limited and had no configuration contract.

**Reasoning:**

- `options` matches the extension option-tree pattern used by cluster services.
- `resolve` keeps custom transformation with the service that owns the contract.
- A required `targets` list gives discovery, cardinality, and dependency code a uniform shape.
- Additional resolver fields can be passed through under `custom` without framework interpretation.

**Consequences:**

- Only `exposes.<name>.custom` has `options` and `resolve`; `requires`/`wants` are markers (D24).
- Custom targets are finite, serializable data; no functions or derivations.
- External custom bindings are not supported.
- Custom endpoints create no ip addresses or names.

## D33: Name aliases are first-class

**Decision:** an `ip` endpoint may declare full-FQDN aliases in addition to its canonical name. `canonical = false` disables only the derived canonical name; aliases still exist. Aliases have no chains and inherit the effective visibility of their endpoints.

**Context:** `enable = false` originally removed all names. Once aliases existed, that meaning was ambiguous, so the canonical name and aliases need independent controls.

**Reasoning:**

- A canonical name is derived; aliases are explicit names for the same target set.
- Full FQDNs avoid ambiguity about the cluster suffix.
- No chains keep DNS realization and hosts entries simple.
- Independent controls allow only-alias configurations.

**Consequences:**

- `enable` is replaced by `canonical`.
- `canonical = false` with aliases yields only aliases; with no aliases it yields no names.
- Alias entries in `network.names` carry `aliasOf`; they use `aliasOf = null` when no canonical name exists.
- Alias collisions are errors; there are no per-alias provider overrides.
- Providers may realize aliases as CNAMEs, duplicate records, or hosts names.
