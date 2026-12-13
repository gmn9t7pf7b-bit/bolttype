using System;
using System.Runtime.InteropServices;
using System.Text;
using BoltType.Core;

namespace BoltType;

/// <summary>
/// API keys in the Windows Credential Manager (per user, encrypted with the user's logon credentials – DPAPI),
/// the Windows counterpart of the macOS keychain. Never written to settings.json or logs.
/// </summary>
internal static class SecretStore
{
    static string Target(string account) => $"{Brand.Name}:{account}";

    public static string? Get(string account)
    {
        if (!Native.CredRead(Target(account), Native.CRED_TYPE_GENERIC, 0, out var ptr)) return null;
        try
        {
            var cred = Marshal.PtrToStructure<Native.CREDENTIAL>(ptr);
            if (cred.CredentialBlobSize == 0 || cred.CredentialBlob == IntPtr.Zero) return null;
            var bytes = new byte[cred.CredentialBlobSize];
            Marshal.Copy(cred.CredentialBlob, bytes, 0, bytes.Length);
            var s = Encoding.Unicode.GetString(bytes);
            Array.Clear(bytes);
            return s;
        }
        finally { Native.CredFree(ptr); }
    }

    public static bool Set(string account, string? value)
    {
        if (string.IsNullOrEmpty(value))
        {
            Native.CredDelete(Target(account), Native.CRED_TYPE_GENERIC, 0);
            return true;
        }
        var bytes = Encoding.Unicode.GetBytes(value);
        if (bytes.Length > 2560) return false; // CRED_MAX_CREDENTIAL_BLOB_SIZE
        var blob = Marshal.AllocHGlobal(bytes.Length);
        try
        {
            Marshal.Copy(bytes, 0, blob, bytes.Length);
            var cred = new Native.CREDENTIAL
            {
                Type = Native.CRED_TYPE_GENERIC,
                TargetName = Target(account),
                CredentialBlobSize = (uint)bytes.Length,
                CredentialBlob = blob,
                Persist = Native.CRED_PERSIST_LOCAL_MACHINE, // stays on this PC (no roaming)
                UserName = Brand.Name,
            };
            return Native.CredWrite(ref cred, 0);
        }
        finally
        {
            for (int i = 0; i < bytes.Length; i++) Marshal.WriteByte(blob, i, 0);
            Marshal.FreeHGlobal(blob);
            Array.Clear(bytes);
        }
    }

    public static bool Has(Provider p) => !p.NeedsKey() || !string.IsNullOrEmpty(Get(p.KeyAccount()));
}
