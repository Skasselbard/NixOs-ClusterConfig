# Network Model Migration Plan

> **Status:** active migration sequencing document. This file records sequencing and
> temporary implementation decisions; it does not override the permanent design docs.
> After Phase 11 it is moved to `archive/provenance/NetworkModelMigrationPlan.md` and
> marked non-authoritative for provenance.
>
> **Scope:** migrate ClusterConfig from the legacy address model to the address, network,
> subnet, endpoint, name, and route model described in `AddressProviders.md`,
> `NodeAddresses.md`, `ClusterNetworks.md`, `ServiceEndpoints.md`, `NameProviders.md`,
> `Routes.md`, and the relevant decisions in `Decisions.md`. Phase 8 implements network
> types/subnets, typed addresses, membership, and network-type-owned routes.

## Agent instructions

AI agents implementing this plan must follow these rules:

1. **Work on exactly one phase at a time.** Do not start the next phase until the
   current phase's exit criteria are met and the result has been reported.
2. **Respect the design docs.** The five linked documents and the accepted decisions
   are the source of truth. This plan records sequencing and temporary implementation
   decisions; it does not override the design docs.
3. **Do not make conceptual changes without reporting back.** If the docs are
   ambiguous, contradictory, or impossible to implement as written, stop and report:
   - the exact conflict;
   - the proposed resolution;
   - which files and behaviour would change;
   - whether the resolution is temporary or permanent.
   Wait for approval, then record the answer in this plan before continuing.
4. **Do not change existing framework behaviour without reporting back.** A behaviour
   change is allowed without a separate approval only when it is explicitly listed as
   a framework change in this migration plan. Anything else must be reported and
   approved before implementation.
5. **Stop after the first implementation pass of a phase and report for directional review before testing.**
   Do not run the phase tests, fix failures, or expand scope until the review has happened.
6. **Run the tests at every reviewed checkpoint.** At minimum, run `nix flake check` and the
   focused tests added for the current phase. Do not proceed with known failures.
7. **Do not silently migrate unrelated modules.** Phases 5–8 are the migration phases;
   earlier phases must leave existing `serviceAddresses` consumers working unchanged.
8. **Record answers to the questions in each phase before coding that phase.** The
   question lists are gates, not optional notes.
9. **Comment non-obvious implementation code.** Explain purpose, invariants, data shapes,
   phase/ordering constraints, and workarounds. Do not comment obvious syntax. Give each new
   module a short header comment and add focused comments to resolver, option-generation,
   transformation, and helper code.

## Fixed decisions for this migration

These decisions are already accepted. The route/cluster-network bullets below record the
original migration baseline; Phase 8 supersedes the Phase 7 route/cluster-network surface
(see Phase 8).

- User declarations and the resolved views are separate.
- The resolved view contains cluster-level and node-level resolved data. The cluster view is
  cluster-scope only and never contains node configuration or node-scope addresses. The node
  view contains node-scope addresses for machines, VMs, and the unified `nodes` view.
- Neither resolved view contains provider declaration subtrees. Provider declarations remain
  under `config.domain...network.<provider>`.
- The resolved addresses are type-grouped (`network.addresses.<type>.<name>`). Provider
  information is carried inside each resolved address as `provider` and `input`; there is no
  provider-keyed resolved view.
- Only the framework creates the resolved view; read-onlyness is not enforced.
- Resolution leaves user declarations untouched.
- No `clusterNetwork` fields are reserved.
- The `known` provider is included in Phase 1.
- The `match` provider is included in Phase 1. It is a node-scope provider whose input is a
  logical name and whose input options select a systemd-networkd interface by stable criteria
  such as MAC address or path. It writes `systemd.network.networks.<input>` and requires
  systemd-networkd; the name-based `interface` provider remains name-only and writes
  `networking.interfaces.<input>`.
- Built-in providers are normal cluster-config modules registered under
  `clusterConfigModules`. The default module includes them, and a deployment can omit the
  default module and import different provider modules instead.
- Address types are extension types registered under `extensions.addressTypes`. Built-in `ip`
  is a normal registration. The resolved `network.addresses.<type>` path is generated from the
  registry, and a typed provider must reference a registered type.
- Pure provider-facing helpers (`ip` and `cidr`) are exposed through `clusterlib.network`. The
  strict address resolver and provider-module injector remain framework-internal.
- A provider's node modules are copied into a node's `nixosModules` only when that node
  declares at least one input for that provider.
- Address-provider `packages` live at the provider root and follow the service package
  contract.
- Address resolution is strict: every declared address must be resolved exactly once, extra
  names are errors, and payload fields are closed.
- `concrete` is not part of the Phase 1 implementation. The existing docs remain unchanged
  until the end of Phase 2, when we decide whether it can be removed or must be documented
  more precisely.
- `resolveAddress` returns the target provider's `resolve` result for the selected
  address.
- `ClusterNetworks.md` remains deferred in the original migration baseline; Phase 8 implements and supersedes that deferral.
- Routes are framework-owned (`network.routes`), not an address provider. A gateway is the
  next hop of a default route, so there is no separate gateway concept.
- A route's `via` is exactly one of a literal IP, `{ address = <name>; }`, or
  `{ tags = [ ... ]; }`, each optionally constrained by `device`. Selector forms must match
  exactly one address.
- The device belongs to the next hop, so it is `via.device`; there is no top-level `dev`.
- The kernel infers the device. The framework states one only for an off-link next hop, an
  ambiguous prefix, or a link-scope route. Devices are named, never tagged and never inferred.
- `onlink` is derived from `via.device` plus prefix containment and is not a declared field.
- `nexthops` expresses load sharing as one multipath route, and its entries are `via` forms
  directly; an ambiguous tag selector is an error rather than an expansion.
- Route realization is per-route isolated: a readiness gate, a scoped pre-flush, independent
  application, and a non-zero exit when anything failed.
- Framework routes carry a private `proto` marker so the framework owns exactly its own routes.
- A cluster route may not state a device; `table` is deferred with `rules` to a policy-routing
  phase.
- Route values are never spliced into the realization script; they are rendered as quoted
  arguments and constrained by pattern.
- The readiness gate tests on-link resolvability, not mere resolvability, because a default route
  otherwise defeats it.
- A route may not capture the node's own connected prefixes, and two routes for the same
  destination and metric are rejected.
- `options` is an allowlist and `type` is restricted to `unicast`.
- IPv6 is unverified until the off-link path is proven.
- Cluster-scope routes are inherited by every node whose `via` resolves and must have a next
  hop.
- A route does not provide internet access; NAT and DNS resolvers are out of scope.
- A cluster name is not a route destination. A cluster network is a named prefix set with tags
  and may be a destination as `{ network = <name|{tags}>; }`; the CIDR form stays valid.
- Existing `serviceAddresses` behaviour remains in place until Phase 6, when unfinished
  Vault is quarantined and the active legacy surface is removed.

## Authorized framework changes

The following framework changes are pre-approved by this plan and may be implemented
without a separate conceptual approval, provided they stay within the phase scope and
do not alter existing behaviour outside the new feature:

- add `extensions.addressTypes`, `extensions.addressProviders`,
  `extensions.endpointTypes`, and `extensions.nameTypes`;
- expose pure `ip` and `cidr` provider helpers as `clusterlib.network`;
- add node and cluster `network` declaration paths;
- add framework-produced `network.addresses`, `network.endpoints`, `network.names`,
  and `network.nameProviders` views;
- add address-provider `packages` evaluation and package-index integration;
- add address resolution to `eval.clusterConfig` in Phase 1;
- add endpoint resolution after service selection in Phase 3;
- add name aggregation and provider filtering after endpoint resolution in Phase 4;
- remove `serviceAddresses` and `clusterlib.ip.*` in Phase 6 after unfinished Vault is
  quarantined;
- add the framework-owned `network.routes` declaration path at node and cluster scope in
  Phase 7, including `via` resolution, `nexthops` resolution, `via.device` handling, derived
  `onlink`, and validation;
- add the framework-owned `clusters.<c>.network.networks` declaration path in Phase 7 as a
  named prefix set with tags, and the `{ network = ...; }` destination form;
- add the framework-owned route realization unit in Phase 7, with per-route failure isolation,
  argument-quoted rendering, and a private `proto` ownership marker, and set
  `systemd.network.config.networkConfig.ManageForeignRoutes = false` on nodes that realize
  routes under systemd-networkd;
- add `routes` and `networks` to `reservedProviderNames` in `src/validation.nix` in Phase 7;
- **not** add any route-related field to the address-provider contract;
- in Phase 8, replace the Phase 7 route/network declaration surface and the single `ip`
  address type with the network-type/subnet model:
  - split built-in address types into `ipv4` and `ipv6` with `placements`;
  - add `extensions.networkTypes`, with `subnet` as the built-in network type and route/gateway
    ownership delegated to the network type;
  - move address-provider declarations into node network memberships
    (`network.networks.<name>.<provider>...`) and standalone address-type roots
    (`network.<addressType>.<provider>...`);
  - replace framework-global route declarations with subnet network-type routes, membership
    route overrides, and a low-level node `hostRoutes` escape hatch;
  - add typed address selection, `ipFamily`, multi-family endpoint target/bind maps, and typed
    name/DNS aggregation;
  - remove the old `ip` payload, `network.routes` cluster/node model, and minimal
    `network.networks` prefix-set model without compatibility shims;
- add the built-in `node-exporter` cluster service in Phase 9;

Anything not listed here, or any change to existing framework behaviour caused by
these additions, must be reported and approved first. In particular, changing
selector/service-selection ordering, `buildCluster` phase semantics, or existing
`clusterConfig` fields is not implied by this plan.

## Recording answers

For every question in every phase, keep the question and add an `Answer:` block with:

```markdown
**Answer:** ...
**Decided by:** ...
**Date:** ...
```

Do not delete unanswered questions. A phase is not ready to start until every question
in that phase has an answer.

## Phase 0 — Documentation alignment

**Goal:** make the design docs and this plan agree with the accepted decisions before any
implementation code is written. No source code changes in this phase.

### Tasks

- [x] Update `AddressProviders.md`, `NodeAddresses.md`, `Extensions.md`, `Decisions.md`,
      `Readme.md`, and `GettingStarted.md` for the accepted decisions.
- [x] Add the `match` provider to the design docs and the built-in catalogue.
- [x] Document that cluster-level and node-level resolved views are declaration-free and
      scope-isolated.
- [x] Document that built-in providers are normal cluster-config modules included by default.
- [x] Document provider node-module injection only for declared node inputs.
- [x] Document provider-root `packages` and their flake/package-index path.
- [x] Document strict address resolution and closed payloads.
- [x] Keep the existing `concrete` wording and add the Phase 2 review task.
- [x] Update this plan with the Phase 1 decisions and remaining implementation questions.
- [x] Run Markdown link, anchor, fence, and trailing-whitespace checks.

### Exit criteria

- The docs do not contradict each other on resolved-view scope, `match`, `known`, provider
  modules, packages, bridge writes, or strict resolution.
- The `match` provider has a complete documented contract.
- `concrete` is not changed in the design docs yet.
- No source code has changed.
- Documentation checks pass.

**Status:** complete. Phase 1 may begin after review.

## Phase 1 — Address provider framework and basic providers

**Goal:** implement the address declaration model, framework resolution, and the
basic providers `interface`, `bridge`, `inference`, `known`, and `match`. Do not implement
`reference`, `nodeAddress`, or `keepalived` in this phase.

### Decisions recorded

1. `known` is included in Phase 1. It exercises inputless scopes and direct
   `network.<provider>.addresses` declarations.
2. Provider node modules are injected during a cluster transformation, before the first node
   evaluation, using the same lazy current-stage `clusterConfig` convention as other
   transformation hooks. They are copied only for nodes that declare at least one provider
   input.
3. The registry does not add `concrete`. Phase 1 providers are concrete and set `type`; the
   alias-provider representation is decided in Phase 2. The docs keep their current
   `concrete` wording until the Phase 2 review.
4. Provider declarations remain in `config.domain`. The resolved cluster and node views are
   declaration-free, type-grouped, and scope-isolated.
5. The cluster resolved view contains only cluster-scope data. The node resolved view contains
   only node-scope data and is exposed under machines, VMs, and the unified `nodes` view.
6. The `ip` payload is `ipv4` and `ipv6`, each nullable, with at least one non-null. Every
   non-null family requires `address` and `prefixLength`.
7. The framework supplies `provider`, `input`, `tags`, and `intents`; providers supply only
   type-defined payload. Payload keys are closed.
8. Address names are unique across all providers, inputs, and types within one node or one
   cluster. The framework validates declarations and resolved output.
9. Resolution is strict: every declared address appears exactly once in `resolve`; missing,
   extra, or unknown payload fields are errors.
10. `interface` writes `networking.interfaces.<input>`. `bridge` writes
    `networking.bridges.<input>.interfaces` and the bridge addresses. `match` writes
    `systemd.network.networks.<input>` and requires systemd-networkd.
11. Provider `packages` live at the provider root, use the service package contract, and are
    exposed under `<cluster>.<provider>.<package>` with package-index kind `addressProvider`.
12. The docs are updated in Phase 0. `known` and `match` are documented as Phase 1 providers.
13. Address types are extension types. Built-in `ip` is registered under
    `extensions.addressTypes`; the resolved address option tree is generated from the registry,
    and providers with an unknown type fail evaluation.
14. Pure provider-facing `ip` and `cidr` helpers are exposed through `clusterlib.network`. The
    strict resolver and provider-module injector stay internal.

### Remaining implementation questions

Record answers here before coding.

1. Which new source module owns the address registry, generated option trees, and pure
   resolution helpers, and which parts remain in `src/lib.nix` and `src/transformations.nix`?

   **Answer:** `src/options/addressProviderOptions.nix` owns the provider registry option type
   and uniqueness check; `src/options/addressTypeOptions.nix` owns the address-type registry;
   `src/options/addressTypes.nix` owns common framework metadata; `src/options/ipAddress.nix`
   and `src/modules/addressTypes/ip.nix` own the built-in `ip` declaration/resolved schema and
   validator; `src/options/networkOptions.nix` generates the provider-keyed declaration tree;
   `src/network/addresses.nix` owns strict resolution, metadata, uniqueness, and `resolveAddress`;
   `src/network/providerModules.nix` owns node-module injection; `src/network/cidr.nix` and
   `src/network/ip.nix` own provider-facing helpers and are exposed as `clusterlib.network`.
   `src/lib.nix` only calls the resolver when building the current-stage views and removes
   declaration trees from copied nodes/clusters. `src/transformations.nix` only registers the
   provider-module transformation and provider package/index entries.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30

2. What exact `extensions.addressProviders.<name>` option types represent `node`, `cluster`,
   `inputOptions`, `addressOptions`, `modules`, `resolve`, and `packages`, and how are reserved
   option names such as `addresses`, `tags`, and `intents` rejected?

   **Answer:** Provider definitions use a custom `addressProvider` option type so registering
   the same provider name twice is an error. `type = nullOr str`; `node` and `cluster` are
   nullable submodules; `inputOptions = nullOr (attrsOf optionTreeValueWorkaround)` (`null`
   means inputless); `addressOptions = attrsOf optionTreeValueWorkaround`; `modules` is `raw`
   with default `[ ]`; `resolve` is `raw` with default `null`; `packages = attrsOf packageType`.
   Address types use the analogous `extensions.addressTypes` registry with `declarationOptions`,
   `resolvedOptions`, and `validate`. `extensionOptions.nix` asserts that provider names do not
   collide with framework namespaces, each provider has at least one scope, every typed provider
   references a registered type, and provider/type options do not redeclare framework fields.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30

3. What exact `network` option schema is shared by `src/options/options.nix` and
   `src/options/nixosOptions.nix`, and how are provider-keyed declaration options omitted from
   the resolved clusterConfig views?

   **Answer:** Declaration options are generated by `networkOptions.nix` per scope: inputful
   providers get `network.<provider>.<input>.addresses.<name>`, inputless providers get
   `network.<provider>.addresses.<name>`. Resolved views use only `network.addresses` with the
   shape `addresses.<type>.<name>`, generated from `extensions.addressTypes`; each type
   contributes its `resolvedOptions`, while the framework adds `provider`, `input`, `tags`, and
   `intents`. `src/lib.nix` removes the `network` declaration before copying each cluster,
   machine, and VM, then adds the resolved `network.addresses` view. The cluster view is built
   only from cluster declarations; node views only from node declarations.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30

4. `match` supports `mac`, `permanentMac`, `path`, `driver`, `type`, and `kind` in Phase 1.
   Record the exact validation and mapping to
   `systemd.network.networks.<input>.matchConfig`, including how multiple criteria are handled.

   **Answer:** `match` exposes a `match` submodule with six nullable string options. The node
   module filters out null values and maps `mac` to `MACAddress`, `permanentMac` to
   `PermanentMACAddress`, `path` to `Path`, `driver` to `Driver`, `type` to `Type`, and `kind`
   to `Kind`. Multiple criteria are all emitted together; systemd treats them as conjunctive.
   Empty criteria fail an assertion. The module also asserts `systemd.network.enable` or
   `networking.useNetworkd`; it writes `systemd.network.networks.<input>.matchConfig` and
   `.addresses`.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30

5. What merge policy applies to `interface`, `bridge`, and `match` writes: plain definitions
   that NixOS merges, or `mkDefault` so user declarations override the provider?

   **Answer:** Plain definitions. The provider writes ordinary NixOS values so the NixOS module
   system merges them with user declarations. `mkDefault` is not used.
   **Decided by:** User
   **Date:** 2026-11-30

6. What is the exact `inference` DHCP-only detection when `useDHCP = null` and
   `networking.useDHCP` is true, and which tests cover it?

   **Answer:** The effective DHCP value is `interface.useDHCP` when it is not null; otherwise it
   is `nodeConfig.networking.useDHCP` (default `false`). When a family/CIDR filter has no
   candidates and the effective value is true, the error adds the "interface uses DHCP; use a
   name provider for dynamic addresses" hint. `dhcpCluster` covers the `useDHCP = true` path;
   `cidrMultipleCluster` covers zero/multiple candidate errors.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30

7. What focused tests and fixtures are required, and where do they live in `tests/eval.nix` or
   a new test module?

   **Answer:** Tests remain in `tests/eval.nix` as focused fixtures: `addressCluster` covers
   machine and VM declarations plus interface, bridge, match, inference, known, metadata,
   and declaration-free scope isolation;
   `cidrCluster` covers `/20`, `/56`, host-form input, `/0`, `/32`, and `/127`;
   `cidrMultipleCluster` and `dhcpCluster` cover inference errors; `duplicateAddressCluster`
   covers name uniqueness; `strictResolveCluster` covers strict resolve output;
   `providerModuleCluster` covers module injection only for declared inputs;
   `providerPackageCluster` covers provider package output and the `addressProvider` index kind;
   `addressTypeRegistry` covers the built-in `ip` registration and generated resolved schema;
   `unregisteredAddressType` covers provider-type validation; `networkHelpers` covers the
   `clusterlib.network.ip` and `clusterlib.network.cidr` helper surface.
   **Decided by:** Implementation, approved Phase 1 plan
   **Date:** 2026-11-30


### Tasks

- [x] Add the `extensions.addressTypes` registry and built-in `ip` type.
- [x] Generate the resolved `network.addresses` option tree from registered address types.
- [x] Add the `extensions.addressProviders` registry and its package support.
- [x] Add node and cluster `network` declaration options.
- [x] Add declaration-free `network.addresses` views at node and cluster level, with no scope
      leakage.
- [x] Add built-in provider modules and register them under `clusterConfigModules`; include
      them in the default module.
- [x] Implement `interface`.
- [x] Implement `bridge` with bridge-specific options and
      `networking.bridges.<input>.interfaces`.
- [x] Implement `inference` with tested CIDR parsing and candidate selection.
- [x] Implement inputless `known`.
- [x] Implement `match` with networkd match options and `systemd.network.networks.<input>`.
- [x] Copy provider node modules only into nodes that declare the provider.
- [x] Extend package evaluation and package-index output for provider-root packages.
- [x] Expose pure `ip` and `cidr` helpers through `clusterlib.network`.
- [x] Comment the address-type registry, resolver, provider modules, CIDR/IP helpers, and tests.
- [x] Add focused tests for declarations, resolution, validation, packages, address types, and helpers.
- [x] Stop after the first implementation pass and report for directional review before
      running tests.
- [x] Update only the docs required by accepted Phase 1 decisions.

### Exit criteria

- Address declarations work under machines, VMs, and clusters.
- Resolved node and cluster address views are declaration-free, type-grouped, and scope-isolated.
- `interface`, `bridge`, `inference`, `known`, and `match` produce correct resolved payloads.
- Provider node modules appear only on nodes that declare the provider.
- Address uniqueness, metadata assembly, inputless behaviour, and strict resolution are validated.
- Address-provider packages are buildable and indexed.
- Existing `serviceAddresses` behaviour is unchanged.
- No endpoint or name implementation exists yet.
- `nix flake check` passes.

**Status:** Phase 1 complete. `nix flake check` and the `tests/eval.nix` evaluation
suite pass. The first test run found three implementation issues, now fixed: registry
validation belongs in `src/validation.nix` because this `evalModules` schema has no
`assertions` option; interface, bridge, and match must write all named addresses for an
input through plural helpers; and failure fixtures force the node address view instead
of deep-forcing the whole NixOS configuration, which otherwise walks derivations and the
recursive cluster view before reaching the address error.

## Phase 2 — Alias and complex address providers

**Goal:** complete the address-provider catalogue with `reference`, `nodeAddress`,
and `keepalived`. Do not start endpoint work in this phase.

### Questions to answer before coding

Record an answer for each question in this section before making implementation
changes.

1. What exact value does `resolveAddress` return? The accepted decision says it
   returns the target provider's `resolve` result for the requested address. State
   whether that is the raw `addresses.<name>` entry or the whole
   `{ addresses = { ... }; }` result, and show the alias-side copy operation.
2. How is an alias provider identified without a `concrete` field? Confirm that only
   the built-in `reference` and `nodeAddress` are supported in this migration and that
   external alias providers are out of scope. At the end of this phase, decide whether
   `concrete` can be removed from the docs or must be documented more precisely.
3. How does `resolveAddress` locate the target provider and input in node and cluster
   scope, and what exact errors are produced for a missing node, missing address, or
   alias-of-alias target?
4. What are the exact declaration/resolved shapes for `reference`? Confirm that it
   copies only the target payload and adds its own `provider`, `input`, `tags`, and
   `intents`.
5. What are the exact declaration/resolved shapes for `nodeAddress`? Confirm that the
   target must be a concrete named node address, that node and VM names share one
   namespace, and that the resulting cluster address defaults to `"cluster"`
   visibility.
6. What is the complete `keepalived` node and cluster option schema? Include
   `interface`, `priority`, `virtualRouterId`, `trackInterfaces`, `nopreempt`,
   `authPass`, `advertInterval`, and all address options.
7. How are keepalived priorities and virtual-router IDs assigned when omitted? Define
   the sorting rule, valid VRRP range, collision handling, and whether IDs are scoped
   per node, cluster, or virtual router.
8. At which stage are keepalived participation modules added, how is the cluster VIP
   resolved, and how is the node/cluster participation mismatch validated? Specify
   the exact context passed to `node.modules` and `node.resolve`.
9. What is the exact NixOS option shape written to
   `services.keepalived.vrrpInstances.<input>` on participating nodes?
10. Do alias and complex providers need `packages` support in this phase, or does the
    Phase 1 package mechanism cover them without additional work?
11. What final doc change is required for `concrete` after alias implementation? Remove it if
    the implementation works without it; otherwise document its exact meaning and why it is
    needed. Report the proposed wording before changing the docs.
12. Which tests are required for aliases, `nodeAddress`, keepalived participation,
    priorities, VRRP IDs, and missing/ambiguous targets?

All answers below were accepted by the user on 12/1/2026.

1. **Answer:** `resolveAddress` returns the resolved target entry's type and payload only:
   `{ type = "<type>"; payload = { ... }; }`. It does not return the target's framework
   metadata or the target provider's whole `{ addresses = ...; }` result. Alias resolvers
   copy this wrapper under their own declared address names; the framework then adds the
   alias's own `provider`, `input`, `tags`, and `intents`. Lookup uses an internal
   concrete-only resolved view, not the full alias-inclusive view. Reading the full view
   from inside a resolver would force the view that is still being built and recurse.
2. **Answer:** `provider.type == null` marks an alias/reference provider. `type` is
   otherwise required for concrete providers. External modules may implement their own
   alias providers using the same contract; the null type is not available for concrete or
   other non-alias providers. `concrete` is not added and will be removed from the design
   docs after this phase.
3. **Answer:** `resolveAddress` validates `nodeName` for node scope, resolves the target
   node through the machine/VM namespace, reads the target network declarations from
   `config.domain`, resolves the target scope's concrete providers, and requires exactly
   one result. Missing node, missing address, ambiguous address, and alias-of-alias
   targets produce explicit errors naming the scope, node, target, and available concrete
   names. Alias targets are excluded from the concrete view.
4. **Answer:** `reference` has node and cluster branches, input is the target address name,
   and address leaves have no payload options. A declaration such as
   `network.reference.primary.addresses.public` resolves to the target type/payload with
   `provider = "reference"`, `input = "primary"`, and the alias leaf's own `tags` and
   `intents`.
5. **Answer:** `nodeAddress` is cluster-only. Its input is a node name, machine and VM names
   share the node namespace, and each leaf has an `address` option naming a concrete node
   address. The cluster entry copies the target type/payload and uses
   `provider = "nodeAddress"`, `input = "<node>"`, with its own tags and intents; visibility
   defaults to `"cluster"`.
6. **Answer:** Node `keepalived.<input>` supports `interface` (required), `priority`,
   `state`, `trackInterfaces`, `nopreempt`, `useVmac`, `vmacInterface`, `vmacXmitBase`,
   `unicastSrcIp`, `unicastPeers`, `trackScripts`, and `extraConfig`. The node scope has no
   VIP addresses. Cluster `keepalived.<input>` supports `virtualRouterId`, `authPass`,
   `advertInterval`, `extraConfig`, and `addresses.<name>` with the `ip` payload, tags, and
   intents.
7. **Answer:** Priorities are per virtual-router input. Participating node names are sorted
   lexicographically; explicit priorities (range 0..255) are reserved and omitted nodes
   receive descending free values from 255. Duplicate or exhausted priorities are errors.
   Virtual-router IDs are cluster-scoped per virtual router, valid 1..255. Explicit IDs are
   reserved; omitted IDs are assigned deterministically from sorted input names. Duplicate
   explicit IDs are errors. `trackInterfaces = null` defaults to `[ interface ]`; explicit
   `[]` disables tracking. `authPass = null` emits no authentication block;
   `advertInterval` defaults to 1.
8. **Answer:** Participation modules are added during the existing provider-module cluster
   transformation, before the first node evaluation. VIPs resolve in `eval.clusterConfig`
   from the current stage. The callback shapes stay unchanged:
   `node.modules = { clusterConfig, nodeName, providerConfig, input }`,
   `node.resolve = { clusterConfig, nodeName, nodeConfig, providerConfig, input, resolveAddress }`,
   and `cluster.resolve = { clusterConfig, providerConfig, input, resolveAddress }`.
   The built-in keepalived provider deliberately uses the framework escape hatch of
   reading raw declarations from the module-level `config.domain`; it does not read the
   recursive resolved address view. Node participation without a cluster VIP and a cluster
   VIP without participants are both errors.
9. **Answer:** On participating nodes the provider writes
   `services.keepalived.enable = true`, `services.keepalived.openFirewall = false`, and
   `services.keepalived.vrrpInstances.<input>` with `interface`, `priority`,
   `virtualRouterId`, `trackInterfaces`, `noPreempt`, generated `virtualIps` entries of the
   form `{ addr = "address/prefix"; }`, and `extraConfig` containing `advert_int` and the
   optional `authentication` block. The provider instead adds the VRRP/AH firewall rules to
   `networking.firewall.extraCommands` and matching guarded deletions to
   `networking.firewall.extraStopCommands`, because NixOS's
   `services.keepalived.openFirewall` deletion commands abort the first firewall reload from
   a configuration without keepalived rules. These are NixOS realization options, not a
   cluster service. The cluster declaration remains under
   `clusters.<c>.network.keepalived`.
10. **Answer:** No additional package work is needed. The Phase 1 provider-root package
    mechanism already applies to alias and complex providers; the built-in providers in
    this phase expose no packages.
11. **Answer:** Remove `concrete` from the docs. Document `type = null` as reserved for
    alias/reference providers, state that concrete providers require a registered type,
    and state that external alias providers are allowed only under the same contract.
12. **Answer:** Tests must cover `reference` in both scopes and payload-only copying,
    `nodeAddress` for machines and VMs, alias-of-alias and missing/ambiguous targets,
    keepalived participation and VIP resolution in both directions, generated NixOS
    keepalived options, auto and explicit priorities, auto and explicit VRRP IDs, range and
    collision errors, and the absence of endpoint/name implementation.

### Tasks

- [x] Implement `reference` using `resolveAddress`.
- [x] Implement `nodeAddress`.
- [x] Implement `keepalived` node participation and cluster VIP resolution.
- [x] Add keepalived NixOS module contribution.
- [x] Add alias/payload copy and one-level target validation.
- [x] Add focused address-provider tests.
- [x] Stop after the first implementation pass and report for directional review before testing.
- [x] Review `concrete`: remove it from the docs if unused, or document it precisely.
- [x] Update docs only for accepted Phase 2 decisions.

### Exit criteria

- The complete address-provider catalogue documented in `AddressProviders.md` is
  implemented, except deliberately deferred extension points.
- `reference` and `nodeAddress` copy payload only.
- Alias chains and invalid alias targets fail with actionable errors.
- Keepalived participation and VIP resolution are validated in both scopes.
- No endpoint or name implementation exists yet.
- `nix flake check` passes.

**Status:** Phase 2 complete. `reference`, `nodeAddress`, and `keepalived` are
registered in the default bundle. Alias resolution uses a concrete-only view and rejects
alias-of-alias targets; external alias providers use the same null-type contract. Keepalived
contributes `services.keepalived` with `enable` and idempotent firewall rules for VRRP/AH on
participating nodes, validates participation in both directions, and assigns priorities/VRRP
IDs deterministically.
`nix flake check --no-build`, the focused Phase 2 tests, and `tests/tooling.sh` pass. The
implementation phase found two keepalived bugs, both fixed: `listToAttrs` entries used
`input` instead of `name`, and the failure fixture had to force a specific VRRP instance
value instead of deep-forcing the whole NixOS configuration. `concrete` was removed from
the design docs in favour of `type = null` for alias/reference providers.

## Phase 3 — Endpoints

**Goal:** implement endpoint types, exposed endpoints, serving-node resolution,
targets, bindings, and dependencies. Do not aggregate names into `network.names` or
implement `names.provide` in this phase.

### Questions to answer before coding

Record an answer for each question in this section before making implementation
changes.

1. What is the exact `extensions.endpointTypes.<type>` schema? Define
   `expose.options.registration`, `expose.options.declaration`,
   `expose.options.shared`, `expose.resolve`, `dependency.options`, and
   `dependency.external.options`, including merge and default rules.
2. Where are the built-in `ip`, `hostname`, and `unix` endpoint types registered, and
   how are duplicate type registrations detected?
3. How are dynamic `exposes.<type>.<name>` service options generated from registered
   endpoint types, and how are these combined with the service definitions in
   `src/options/extensionOptions.nix`?
4. What is the exact registration and cluster-declaration schema for `ip`,
   `hostname`, and `unix`, including `required`, `description`, `servingRoles`,
   `address`, `bind`, `hostname`, `aliases`, `path`, `protocol`, `scheme`, `port`,
   `name`, and `intents.visibility`?
5. At which pipeline step are endpoints resolved, and what `clusterConfig`/service
   view does the resolver receive? Map this to concrete steps in
   `src/default.nix` and `src/lib.nix`.
6. How is `servingNodes` computed after service selection? Define role validation,
   role union semantics, duplicate roles, service-selector requirements, disabled
   endpoints, and required endpoints with no serving nodes.
7. What is the exact resolver input/output contract for `servingNodes`/`nodeData`?
   Specify how omitted nodes become `{ }`, which keys are valid, and how built-in
   `bind` data is represented.
8. What are the exact resolved target shapes for `ip`, `hostname`, `unix`, and
   extension types? Define optional fields such as `node` and `name`, and state
   whether `port = null` is valid.
9. What are the exact `bind` semantics? Resolve the default for node address selectors,
   the required bind for cluster address selectors, selector syntax, tag conjunction,
   exactly-one-match validation, wildcard/loopback handling, and local visibility
   constraints.
10. How is per-endpoint `names` represented in this phase? Confirm that it is
    type-defined per-name-type data and that `network.names` aggregation is deferred to
    Phase 4.
11. What is the exact shape of `network.endpoints` and
    `services.<service>.endpoints.exposes`? Confirm whether they are the same value and
    whether `requires`/`wants` are excluded from the public catalogue.
12. What is the exact dependency schema for `requires` and `wants`? Define `types`,
    internal bindings, external bindings, `service`, `endpoint`, flattened type
    options, `null`, missing bindings, missing producer endpoints, and the
    `source`/`endpoint`/`targets` envelope.
13. What are the exact external `ip` binding rules for `name`, `address`, and `port`?
    Confirm exactly-one-of validation and the resolved target shapes.
14. How are extension endpoint types validated for `targets`, `names`, `nodeData`,
    and optional `visibility` without allowing them to bypass common framework
    invariants?
15. Which docs need adjustment if the implementation reveals a gap in the endpoint
    contract? Report conceptual changes before applying them.
16. Which focused tests and fixtures are required for endpoint resolution, role
    affinity, bind validation, dependency bindings, and extension types?

### Answers

1. **`extensions.endpointTypes.<type>` schema:** the registry entry has
   `expose.options.registration`, `expose.options.declaration`, and
   `expose.options.shared` option trees using the existing
   `optionTreeValueWorkaround`; `expose.resolve` is a required raw resolver
   function; `dependency.options` is an option tree for flattened requirement
   settings; and `dependency.external.options` is the option tree for an
   external binding. Option trees merge contributions at distinct paths and
   reject conflicting declarations of the same path. `registration` is
   service-maintainer-only, `declaration` is cluster-user-only, and `shared`
   supplies registration defaults that the cluster user may override.
2. **Built-in registration:** `ip`, `hostname`, and `unix` live under
   `src/modules/endpointTypes/` and are loaded by the default endpoint-type
   bundle from `flake.nix`, matching address types. An endpoint type is
   registered exactly once; the registry uses an exact-one-definition merge and
   rejects duplicate type names.
3. **Dynamic options:** `src/options/endpointOptions.nix` generates both the
   registration options under `extensions.clusterServices.<svc>.endpoints` and
   the cluster-user options under `services.<svc>.endpoints`. The user-side
   `exposes.<type>.<name>` option is generated only for registered types and
   names; its submodule combines `declaration` and `shared`, with registration
   shared values injected as per-leaf defaults. The user side also has a
   `nullOr` wrapper so optional endpoints can be absent or explicitly disabled.
   Unknown types and names have no option path.
4. **Built-in schemas:** `ip` has required `address` and optional `bind`
   declarations, shared `name`, `protocol`, `scheme`, and nullable `port`;
   `hostname` has required declaration `hostname`, shared `aliases`, `protocol`,
   and required `port`, and a declaration `bind` limited to `any` or `loopback`;
   `unix` has a required shared `path` and no address, name, bind, port, or
   protocol. Framework common fields are `required`, `description`,
   `servingRoles`, and shared `intents.visibility`.
5. **Pipeline:** endpoint resolution is a new `src/network/endpoints.nix` step in
   `src/default.nix` immediately after service selection and before
   `moduleTransformations`. It receives the pre-resolution cluster configuration
   and the resolved cluster view, including resolved selectors and roles, node
   addresses, and initial node configuration. `src/lib.nix` preserves
   `network.endpoints` in the resolved view, and `nixosOptions.nix` exposes it
   to final node modules.
6. **Serving nodes:** service selectors resolve to selected node names. An empty
   `servingRoles` uses all selected nodes; otherwise `servingNodes` is the unique
   union of the resolved role node sets. Every role node must be selected, every
   role name must be declared by the service, duplicates do not duplicate nodes,
   and every enabled endpoint needs at least one serving node. Disabled optional
   endpoints are skipped entirely.


7. **Resolver contract:** `servingNodes` is an attrset keyed by node name whose
   values are resolved node objects. A resolver returns `targets` (non-empty
   list), optional `names` (`nameType -> name -> entry`), optional `nodeData`
   (`node -> arbitrary attrset`), and optional `visibility`. The framework
   creates `{}` entries for omitted node data and rejects extra node-data keys;
   built-in `ip` and `hostname` use `{ bind = <normalized listener binding>; }`, and `unix`
   uses `{}`.
8. **Targets:** an `ip` node target is `{ node; address; name; port; }`; a
   cluster-address target omits `node`; `hostname` is `{ hostname; port; }`;
   `unix` is `{ node; path; }` per serving node; extension targets are
   type-defined. `port = null` is valid for `ip` because the endpoint contract
   declares `ip.port` as nullable and an IP-backed endpoint can be address-only;
   `hostname` and external `ip` require a port, and `unix` has no port.
9. **Bind semantics:** selectors are exactly one of a name or a tag object; tag
   matching is conjunction; a name or tag selector must match exactly one
   address. `bind` is `"any"`, `"loopback"`, `{ address = <name>; }`, or
   `{ tags = [ ... ]; }`, and is resolved independently on every serving node.
   `ip` defaults to the selected node address for a node selector and requires a
   bind for a cluster selector; `hostname` defaults to `"any"` and accepts only
   `"any"` or `"loopback"`; `unix` has no bind. Built-in resolvers normalize the
   per-node resolved bind to `{ mode = "any" | "loopback" | "address"; ipv4 = {
   address; } | null; ipv6 = { address; } | null; }`: `"any"` resolves to
   `0.0.0.0`/`::`, `"loopback"` to `127.0.0.1`/`::1`, and an address selector
   copies its configured families. Local target visibility constrains the
   declaration source per D29; mixed local and non-local targets are errors.
10. **Names in this phase:** resolvers return raw per-name-type data under
    `names.<nameType>.<name>`. Built-in `ip` and `hostname` produce `dns` entries
    and `unix` produces none. `managed`, the name-type registry, and
    `network.names` aggregation are deferred to Phase 4.
11. **Resolved views:** `network.endpoints.<service>.<type>.<name>` is the public
    catalogue and `services.<service>.endpoints.exposes` uses the same resolved
    values. `requires` and `wants` are excluded from the public catalogue and
    remain service-local only.
12. **Dependencies:** registration declares `types` (non-empty) and
    `external = false` by default. User bindings are type-first; the selected
    type must be listed, an internal binding sets `service` and `endpoint`, and
    an external binding uses `external` only when permitted. `requires` must be
    bound; `wants` may be absent or null and degrades when the producer endpoint
    is absent. The resolved envelope is exactly `source`, `endpoint`, and
    `targets`; internal `source` has `service`, `type`, and `endpoint`, external
    `source` has `external`. Type-specific dependency options are binding inputs
    and are not added to the resolved envelope.
13. **External `ip`:** exactly one of literal `name` or `address` is required and
    `port` is required. `name` resolves to `{ hostname; port; }` and `address`
    resolves to `{ address; port; }`. External targets are never resolved
    against the network views or published.
14. **Extension validation:** the framework requires an attrset result with only
    `targets`, `names`, `nodeData`, and `visibility`; targets must be a non-empty
    list; names and node data must be attrsets with valid serving-node keys; and
    visibility must use the address visibility vocabulary. Effective visibility
    is still framework-owned and defaults to `"cluster"` when omitted. Extension
    types cannot bypass common serving-node, target, node-data, visibility, or
    envelope invariants.
15. **Docs gaps:** if implementation exposes a gap, report its description and at
    least one concrete solution before applying a conceptual change. The first
    pass must not add `source.options`; the dependency envelope remains as
    documented.
16. **Focused tests:** cover built-in node and cluster targets, role affinity,
    bind defaults and validation, selector cardinality and tag conjunction,
    local visibility constraints, optional/required/disabled endpoints, unknown
    roles, empty serving sets, extension target/name/node-data/visibility
    validation, internal and external dependencies, missing producers, and the
    absence of `network.names` aggregation.


### Tasks

- [x] Add `extensions.endpointTypes`.
- [x] Register built-in `ip`, `hostname`, and `unix`.
- [x] Add service endpoint registration and cluster endpoint declaration options.
- [x] Add serving-node computation and role validation.
- [x] Add endpoint resolution, `targets`, `nodeData`, per-endpoint `names`, and
      effective visibility.
- [x] Add `network.endpoints` and resolved `services.<service>.endpoints.exposes`.
- [x] Add `requires`/`wants` bindings and dependency envelopes.
- [x] Add built-in target, bind, external-target, and local-visibility validation.
- [x] Add focused endpoint tests.
- [x] Stop after the first implementation pass and report for directional review before testing.
- [x] Update docs only for accepted Phase 3 decisions.

### Exit criteria

- Exposed endpoints resolve into `network.endpoints` and the service-local view.
- `servingRoles` correctly controls serving nodes, node targets, and per-node bind
  data for the built-in types.
- `ip` address and bind selectors resolve exactly one value where required.
- Dependency bindings resolve to the documented envelope.
- Per-endpoint `names` are computed but `network.names` is not aggregated yet.
- Existing services and `serviceAddresses` consumers remain unchanged.
- `nix flake check` passes.

**Status:** Phase 3 complete. Endpoint types, built-in `ip`/`hostname`/`unix`
registrations, generated service options, serving-role resolution, target/bind
validation, `network.endpoints`, and dependency envelopes are implemented. The
literal `hostname` value is a cluster declaration; the service registration owns
the endpoint contract and shared defaults. `network.names` and name-provider
filtering remain deferred to Phase 4. The first implementation pass required
fixes for endpoint declaration path generation, bind selector handling when
nullable option defaults are present, and endpoint error messages using the
type-defined `name` option instead of the endpoint identity.
`nix flake check --no-build` and the focused endpoint fixtures pass.

## Phase 4 — Name provisioning

**Goal:** add name types, aggregate endpoint names into `network.names`, and implement
name-provider services and filters. Do not migrate production consumers in this
phase.

### Questions to answer before coding

Record an answer for each question in this section before making implementation
changes.

1. What is the exact `extensions.nameTypes.<type>` schema, and how are built-in
   `dns` options (`canonical`, `aliases`, `aliasOf`) represented?
2. How does the framework add `managed` to endpoint name results and aggregate name
   entries without allowing a name type or endpoint type to override it?
3. What is the exact flat shape of an endpoint `names.<nameType>` result versus a
   `network.names.<nameType>` aggregate entry, including `visibility`, `endpoints`,
   and `addresses`?
4. How is `network.names` built from resolved endpoints, and how do we avoid
   accidental recursive forcing when aggregate entries contain full resolved endpoint
   objects and endpoints contain name results?
5. What exact `clusterConfig` value is passed to a `names.provide` filter? Confirm
   whether it includes the current `network.names`, `network.nameProviders`, or only a
   base view, and how self-reference is prevented or accepted.
6. What is the exact `names.provide.<nameType>` registration schema, filter signature,
   boolean validation, and `settings` value?
7. How are unmanaged `hostname` entries represented, excluded from filtering, and
   prevented from appearing in `network.nameProviders`?
8. What is the exact `network.nameProviders.<service>` view? Include `service`,
   `selectors`, `roles`, filtered `names`, and the framework entry metadata; node names
   are part of the aggregate rather than a provider-specific setting.
9. How are canonical names, aliases, standalone aliases, `aliases = []`, and
   `canonical = false` aggregated, validated, and checked for collisions?
10. How are DNS name validity, cluster suffix, empty suffix, and FQDN attribute names
    validated?
11. How is effective visibility computed for name entries, including explicit
    endpoint visibility, `ip` target minimum, `hostname` fallback, and `unix` fallback
    when no names are produced?
12. When and where is the managed-name-without-provider warning emitted, and how do
    unmanaged names avoid it?
13. Which docs need adjustment if name filtering or aggregate semantics are not
    implementable exactly as written? Report conceptual changes before applying them.
14. Which focused tests and fixtures are required for name types, aggregation,
    aliases, filtering, visibility, conflicts, and warnings?

### Answers

1. **`extensions.nameTypes.<type>` schema:** the registry entry has a
   `description`, a required `entry.options` option tree for the final flat entry
   fields, optional `endpoints.options` and `node.options` source schemas, and an
   optional `validateName` function. Option trees merge contributions at distinct
   paths and reject duplicate type registrations. The built-in `dns` type defines
   `canonical` (boolean), `aliases` (list of strings, default `[ ]`), and `aliasOf`
   (nullable string, default `null`) for entries and endpoints, plus `canonical` and
   `aliases` for node declarations, and uses the existing DNS name validator for its
   keys.
2. **Managed ownership:** endpoint types declare `expose.names.managed` (boolean,
   default `true`; `hostname` sets `false`). Endpoint resolution strips any
   resolver-supplied `managed` field and injects the type-level value. Name-type
   options must not declare `managed`; validation rejects it. The framework therefore
   owns the field and neither a name type nor an endpoint resolver can override it.
3. **Name entry shapes:** endpoint `names.<nameType>.<fqdn>` and aggregate
   `network.names.<nameType>.<fqdn>` use the same type-specific fields plus
   framework-owned `managed`, `visibility`, and `addresses`. Endpoint entries do not
   contain `endpoints`; that field would be redundant and recursive. Aggregate entries
   add `endpoints` containing the full resolved endpoint objects. Endpoint identities
   are used internally only for grouping and deduplication.
4. **Aggregation:** a pure name helper called from `eval.clusterConfig` derives
   `network.names` from the resolved `network.endpoints` view. Contributions are
   grouped by name type and FQDN, merged into the same flat entry shape, and then
   mapped back to full endpoint objects. Endpoint name entries contain no
   `endpoints` field, so the aggregate-to-endpoint-to-names path has no cycle. A
   focused deep-forcing test verifies this.
5. **Filter cluster view:** `names.provide` filters receive the endpoint-resolved
   cluster view, i.e. the `eval.clusterConfig` result after endpoint resolution but
   before name aggregation. `network.names` and `network.nameProviders` are not
   populated in that view. There are two main concepts: the **cluster definition**
   (the declaration tree under `config.domain`) and the **resolved view** (the
   `eval.clusterConfig` result). Stages are sub-qualifiers of the resolved view, not
   separate concepts; “pre-resolution” is not used.
6. **`names.provide` schema:** `extensions.clusterServices.<service>.names.provide`
   is generated from registered name types; each `<nameType>` entry is nullable and
   defaults to `null`. A non-null filter is called with
   `{ name, entry, settings, clusterConfig }`, where `settings` is the resolved
   service configuration. The filter must be a function and return a boolean;
   otherwise evaluation fails naming the provider and FQDN.
7. **Unmanaged entries:** `hostname` names have `managed = false`. They remain in
   `network.names` but are excluded before filter invocation and never appear in
   `network.nameProviders`. They never produce the unprovided-name warning.
8. **Provider view:** `network.nameProviders.<service>` is a minimal 1:1 projection
   `{ service = <full resolved service object>; names = <filtered names>; }`. Selectors,
   roles, and user settings are read through `service`; they are not flattened or
   copied into the view. A service with no non-null `names.provide` is not present.
9. **Canonical names and aliases:** every canonical name, alias, and standalone alias
   is a complete flat entry. Canonical entries keep `aliases` as navigation only;
   alias entries carry `aliasOf`. `canonical = false` with aliases produces alias
   entries, and with no aliases produces none. Duplicate FQDNs merge when management
   and normalized type-specific fields agree; managed/unmanaged conflicts and
   incompatible fields are errors. Disjoint address sets on duplicate managed names
   warn.
10. **DNS validation:** the `dns` name type validates every aggregate FQDN, including
    names produced by extension endpoint types. `domain.suffix` uses the existing
    FQDN option validation; generated canonical names are validated after assembly.
    FQDN attribute keys are ordinary quoted Nix strings; DNS validity is enforced by
    the name type.
11. **Visibility:** endpoint resolution owns effective visibility. An explicit
    endpoint `intents.visibility` wins; otherwise `ip` uses the minimum target address
    visibility, `hostname` falls back to `cluster`, `unix` to `node`, and extension
    types default to `cluster`. Aggregate visibility is the minimum across
    contributing endpoints using `loopback < node < cluster < site < public`.
12. **Unprovided-name warning:** during name aggregation, after provider views are
    known, emit one warning per managed FQDN whose name type has no configured
    provider service with a non-null `names.provide.<type>`. A provider that
    intentionally filters a name out does not trigger this warning. Unmanaged names
    are skipped.
13. **Docs adjustments:** `NameProviders.md` and `ServiceEndpoints.md` will use the
    two-concept terminology, document the endpoint-type `expose.names.managed` flag,
    the name-type `validateName`, the revised entry shapes, aggregate full endpoint
    objects, the minimal provider view, and the warning rule. Decision text D33/D35 is
    updated only where it now conflicts with those accepted details.
14. **Focused tests:** cover name-type registration and DNS validation, canonical and
    alias aggregation, no-name cases, managed and unmanaged entries, visibility,
    duplicate merge and conflict errors, deep forcing of `network.names`, extension
    name types, managed-only filtering, filter boolean validation, provider view
    shape, and the unprovided managed-name warning.

### Tasks

- [x] Add `extensions.nameTypes` with built-in `dns`.
- [x] Aggregate endpoint names into `network.names`.
- [x] Add managed and unmanaged name entries, visibility, endpoints, and addresses.
- [x] Add canonical-name and alias aggregation with collision validation.
- [x] Add `names.provide` to cluster service registrations.
- [x] Implement managed-only filter invocation and `network.nameProviders`.
- [x] Add the managed-name-without-provider warning.
- [x] Add focused name tests.
- [x] Stop after the first implementation pass and report for directional review before testing.
- [x] Update docs only for accepted Phase 4 decisions.

### Exit criteria

- `network.names` contains canonical names, aliases, and unmanaged entries.
- Name providers receive only managed entries and generate filtered views.
- Name aggregation does not mutate endpoint or declaration data and does not create
  recursive forcing.
- Visibility and conflict rules match the docs.
- Production DNS, hosts, and other consumers are not migrated yet.
- `nix flake check` passes.

**Status:** Phase 4 first implementation pass complete. Name types, the built-in
`dns` schema, endpoint `expose.names.managed`, framework name metadata, full
`network.names` aggregation, filtered `network.nameProviders`, and the
managed-name-without-provider warning are implemented. Endpoint name entries omit
`endpoints`; aggregate entries contain full resolved endpoint objects. Name
aggregation lives in `eval.clusterConfig` through a pure helper, not in a
transformation. `nix flake check` passes with the focused name and provider fixtures.

## Phase 5 — Name-provider migration

**Goal:** migrate the built-in DNS/hosts service and any other name-producing consumer
to `network.names`/`names.provide`/`network.nameProviders`. Do not migrate Vault or
Kubernetes in this phase.

### Questions to answer before coding

Record an answer for each question in this section before making implementation
changes.

1. Is the DNS service a `names.provide.dns` provider, a `network.nameProviders`
   consumer, or both? State the exact filter and provider view it reads.
2. How does the service include node FQDNs independently of endpoint names? Use the
   node-name source in `network.names`; the deprecated `hosts` role is removed.
3. What replaces `dns.customEntries`? Is it removed, retained as an explicit escape
   hatch, or expressed through `hostname` endpoints?
4. Does the active service remain `dns`, become `hosts`, or keep `simple-dns` as the
   module name? State the module/service naming contract.
5. How are unmanaged `hostname` names excluded from provider output while remaining in
   `network.names`?
6. Which focused tests prove the service consumes the provider view and does not
   bypass the name/address model?
7. Which permanent docs, status lines, and example references must be updated now, and
   which wait for the example phase?

### Tasks

- [x] Add the `names.provide.dns` registration to the DNS/hosts service.
- [x] Rewrite the DNS/hosts module to consume `network.nameProviders`/`network.names`.
- [x] Decide and implement node-name aggregation and inclusion.
- [x] Keep `customEntries` until Phase 6 and add typed `services.dns.records`.
- [x] Add focused tests for provider filtering, managed-only names, and node entries.
- [x] Update `ClusterServices.md`, `NameProviders.md`, and related status lines.
- [x] Leave Vault and Kubernetes on their existing surfaces.
- [x] Complete the first implementation pass.

### Exit criteria

- The DNS/hosts service consumes the name-provider view or explicitly documented name
  aggregate.
- Managed endpoint names are published; unmanaged names are not.
- Node FQDN behavior is documented and tested.
- `customEntries` is either removed or explicitly justified and documented.
- No Vault or Kubernetes migration is included.
- Focused tests and `nix flake check` pass.

### Phase 5 implementation decisions

- The service remains `dns`; the module remains `simple-dns`.
- The DNS service is both a `names.provide.dns` provider and a consumer of
  `network.nameProviders.dns.names.dns`.
- Name types require a final `entry.options` schema; `endpoints.options` and
  `node.options` are optional source schemas. All entries are normalized against
  `entry.options`.
- The DNS service no longer has `includeNodeNames` or the `hosts` role; it publishes all
  managed names with addresses on the selected nodes.
- Node names are intrinsic sources in `network.names`, not endpoint names.
- Node names are declared under `machines.<n>.network.name.<type>` and
  `vms.<n>.network.name.<type>`.
- Name types declare a required `entry.options` schema and optional `endpoints.options`
  and `node.options` source schemas. A null endpoint schema does not disable endpoint
  names; a null node schema disables the node declaration path.
- Node names are managed by default. `managed = false` keeps them in `network.names` but
  excludes them from provider views and warnings.
- Node addresses come from `node.network.addresses.ip`; `loopback` and `node` visibility
  addresses are excluded; `primary` sorts first.
- `customEntries` remains until Phase 6. `services.dns.records` is the typed,
  provider-specific replacement.

**Status:** Phase 5 first implementation pass complete. Endpoint and node names share
`network.names`; name types define required `entry.options` plus optional source schemas,
and the built-in DNS service consumes the filtered provider view and writes managed endpoint
names, managed node names, and typed static records. Focused fixtures, `nix flake check`, and
`tests/tooling.sh` pass.

## Phase 6 — Quarantine unfinished Vault and remove the legacy surface

**Goal:** remove the active `serviceAddresses`/`clusterlib.ip.*` surface as early as
possible without pretending Vault is migrated. Vault is unfinished and is quarantined
outside active evaluation.

### Questions to answer before coding

1. What exactly moves into `archive/unfinished/vault/`? Include the service module,
   examples 05/06, and any Vault-only helper files.
2. How is the inactive Vault module removed from the flake/module index and from
   active documentation/module tables?
3. Which active examples or tests still reference Vault, `serviceAddresses`, or
   `clusterlib.ip.*`, and how are they removed or archived?
4. Which fields in `src/options/options.nix`, `src/options/nixosOptions.nix`, and
   `src/lib.nix` exist only for `serviceAddresses` and can now be removed?
5. Which legacy helpers remain under `clusterlib.ip.*`, and what replaces them for
   current examples and internal users?
6. Which searches prove the active tree is clean while excluding `archive/`?
7. What marker/status text communicates that Vault is unfinished rather than removed
   because it was completed?

### Legacy inventory

Every deprecated symbol must be removed, replaced, or explicitly assigned to a later phase:

| Symbol | Current consumers | Replacement | Removal |
| --- | --- | --- | --- |
| `serviceAddresses` | Vault, legacy options | endpoints | Phase 6 |
| `clusterlib.ip.*` | Vault examples, old options examples | address providers/endpoints | Phase 6 |
| `customEntries` | Vault examples | `services.dns.records` | Phase 6 |
| `node.ips` | Kubernetes; no longer DNS | `network.addresses` | Phase 10 |
| `get.ips` | `node.ips` | new node address view or removed | Phase 10 |
| `get.interface.*` | `get.ips` | removed with `get.ips` | Phase 10 |
| `virtualIps` | Kubernetes | keepalived address provider | Phase 10 |

Add an allowlisted search that excludes `archive/`, generated results, and historical
decision text:

```sh
rg -n --glob '!archive/**' --glob '!**/result/**' \
  '\bserviceAddresses\b|\bclusterlib\.ip\b|\bcustomEntries\b|\bvirtualIps\b|\bnode\.ips\b|\bget\.ips\b|get\.interface' \
  src tests examples doc
```

### Tasks

- [x] Create `archive/unfinished/vault/README.md`.
- [x] Move the Vault service and examples 05/06 under
      `archive/unfinished/vault/`.
- [x] Remove `clusterConfigModules.vault` from the active flake surface.
- [x] Remove active Vault references from `Readme.md`, `examples/readme.md`, and
      `ClusterServices.md`.
- [x] Remove `serviceAddresses` from active options and the resolved machine/VM view.
- [x] Remove `clusterlib.ip.*` from active public helpers.
- [x] Keep Kubernetes `virtualIps` independent; do not remove it in this phase.
- [x] Add legacy searches that exclude `archive/` and historical decision text.
- [x] Stop after the first implementation pass and report for directional review
      before testing.

### Exit criteria

- No active source, test, example, or flake module consumes `serviceAddresses`.
- No active source or example exposes or consumes `clusterlib.ip.*`.
- Vault code and examples are clearly archived as unfinished, not presented as
  completed.
- Kubernetes retains its own `virtualIps` surface until Phase 10.
- Searches pass when `archive/` and historical `Decisions.md` text are excluded.
- `nix flake check` passes for the active tree.

**Status:** Phase 6 implementation complete. Unfinished Vault and examples 05/06 are
archived under `archive/unfinished/vault/`; the active flake no longer exposes Vault.
`serviceAddresses`, `clusterlib.ip.*`, and `services.dns.customEntries` have been removed.
Kubernetes `virtualIps` remains intentionally independent. The legacy search, `nix flake
check`, and `tests/tooling.sh` pass.


## Phase 7 — Routes and gateways

> **Superseded in part:** The route declaration surface and minimal cluster-network model
> in this phase are replaced by Phase 8's network-type/subnet model. The route realization
> engine, ownership marker, safety guards, readiness gate, and IPv6 verification remain
> reusable. The old `network.routes` cluster/node surface and `network.networks` minimal
> prefix-set surface are removed in Phase 8, with no compatibility shim.

**Goal:** give the network model a first-class route concept, specified and documented before
implementation, so the examples can teach forwarding without inventing NixOS-level wiring.

The framework has no route or gateway concept at all. No address provider writes a route,
`network.routes` does not exist, and `src/deployment.nix` copies interfaces but not routes. The
example curriculum cannot teach a realistic network without one, so this phase comes before the
examples.

### Questions and answers

1. **Is `network.routes` the right framework path, or `network.route`?**
   `network.routes`. It is a framework-owned collection next to `addresses`, `endpoints`,
   `names`, and `nameProviders`, and it is added to `reservedProviderNames` in
   `src/validation.nix` so a provider cannot collide with it. `networks` is added to the same
   list.

2. **Does a provider `device`/`routes` hook belong on the address-provider contract?**
   No. Both drafted fields are withdrawn ([D45](Decisions.md#d45-routes-add-no-field-to-the-address-provider-contract)).
   Once realization is device-independent neither is needed, and a hook would put a third
   responsibility on the address contract for no gain.

3. **Should `metric` be rejected on networkd?**
   No longer applicable. `metric` is passed to `ip route`, so the nixpkgs
   `networking.interfaces` string-typing defect never arises and `metric` works on both backends.

4. **Should cluster routes be opt-in per node, or inherited?**
   Inherited by every node whose `via` selector resolves
   ([D43](Decisions.md#d43-cluster-routes-are-inherited-by-the-nodes-that-can-realize-them)). A
   cluster route must have a next hop, so a literal `via` and a link-scope route are node-scope
   only.

5. **Does `type` need more than the four values `networking.interfaces` accepts?**
   No. The four `ip route` values are passed through; the framework does not restrict them to a
   nixpkgs option type.

6. **How is the device inferred — is it really needed for every route?**
   The framework does not infer devices; the kernel does. A device is stated only for an off-link
   next hop, an ambiguous prefix, or a link-scope route
   ([D41](Decisions.md#d41-devices-are-named-never-tagged-and-never-inferred)). Verified: an
   on-link `via` needs no device, an off-link `via` is rejected without one, and a device that
   does not carry the next hop is rejected too.

7. **Is a provider `device` field needed?**
   No. `AddressProviders.md` gains no route-related field.

8. **How is a device selected for a cluster route?**
   Per node, by the same rule: omit `via.device` when the next hop is on-link, or state it.

9. **Where does the device live in the declaration?**
   Under the next hop, as `via.device`, not as a top-level `dev`
   ([D40](Decisions.md#d40-the-device-belongs-to-the-next-hop-so-it-is-viadevice)).

10. **How do off-link gateways work, given the kernel rejects them?**
    `via.device` plus `onlink`, and `onlink` is **derived** rather than declared
    ([D42](Decisions.md#d42-onlink-is-derived-never-declared)). Verified: device without `onlink`
    fails, `onlink` without a device fails, and `onlink` takes no value so it cannot travel
    through `options`.

11. **Should a minimal cluster network be introduced?**
    Yes, as a name, a CIDR list, and tags only
    ([D47](Decisions.md#d47-a-cluster-name-is-not-a-route-destination-a-cluster-network-is)). It
    promises nothing `ClusterNetworks.md` forbids, so that document stays deferred.

12. **Should devices be tagged?**
    No. There is no device registry and none is added to the provider contract.

13. **Should device names be validated?**
    No. `match` has no kernel name, plain NixOS configuration can own a device, and a route may
    target a device no provider declares. A wrong name fails loudly at activation.

14. **What happens when a tag `via` matches several addresses?**
    It is an error listing the candidates. Load sharing is expressed explicitly with `nexthops`,
    which realizes one multipath route
    ([D44](Decisions.md#d44-duplicate-destinations-are-a-metric-decision-never-an-expansion)).
    Verified: duplicate destination plus same metric is refused by the kernel.

15. **Can a next hop be in another cluster?**
    Yes. `via` accepts an optional `cluster` qualifier
    ([D48](Decisions.md#d48-cross-cluster-next-hops-are-supported)). Verified: a node can read
    another cluster's resolved addresses, and mutual reads across two clusters do not recurse.

16. **Does this make internet access work?**
    No, and the phase must not claim it does
    ([D49](Decisions.md#d49-a-route-does-not-provide-internet-access)). NAT and DNS resolvers stay
    out of scope; `deployment.nix` keeps its nameserver `# TODO`.

17. **Is `via = { device = ...; };` a gateway?**
    No. It is a link-scope route: the prefix is directly attached to that device
    ([D50](Decisions.md#d50-a-link-scope-route-is-local-reachability-not-a-gateway)). Verified:
    it stores as `scope link`, so no router is consulted. Useful for local reachability, never for
    reaching the internet.

### Design

**Terminology.** A *gateway* is the next hop of a default route. A *route* is a destination
prefix plus a next hop and attributes. The model has routes only; a gateway is
`destination = "0.0.0.0/0"` (or `"::/0"`). Several default routes are several routes with
different `metric` values.

**A route is destination plus next hop. The device is an optional constraint.** This is the
kernel's own model and the model of the systems that own forwarding tables: the Linux kernel, CNI,
Neutron, cloud route tables, VyOS, FRR, BIRD, and NixOS `networking.defaultGateway` all treat the
device as optional. Only systemd-networkd binds routes to a device, and it does so because
`[Route]` lives inside a `[Match]`-bound `.network` file, not because the concept requires it.

**Declaration.** Framework-owned and provider-independent, at node and cluster scope:

```nix
network.routes.<name> = {
  destination = "10.50.0.0/16";   # CIDR, or { network = <name|{tags}>; }
  via = ...;                       # one next hop
  # or
  nexthops = [ ... ];              # one multipath route; entries are `via` forms
  metric = 100;
  type = "unicast";                # unicast only in this phase
  options = { scope = "global"; };  # allowlisted keys only
};
```

`via` and `nexthops` are mutually exclusive. `metric` and the allowlisted `options` keys are passed
to `ip route`; the framework interprets only `destination`, `via`/`nexthops`, and `onlink`. `table`
is deferred to a policy-routing phase together with `rules`
([D55](Decisions.md#d55-table-ships-with-rules-in-a-later-policy-routing-phase)), and `options` is
an allowlist so that deferral is enforced rather than promised
([D60](Decisions.md#d60-options-is-an-allowlist-not-free-form)). `type` is `unicast` only
([D61](Decisions.md#d61-type-is-restricted-to-unicast)).

**`via` forms.**

| Form | Meaning |
| --- | --- |
| `via = "<literal ip>";` | literal next hop; kernel resolves the device |
| `via = { address = <name>; };` | named next hop; kernel resolves the device |
| `via = { tags = [ ... ]; };` | tag next hop; kernel resolves the device |
| `via = <one of the above> // { device = <name>; };` | the link that must carry the next hop |
| `via = { device = <name>; };` | no next hop; a link-scope route |

`{ address }` and `{ tags }` follow the endpoint `bind` selector rules: exactly one match, no
fallback, no first-match. `{ address = "<name>"; }` is an address entry name under
`network.addresses.ip.<name>`, not a DNS name under `network.names`. Both selector forms accept an
optional `cluster` qualifier, defaulting to the node's own cluster.

The literal form is not bad practice; it is the only way to name a next hop the model does not
know, such as an external router.

**The device.** `via.device` is a plain device name. There is no device tag selector and no device
registry. The user must know the name; the framework does not validate it against the declared
providers.

**`onlink` is derived.** The kernel requires `onlink` exactly when a device is stated and the next
hop is outside that device's prefixes, and rejects `onlink` without a device. The framework emits
it when and only then. There is no `onlink` field. `onlink` is the one nexthop attribute that
takes no value, so it cannot travel through `options`.

The device's prefixes come from the resolved address view, or from `config.networking.interfaces`
when the device is declared by plain NixOS configuration. Reading the latter is safe because the
route module writes a unit rather than that option; a module that both read and wrote it
recurses.

**Multi-match.** An ambiguous tag selector is an error listing the candidates. Load sharing uses
`nexthops`, which realizes one ECMP route. An automatic "one route per match" rule is rejected:
duplicate destinations with equal metrics are refused by the kernel, and inventing metrics would
change selection behaviour silently.

**Realization.** One framework-owned systemd oneshot, `Type = oneshot`,
`RemainAfterExit = true`, `path = [ iproute2 ]`, ordered like `networking.localCommands`, running
`ip route replace …` and the inverse on stop ([D46](Decisions.md#d46-routes-are-realized-by-a-systemd-oneshot)).
It writes neither `networking.interfaces` nor `systemd.network.networks`. This is required, not
merely preferred:

- a `40-<dev>` unit emitted through `networking.interfaces` sorts before a `match` provider's
  `.network` unit and shadows it, so the provider's addresses are never applied (verified);
- the same option needs a kernel device name, so it cannot express a device-independent route;
- the nixpkgs option rejects `metric` on networkd.

On networkd the framework sets `systemd.network.config.networkConfig.ManageForeignRoutes = false`,
because networkd otherwise removes routes it did not configure. This is a global setting and is
documented as a side effect.

The unit is built in four steps ([D51](Decisions.md#d51-a-faulty-route-must-not-cost-a-node-its-connectivity)):
an **on-link readiness gate** ([D57](Decisions.md#d57-the-readiness-gate-tests-on-link-resolvability-not-resolvability)),
a **scoped pre-flush** by `(proto, table)` ([D52](Decisions.md#d52-the-framework-owns-exactly-its-own-routes-marked-by-a-private-proto)),
**independent per-route application**, and a **non-zero exit** when anything failed.

**Security.** Every value is rendered as a quoted argument with `lib.escapeShellArgs` and is
additionally pattern-constrained; nothing is spliced into the script
([D56](Decisions.md#d56-route-values-are-never-spliced-into-the-realization-script)). Two guards
protect the node from a self-inflicted outage: a route may not capture one of the node's own
connected prefixes ([D58](Decisions.md#d58-a-route-may-not-capture-the-nodes-own-connected-prefixes)),
and two routes for the same `(destination, metric)` are rejected
([D59](Decisions.md#d59-two-routes-for-the-same-destination-and-metric-are-rejected)).

**IPv6.** The family is selected from the parsed destination (`ip route` versus `ip -6 route`).
The off-link `via.device` plus derived `onlink` path is verified for IPv4 only and is documented
as unverified for IPv6 until proven
([D62](Decisions.md#d62-ipv6-is-unverified-until-the-off-link-path-is-proven)).

**Cluster scope.** A cluster route is inherited by every node whose `via` selector resolves. A
node without a matching address does not get the route and does not fail. A cluster route must
have a next hop, so a literal `via` and a link-scope route are node-scope only, because neither
can filter nodes.

**Destinations and cluster networks.** `destination` is a CIDR or `{ network = <name|{tags}>; }`.
A cluster network is declared at `clusters.<c>.network.networks.<name> = { cidrs; tags; }` and
expands to one route per CIDR. It is a name, a list of prefixes, and tags only: no overlay, no
address generation, no DNS, no routing protocol. `ClusterNetworks.md` stays deferred and keeps its
open questions. A bare cluster name is not a destination.

**Validation.**

- `destination` is a CIDR or a network reference; every expanded CIDR must parse.
- `via` is exactly one form; `via` and `nexthops` are mutually exclusive.
- A selector must match exactly one address; several matches is an error listing the candidates.
- A cluster route must have a next hop.
- `device` is a plain name and is not validated against providers.
- Route names are unique per scope; node and cluster names are independent.
- A network reference must exist and must have at least one CIDR.
- `routes` and `networks` are added to `reservedProviderNames` in `src/validation.nix`.

**ISO.** Routes are realized by a unit, so they no longer reach the installation ISO through
`networking.interfaces`; the unit is copied explicitly in `src/deployment.nix`. The
`# TODO: nameservers and gateway!` becomes: nameservers still missing, gateway covered by routes.
NAT and resolvers remain out of scope.

### Tasks

7a — spec and documentation:

- [x] Write `doc/Routes.md`.
- [x] Record the decisions in `doc/Decisions.md`.
- [x] Update `NodeAddresses.md`, `AddressProviders.md`, `ClusterNetworks.md`, `Readme.md`.
- [x] Insert this phase, renumber the following phases, and extend the authorized framework
      changes in this plan.
- [x] Revise the spec for the device-independent model: no provider `device`/`routes` field, no
      device inference, `via.device` instead of top-level `dev`, derived `onlink`, `nexthops`,
      cross-cluster `via`, cluster networks, oneshot realization, `ManageForeignRoutes`.
- [ ] Stop for directional review of the revised spec.

7b — implementation, after review:

- [x] Add `network.routes` at node and cluster scope, `clusters.<c>.network.networks`, and
      `routes`/`networks` to `reservedProviderNames`.
- [x] Add `via` resolution (literal, address, tags, optional `device`), `nexthops` ECMP
      resolution, cross-cluster resolution, destination expansion, derived `onlink`, and
      validation.
- [x] Add the route oneshot: on-link readiness gate, scoped pre-flush by `(proto, table)`,
      independent per-route application, non-zero exit on failure, and
      `ManageForeignRoutes = false` on networkd.
- [x] Render the unit with `lib.escapeShellArgs`; never splice strings.
- [x] Constrain `device`, `options` keys, and `options` values by pattern, and allowlist
      `options` keys.
- [x] Reject a route that overlaps one of the node's own connected prefixes.
- [x] Reject two realized routes for the same `(destination, metric)`.
- [x] Restrict `type` to `unicast`.
- [x] Select the `ip`/`ip -6` family from the destination and verify the IPv6 off-link path.
- [x] Copy the route unit into the installation ISO.
- [x] Add focused tests: every `via` form including `via.device`, link-scope routes, `nexthops`
      including a default route, cross-cluster `via`, network destinations, cluster-scope
      inheritance, derived `onlink` in both directions, `metric`, both backends, and a test
      asserting a `match` provider's `.network` unit is neither perturbed nor shadowed.
- [x] Add failure tests: one invalid route does not prevent the default route or later routes;
      a foreign route with another `proto` survives the pre-flush; a renamed declaration is
      cleaned up; a not-ready next hop is reported as unreachable rather than as a config error.
- [x] Add security tests: an injected device name or `options` value cannot execute a command; a
      route overlapping a connected prefix is rejected; a duplicate `(destination, metric)` is
      rejected; a rejected `options` key names the phase that will add it.
- [x] Run `nix flake check --no-build` and `./tests/tooling.sh`.

7c — corrections found while planning Phase 9 (D12):

- [x] Branch the readiness gate on whether a route states a device: a stated device gates on
      the device existing, an omitted device gates on on-link resolvability (D63).
- [x] Retry the readiness gate within a bounded window instead of a single probe (D64).
- [x] Add `via.ip` for a literal next hop so a literal can carry a device, with error hints
      pointing between `ip` and `address` (D13, D65).
- [x] Refuse a `network.routes` default route while `networking.defaultGateway` or
      `networking.defaultGateway6` is set for the same family (D66).
- [x] Verify the IPv6 off-link path and drop the unverified caveat (D67).
- [x] Add tests for each correction and re-run `nix flake check --no-build` and
      `./tests/tooling.sh`.

### Exit criteria

- `doc/Routes.md` is authoritative and reviewed, including the on-link/off-link explanation.
- `network.routes` exists at node and cluster scope; `network.networks` exists at cluster scope.
- A default route, a named-address next hop, a tag next hop, and a cross-cluster next hop all
  evaluate and realize.
- A network destination expands to one route per CIDR.
- A link-scope route realizes a `scope link` route and needs no next hop.
- Cluster routes reach exactly the nodes whose `via` resolves.
- `via.device` is stated only for off-link, ambiguous, or link-scope routes, and an on-link route
  emits no `onlink`.
- An ambiguous tag selector fails with the candidates listed; `nexthops` produces one ECMP route.
- A route never writes `networking.interfaces` or `systemd.network.networks`, proven by a test
  that a `match` provider's unit is unchanged and unshadowed.
- Routes reach the installation ISO.
- No address provider gained a route-related field, and no device registry exists.
- A single faulty route cannot remove or prevent the default route; failures are reported per
  route and the unit exits non-zero.
- The pre-flush deletes only framework-owned routes and leaves foreign `proto` routes intact.
- An off-link route with `via.ip` and `via.device` realizes, and the readiness gate waits for a
  late address instead of failing.
- A framework default route and a NixOS default gateway for the same family cannot coexist.
- A renamed or removed route declaration is cleaned up on the next activation.
- No value can execute a command: the unit is rendered with quoted arguments and pattern-checked
  values, proven by a test.
- A route that would capture a connected prefix, or duplicate a `(destination, metric)`, is
  rejected at evaluation.
- `options` rejects `table` and the other reserved keys, and `type` rejects everything but
  `unicast`.
- IPv6 is either verified end to end or documented as unverified; it is not claimed on the
  strength of IPv4 symmetry.
- The phase does not claim internet access works; NAT and resolvers remain outstanding.
- `ClusterNetworks.md` remains deferred, keeps its open questions, and gains the named-prefix note.

## Phase 8 — Network types, subnets, and membership model

**Goal:** replace the Phase 7 route/cluster-network model and the single `ip` address type
with the network-type/subnet model documented in `ClusterNetworks.md`, `NodeAddresses.md`,
`AddressProviders.md`, `Routes.md`, `ServiceEndpoints.md`, and `NameProviders.md`. This is a
breaking redesign; this is the initial implementation branch, so no compatibility shims are
kept.

**Starting point:** Phase 7 routes and cluster networks are implemented in the current
branch, but the design review found that a gateway is not a cluster address, that a subnet is
the natural L3 network unit, and that address family/prefix belong to the network, not the
address. The docs have been updated first to the target model. Implementation starts here.

### Questions and answers

1. **What is a subnet and a network type?**
   A subnet is a network type with one CIDR and one address type. Network types are registered
   under `extensions.networkTypes`; a network instance declares exactly one address type chosen
   from the type's registered `addressTypes` list. Built-in `subnet` accepts `ipv4` and `ipv6`.
   Network types own their declaration/resolved payload and membership validation.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

2. **How are address types split and placed?**
   Split `ip` into `ipv4` and `ipv6`, each with a single-address payload and no prefix or family
   wrapper. Address types declare `placements = [ "network" "standalone" ] | [ "network" ] |
   [ "standalone" ]`. `ipv4`/`ipv6` allow both placements; a standalone address type such as a
   Unix socket allows only `standalone`. A network-bound address infers type and prefix from the
   network; a standalone address has no network and requires explicit address-type placement via
   the `network.<addressType>` root.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

3. **Where are node interfaces and provider declarations written?**
   Inside node network memberships for network-bound addresses:
   `machines.<n>.network.networks.<name>.<provider>.<input>.addresses.<address>`.
   The membership block is the node's attachment to the network, including route overrides.
   Address declarations outside memberships live under the address-type root:
   `machines.<n>.network.<addressType>.<provider>...` and are standalone/external. The same
   placement rule applies at cluster scope. Provider declarations from multiple memberships are
   merged per node/provider/input; shared input options must agree and address names remain
   unique per node across all placements.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

4. **How are routes and gateways owned?**
   Routes are a network-type property, not a framework-global cluster option. The built-in
   `subnet` type owns `gateways`, `routes`, destination expansion, and route-family validation.
   The framework keeps a reusable route-realization engine (unit, ownership `proto`, scoped
   flush, readiness gate, failure isolation, quoted arguments, guards). Node-local special
   cases use a separate low-level `network.hostRoutes` escape hatch with literal/device/offlink
   forms; it is not part of the network-type model. Per-node membership overrides can disable or
   patch inherited network routes (`routes.<name> = null` or a route patch).
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

5. **How do endpoints select and bind multiple address types?**
   The `ip` endpoint accepts address types `ipv4` and/or `ipv6`; `ipFamily = "any" | "ipv4" |
   "ipv6"` (default `"any"`) constrains both target and bind resolution. A name selector
   resolves one address; a tag selector resolves at most one address per accepted address type
   and at least one overall. One target remains per serving node/cluster; the target carries
   `addresses = { ipv4 = <resolved address> | null; ipv6 = ... }` (Option A). Bind normalizes
   to the same family map. D29 local-target validation is per address type: every local target
   address must be covered by a matching bind. Names aggregate typed addresses; DNS emits A for
   `ipv4` and AAAA for `ipv6`.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

6. **How do external addresses and references work?**
   Standalone addresses are structural external addresses under `network.<addressType>`; no
   reserved `"external"` string is needed. `reference` must stay in the same network as its
   target and inherits the target network when omitted; `nodeAddress` preserves the network.
   Network-bound host-interface addresses derive their prefix from the subnet; a standalone
   configured interface address supplies its prefix manually. Unconfigured standalone addresses
   (known/VIP/endpoint) may omit a prefix. Standalone configured addresses are therefore allowed
   with an explicit `prefixLength`.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

7. **Are old APIs kept?**
   No. The old single `ip` payload (`ipv4`/`ipv6` wrappers and address-level prefix), old
   cluster/node `network.routes`, old minimal `network.networks` prefix sets, and old reserved
   provider-name root model are removed or superseded. Docs are authoritative; implementation
   breaks them directly.
   **Decided by:** project direction (pre-publication initial branch), carried into Phase 8.
   **Date:** 2026-12-19.

8. **Can keepalived VIPs be gateway definitions?**
   Yes, explicitly: a gateway can use a literal `ip`, a same-network address name, or a same-
   network tag selector, resolved per node against node and cluster addresses in that network.
   A keepalived VIP is a valid gateway reference when the owning service actually forwards
   traffic; the framework does not enable forwarding/NAT or verify router health.
   **Decided by:** design review, carried into Phase 8. **Date:** 2026-12-19.

### Design snapshot

```nix
# cluster network declaration
clusters.example.network.networks.subnet.lan = {
  addressType = "ipv4";
  cidr = "192.168.122.0/24";

  gateways = {
    default = { ip = "192.168.122.1"; };
    router = { address = "router-vip"; };
    backup = { tags = [ "uplink-router" ]; };
  };

  routes = {
    default      = { destination = "0.0.0.0/0"; gateway = "default"; };
    default-backup = { destination = "0.0.0.0/0"; gateway = "backup"; metric = 200; };
    storage      = { destination = { network = "storage"; }; gateway = "default"; };
  };
};

# node membership: address providers and route overrides
machines.vm0.network.networks.lan = {
  interface.eth0.addresses.primary = { address = "192.168.122.200"; };
  routes.default = null;
};

machines.vm0.network.networks.lan6 = {
  interface.eth0.addresses.primary6 = { address = "fd00:1234::200"; };
};

# standalone/external address (no network)
machines.vm0.network.ipv4.known.addresses.management = {
  address = "10.0.0.50";
};

# standalone configured interface address supplies its prefix manually
machines.vm0.network.ipv4.interface.lo.addresses.loopback = {
  address = "127.0.0.1";
  prefixLength = 8;
  intents.visibility = "loopback";
};

# deployment target selector (node-scope address)
machines.vm0.deployment.targetHost = { address = "primary"; };

# low-level node-local escape hatch
machines.vm0.network.hostRoutes.offlink = {
  destination = "203.0.113.0/24";
  via = { ip = "198.51.100.1"; device = "eth0"; };
};
```

### Tasks

- [x] Update design docs first: `ClusterNetworks.md`, `NodeAddresses.md`, `AddressProviders.md`,
      `Routes.md`, `ServiceEndpoints.md`, `NameProviders.md`, `Extensions.md`, `Concepts.md`,
      `GettingStarted.md`, `VirtualMachines.md`, `Decisions.md`.
- [x] Add `extensions.addressTypes` split/placements and built-in `ipv4`/`ipv6` types; remove
      the single `ip` payload schema and address-level prefix wrapper. Add `networkLinkedFields`
      and standalone manual `prefixLength` validation.
- [x] Add `extensions.networkTypes` registry with registered-address-type validation, `subnet`
      built-in type, declaration/resolved options, `validateAddress`, `deriveAddress`, and
      route/gateway schema.
- [x] Implement cluster `network.networks.<type>.<name>` and node `network.networks.<name>`
      membership declarations, cluster/node provider declaration flattening and Nix-option-based
      merging (plus optional provider merge hook), and standalone `network.<addressType>.<provider>...`
      roots.
- [x] Implement resolved network views with `members` and grouped `addresses` (`cluster` and
      `nodes`); leave names as a future filtered reference view.
- [x] Update address providers to concrete address types (`ipv4`/`ipv6`), membership placement,
      network-derived linked fields or standalone explicit prefix, same-network alias rules, and
      provider validation. Bridge-style shared input declarations must merge with provider option
      semantics (unique-list where appropriate).
- [x] Replace `deployment.targetHost` special `"{hostname}"` handling with literal/null or a
      node-scope address selector resolving exactly one node address; update deploy/create/format,
      Colmena, nixosAnywhere, secret-service tooling, and docs.
- [x] Implement subnet network type gateways (literal/address/tags, per-node resolution) and
      subnet routes (destinations, family, metrics, multipath, realization on members).
- [x] Adapt existing route realization engine and guards; add membership route overrides and
      the low-level `network.hostRoutes` escape hatch; remove old cluster/node `network.routes`.
- [x] Update `ip` endpoint type for accepted address types, `ipFamily`, multi-address tag
      selection, family-map targets/binds, and per-type D29 validation.
- [x] Update name aggregation and DNS provider for typed addresses, A/AAAA emission, and
      multi-family names.
- [x] Migrate active examples/tests and add focused evaluation tests for all new rules; keep the
      tree evaluable at the end of the phase.
- [x] Run `nix flake check` and `./tests/tooling.sh`.

### Exit criteria

- No single `ip` address-type wrapper, address-level family/prefix, old `network.routes`, or old
  minimal `network.networks` surface remains.
- Network types and address types are separated correctly, one address type per network instance,
  and placement rules are enforced.
- Provider declarations under memberships/networks/standalone roots resolve and merge correctly
  using provider option semantics; bridge input options merge without duplicating members.
- Cluster-level network addresses and standalone cluster addresses work; resolved network views
  expose members and grouped addresses.
- Network-linked fields are derived from network types; standalone configured addresses require
  manual prefixes; unconfigured standalone addresses may omit them.
- `deployment.targetHost` accepts literals or exactly-one node address selectors; the
  `"{hostname}"` magic string and special cases are removed; cluster/other-node addresses are
  rejected for machine deployment targets.
- Subnet gateways/routes, membership overrides, and node `hostRoutes` realize correctly; old
  route safety guarantees remain (D46, D51, D52, D56, D58, D59, D66, D67).
- `ip` endpoints and names support single/dual-family resolution, `ipFamily`, typed target/bind
  maps, and per-type local validation.
- No compatibility shims remain; tests and active examples evaluate.
- Phase 9 then repeats the example-curriculum review/validation against this new surface.

**Status:** completed — the network-type/address/route/deployment-target model is implemented; evaluation tests, tooling tests, and active examples 01–06 evaluate. Example 08 still hits the pre-existing microvm/nixpkgs initrd bootstrap issue.

## Phase 9 — Example curriculum review and implementation

> **Post-Phase-8 repeat required:** This phase was originally planned and completed against the
> Phase 7 route/network model. Phase 8 replaces that declaration surface with network types,
> typed addresses, memberships, subnet routes, and the node host-route escape hatch. The
> curriculum review and per-example validation tasks below must be repeated against the Phase 8
> APIs; references to the old `network.routes` model in this phase are historical until that
> repeat is completed.

**Goal:** review the implemented feature set against the example set, define a
progressive learning path, update existing examples one by one, and add the missing
network-model examples. Do not use `serviceAddresses` or `clusterlib.ip.*`.

The examples are a teaching path, not a feature dump. They should follow how a real
cluster grows: start with a minimal deployment, add services and names, then
high-availability addresses, then service-specific platforms and VMs.

### Questions to answer before coding

1. Which implemented features are currently demonstrated, which are only covered by
   tests, and which have no user-facing example?
2. Does the proposed progression match typical cluster growth: minimal cluster →
   deployment mechanics → users/secrets → service networking → HA addresses →
   Kubernetes → VMs?
3. Which existing examples should be kept, updated, simplified, merged, or archived?
4. What should the new active example 05 teach: service endpoints, managed names,
   aliases, and DNS/name-provider consumption?
5. What should the new active example 06 teach: address declarations, provider
   selection, and keepalived/HA behavior?
6. Which examples remain blocked by later service migrations? Example 07 waits for
   Phase 10.
7. What per-example evaluation and README checks are required?
8. Which example index, links, status notes, and screenshots/diagrams need updating?

### Answers

1. **Answer:** Demonstrated: basic cluster/machines/users/services/selectors (01–04, 08),
   deployment/ISO/format (01, 02), Home Manager (03), secrets (04), certificates and
   Kubernetes (07, legacy), VMs (08). Only in tests: address types/providers, endpoints,
   targets/binds/dependencies/visibility, names/aliases/name providers, keepalived. No
   user-facing example: address declarations, endpoints, names, HA, routes.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
2. **Answer:** It matches cluster growth, with one correction: example 01 must make its DNS
   claim true, and 05/06 fill the service-networking and HA gap. The address story also
   progresses: static NixOS module (01–04) → `inference` (adopt it) → `interface`/`known`
   (declare it in the cluster config) → `keepalived` (HA) → `routes` (forwarding).
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
3. **Answer:** Keep 01–04 and 08 and update all of them; keep 07 but add a README and defer
   its migration; no merges are needed; nothing else needs archiving.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
4. **Answer:** The built-in `node-exporter` service exposes an `ip` endpoint on port 9100;
   node names with aliases; managed names versus `services.dns.records`; what replaces
   manual `/etc/hosts` wiring.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
5. **Answer:** `interface`/`known` for declared addresses, `inference` for adopted ones,
   `reference`/`nodeAddress` aliases, a `keepalived` VIP with a cluster-address endpoint and
   `bind`, `match`/`bridge` where they fit, and `network.routes` with a literal next hop, a
   named address, a tag selector, a `via.device` off-link gateway, a link-scope route, and a
   named cluster-network destination.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
6. **Answer:** Example 07 waits for Phase 10 and the certificate gate.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
7. **Answer:** Evaluate every `nixosConfigurations` entry to `drvPath`; assert the expected
   `networking.extraHosts`, `network.names`, `network.endpoints`, and the realized route set on
   the route unit; assert no duplicate interface addresses; require the README to match
   behaviour; require no legacy APIs. Routes are asserted through the route unit, not through
   `networking.interfaces`, and an example must not claim internet access works.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.
8. **Answer:** `examples/readme.md` progression and archived-Vault note; the 04→05 link; a
   new 07 README; the 01 DNS comment; the `Readme.md` module table gains `node-exporter`.
   **Decided by:** Phase 7 investigation, carried into Phase 9.
   **Date:** 2026-12-10.

### Baseline

Verified on the tree at the start of Phase 7:

| Check | Result |
| --- | --- |
| `nix flake check --no-build` (root) | passes |
| `./tests/tooling.sh` | passes |
| `nix eval ./examples/<e>#nixosConfigurations --apply builtins.attrNames` | passes for 01, 02, 03, 04, 07, 08 |
| `nix eval ... .config.system.build.toplevel.drvPath` | passes for 01, 02, 03, 04, 08; **fails for 07** (infinite recursion at `examples/07-kubernetes/flake.nix:277`) |
| `nix flake check ./examples/01-simpleCluster` | **fails**: `packages.x86_64-linux.example` is a namespace, not a derivation |
| Legacy search (`serviceAddresses`, `clusterlib.ip`, `customEntries`, `node.ips`, `get.ips`) | clean outside `archive/` and historical `Decisions.md` |
| `network.*` declarations in `examples/` | **none** |

`nix flake check` is not a per-example gate. Use the `nixosConfigurations` toplevel
evaluation instead.

### Decisions

- **D1 — Example 01 keeps `simple-dns` and teaches intrinsic node names.** Add
  `network.inference` plus `network.name.dns.aliases` so `ping vm1` becomes true. No change
  to `tests/tooling.sh`.
- **D2 — Multiple address providers, taught in example 06.** Examples 01–05 stay minimal
  (01 uses `inference` because DNS needs an address). Example 06 teaches `interface`,
  `known`, `inference`, `reference`, `nodeAddress`, `keepalived`, and `match`/`bridge` where
  they fit the existing static-IP VM setup.
- **D3 — Per-example `network` declarations.** Each example's `flake.nix` shows its own
  declarations; `00-exampleConfigs` stays free of cluster-model teaching.
- **D4 — Built-in `node-exporter` service, approved as a framework change.** A small
  built-in service exposing an `ip` endpoint on port 9100. Verified end to end: two serving
  nodes produce two targets, the shared canonical name resolves to both addresses, and
  `simple-dns` publishes it.
- **D5 — Extract the static interface config into its own module.** The "normal NixOS"
  address config stays as it is today but moves out of `vm.nix` into a separate module (for
  example `00-exampleConfigs/machines/staticInterface.nix`) that early examples add and
  later examples drop. `vm.nix` keeps only hardware, boot, SSH, and disko.
- **D6 — Routes appear only in example 06.** Not in 01–05 or 08. The first appearance is in
  the example that is already about replacing hand-written networking.
- **D7 — Example 06 drops `networking.defaultGateway` and declares the default as a
  `network.routes` route.** The NixOS gateway is kept *until* routes are introduced; example
  06 is where they are introduced. The F1 guard makes the combination impossible to get
  wrong, and the README shows the before/after. Depends on the F6 and F7 fixes: without the
  retry loop, dropping the gateway leaves the node with no default route at boot.
- **D8 — Example 06 teaches routes as a migration from hand-written NixOS config.** Step 1
  is the NixOS form the reader already knows; the cluster form is introduced as the
  improvement. This is the "familiar to a normal NixOS user" requirement.
- **D9 — No `node-exporter` service is built in this phase.** F4: it does not exist, and
  building it is a framework change, not an example edit. Example 05 teaches endpoints with
  a small inline service module in the example.
- **D10 — Example 08 is not changed to teach routes.** F5: its VMs are behind user-mode NAT
  with no routed prefix. Routes do not serve a purpose there. If 08 later gains a tap or
  bridge interface, a route would fit.
- **D11 — Examples 01–05 keep `networking.defaultGateway`.** Only example 06 replaces it.
- **D12 — The F6/F7/F8 fixes are Phase 7 corrections, done first.** They are framework bugs
  found while planning Phase 9, not example edits. They are recorded here because example 06
  depends on them.
- **D13 — A literal next hop is the `ip` field on the `via` attrset.** The bare string form
  stays as shorthand for it. `address` keeps its meaning as an address entry name, consistent
  with `bind`. `ip` was chosen over `literal`, `addressName`, and `named`; the namespace
  overlap with `network.addresses.ip` is handled in the docs and error hints. See
  [D65](Decisions.md#d65-a-literal-next-hop-is-the-ip-field-on-via).

### Blocking findings

1. **The DNS service is a no-op in every example.** `simple-dns` is configured in 01–04 and
   08, but no example declares `network.*` addresses or node names, so `network.names` is
   empty and `networking.extraHosts` evaluates to `""`. Example 01's README and `test.sh`
   claim `ping vm1` works; it cannot. → D1.
2. **`interface` duplicates addresses.** `vm.nix` already sets the address; adding
   `network.interface.eth0` on top produces two identical entries (verified). → D5.
3. **No built-in service registers endpoints.** `kubernetes`, `secret-service`, and `dns`
   have no `endpoints.exposes.*`. → D4.
4. **Short names need aliases.** Node names publish only the FQDN (`vm1.example.com`).
   `ping vm1` requires `network.name.dns.aliases = [ "vm1" ]`. → D1.
5. **Example 04 links to an archived example.** `examples/04-secretDeployment/readme.md`
   points at `../05-vault-raftCluster/readme.md`, which no longer exists.
6. **Example 07 has no README and cannot be deep-evaluated.** It gets a README stating it is
   deferred to Phase 10 and is not re-tested; do not force its toplevel.
7. **Per-example validation command must be defined.** `nix flake check` cannot be used per
   example; use a `nixosConfigurations` toplevel evaluation instead.
8. **A route-unit default silently takes over a NixOS default gateway.** `ip route replace`
   matches on destination and metric, not on `proto`, so a framework default route replaces
   `networking.defaultGateway` without warning. Verified in a network namespace. → D66; fixed
   by a node assertion refusing a `network.routes` default while the NixOS gateway is set for
   the same family.
9. **The readiness gate rejected every valid off-link route.** The gate applied the on-link
   test to routes that state a device, which is exactly the documented off-link form. → D63;
   fixed by branching the gate on whether a device is stated.
10. **The readiness gate had no retry loop.** The docs promised a bounded window; the code did
    one `ip route get`. The route unit does not order against the per-interface address units,
    so it can run before the address exists. Masked by `networking.defaultGateway` today, and
    a boot-time outage the moment example 06 drops it. → D64; fixed with a bounded retry loop.
11. **The documented off-link `via` form was not expressible.** `via = { address = "203.0.113.9";
    device = "eth1"; }` throws because `address` is an entry-name selector, and there was no
    literal form that could carry a device. → D13, D65; fixed by adding `via.ip`.

### Feature inventory

Recorded matrix of implemented features and example coverage:

| Feature | Examples | Tests | Gap |
| --- | --- | --- | --- |
| cluster, machines, users, services, selectors | 01–04, 08 | yes | roles not shown in examples |
| deployment, ISO, format scripts | 01, 02 | yes | — |
| Home Manager | 03 | yes | — |
| secrets | 04 | yes | — |
| certificates | 07 | yes | legacy |
| address declarations/types/providers | none | yes | new example 06 |
| endpoints/targets/binds/dependencies/visibility | none | yes | new example 05 |
| names/aliases/unmanaged hostname/name providers | none | yes | new examples 05/06 |
| DNS/hosts provisioning | 01–04, 08 (configured, emits nothing) | yes | broken claim |
| routes / gateways / cluster networks | none | yes | example 06 (D6) |
| keepalived/VIP | 07 (legacy `virtualIps`) | yes | new example 06 |
| Kubernetes | 07 (legacy, no README) | yes | Phase 10 |
| VMs | 08 | yes | — |

The matrix identifies duplicate coverage, stale examples, and features that need a new
example.

### Learning progression

Use the freed example numbers. The active path becomes:

| Example | Topic | Progression |
| --- | --- | --- |
| `00` | Shared configuration | Common machine, user, and secret inputs |
| `01` | Simple cluster | Minimal deployable cluster |
| `02` | Format scripts | Deployment mechanics |
| `03` | Home Manager | Per-user configuration |
| `04` | Secret deployment | User and machine secrets |
| `05` | Service endpoints and names | Service networking with managed names |
| `06` | Addresses, providers, HA, and routes | Static, VIP-backed, and routed address behavior |
| `07` | Kubernetes | Service-specific platform after the certificate gate |
| `08` | VMs | Hosted virtual machines |

### Existing-example review

Review each active example individually:

- keep it if it still teaches a distinct concept;
- update it to current APIs;
- simplify it if it duplicates another example;
- archive it if it is unfinished or redundant;
- add a README for example 07.

Examples 01–04 and 08 are updated in this phase. Example 07 is updated in Phase 10
because it depends on Kubernetes and the certificate gate.

### New active examples

**05 — Service endpoints and names**

Show:

- a service endpoint declaration;
- an `ip` target and port;
- canonical names and aliases;
- name-provider consumption and DNS/hosts output;
- what replaces manual `/etc/hosts` or `customEntries` wiring.

**06 — Addresses, address providers, HA, and routes**

Show:

- address declarations;
- provider selection such as `interface`, `known`, and `keepalived`;
- a VIP-backed endpoint;
- how endpoint visibility and names relate to the address;
- `network.routes` with a literal next hop, a named-address next hop, and a tag selector;
- a `via.device` off-link gateway, and a link-scope route shown for what it is: local
  reachability, not a gateway;
- a named cluster-network destination as the improvement over a repeated CIDR;
- what the user no longer has to wire manually.

Teach in that order. `destination = "10.50.0.0/16"` comes before
`destination = { network = "storage"; }`, and `via.device` appears only where it earns its
place. If it turns out to be needed on every route, that is a finding to report, not something
to write around.

The route progression inside example 06, in order (D8):

1. **Start from what a NixOS user knows.** Show the existing `networking.defaultGateway` and a
   `networking.interfaces.eth0.ipv4.routes` entry, and say plainly: this still works, and it
   is what you would write without ClusterConfig.
2. **Show the limitation.** The hand-written route names a kernel device and a literal next
   hop. It cannot follow an address that moves, and it cannot be declared once for the
   cluster.
3. **Introduce `network.routes` with a literal next hop.** The smallest possible step: the
   same route, expressed in the cluster model. Nothing else changes. Use the bare string
   shorthand (`via = "192.168.122.1";`) first, then `via = { ip = "..."; device = "..."; };`
   when the device has to be stated.
4. **Replace the literal with a named address.** `via = { address = "gateway"; };` — the
   route now follows the address.
5. **Add a tag selector.** `via = { tags = [ "storage-gw" ]; };` — loose coupling.
6. **Add a cluster route.** Declared once, inherited by the nodes whose selector resolves.
7. **Add a named cluster network.** `destination = { network = "storage"; };` as the
   improvement over repeating a CIDR.
8. **Show `via.device` only where it earns its place** — the off-link gateway, written as
   `via = { ip = "203.0.113.9"; device = "eth1"; };` — and a link-scope route labelled as
   local reachability, not a gateway.

Example 06 drops `networking.defaultGateway` and declares the default as a `network.routes`
route (D7). The README shows the before/after, and the F1 guard (D66) makes the combination
impossible to get wrong.

Explicitly **not** in example 06:

- `nexthops` load sharing, unless the example has two real uplinks. It does not.
- `table` / policy routing: deferred by D55.

These examples should reuse the existing static-IP VM setup and not introduce a new
infrastructure requirement.


### Per-example quality gates

Each active example must:

- evaluate independently;
- use only current public APIs;
- have an accurate README that states what it teaches and what changed from the
  preceding example;
- avoid `serviceAddresses` and `clusterlib.ip.*`;
- avoid stale migration comments and dead options;
- avoid duplicating another example's purpose;
- explain any feature it deliberately omits.

### Tasks

- [x] Complete the feature-to-example inventory.
- [x] Fix the Phase 7 route bugs found while planning (D12): the readiness gate branches on
      a stated device (D63), the gate retries within a bounded window (D64), a literal next
      hop is `via.ip` (D13, D65), and a framework default route may not coexist with a NixOS
      default gateway (D66).
- [x] Extract the static interface module (D5) and update `00-exampleConfigs/default.nix`.
- [x] Fix the shared prerequisites: the 04→05 dead link, the example 01 DNS claim (F3), and
      the `Readme.md` module table.
- [x] Update `examples/readme.md` with the progression, archived Vault status, and
      active example links.
- [x] Update examples 01, 02, 03, 04, and 08 one at a time, keeping
      `networking.defaultGateway` (D11).
- [x] Add active example 05 for service endpoints and names, using an inline service module
      rather than a built-in `node-exporter` (D9).
- [x] Add active example 06 for addresses, providers, HA, and routes, following the
      eight-step progression and dropping the NixOS gateway (D6, D7, D8).
- [x] Add a README for example 07 and mark its Kubernetes/address migration as
      deferred to Phase 10.
- [x] Validate each active example independently.
- [x] Stop after the first implementation pass and report for directional review
      before testing.

### Exit criteria

- The example curriculum is documented and follows progressive learning.
- Every active example has a clear audience, purpose, and README.
- New examples 05 and 06 teach the name/address model without legacy wiring.
- Archived Vault examples are not presented as active examples.
- Each active example evaluates with the current tree.
- No active example uses removed APIs.
- Example 06 realizes the routes it declares and does not set
  `networking.defaultGateway`.
- No active example declares both a framework default route and a NixOS default gateway.
- `tests/examples.sh` validates the active examples.

## Gate — Pre-Kubernetes certificate-generation review

This is an explicit review gate, not a migration phase and not implementation work.
It prevents certificate-generation refactoring from being smuggled into the Kubernetes
migration.

### Entry condition

Phase 9 is complete and Phase 10 has not started.

### Review scope

- `src/modules/certificates/clusterModule.nix`
- `src/modules/certificates/options.nix`
- `src/modules/certificates/generate-certs.sh`
- `src/services/kubernetes/certificates/*`
- Kubernetes account-to-certificate generation
- example 07's `certificates.sets`

### Required decision

Record exactly one outcome in this plan before starting Phase 10:

1. **Proceed as-is:** certificate generation is adequate for the Kubernetes migration.
2. **Separate refactor:** certificate generation needs changes; pause this migration
   and plan that refactor outside this plan.
3. **Defer Kubernetes:** the Kubernetes migration is postponed.

### Rule

Do not refactor certificate generation as part of this migration plan. If the review
selects option 2, Phase 10 stays blocked until the separate refactor is complete and the
plan is updated.

### Exit criteria

- The review is recorded with a named decision.
- No certificate refactor changes are included in the migration diff.
- Phase 10 has an explicit approved starting point.


## Phase 10 — Kubernetes/keepalived migration

**Goal:** migrate Kubernetes and its keepalived integration to the endpoint/address
model and update example 07. Phase 10 must not start unless the certificate gate has an
approved decision.

### Questions to answer before coding

1. What endpoint represents the Kubernetes API, and which port/name/aliases does it
   expose?
2. How does the keepalived address provider replace `virtualIps`?
3. How do per-machine `kubernetes.keepalived` interface and priority settings map to
   the address-provider/endpoint model?
4. How do HAProxy, certificate SANs, kubeconfig generation, and accounts consume the
   resolved endpoint instead of `virtualIps`?
5. Which Kubernetes options are removed, retained, or renamed?
6. How does example 07 demonstrate the new model without certificate refactoring?
7. What focused tests cover endpoint resolution, VIP address behavior, and role
   selection?
8. Which docs and status lines change now, and which wait for the final audit?

### Tasks

- [ ] Add the Kubernetes endpoint declaration.
- [ ] Replace `virtualIps` with the endpoint/address-provider model where appropriate.
- [ ] Migrate keepalived and HAProxy wiring.
- [ ] Update certificate SANs and kubeconfig consumers through the endpoint.
- [ ] Remove Kubernetes-specific legacy address handling.
- [ ] Update example 07 and add its README.
- [ ] Add focused tests.
- [ ] Stop after the first implementation pass and report for directional review
      before testing.

### Exit criteria

- Kubernetes exposes and consumes the new endpoint contract.
- `virtualIps` is removed or fully replaced by the endpoint/address model.
- Example 07 evaluates and demonstrates the new model.
- No certificate-generation refactor is included; only the gate's approved outcome is
  reflected.
- Focused tests and `nix flake check` pass.

## Phase 11 — Archive the migration plan

**Goal:** preserve this migration record for provenance and remove it from the
authoritative documentation tree. Do not delete it.

### Tasks

- [ ] Create `archive/README.md`.
- [ ] Create `archive/provenance/README.md`.
- [ ] Create `archive/provenance/NetworkModelMigrationPlan.md` by moving this file.
- [ ] Add a non-authoritative banner to the archived plan.
- [ ] Replace all deletion language with archival language.
- [ ] Add a short historical-archive notice to the root `Readme.md`.
- [ ] Update remaining links to the old path.
- [ ] Keep `archive/unfinished/vault/` separate and clearly marked unfinished.
- [ ] Stop after the first implementation pass and report for directional review
      before final validation.

### Exit criteria

- The active tree no longer presents the migration plan as current guidance.
- The plan is preserved at `archive/provenance/NetworkModelMigrationPlan.md`.
- `archive/README.md` clearly states that archived material is non-authoritative.
- No permanent document instructs readers to follow the migration plan.
- The unfinished Vault material is separately marked and not mixed with provenanced
  completed work.

## Phase 12 — Final documentation-vs-implementation audit

**Goal:** verify every active document and example against the finished
implementation. This is the final phase.

### Questions to answer before coding

1. Which documents are authoritative, and which are historical or deferred?
2. Which documented option paths, module names, and examples no longer match the code?
3. Which status lines still say design draft, not implemented, migration-only, or
   otherwise describe a prior migration phase?
4. What searches prove no active legacy surface remains?
5. Which examples need to be evaluated or archived before the audit is complete?
6. Who confirms that the archive is provenance-only and the permanent docs are
   accurate?

### Audit checklist

- [ ] `AddressProviders.md`
- [ ] `NodeAddresses.md`
- [ ] `ServiceEndpoints.md`
- [ ] `NameProviders.md`
- [ ] `Routes.md`
- [ ] `Extensions.md`
- [ ] `Decisions.md`
- [ ] `ClusterServices.md`
- [ ] `Concepts.md`
- [ ] `GettingStarted.md`
- [ ] `Usage.md`
- [ ] `CheatSheet.md`
- [ ] `VirtualMachines.md`
- [ ] `Tooling.md`
- [ ] `OpenIssues.md`
- [ ] root `Readme.md`
- [ ] all active example READMEs
- [ ] `archive/README.md` and `archive/provenance/README.md`

### Required searches

Run searches for:

```text
serviceAddresses
clusterlib.ip
ip.staticIp
ip.tag
ip.openTcp
ip.openUdp
virtualIps
simple-dns
```

Expected results:

- no matches in active `src`, `tests`, or `examples` except explicitly approved
  current APIs;
- `virtualIps` absent after Phase 10;
- legacy terms allowed only in historical `Decisions.md` text and `archive/`;
- no active docs reference the archived migration plan as instructions.

### Tasks

- [ ] Update permanent docs to the implemented behavior.
- [ ] Remove migration-only language and stale status banners.
- [ ] Align example READMEs and module tables.
- [ ] Evaluate every active example.
- [ ] Run `nix flake check`.
- [ ] Run `tests/tooling.sh`.
- [ ] Run final legacy searches.
- [ ] Confirm the archive is non-authoritative.
- [ ] Stop after the first implementation pass and report for directional review
      before final validation.

### Exit criteria

- Permanent docs match the implementation and contain no migration-only guidance.
- All active examples evaluate.
- No active source, test, or example uses removed APIs.
- Legacy references remain only in historical decision text and `archive/`.
- The migration plan is preserved for provenance and clearly non-authoritative.
- `nix flake check` and `tests/tooling.sh` pass.

