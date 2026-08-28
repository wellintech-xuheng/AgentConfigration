# Phase 3 Compose static acceptance

Run from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\commercial-license\tests\compose\Test-Phase3StaticAcceptance.ps1
```

The script validates both `docker-compose-template.yaml` and the generated `docker-compose.yaml`. It has no third-party module dependency and fails with an aggregated list instead of stopping at the first missing boundary.

The current test is intentionally failure-first. It must remain red until Phase 3 provides local commercial images, an internal Gateway, a single nginx host entry, exact recovery routes, nginx authorization subrequests and the server-owned `COMMERCIAL_LICENSE_ENABLED` configuration.
