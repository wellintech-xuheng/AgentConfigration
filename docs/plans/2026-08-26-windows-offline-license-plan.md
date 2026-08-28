# Windows offline commercial license implementation plan

## Objective

Produce a complete, redistributable Dify repository for Windows + Docker Desktop that starts with no application data, requires a valid machine-bound offline license, permits only one workspace, disables confirmed online product entry points, and retains sanitized Workflow/Chatflow DSL examples only.

## Phase 1 - repository and example baseline

- Verify the commercial worktree remains isolated from `dify-main`.
- Inventory current Dify Workflow/Chatflow applications through a read-only export path.
- Export DSL with secrets disabled, remove knowledge-base dependencies or document unresolved example prerequisites, and scan the result for credentials, IDs and private data.
- Add repository exclusions and a release scan that rejects Docker volumes, databases, vector data, customer licenses, issuer private keys and runtime `.env` values.

Acceptance: a clean deployment contains no user data; all committed examples pass the sensitive-content scan and import as examples or are explicitly excluded with evidence.

## Phase 2 - licensing core, failure first

- Add frozen license schemas and failing tests for canonicalization, Ed25519 verification, permanent/term licenses, seven-day grace, machine binding and tamper cases.
- Implement the Windows agent identity normalization, device key generation, DPAPI LocalMachine store, trusted-time journal, license installation and nonce attestation.
- Implement the Docker gateway policy state machine, signed short leases, upload/status portal, request authentication and fail-closed agent handling.
- Keep the issuer private key and production signing tool outside the public repository; include only public verification material and test-only keys clearly marked as non-production.

Acceptance: deterministic tests pass; malformed or modified licenses fail; reinstall/restart retains identity; copied state cannot attest without the original DPAPI-protected device key.

## Phase 3 - Dify and Docker enforcement

- Add independent commercial-license configuration while retaining Community edition semantics.
- Add nginx authorization checks and only the minimal unlicensed routes needed for health and license recovery.
- Add API defense-in-depth checks and signed-lease validation.
- Gate new Celery business tasks at the common task entry point with bounded retry/defer behavior and a minimal recovery allowlist.
- Add transactional single-workspace binding and enforce it across setup, owner creation and dashboard paths.
- Add isolated Compose networks and service configuration through the Compose template and `docker/envs` example.

Acceptance: bypassing the UI or normal reverse-proxy path does not enable business APIs; a second workspace cannot be created; expired/invalid/tampered states lock without deleting user data.

## Phase 4 - offline frontend

- Add server-authoritative `network_access_mode` and centralized deployment capabilities.
- Hide and guard Marketplace, template marketplace, GitHub install, online update and nonessential external links.
- Preserve installed-plugin management and local `.difypkg` installation.
- Replace missing-plugin online actions with local-package guidance.
- Tighten CSP and add direct-route plus zero-unapproved-network tests.

Acceptance: confirmed online features cannot be reached by navigation or deep link, while local plugins and core application workflows continue to work.

## Phase 5 - current evidence and release

- Run focused unit tests, affected regression suites, frontend build, backend checks, Compose rendering and container startup probes.
- Verify streaming Chatflow, WebSocket/file paths, task expiry races, upload recovery and one-workspace behavior.
- Run the real two-machine copy test and artifact/history/layer security scans.
- Add operator documentation for installation, machine-code collection, offline license upload, expiry/grace behavior, reauthorization and recovery.
- Configure GitHub and Gitee remotes only after repository URLs and credentials are supplied, then publish the reviewed commit.

Acceptance: every design acceptance criterion has current, reviewable evidence. Any unexecuted real-machine or end-to-end gate remains explicitly incomplete.

## Rollback

All changes remain on `commercial/windows-offline-license-v1`. Testing uses a distinct Compose project and volumes. Rollback means stopping only that project and reverting commercial-branch commits; the existing `dify-main` deployment is not modified.
