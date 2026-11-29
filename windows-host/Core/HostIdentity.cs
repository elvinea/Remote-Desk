using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;

namespace RemoteDesk.Host.Core;

/// <summary>
/// The host's long-lived identity: a self-signed TLS certificate.
/// The iPhone pins its SHA-256 fingerprint at pairing, so nobody can impersonate the PC.
/// Stored in %AppData%\RemoteDesk, encrypted to the Windows user with DPAPI.
/// </summary>
internal sealed class HostIdentity
{
    public X509Certificate2 Certificate { get; }

    /// <summary>Lowercase hex SHA-256 of the certificate (DER).</summary>
    public string Fingerprint { get; }

    /// <summary>Short stable ID: first 16 hex chars of the fingerprint.</summary>
    public string HostId => Fingerprint[..16];

    public string HostName { get; } = Environment.MachineName;

    private HostIdentity(X509Certificate2 cert)
    {
        Certificate = cert;
        Fingerprint = Convert.ToHexString(SHA256.HashData(cert.RawData)).ToLowerInvariant();
    }

    public static HostIdentity LoadOrCreate()
    {
        if (File.Exists(AppPaths.IdentityFile))
        {
            try
            {
                var pfx = ProtectedData.Unprotect(File.ReadAllBytes(AppPaths.IdentityFile), null, DataProtectionScope.CurrentUser);
                return new HostIdentity(LoadPfx(pfx));
            }
            catch (Exception ex)
            {
                // Unreadable identity (e.g. copied from another user). Make a new one;
                // devices will need to pair again.
                Log.Error("Could not load host identity, creating a new one", ex);
            }
        }

        var created = Create();
        File.WriteAllBytes(AppPaths.IdentityFile,
            ProtectedData.Protect(created, null, DataProtectionScope.CurrentUser));
        Log.Info("Created new host identity");
        return new HostIdentity(LoadPfx(created));
    }

    private static byte[] Create()
    {
        using var rsa = RSA.Create(2048);
        var request = new CertificateRequest(
            $"CN=RemoteDesk Host {Environment.MachineName}", rsa, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1);
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false, false, 0, true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(
            X509KeyUsageFlags.DigitalSignature | X509KeyUsageFlags.KeyEncipherment, true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(
            new OidCollection { new Oid("1.3.6.1.5.5.7.3.1") }, false)); // server auth

        using var cert = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays(-1), DateTimeOffset.UtcNow.AddYears(20));
        return cert.Export(X509ContentType.Pfx);
    }

    private static X509Certificate2 LoadPfx(byte[] pfx) =>
        // Re-importing from PFX gives Windows SChannel a key it can use for TLS.
        new(pfx, (string?)null, X509KeyStorageFlags.UserKeySet | X509KeyStorageFlags.Exportable);
}
