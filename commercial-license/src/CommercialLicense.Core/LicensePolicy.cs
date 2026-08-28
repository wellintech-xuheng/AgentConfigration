namespace Dify.CommercialLicense.Core;

public enum LicenseState
{
    Valid,
    Grace,
    Expired,
}

public static class LicensePolicy
{
    public static LicenseState Evaluate(LicensePayload license, DateTimeOffset now)
    {
        ArgumentNullException.ThrowIfNull(license);
        if (license.ExpiresAt is null)
            return LicenseState.Valid;

        var utcNow = now.ToUniversalTime();
        var expiresAt = license.ExpiresAt.Value;
        if (utcNow < expiresAt)
            return LicenseState.Valid;
        var graceTicks = TimeSpan.FromDays(license.GraceDays).Ticks;
        var maximumTicks = DateTimeOffset.MaxValue.UtcDateTime.Ticks;
        var expiryTicks = expiresAt.UtcDateTime.Ticks;
        var isSaturated = expiryTicks > maximumTicks - graceTicks;
        var graceEndTicks = isSaturated ? maximumTicks : expiryTicks + graceTicks;
        if (utcNow.UtcDateTime.Ticks < graceEndTicks || (isSaturated && utcNow.UtcDateTime.Ticks == maximumTicks))
            return LicenseState.Grace;
        return LicenseState.Expired;
    }
}
