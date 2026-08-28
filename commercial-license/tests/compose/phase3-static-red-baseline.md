# Phase 3 static acceptance red baseline

Date: 2026-08-26

## Command

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\commercial-license\tests\compose\Test-Phase3StaticAcceptance.ps1
```

Working directory: repository root.

## Result

- Exit code: 1
- Passed assertions: 34
- Failed assertions: 41

The script itself completed normally and reported all failures, so this is an actionable failure-first baseline rather than a test infrastructure failure.

## Confirmed existing behavior

- Both Compose files exist and define the current API and Web services.
- API, API WebSocket, worker, beat and Web do not directly publish host ports.
- nginx publishes the current HTTP entry.
- All expected business locations currently exist.
- `proxy_buffering off` remains enabled for streaming.
- The Gateway recovery allowlist is exactly:
  - `GET /health/live`
  - `GET /license`
  - `GET /license/status`
  - `GET /license/machine`
  - `POST /license/upload`

## Missing Phase 3 boundaries

- API and Web use upstream images and do not have local commercial builds.
- `commercial_license_gateway` is absent from both Compose files.
- Optional infrastructure services still publish host ports in addition to nginx.
- Neither Compose file wires `COMMERCIAL_LICENSE_ENABLED` or a commercial-license env file.
- None of the 11 business nginx locations uses `auth_request`.
- The internal body-free authorization subrequest location is absent.
- Exact nginx recovery proxy locations are absent.
- `docker/envs/commercial-license.env.example` is absent.
- The API configuration has no `COMMERCIAL_LICENSE_ENABLED` field.

## Evidence boundary

This is static source acceptance only. A future green result will prove the required configuration is present, but will not by itself prove runtime authorization, mTLS, SSE/WebSocket compatibility or bypass resistance. Those require current container and end-to-end evidence.
