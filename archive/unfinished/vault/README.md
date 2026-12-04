# Unfinished Vault material

This directory contains the unfinished HashiCorp Vault service and its examples,
archived during Phase 6 of the network-model migration.

Vault was **not migrated** to the address/endpoint/name model. The archived code
still relies on legacy surfaces that were removed from the active tree:

- `serviceAddresses`
- `clusterlib.ip.*`
- `services.dns.customEntries`

It is kept for reference and possible future work. It is not imported by the
active flake, is not evaluated by the active tests, and must not be treated as
current guidance or as completed functionality.

Preserved paths:

- `src/services/vault/`
- `examples/05-vault-raftCluster/`
- `examples/06-vault-initialization/`

The examples retain their original relative layout for recovery purposes. Their
references to the active flake or to the removed legacy helpers may need to be
reconstructed if this work is resumed.
