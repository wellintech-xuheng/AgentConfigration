using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using Dify.CommercialLicense.Core;
using Dify.CommercialLicense.WindowsAgent;
using Microsoft.AspNetCore.Server.Kestrel.Https;

if (!OperatingSystem.IsWindows())
    throw new PlatformNotSupportedException("The commercial license Agent runs only on Windows.");

var stateRoot = Environment.GetEnvironmentVariable("COMMERCIAL_LICENSE_STATE_DIR")
    ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "DifyCommercialLicense");
Directory.CreateDirectory(stateRoot);
var protector = new DpapiLocalMachineProtector();
var deviceSeedPath = Path.Combine(stateRoot, "device-seed.dpapi");
var activationHistoryPath = Path.Combine(stateRoot, "activation-history.dpapi");

if (args.Length == 1 && string.Equals(args[0], "provision", StringComparison.OrdinalIgnoreCase))
{
    PersistentDeviceAttestationSigner.ProvisionNew(deviceSeedPath, protector);
    PersistentAgentActivationHistory.ProvisionNew(activationHistoryPath, protector);
    PrintIdentity(deviceSeedPath, activationHistoryPath, protector);
    return;
}
if (args.Length == 1 && string.Equals(args[0], "identity", StringComparison.OrdinalIgnoreCase))
{
    PrintIdentity(deviceSeedPath, activationHistoryPath, protector);
    return;
}
if (args.Length == 1 && string.Equals(args[0], "request", StringComparison.OrdinalIgnoreCase))
{
    PrintLicenseRequest(deviceSeedPath, activationHistoryPath, protector);
    return;
}
if (args.Length == 1 && string.Equals(args[0], "migration-status", StringComparison.OrdinalIgnoreCase))
{
    PrintMigrationStatus(stateRoot, deviceSeedPath, activationHistoryPath, protector);
    return;
}
if (args.Length == 2 && string.Equals(args[0], "verify-license", StringComparison.OrdinalIgnoreCase))
{
    PrintLicenseVerification(args[1], deviceSeedPath, activationHistoryPath, protector);
    return;
}

var serverPfxPath = RequiredEnvironment("COMMERCIAL_LICENSE_AGENT_SERVER_PFX");
var serverPfxPassword = ReadSecretFile(RequiredEnvironment("COMMERCIAL_LICENSE_AGENT_SERVER_PASSWORD_FILE"));
var gatewayCaPath = RequiredEnvironment("COMMERCIAL_LICENSE_GATEWAY_CA_CERT");
var serverCertificate = new X509Certificate2(serverPfxPath, serverPfxPassword,
    X509KeyStorageFlags.MachineKeySet | X509KeyStorageFlags.PersistKeySet);
var gatewayCa = new X509Certificate2(gatewayCaPath);

var signer = new PersistentDeviceAttestationSigner(deviceSeedPath, protector);
var machineProvider = new WindowsHardwareIdentityProvider(new WindowsHardwareSource());
var installedLicense = new PersistentInstalledLicenseStore(Path.Combine(stateRoot, "license.json"));
var activation = new PersistentAgentActivationStore(Path.Combine(stateRoot, "activation.dpapi"), protector);
var activationHistory = new PersistentAgentActivationHistory(activationHistoryPath, protector);
var journalStore = new ProtectedDirectoryBlobStore(Path.Combine(stateRoot, "trusted-time"), protector);
var journal = signer.CreateTrustedTimeJournal(journalStore);
var authority = AgentLicenseAuthority.CreateProduction(installedLicense, activation, journal, machineProvider, signer,
    activationHistory, new SystemAgentClock(), TimeSpan.FromSeconds(30));

var builder = WebApplication.CreateBuilder(args);
builder.Host.UseWindowsService(options => options.ServiceName = "Dify Commercial License Agent");
builder.WebHost.ConfigureKestrel(options =>
{
    options.Limits.MaxRequestBodySize = 64 * 1024;
    options.ListenAnyIP(ReadPort(), listen => listen.UseHttps(https =>
    {
        https.ServerCertificate = serverCertificate;
        https.ClientCertificateMode = ClientCertificateMode.RequireCertificate;
        https.ClientCertificateValidation = (certificate, _, _) =>
            ValidateGatewayCertificate(certificate, gatewayCa);
    }));
});

var app = builder.Build();
app.MapCommercialLicenseAgent(authority);
app.MapGet("/v1/machine", () => Results.Json(new
{
    machine_code = machineProvider.GetMachineIdentity().MachineCode,
    device_public_key = Base64Url.Encode(signer.PublicKey),
}));
app.MapGet("/v1/license-context", () =>
{
    var snapshot = authority.GetSnapshot();
    var license = installedLicense.Read() ?? throw new AgentLockedException(AgentLockReason.Unlicensed, "No license installed.");
    return Results.Json(new
    {
        license = Base64Url.Encode(license),
        state = snapshot.LicenseState.ToString().ToLowerInvariant(),
    });
});
app.MapPost("/v1/license/install", async (HttpRequest request, CancellationToken cancellationToken) =>
{
    if (!string.Equals(request.ContentType?.Split(';', 2)[0].Trim(), "application/json", StringComparison.OrdinalIgnoreCase) ||
        request.ContentLength is null or <= 0 or > 64 * 1024)
        return Results.BadRequest(new { error = "invalid_size" });
    var candidate = await ReadBoundedAsync(request.Body, 64 * 1024, cancellationToken);
    if (candidate is null || candidate.Length != request.ContentLength.Value)
        return Results.BadRequest(new { error = "length_mismatch" });
    try
    {
        authority.Install(candidate);
        return Results.NoContent();
    }
    catch (LicenseInstallException)
    {
        return Results.BadRequest(new { error = "invalid_license" });
    }
    catch (AgentLockedException exception)
    {
        return Results.Json(new { error = "license_locked", reason = exception.Reason.ToString() }, statusCode: 423);
    }
});
app.Run();

static string RequiredEnvironment(string name) =>
    Environment.GetEnvironmentVariable(name) is { Length: > 0 } value
        ? value
        : throw new InvalidOperationException($"Required environment variable {name} is missing.");

static string ReadSecretFile(string path) => File.ReadAllText(path).TrimEnd('\r', '\n');

static void PrintIdentity(string deviceSeedPath, string activationHistoryPath, ISecretProtector protector)
{
    var history = new PersistentAgentActivationHistory(activationHistoryPath, protector);
    _ = history.Read();
    var provisionedSigner = new PersistentDeviceAttestationSigner(deviceSeedPath, protector);
    var provisionedMachine = new WindowsHardwareIdentityProvider(new WindowsHardwareSource()).GetMachineIdentity();
    Console.WriteLine($"Machine code: {provisionedMachine.MachineCode}");
    Console.WriteLine($"Device public key: {Base64Url.Encode(provisionedSigner.PublicKey)}");
}

static void PrintLicenseRequest(string deviceSeedPath, string activationHistoryPath, ISecretProtector protector)
{
    var history = new PersistentAgentActivationHistory(activationHistoryPath, protector);
    _ = history.Read();
    var provisionedSigner = new PersistentDeviceAttestationSigner(deviceSeedPath, protector);
    var provisionedMachine = new WindowsHardwareIdentityProvider(new WindowsHardwareSource()).GetMachineIdentity();
    Console.WriteLine(JsonSerializer.Serialize(new
    {
        request_version = 1,
        product = LicenseVerifier.RequiredProduct,
        machine_code = provisionedMachine.MachineCode,
        device_public_key = Base64Url.Encode(provisionedSigner.PublicKey),
    }, new JsonSerializerOptions { WriteIndented = true }));
}

static void PrintMigrationStatus(
    string stateRoot,
    string deviceSeedPath,
    string activationHistoryPath,
    ISecretProtector protector)
{
    var history = new PersistentAgentActivationHistory(activationHistoryPath, protector).Read();
    var signer = new PersistentDeviceAttestationSigner(deviceSeedPath, protector);
    var machine = new WindowsHardwareIdentityProvider(new WindowsHardwareSource()).GetMachineIdentity();
    var trustedTimeRoot = Path.Combine(stateRoot, "trusted-time");
    var trustedTimePresent = File.Exists(trustedTimeRoot) || Directory.Exists(trustedTimeRoot);
    Console.WriteLine(JsonSerializer.Serialize(new
    {
        migration_status_version = 1,
        machine_code = machine.MachineCode,
        device_public_key = Base64Url.Encode(signer.PublicKey),
        activation_history_phase = history.Phase.ToString().ToLowerInvariant(),
        license_present = PathExists(Path.Combine(stateRoot, "license.json")),
        activation_present = PathExists(Path.Combine(stateRoot, "activation.dpapi")),
        trusted_time_present = trustedTimePresent,
    }, new JsonSerializerOptions { WriteIndented = true }));
}

static bool PathExists(string path) => File.Exists(path) || Directory.Exists(path);

static void PrintLicenseVerification(
    string licensePath,
    string deviceSeedPath,
    string activationHistoryPath,
    ISecretProtector protector)
{
    var fullLicensePath = Path.GetFullPath(licensePath);
    var licenseInfo = new FileInfo(fullLicensePath);
    if (!licenseInfo.Exists || licenseInfo.Length is <= 0 or > 64 * 1024)
        throw new LicenseInstallException("Replacement license file is missing or has an invalid size.");

    var history = new PersistentAgentActivationHistory(activationHistoryPath, protector);
    _ = history.Read();
    var provisionedSigner = new PersistentDeviceAttestationSigner(deviceSeedPath, protector);
    var provisionedMachine = new WindowsHardwareIdentityProvider(new WindowsHardwareSource()).GetMachineIdentity();
    var result = ProductionLicensePreflight.Validate(
        File.ReadAllBytes(fullLicensePath),
        provisionedMachine.MachineCode,
        provisionedSigner.PublicKey,
        DateTimeOffset.UtcNow);
    Console.WriteLine(JsonSerializer.Serialize(new
    {
        valid = true,
        license_id = result.LicenseId,
        customer = result.Customer,
        expires_at = result.ExpiresAt is null ? null : LicenseDocument.FormatTimestamp(result.ExpiresAt.Value),
        state = result.State.ToString().ToLowerInvariant(),
    }, new JsonSerializerOptions { WriteIndented = true }));
}

static async Task<byte[]?> ReadBoundedAsync(Stream stream, int maximumBytes, CancellationToken cancellationToken)
{
    using var buffer = new MemoryStream(maximumBytes);
    var chunk = new byte[8192];
    while (buffer.Length <= maximumBytes)
    {
        var remaining = maximumBytes + 1 - (int)buffer.Length;
        var read = await stream.ReadAsync(chunk.AsMemory(0, Math.Min(chunk.Length, remaining)), cancellationToken);
        if (read == 0)
            return buffer.ToArray();
        buffer.Write(chunk, 0, read);
    }
    return null;
}

static int ReadPort() => int.TryParse(Environment.GetEnvironmentVariable("COMMERCIAL_LICENSE_AGENT_PORT"), out var port)
    && port is > 0 and <= 65535 ? port : 19443;

static bool ValidateGatewayCertificate(X509Certificate2? certificate, X509Certificate2 root)
{
    if (certificate is null || !string.Equals(certificate.GetNameInfo(X509NameType.SimpleName, false),
            "Dify Commercial License Gateway", StringComparison.Ordinal))
        return false;
    using var chain = new X509Chain();
    chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
    chain.ChainPolicy.CustomTrustStore.Add(root);
    chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
    chain.ChainPolicy.ApplicationPolicy.Add(new Oid("1.3.6.1.5.5.7.3.2"));
    return chain.Build(certificate);
}
