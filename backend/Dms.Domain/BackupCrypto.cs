using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Dms.Domain;

/// <summary>المفتاح الخاصّ مقفلاً بسرٍّ واحد — كلمة المرور أو رمز الاسترداد.</summary>
public sealed record KeyWrap(string Kind, string Salt, int Iterations, string Nonce, string Data, string Tag);

/// <summary>زوج مفاتيح النسخ: العامّ يقفل، والخاصّ <b>مقفلٌ دائماً</b> — فالسيرفر لا يستطيع فتح ما يكتبه.</summary>
public sealed record BackupKeySet(string KeyId, DateTime CreatedAtUtc, string PublicKey, List<KeyWrap> Wraps);

/// <summary>ما تقوله النسخة المشفّرة عن نفسها <b>بلا فتحها</b> — ليُفحص توافقها ويُعرض تاريخها.</summary>
public sealed record SealedBackupInfo(
    string? AppVersion, string? LastMigration, int? SqlMajorVersion, DateTime CreatedAtUtc, bool HasFiles);

public sealed record SealedHeader(
    int V, string KeyId, SealedBackupInfo Info, List<KeyWrap> Wraps, string DataKey, int ChunkSize);

/// <summary>نسخةٌ مشفّرة تالفة أو ليست نسخة.</summary>
public sealed class SealedBackupException(string message) : Exception(message);

/// <summary>
/// صيغة النسخة المشفّرة <c>.dmsb</c> (ADR-072) — <b>بمكتبة ‎.NET وحدها</b>، تستعملها الخدمة وأداة الفكّ المستقلّة.
/// </summary>
/// <remarks>
/// <code>"DMSBACK1" · طول الترويسة (4) · ترويسة JSON · قطعٌ: [نصٌّ مشفّر ≤ 1MB · وسم 16]…</code>
/// <list type="bullet">
/// <item>لكل ملفٍّ مفتاحٌ عشوائيّ (AES-256-GCM) مقفلٌ بالمفتاح العامّ (RSA-3072 OAEP-SHA256).</item>
/// <item>والخاصّ <b>داخل الملفّ نفسه</b> مقفلاً مرّتين: بكلمة المرور (PBKDF2) وبرمز الاسترداد — فالملفّ مكتفٍ بنفسه ولو ضاع السيرفر.</item>
/// <item>رقم القطعة وعلامة «الأخيرة» في الـnonce وبصمة الترويسة في الـAAD: <b>الحذف والقصّ وتبديل الترتيب والعبث بالترويسة تُكشف كلُّها</b>.</item>
/// </list>
/// ⚠️ <b>المفتاح العامّ لا يُكتب في الملفّ</b> — وإلا صنع مَن وجده نسخةً مزوّرةً تُفتح بكلمة المالك.
/// </remarks>
public static class BackupCrypto
{
    public const string Extension = ".dmsb";
    public const string PasswordKind = "password", RecoveryKind = "recovery";
    public const int MinPasswordLength = 12;
    public const int Iterations = 600_000;

    private const int Version = 1, KeySize = 32, NonceSize = 12, TagSize = 16, DefaultChunk = 1 << 20;
    private const int MaxHeader = 64 * 1024, MaxChunk = 8 << 20, MaxIterations = 10_000_000;
    private static readonly byte[] Magic = "DMSBACK1"u8.ToArray();
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    // بلا I وL وO وU: يُنسخ الرمز من ورقةٍ بلا التباس.
    private const string Alphabet = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    private const int RecoveryLength = 32; // 160 بتّاً

    // ─────────────────────────── المفتاحان ───────────────────────────

    public static void EnsurePassword(string? password)
    {
        if (string.IsNullOrWhiteSpace(password) || password.Trim().Length < MinPasswordLength)
            throw new ValidationException($"كلمة مرور النسخ لا تقلّ عن {MinPasswordLength} حرفاً — فمَن يجد الفلاش يجرّب عليها ما شاء.");
        if (NormalizeRecovery(password) is not null)
            throw new ValidationException("هذه الكلمة بشكل رمز الاسترداد — اختر كلمةً أخرى.");
    }

    /// <summary>يصنع زوج مفاتيح ورمزَ استردادٍ <b>يُعرض مرّةً واحدة ولا يُحفظ</b>، ويجرّب الفتح بكليهما قبل أن يعيدهما.</summary>
    public static (BackupKeySet Keys, string RecoveryCode) CreateKeys(string password, int iterations = Iterations)
    {
        EnsurePassword(password);
        var id = Convert.ToHexString(RandomNumberGenerator.GetBytes(8));
        var code = string.Create(RecoveryLength, 0, static (s, _) =>
        {
            for (var i = 0; i < s.Length; i++) s[i] = Alphabet[RandomNumberGenerator.GetInt32(Alphabet.Length)];
        });

        using var rsa = RSA.Create(3072);
        var priv = rsa.ExportPkcs8PrivateKey();
        try
        {
            var keys = new BackupKeySet(id, DateTime.UtcNow, Convert.ToBase64String(rsa.ExportSubjectPublicKeyInfo()),
                [Wrap(id, PasswordKind, NormalizePassword(password), priv, iterations), Wrap(id, RecoveryKind, code, priv, iterations)]);
            if (Identify(keys.KeyId, keys.Wraps, password) != PasswordKind || Identify(keys.KeyId, keys.Wraps, code) != RecoveryKind)
                throw new CryptographicException("فشل اختبار المفتاحين بعد صنعهما.");
            return (keys, FormatRecovery(code));
        }
        finally { CryptographicOperations.ZeroMemory(priv); }
    }

    /// <summary>كلمةٌ جديدة للمفاتيح نفسها — <b>ورمز الاسترداد يبقى صالحاً</b> للنسخ القديمة والجديدة.</summary>
    /// <remarks>⚠️ النسخ المأخوذة قبل التغيير تبقى بكلمتها القديمة (قفلُها داخلها).</remarks>
    public static BackupKeySet ChangePassword(BackupKeySet keys, string currentSecret, string newPassword, int iterations = Iterations)
    {
        EnsurePassword(newPassword);
        var (priv, _) = Unwrap(keys.KeyId, keys.Wraps, currentSecret) ?? throw new ValidationException(WrongSecret);
        try
        {
            return keys with
            {
                Wraps = [Wrap(keys.KeyId, PasswordKind, NormalizePassword(newPassword), priv, iterations),
                    .. keys.Wraps.Where(w => w.Kind != PasswordKind)],
            };
        }
        finally { CryptographicOperations.ZeroMemory(priv); }
    }

    public const string WrongSecret = "كلمة مرور النسخ أو رمز الاسترداد غير صحيح.";

    /// <summary>أيُّ السرّين هذا؟ — أو <c>null</c> إن لم يفتح.</summary>
    public static string? Identify(string keyId, IReadOnlyList<KeyWrap> wraps, string? secret)
    {
        if (Unwrap(keyId, wraps, secret) is not { } u) return null;
        CryptographicOperations.ZeroMemory(u.Key);
        return u.Kind;
    }

    public static string FormatRecovery(string code) =>
        string.Join('-', Enumerable.Range(0, code.Length / 4).Select(i => code.Substring(i * 4, 4)));

    /// <summary>الرمز كما كُتب باليد (بشرطاتٍ أو مسافات، صغيراً أو كبيراً) — أو <c>null</c> إن لم يكن بشكله.</summary>
    public static string? NormalizeRecovery(string? typed)
    {
        if (typed is null) return null;
        var sb = new StringBuilder(RecoveryLength);
        foreach (var raw in typed)
        {
            if (raw is '-' or '–' or '—' || char.IsWhiteSpace(raw)) continue;
            var c = char.ToUpperInvariant(raw) switch { 'O' => '0', 'I' or 'L' => '1', var x => x };
            if (!Alphabet.Contains(c) || sb.Length == RecoveryLength) return null;
            sb.Append(c);
        }
        return sb.Length == RecoveryLength ? sb.ToString() : null;
    }

    // الحرف العربي قد يُكتب بصورتين متطابقتين شكلاً — والمسافة الأخيرة لا تُرى.
    private static string NormalizePassword(string p) => p.Trim().Normalize(NormalizationForm.FormC);

    private static byte[] Derive(string secret, byte[] salt, int iterations) =>
        Rfc2898DeriveBytes.Pbkdf2(Encoding.UTF8.GetBytes(secret), salt, iterations, HashAlgorithmName.SHA256, KeySize);

    private static byte[] WrapAad(string keyId, string kind) => Encoding.UTF8.GetBytes($"dms-backup|{keyId}|{kind}");

    private static KeyWrap Wrap(string keyId, string kind, string secret, byte[] priv, int iterations)
    {
        byte[] salt = RandomNumberGenerator.GetBytes(16), nonce = RandomNumberGenerator.GetBytes(NonceSize);
        byte[] data = new byte[priv.Length], tag = new byte[TagSize];
        var kek = Derive(secret, salt, iterations);
        using var gcm = new AesGcm(kek, TagSize);
        gcm.Encrypt(nonce, priv, data, tag, WrapAad(keyId, kind));
        CryptographicOperations.ZeroMemory(kek);
        return new(kind, Convert.ToBase64String(salt), iterations, Convert.ToBase64String(nonce),
            Convert.ToBase64String(data), Convert.ToBase64String(tag));
    }

    private static (byte[] Key, string Kind)? Unwrap(string keyId, IReadOnlyList<KeyWrap> wraps, string? secret)
    {
        if (string.IsNullOrWhiteSpace(secret)) return null;
        var recovery = NormalizeRecovery(secret);
        foreach (var w in wraps)
        {
            var candidate = w.Kind == RecoveryKind ? recovery : NormalizePassword(secret);
            // ⚠️ الملفّ قد يأتي من الخارج: تكرارٌ هائل فيه يشغّل المعالج دقائق.
            if (candidate is null || w.Iterations is < 1 or > MaxIterations) continue;
            byte[]? kek = null;
            try
            {
                var data = Convert.FromBase64String(w.Data);
                var priv = new byte[data.Length];
                kek = Derive(candidate, Convert.FromBase64String(w.Salt), w.Iterations);
                using var gcm = new AesGcm(kek, TagSize);
                gcm.Decrypt(Convert.FromBase64String(w.Nonce), data, Convert.FromBase64String(w.Tag), priv, WrapAad(keyId, w.Kind));
                return (priv, w.Kind);
            }
            catch (Exception e) when (e is CryptographicException or FormatException or ArgumentException) { /* ليس هذا السرّ */ }
            finally { if (kek is not null) CryptographicOperations.ZeroMemory(kek); }
        }
        return null;
    }

    // ─────────────────────────── الكتابة ───────────────────────────

    /// <summary>يفتح مجرى كتابةٍ مشفّراً فوق <paramref name="output"/>. <b>الإغلاق يختمه</b> — فمَن فشل قبله يحذف الملفّ.</summary>
    /// <param name="dataKey">مفتاح هذا الملفّ وحده — للتحقّق منه بعد كتابته ثم يُنسى.</param>
    public static Stream OpenWrite(Stream output, BackupKeySet keys, SealedBackupInfo info, out byte[] dataKey, int chunkSize = DefaultChunk)
    {
        dataKey = RandomNumberGenerator.GetBytes(KeySize);
        using var rsa = RSA.Create();
        rsa.ImportSubjectPublicKeyInfo(Convert.FromBase64String(keys.PublicKey), out _);
        var header = new SealedHeader(Version, keys.KeyId, info, keys.Wraps,
            Convert.ToBase64String(rsa.Encrypt(dataKey, RSAEncryptionPadding.OaepSHA256)), chunkSize);
        var json = JsonSerializer.SerializeToUtf8Bytes(header, Json);
        var prefix = new byte[Magic.Length + 4 + json.Length];
        Magic.CopyTo(prefix, 0);
        BinaryPrimitives.WriteInt32LittleEndian(prefix.AsSpan(Magic.Length), json.Length);
        json.CopyTo(prefix, Magic.Length + 4);
        output.Write(prefix);
        return new SealingStream(output, dataKey, SHA256.HashData(prefix), chunkSize);
    }

    private static void SetNonce(Span<byte> nonce, long index, bool last)
    {
        nonce.Clear();
        nonce[0] = last ? (byte)1 : (byte)0;
        BinaryPrimitives.WriteInt64LittleEndian(nonce[4..], index);
    }

    private sealed class SealingStream(Stream output, byte[] key, byte[] aad, int chunk) : Stream
    {
        private readonly AesGcm _gcm = new(key, TagSize);
        private readonly byte[] _plain = new byte[chunk], _cipher = new byte[chunk + TagSize], _nonce = new byte[NonceSize];
        private int _used;
        private long _index;
        private bool _closed;

        private void Seal(bool last)
        {
            SetNonce(_nonce, _index++, last);
            _gcm.Encrypt(_nonce, _plain.AsSpan(0, _used), _cipher.AsSpan(0, _used), _cipher.AsSpan(_used, TagSize), aad);
            output.Write(_cipher, 0, _used + TagSize);
            _used = 0;
        }

        public override void Write(ReadOnlySpan<byte> data)
        {
            while (data.Length > 0)
            {
                // قطعةٌ ممتلئة لا تُختم حتى يأتي بعدها شيء — فالأخيرة تُعلَّم «أخيرة».
                if (_used == chunk) Seal(last: false);
                var n = Math.Min(chunk - _used, data.Length);
                data[..n].CopyTo(_plain.AsSpan(_used));
                _used += n;
                data = data[n..];
            }
        }

        public override void Write(byte[] buffer, int offset, int count) => Write(buffer.AsSpan(offset, count));

        protected override void Dispose(bool disposing)
        {
            if (disposing && !_closed)
            {
                _closed = true;
                try { Seal(last: true); output.Flush(); }
                finally { _gcm.Dispose(); CryptographicOperations.ZeroMemory(_plain); output.Dispose(); }
            }
            base.Dispose(disposing);
        }

        public override void Flush() { }
        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
    }

    // ─────────────────────────── القراءة ───────────────────────────

    /// <summary>هل يبدأ الملفّ بعلامة النسخة المشفّرة؟ — <b>من المحتوى لا من الاسم</b>.</summary>
    public static bool IsSealed(string path)
    {
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        Span<byte> head = stackalloc byte[8];
        return f.ReadAtLeast(head, 8, throwOnEndOfStream: false) == 8 && head.SequenceEqual(Magic);
    }

    public static SealedHeader ReadHeader(string path)
    {
        using var f = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
        return ReadHeader(f).Header;
    }

    /// <summary>يقرأ الترويسة ويترك المجرى عند أوّل قطعة.</summary>
    public static (SealedHeader Header, byte[] Hash) ReadHeader(Stream input)
    {
        try
        {
            var start = new byte[Magic.Length + 4];
            input.ReadExactly(start);
            if (!start.AsSpan(0, Magic.Length).SequenceEqual(Magic)) throw new SealedBackupException("الملف ليس نسخةً مشفّرة من النظام.");
            var length = BinaryPrimitives.ReadInt32LittleEndian(start.AsSpan(Magic.Length));
            if (length is < 2 or > MaxHeader) throw new SealedBackupException("ترويسة النسخة المشفّرة تالفة.");
            var prefix = new byte[start.Length + length];
            start.CopyTo(prefix, 0);
            input.ReadExactly(prefix.AsSpan(start.Length));
            var h = JsonSerializer.Deserialize<SealedHeader>(prefix.AsSpan(start.Length), Json);
            if (h is not { Info: not null, Wraps: not null, KeyId: not null, DataKey: not null } || h.ChunkSize is < 1 or > MaxChunk)
                throw new SealedBackupException("ترويسة النسخة المشفّرة تالفة.");
            if (h.V != Version) throw new SealedBackupException("هذه النسخة بصيغةٍ أحدث — استعمل إصداراً أحدث من البرنامج.");
            return (h, SHA256.HashData(prefix));
        }
        catch (Exception e) when (e is EndOfStreamException or JsonException)
        {
            throw new SealedBackupException("ترويسة النسخة المشفّرة تالفة أو الملف مقطوع.");
        }
    }

    /// <summary>مفتاح الملفّ من سرٍّ واحد — أو <c>null</c> إن كان السرّ خاطئاً.</summary>
    public static byte[]? Unlock(SealedHeader header, string? secret)
    {
        if (Unwrap(header.KeyId, header.Wraps, secret) is not { } u) return null;
        try
        {
            using var rsa = RSA.Create();
            rsa.ImportPkcs8PrivateKey(u.Key, out _);
            var key = rsa.Decrypt(Convert.FromBase64String(header.DataKey), RSAEncryptionPadding.OaepSHA256);
            return key.Length == KeySize ? key : throw new SealedBackupException("مفتاح النسخة تالف.");
        }
        catch (Exception e) when (e is CryptographicException or FormatException) { throw new SealedBackupException("مفتاح النسخة تالف."); }
        finally { CryptographicOperations.ZeroMemory(u.Key); }
    }

    /// <summary>يفكّ (أو <b>يتحقّق فقط</b> مع <see cref="Stream.Null"/>). أيُّ تلفٍ أو قصٍّ يرمي <see cref="SealedBackupException"/>.</summary>
    public static void Decrypt(Stream input, Stream output, byte[] dataKey, Action<long>? onProgress = null, CancellationToken ct = default)
    {
        var (h, aad) = ReadHeader(input);
        using var gcm = new AesGcm(dataKey, TagSize);
        byte[] current = new byte[h.ChunkSize + TagSize], next = new byte[h.ChunkSize + TagSize];
        byte[] plain = new byte[h.ChunkSize], nonce = new byte[NonceSize];
        long index = 0, done = 0;
        var have = input.ReadAtLeast(current, current.Length, throwOnEndOfStream: false);
        while (true)
        {
            ct.ThrowIfCancellationRequested();
            var following = have == current.Length ? input.ReadAtLeast(next, next.Length, throwOnEndOfStream: false) : 0;
            var last = following == 0;
            if (have < TagSize) throw Damaged();
            var size = have - TagSize;
            SetNonce(nonce, index++, last);
            try { gcm.Decrypt(nonce, current.AsSpan(0, size), current.AsSpan(size, TagSize), plain.AsSpan(0, size), aad); }
            catch (CryptographicException) { throw Damaged(); }
            output.Write(plain, 0, size);
            onProgress?.Invoke(done += have);
            if (last) return;
            (current, next) = (next, current);
            have = following;
        }

        static SealedBackupException Damaged() => new("النسخة المشفّرة تالفة أو مقطوعة — لا يمكن فتحها كاملة.");
    }
}
