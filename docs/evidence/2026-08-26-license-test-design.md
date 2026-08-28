# Commercial license test design evidence

## Release gates

1. Pure deterministic tests for canonical payloads, Ed25519 signatures, machine identity normalization, expiry/grace boundaries and trusted-time state.
2. Real Windows tests for DPAPI LocalMachine storage, nonce challenges, replay rejection and atomic state updates.
3. Gateway, nginx, API, worker and single-workspace integration tests, including bypass and race paths.
4. A real two-Windows-machine copy test: copying the license, all Docker volumes and saved state to the second machine must remain unauthorized.
5. Working-tree, Git-history, image-layer and release-artifact scans for issuer private keys, customer licenses, real credentials and runtime data.

## Frozen security expectations

- Use RFC 8785 JSON Canonicalization Scheme and reject unknown fields, floating-point values, invalid types and non-canonical signed payloads.
- Modifying any signed field invalidates the license.
- Missing, default or changed hardware identity inputs fail closed according to the published identity policy.
- Expiry and the exact seven-day grace boundary use UTC and have explicit boundary tests.
- Trusted-time deletion, tampering and material rollback lock immediately.
- A mock-machine test cannot replace the final real two-machine release gate.

## Mutation statement

The test designer performed a read-only review and changed no repository files.
