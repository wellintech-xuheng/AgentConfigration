# Commercial license tests

These suites freeze and verify the current public security contracts for the core, Windows Agent and Gateway components.

The fixed Ed25519 seed in `TestLicenseFactory.cs` is an RFC 8032 test vector and is **TEST-ONLY**. It must never be accepted as a production issuer key or copied into release configuration.

Run with:

```powershell
dotnet test commercial-license/tests/CommercialLicense.Core.Tests/CommercialLicense.Core.Tests.csproj
dotnet test commercial-license/tests/CommercialLicense.WindowsAgent.Tests/CommercialLicense.WindowsAgent.Tests.csproj
dotnet test commercial-license/tests/CommercialLicense.Gateway.Tests/CommercialLicense.Gateway.Tests.csproj
```
