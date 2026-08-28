# Dify commercial license components

This directory contains the separately developed Windows host authorization agent, Docker license gateway, shared protocol core and their tests.

Security boundaries and accepted limitations are documented in:

- `../docs/specs/2026-08-26-windows-offline-license-design.md`
- `../docs/decisions/2026-08-26-commercial-license-dotnet.md`

The production issuer private key and production signing tool are intentionally not part of this repository. Test keys are RFC test vectors restricted to test projects and must never be configured as production trust anchors.

The repository root `LICENSE` remains applicable to Dify source. Final commercial terms for newly developed components require the distributor's legal identity and legal review before public release.
