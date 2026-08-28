namespace Dify.CommercialLicense.Gateway;

public static class RecoveryRoutePolicy
{
    private static readonly HashSet<(string Method, string Path)> Allowed =
    [
        ("GET", "/health/live"),
        ("GET", "/license"),
        ("GET", "/license/status"),
        ("GET", "/license/machine"),
        ("POST", "/license/upload"),
    ];

    public static bool IsAllowedWhileLocked(string method, string path)
    {
        if (string.IsNullOrEmpty(method) || string.IsNullOrEmpty(path) ||
            path.Contains("..", StringComparison.Ordinal) || path.Contains('%') ||
            path.Contains('?') || path.Contains('#'))
        {
            return false;
        }
        return Allowed.Contains((method, path));
    }
}
