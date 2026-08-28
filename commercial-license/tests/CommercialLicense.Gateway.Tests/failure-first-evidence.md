# Gateway failure-first evidence

## Baseline command

```powershell
dotnet restore .\tests\CommercialLicense.Gateway.Tests\CommercialLicense.Gateway.Tests.csproj --use-lock-file
dotnet test .\tests\CommercialLicense.Gateway.Tests\CommercialLicense.Gateway.Tests.csproj --no-restore
```

Working directory: `commercial-license`.

## Observed result on 2026-08-26

- Restore completed and generated `packages.lock.json` from the repository's pinned central package versions.
- Test/build exited with code 1 before executing tests.
- Primary expected warning: referenced project `src/CommercialLicense.Gateway/CommercialLicense.Gateway.csproj` does not exist.
- Primary expected compiler error: namespace `Dify.CommercialLicense.Gateway` does not exist.
- Follow-on expected compiler errors enumerate the frozen missing types, including `RecoveryRoutePolicy`, `GatewayAuthorizer`, `LicenseUploadService`, `GatewayStatusPresenter`, `AgentAttestationVerifier`, their DTOs and injectable interfaces.

This is the intended red baseline. It proves the tests precede the Gateway implementation; it is not acceptance evidence and must not be reported as passing. The next implementation step is to satisfy `REQUIRED-API.md`, rerun this exact command and retain the behavior assertions unchanged unless a reviewed contract change is recorded.
