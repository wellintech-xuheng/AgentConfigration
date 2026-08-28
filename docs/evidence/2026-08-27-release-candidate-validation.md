# Commercial release-candidate validation evidence

Date: 2026-08-27

Workspace: repository root

Branch: `commercial/windows-offline-license-v1`

Base commit: `98c2ffeec72a13baffbcf95ee59a2fc8a1db88cc`

This evidence supports a source-repository release candidate. It does not mark a
formal commercial release: the physical second-machine copy test,
administrator-mode service/firewall installation test and legal review remain
external release gates.

## Production images

The three customized production images were present locally and inspected.
This candidate's pinned-image boundary is the default PostgreSQL + Weaviate
deployment path and these three custom images. Inherited optional database and
vector-store profiles are not claimed as digest-pinned or end-to-end validated
by this candidate:

| Image | Image/config ID | Size | Runtime user |
| --- | --- | ---: | --- |
| `dify-commercial-api:local` | `sha256:b087c1daa3b218d24f84db631de27d014042c5a7881b71516ea311febe148f94` | 2,927,205,051 bytes | `dify` / UID 1001 |
| `dify-commercial-web:local` | `sha256:5935c445485cb6ceaa634f9726bcbd864a26a219d00c080f7485825f5bf26215` | 473,093,582 bytes | `dify` / UID 1001 |
| `dify-commercial-license-gateway:local` | `sha256:beb8fa269c760033fc0797585875a497ea25088d85d87e886e9b29d8633392f1` | 222,599,979 bytes | UID 1654 |

The Web image was built from the tracked, digest-pinned Dockerfile. Its
production build:

- used the fixed `pnpm 11.21.0` package manager and the frozen lock file;
- passed the lock-file supply-chain policy check for 1,577 entries;
- built the shared `dev-proxy` package;
- passed the complete TypeScript 6 check with an 8 GiB heap and JIT disabled;
- completed the Next 16.3.0 optimized production build;
- generated all 40 static pages;
- copied only the standalone runtime output into the non-root production stage.

In addition to dependency caches used during installation, the final Dockerfile
mounts a dedicated BuildKit cache at `.next/cache`. This fixed a reproducibility
problem where an interrupted clean Turbopack compile discarded all incremental
state. None of these build caches is copied into the production image.

The build exposed and closed two reproducibility defects:

- a pure environment-tab layout helper named `layout.ts` under the Next `app`
  tree was interpreted as a route layout; it is now `tab-layout.ts`;
- `web/scripts/a11y/oxlint.config.ts` imports the repository-root
  `lint.config.ts`, so the Web Dockerfile now copies that file explicitly.

The API production build initially failed because the Debian mirror exhausted
all retries on the single large `fonts-noto-cjk` download. Runtime packages and
the font were separated into cached BuildKit layers, and the font layer uses
the Debian HTTPS endpoint. A clean retry then built the digest-pinned image.

A temporary Web container returned HTTP 200 from `/`, ran `next-server` as UID
1001, contained no source tar, pnpm archive or build-workspace `node_modules`
(only the dependencies required by the Next standalone runtime), and returned
a 307 redirect from `/marketplace` to `/integrations/model-provider`. The exact
temporary Web container was removed after the probe.

The API and Gateway production images also ran as their configured non-root
users. No customer license, issuer key container or runtime state was found in
their application paths or image history. The API Python environment contains
certificate/key fixtures shipped by third-party Python dependencies (including
`future` and `gevent` test data); these are upstream package fixtures, not the
product issuer key or a deployment secret.

## Current regression results

- Commercial license .NET projects: 145 passed, 0 failed.
  - Core: 49
  - Windows Agent: 26
  - Agent/Gateway integration: 14
  - Gateway: 56
- API commercial-license and single-workspace scope: 60 passed, 0 failed.
  This includes direct `/inner/api`, Socket.IO handshake and post-upgrade event
  lease tests. An established socket is revalidated after a one-second lease;
  denial or check failure disconnects it before event relay.
- Web focused scope: 146 passed, 0 failed across nine files.
  - Commercial offline capabilities: 2
  - application catalog/creation, environment-tab layout, plugin item/detail,
    external Endpoint/debug documentation, deprecation and Goto Anything
    offline behavior: 144
- TypeScript 6 complete project check: passed with JIT disabled and an 8 GiB
  heap limit.
- Phase 3 Compose/nginx/deployment static acceptance: 165 passed, 0 failed.
- Release path scan: 13,515 tracked or unignored paths passed on the committed
  worktree (the pre-commit candidate count was 13,516).
- Release content scan: 13,443 candidate text files passed.

The Web React tests still emit existing `act(...)` warnings from
`ScrollAreaRoot`; these warnings did not fail any test and remain test-quality
debt.

Running the API test image with its broad default `pytest` command attempts to
collect 20,781 upstream tests and stops on two unrelated upstream collection
conflicts:

- a stale `Overflow` import in a Redis broadcast-channel integration helper;
- duplicate `openapi/conftest.py` plugin registration across two integration
  test trees.

No full-upstream-suite pass is claimed. The affected commercial-license and
single-workspace scope was then run explicitly and passed all 60 tests.

## SBOM

`Generate-ReleaseSbom.ps1` now defaults to exactly the three customized
production images (API, Gateway and Web), without depending on optional Compose
profiles. It was exercised against the final local images.

The corrected run produced parseable SPDX 2.3 documents:

| Image | SPDX package entries | SPDX SHA-256 |
| --- | ---: | --- |
| API | 1,029 | `22EBBEC5ACE9F8D86B0F6ADAA7CC908071B222A1BCF58AB58A2B83F935156E46` |
| Gateway | 140 | `AF03EA27D2B73AC8126086D7DF231E557926C8A823F72B6373A137DC071DB4C8` |
| Web | 415 | `F8E53EE26F613100F6B8EEBCEF313CA64F7BB3C3A5F77237418372A2ECCD0715` |

The generated SBOMs are release artifacts by design and are not committed to
the source repository. They were removed with the ignored build artifacts
after their schema, package counts and hashes were verified.

## Existing deployment protection

The existing `dify` and TDengine/IDMP deployments were never intentionally
stopped, rebuilt or attached to the commercial test project. Docker Desktop did
perform one engine-level automatic restart during concurrent final-image
inspection; no restart command was issued by this validation. After the engine
recovered:

- PostgreSQL reported that it was accepting connections;
- Redis returned `PONG`;
- the existing Dify HTTP entry returned its expected redirect;
- the existing IDMP AI entry returned HTTP 200.

No Docker volume or business data directory was deleted.

An earlier repeated API test invocation exposed a Docker Desktop event-channel
defect: the temporary container had no reported process but remained marked
running, and Docker could not receive its exit event. During a later concurrent
Web-smoke/SBOM operation, Docker's named-pipe API returned HTTP 500 and Docker
Desktop automatically restarted its engine. The prior zombie was cleared by
that engine restart. Existing services were recreated by their restart policy;
current probes then returned Dify HTTP 307 and IDMP AI HTTP 200, while the key
API and PostgreSQL containers reported healthy. This host-runtime instability
does not replace the still-open clean-host full-Compose acceptance gate.

## Cleanup and repository boundary

After image evidence collection, the exact temporary API and Web containers and
their test resources were removed. The former `lucid_goldstine` zombie no
longer exists after Docker Desktop's automatic engine restart. The following
Git-ignored workspace paths were removed and verified absent:

- `docker/.env`
- `docker/envs/commercial-license.env`
- `commercial-license/artifacts/`
- `commercial-license/runtime/`
- `commercial-license/private-issuer/`
- `web/.node-rootfs.tar`

This cleanup removed only reproducible build/test state. It did not access the
external operator seed outside the repository, the protected upstream
worktree, or existing Docker data volumes.

## Reviewed Git checkpoint

The reviewed implementation was committed locally as
`1ea65cf2698bffed29c548c7e247fa9602cbd1b4` on
`commercial/windows-offline-license-v1`. Its author is the one-shot neutral
identity `Commercial Release Builder <noreply@local.invalid>` because the host
had no configured Git identity; no global or repository Git configuration was
changed.

The incremental range from base
`98c2ffeec72a13baffbcf95ee59a2fc8a1db88cc` through that commit passed:

- `git diff --check`;
- the release path/content scan (13,515 / 13,443);
- a new-history object scan with zero blobs larger than 10 MiB;
- zero sensitive credential/license extensions;
- zero matches for the audited private-key, GitHub-token, AWS-key and local
  absolute-path patterns.

`origin` remains the shared upstream URL and was not modified or pushed. A new
repository must be addressed by explicit URL. Before finalizing this source
candidate, all 35 inherited upstream GitHub Actions were moved intact from
`.github/workflows/` to `.github/workflows-disabled/`; GitHub ignores that
archive directory. Only `commercial-release-validation.yml` remains active.
Restoring any archived workflow requires a destination-specific review of its
permissions, runners, secrets, schedules, deployment targets, external services
and action SHA pins.

## Portable repository verification

After the reviewed implementation and checkpoint documentation were committed,
the resulting source candidate at
`bce50ed470410aed304a77eb7ba9e7c06c48500f` was independently reconstructed
from a newly generated Git bundle. The source and reconstructed clone both had
clean worktrees and identical HEADs. The following checks passed:

- `git diff --check` from the upstream base through the candidate HEAD;
- `git bundle verify`, which reported a complete SHA-1 history;
- `git fsck --full --no-dangling` in the reconstructed clone;
- the release path/content scan in both the source and reconstructed clone
  (13,515 tracked/unignored paths and 13,443 candidate text files).

The temporary bundle and reconstructed clone were deleted after verification.
This proves that the committed candidate is portable without relying on
untracked workspace files. It does not replace the physical-host and full-stack
formal-release gates below.

## External formal-release gates

The following are intentionally not represented as complete by this
single-machine source-candidate validation:

- copy the license, all relevant Docker volumes and transferable state to a
  second physical Windows computer and prove it remains locked;
- run the elevated Windows Agent service/ACL/firewall installer and renewal
  workflow on a clean physical deployment host;
- deploy the complete commercial Compose stack from clean prepared
  configuration and exercise locked, upload, licensed, streaming, WebSocket and
  file paths as one end-to-end system;
- complete legal review of the upstream Dify license, third-party notices,
  optional plugin redistribution and the publisher's commercial terms;
- create the GitHub/Gitee repositories, configure credentials and push the
  reviewed commits.
