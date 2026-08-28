# Gateway gap audit evidence

Date: 2026-08-26

Scope: tests only. No production Gateway, Dify or nginx source was modified.

## Added coverage

- Recovery routes return immediately without calling the Windows agent.
- Two business authorizations receive distinct 256-bit random nonces and accept correctly signed challenge responses.
- Caller cancellation must propagate as `OperationCanceledException`.
- Upload enforcement uses the bytes actually read, not only the declared length.
- A body larger than its declared length is rejected even when it remains below the global maximum.
- Empty and negative-length uploads cannot reach installation.
- Percent-encoded, double-encoded, backslash, NUL-suffixed and double-slash paths cannot enter the recovery allowlist.

## Red run

Command from `commercial-license`:

```powershell
$env:MSBUILDDISABLENODEREUSE='1'
dotnet test .\tests\CommercialLicense.Gateway.Tests\CommercialLicense.Gateway.Tests.csproj --no-restore --nologo -m:1 -p:UseSharedCompilation=false -p:BuildInParallel=false --filter FullyQualifiedName~GatewayGapTests --logger "console;verbosity=minimal"
```

Result: exit code 1; 18 total, 14 passed, 4 failed.

Observed failures:

1. `Caller_cancellation_is_propagated_instead_of_being_changed_to_an_authorization_result`: the current authorizer swallows caller cancellation and returns a denial result.
2. `Upload_rejects_body_larger_than_declared_length_even_when_below_global_limit`: the current upload service installs a candidate whose actual size exceeds the declared size.
3. `Upload_rejects_empty_body_even_if_candidate_validator_is_permissive`: the current upload service can install an empty candidate when a validator returns true.
4. `Upload_rejects_negative_declared_length_without_installing_the_body`: the current upload service can install a candidate with a negative declared length.

## Green subset

Command:

```powershell
dotnet test .\tests\CommercialLicense.Gateway.Tests\CommercialLicense.Gateway.Tests.csproj --no-build --no-restore --nologo -m:1 --filter "FullyQualifiedName~Recovery_route_authorization|FullyQualifiedName~Business_authorization_uses|FullyQualifiedName~actual_body_larger_than_limit|FullyQualifiedName~Encoded_or_noncanonical_paths" --logger "console;verbosity=minimal"
```

Result: exit code 0; all 14 selected tests passed. This confirms:

- recovery routes do not contact the agent;
- random-challenge happy path works across two requests;
- actual bodies over the global maximum are rejected even with a small declared length;
- tested encoded/noncanonical path bypasses are rejected.

## Full regression result

Command:

```powershell
dotnet test .\tests\CommercialLicense.Gateway.Tests\CommercialLicense.Gateway.Tests.csproj --no-build --no-restore --nologo -m:1 --logger "console;verbosity=minimal"
```

Result: exit code 1; 55 total, 51 passed, 4 failed. The pre-existing 37 tests remain green; the only failures are the four new failure-first cases listed above.
