using System.Net.Security;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using Dify.CommercialLicense.Gateway;

var agentUri = ValidateAgentUri(RequiredEnvironment("COMMERCIAL_LICENSE_AGENT_URL"));
var clientPfx = RequiredEnvironment("COMMERCIAL_LICENSE_GATEWAY_CLIENT_CERT_PATH");
var clientPassword = File.ReadAllText(RequiredEnvironment("COMMERCIAL_LICENSE_GATEWAY_CLIENT_CERT_PASSWORD_FILE")).Trim();
var agentCa = new X509Certificate2(RequiredEnvironment("COMMERCIAL_LICENSE_AGENT_CA_PATH"));
var clientCertificate = new X509Certificate2(clientPfx, clientPassword, X509KeyStorageFlags.EphemeralKeySet);
var handler = new HttpClientHandler
{
    AllowAutoRedirect = false,
    UseProxy = false,
    ServerCertificateCustomValidationCallback = (_, certificate, _, errors) =>
        (errors & SslPolicyErrors.RemoteCertificateNameMismatch) == 0 && ValidateAgentCertificate(certificate, agentCa),
};
handler.ClientCertificates.Add(clientCertificate);
var httpClient = new HttpClient(handler) { BaseAddress = agentUri, Timeout = TimeSpan.FromSeconds(3) };
var agent = new HttpAgentAttestationClient(httpClient);
var authorizer = new ProductionGatewayAuthorizer(agent, new InMemoryAttestationReplayStore(), new SystemGatewayClock());
GatewayApplication.Build(new GatewayRuntime(agent, authorizer), args).Run();

static string RequiredEnvironment(string name) => Environment.GetEnvironmentVariable(name) is { Length: > 0 } value
    ? value : throw new InvalidOperationException($"Required environment variable {name} is missing.");

static Uri ValidateAgentUri(string value)
{
    if (!Uri.TryCreate(value, UriKind.Absolute, out var uri) ||
        !string.Equals(uri.Scheme, Uri.UriSchemeHttps, StringComparison.Ordinal) ||
        !string.Equals(uri.Host, "host.docker.internal", StringComparison.OrdinalIgnoreCase) ||
        !string.IsNullOrEmpty(uri.UserInfo) || !string.IsNullOrEmpty(uri.Query) || !string.IsNullOrEmpty(uri.Fragment) ||
        uri.AbsolutePath != "/" || uri.Port != 19443)
        throw new InvalidOperationException("COMMERCIAL_LICENSE_AGENT_URL must be exactly https://host.docker.internal:19443.");
    return uri;
}

static bool ValidateAgentCertificate(X509Certificate2? certificate, X509Certificate2 root)
{
    if (certificate is null || !string.Equals(certificate.GetNameInfo(X509NameType.DnsName, false),
            "host.docker.internal", StringComparison.OrdinalIgnoreCase))
        return false;
    using var chain = new X509Chain();
    chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
    chain.ChainPolicy.CustomTrustStore.Add(root);
    chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
    chain.ChainPolicy.ApplicationPolicy.Add(new Oid("1.3.6.1.5.5.7.3.1"));
    return chain.Build(certificate);
}
