using System.Security.Cryptography;
using BoltType.Core;

namespace BoltType;

/// <summary>History, meetings and recordings are encrypted with DPAPI for the current Windows user (the Windows counterpart
/// of the Mac keychain key): other users and copies of the files on another PC can't read them.</summary>
internal sealed class DpapiProtector : IProtector
{
    static readonly byte[] Entropy = "BoltType.Vault.v1"u8.ToArray();

    public byte[] Protect(byte[] plain) => ProtectedData.Protect(plain, Entropy, DataProtectionScope.CurrentUser);

    public byte[]? Unprotect(byte[] cipher)
    {
        try { return ProtectedData.Unprotect(cipher, Entropy, DataProtectionScope.CurrentUser); }
        catch (CryptographicException) { return null; }
    }

    public static Vault Vault(string folder) => new(System.IO.Path.Combine(Paths.DataDir, folder), new DpapiProtector());
}
