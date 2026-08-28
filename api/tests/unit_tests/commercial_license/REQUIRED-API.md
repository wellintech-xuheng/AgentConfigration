# Phase 3 API commercial-license boundary contract

## Service

`services.commercial_license_service.CommercialLicenseService` is the only API/worker client of the
internal Gateway.

- Constructor: `CommercialLicenseService(http_client, gateway_url, timeout_ms, workspace_state_validator)`.
- `is_request_allowed(method, path) -> bool` sends `POST /internal/authorize` with
  `{kind: http, method, path}`.
- `is_task_allowed(task_name) -> bool` uses the same endpoint with `{kind: celery, task}`.
- Timeout is passed in seconds.
- Only HTTP `204` with an empty body means allowed. `403`, `423`, `503`, every other status,
  unexpected content, transport timeout, parse error, or exception means denied.
- `CommercialLicenseTaskBlockedError` is the fail-closed worker exception.

The application may use a process-wide configured instance or class facade, but `app_factory` and
`extensions.ext_celery` expose `CommercialLicenseService.is_request_allowed` and
`CommercialLicenseService.is_task_allowed` at their import boundaries so tests and operators have one
policy owner.

## HTTP boundary

- When `COMMERCIAL_LICENSE_ENABLED` is false, Community behavior is unchanged and Gateway is not called.
- When enabled, `/console/api`, `/api`, `/v1`, `/openapi`, `/files`, `/mcp`, and `/triggers` are gated.
- `/health` remains reachable and never calls Gateway.
- A positive check permits the original handler. Denial or service exception returns HTTP `423` with
  machine-readable marker `commercial_license_required` before the business handler.

## Celery boundary

`extensions.ext_celery.create_flask_task_class(app)` owns the common `FlaskTask` implementation used by
`init_app`.

- Disabled: do not call Gateway; invoke `task.run` exactly as Community does.
- Enabled and allowed: invoke `task.run` once.
- Enabled and denied, timed out, malformed, or raised: use Celery's retry primitive before entering
  `task.run`, with a fixed 10-second delay and at most 60 retries by default. Exhaustion fails closed
  with `CommercialLicenseTaskBlockedError`; it never executes business code without authorization.
