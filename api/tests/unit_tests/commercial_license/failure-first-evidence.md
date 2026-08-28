# Phase 3 failure-first evidence

The tests in this directory define the API and Celery commercial-license boundary before production
implementation. Run them with:

```powershell
uv run --project api pytest api/tests/unit_tests/commercial_license -q
```

The initial expected result is collection failure because `services.commercial_license_service` and
the extracted `extensions.ext_celery.create_flask_task_class` do not yet exist. This is the red baseline,
not a passing implementation claim. No API production file is changed by this test task.

## Current host result

- The prescribed command could not start because `uv` is not installed or on `PATH`.
- Fallback `python -m pytest` also could not start because the system Python has no `pytest` module.
- Docker fallback was unavailable because this process cannot access the Docker Desktop engine pipe.
- A read-only Python AST parse succeeded for all four Python files in this directory.
- Static production checks confirmed both expected red-baseline owners are absent:
  - `api/services/commercial_license_service.py` does not exist;
  - `api/extensions/ext_celery.py` has no `create_flask_task_class`.

Accordingly, this evidence proves the tests are syntactically valid and the frozen production API is
missing, but it is not a pytest collection result. The suite must be rerun with the repository's `uv`
environment before the red baseline can be promoted to executable test evidence.
