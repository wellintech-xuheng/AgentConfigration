# Agent Configuration license components

This directory contains the Windows host authorization agent, Docker license gateway, shared protocol core, deployment scripts and their tests.

The authorization boundary provides:

- strict Windows machine and device-public-key binding;
- permanent and term licenses;
- a fixed seven-day grace period for expired term licenses;
- basic trusted-time rollback detection;
- mTLS communication between the Windows Agent and Docker Gateway;
- fail-closed enforcement by the Gateway and application services.

The production issuer private key and production signing tool are intentionally not part of this repository. Test keys are RFC test vectors restricted to test projects and must never be configured as production trust anchors.

Installation and license acquisition are documented in `../docs/commercial/WINDOWS-DOCKER-DEPLOYMENT.md`. The repository root `LICENSE` and `THIRD-PARTY-NOTICES.md` remain applicable. Final commercial terms for newly developed components require the distributor's legal identity and legal review before public release.
