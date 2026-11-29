using System.Security.Cryptography;

namespace RemoteDesk.Host.Core;

/// <summary>
/// One pairing window: a 6-digit code valid for 2 minutes, single use,
/// cancelled after 5 wrong attempts.
/// </summary>
internal sealed class PairingSession
{
    public static readonly TimeSpan Lifetime = TimeSpan.FromMinutes(2);
    private const int MaxAttempts = 5;

    private readonly object _gate = new();
    private int _attempts;

    public string Code { get; } = RandomNumberGenerator.GetInt32(0, 1_000_000).ToString("D6");
    public DateTime ExpiresAt { get; } = DateTime.Now + Lifetime;
    public bool IsUsed { get; private set; }
    public bool IsCancelled { get; private set; }

    public bool IsActive => !IsUsed && !IsCancelled && DateTime.Now < ExpiresAt;

    /// <summary>Try the code. True = accepted (and now used up).</summary>
    public bool TryUse(string code)
    {
        lock (_gate)
        {
            if (!IsActive) return false;

            var ok = CryptographicOperations.FixedTimeEquals(
                System.Text.Encoding.ASCII.GetBytes(code ?? ""),
                System.Text.Encoding.ASCII.GetBytes(Code));

            if (ok)
            {
                IsUsed = true;
                return true;
            }

            if (++_attempts >= MaxAttempts) IsCancelled = true;
            return false;
        }
    }

    public void Cancel()
    {
        lock (_gate) IsCancelled = true;
    }
}
