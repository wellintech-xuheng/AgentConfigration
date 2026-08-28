# Architecture review evidence

## Result

The independent architecture review supports the approved Windows host agent plus Docker license gateway design, with these binding implementation decisions:

- Keep `DEPLOYMENT_EDITION=COMMUNITY` for V1. Introduce an independent `COMMERCIAL_LICENSE_ENABLED` policy instead of reusing `ENTERPRISE` behavior.
- Make the Windows host agent the authority for machine identity, the DPAPI-protected device key, installed license, and trusted-time state.
- Use a Docker gateway for the upload/status portal and short signed leases. Keep nginx as the mature SSE/WebSocket reverse proxy and add fail-closed authorization checks.
- Add defense-in-depth gates to the API and the common Celery task entry point. Tasks already running are not forcibly interrupted; new business tasks are deferred while locked.
- Enforce one workspace transactionally on every workspace creation path. If existing data contains multiple workspaces, lock and diagnose without deleting data.
- Keep the gateway off the general application and SSRF networks. API and workers talk only to the gateway; only the gateway talks to the Windows agent.
- Store optional Docker settings in `docker/envs/commercial-license.env.example`; regenerate Compose from its template rather than editing generated Compose directly.

## Main risks requiring tests

- nginx path exemptions, streaming, WebSocket, file and webhook behavior;
- Celery retry/defer behavior and cleanup semantics;
- existing multi-workspace migration and races;
- agent/gateway loss, lease expiry and fail-closed behavior;
- source administrators can still patch a public-source implementation, which is an accepted limitation of ordinary commercial protection.

## Mutation statement

The architecture reviewer performed a read-only review and changed no repository files.
