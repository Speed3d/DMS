using Dms.Domain;
using Dms.Infrastructure.Services;
using Microsoft.Extensions.Configuration;

namespace Dms.Infrastructure.Backup;

/// <param name="Removable">فلاش — وإلا قرصٌ ثانٍ أو خارجيّ (ويندوز يعدّ أقراص USB الكبيرة «ثابتة»).</param>
/// <param name="LastBackupAtUtc">تاريخ أحدث نسخةٍ عليه — <b>من داخل الملفّ لا من تاريخ نسخه</b>.</param>
public sealed record BackupDrive(
    string Root, string Label, string Format, bool Removable, long FreeBytes, long TotalBytes,
    int Backups, DateTime? LastBackupAtUtc, bool? LastIsFull);

/// <summary>الأقراص الموصولة <b>بالسيرفر</b> التي تصلح لنسخة الفلاش (ADR-072).</summary>
public sealed class BackupDrives(AppPaths paths, IConfiguration config)
{
    public const string Folder = "DMS-Backups";

    /// <summary>مجلداتٌ تُعامَل كأقراص — للاختبار على جهازٍ بلا فلاش، <b>في التطوير وحده</b>.</summary>
    private string[] TestRoots =>
        Environment.GetEnvironmentVariable("ASPNETCORE_ENVIRONMENT") == "Development"
            ? (config["Backup:TestDrives"] ?? "").Split(';', StringSplitOptions.RemoveEmptyEntries) : [];

    public List<BackupDrive> List()
    {
        // 🔴 قرصُ النظام وقرصُ البيانات لا يُعرضان: نسخةٌ على القرص نفسه تضيع معه.
        var own = new[] { Environment.SystemDirectory, paths.StorageRoot, paths.BackupDir, AppContext.BaseDirectory }
            .Select(p => Path.GetPathRoot(Path.GetFullPath(p))).ToHashSet(StringComparer.OrdinalIgnoreCase);

        var list = new List<BackupDrive>();
        foreach (var d in DriveInfo.GetDrives())
        {
            try
            {
                if (!d.IsReady || own.Contains(d.Name) || d.DriveType is not (DriveType.Removable or DriveType.Fixed)) continue;
                list.Add(Describe(d.Name, d.VolumeLabel, d.DriveFormat, d.DriveType == DriveType.Removable, d.AvailableFreeSpace, d.TotalSize));
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { /* نُزع الآن أو مقفلٌ بـBitLocker */ }
        }
        foreach (var root in TestRoots.Where(Directory.Exists))
        {
            var host = new DriveInfo(Path.GetPathRoot(Path.GetFullPath(root))!);
            list.Add(Describe(root, "اختبار", host.DriveFormat, true, host.AvailableFreeSpace, host.TotalSize));
        }
        return [.. list.OrderByDescending(d => d.Removable).ThenBy(d => d.Root)];
    }

    /// <summary>قرصٌ من القائمة نفسها — 🔐 فلا يُكتب في مسارٍ يأتي من الطلب.</summary>
    public BackupDrive Require(string? root) =>
        List().FirstOrDefault(d => string.Equals(d.Root, root, StringComparison.OrdinalIgnoreCase))
        ?? throw new NotFoundException("القرص غير موصول بالسيرفر — أعِد توصيله وحدّث القائمة.");

    private static BackupDrive Describe(string root, string label, string format, bool removable, long free, long total)
    {
        var dir = Path.Combine(root, Folder);
        var count = 0;
        SealedBackupInfo? last = null;
        if (Directory.Exists(dir))
            foreach (var f in Directory.EnumerateFiles(dir, "backup-*" + BackupCrypto.Extension))
            {
                try
                {
                    var info = BackupCrypto.ReadHeader(f).Info;
                    count++;
                    if (last is null || info.CreatedAtUtc > last.CreatedAtUtc) last = info;
                }
                catch (Exception e) when (e is SealedBackupException or IOException or UnauthorizedAccessException) { /* ليست نسخة */ }
            }
        return new(root, label, format, removable, free, total, count, last?.CreatedAtUtc, last?.HasFiles);
    }

    /// <summary>هل يتّسع؟ — قبل البدء لا بعد ساعة.</summary>
    public static void EnsureRoom(BackupDrive d, long estimatedBytes)
    {
        const long fat32Max = 4L << 30;
        if (d.Format.Equals("FAT32", StringComparison.OrdinalIgnoreCase) && estimatedBytes >= fat32Max)
            throw new ValidationException(
                "الفلاش مهيّأ بنظام FAT32 الذي لا يقبل ملفاً أكبر من 4 غيغابايت. هيّئه بنظام exFAT (التهيئة تمحو ما عليه)، أو خُذ نسخة قاعدةٍ فقط.");
        if (d.FreeBytes < estimatedBytes)
            throw new ValidationException(
                $"مساحة القرص لا تكفي: يلزم نحو {BackupUploadService.Size(estimatedBytes)} والمتاح {BackupUploadService.Size(d.FreeBytes)}.");
    }
}

/// <summary>قراءةٌ <b>من القرص نفسه لا من ذاكرة ويندوز</b> — وإلا «تحقّقنا» مما كتبناه في الذاكرة والفلاش تالف.</summary>
internal static class UncachedFile
{
    private const int Align = 4096, Block = 1 << 20;

    public static Stream OpenRead(string path)
    {
        try
        {
            // FILE_FLAG_NO_BUFFERING
            var handle = File.OpenHandle(path, FileMode.Open, FileAccess.Read, FileShare.Read, (FileOptions)0x20000000);
            return new Reader(handle);
        }
        catch (Exception e) when (e is IOException or ArgumentException or NotSupportedException)
        {
            return new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read); // نظامُ ملفاتٍ لا يدعمها
        }
    }

    private sealed unsafe class Reader(Microsoft.Win32.SafeHandles.SafeFileHandle handle) : Stream
    {
        private byte* _block = (byte*)System.Runtime.InteropServices.NativeMemory.AlignedAlloc(Block, Align);
        private int _have, _at;
        private long _offset;

        public override int Read(Span<byte> buffer)
        {
            if (_at == _have)
            {
                _have = RandomAccess.Read(handle, new Span<byte>(_block, Block), _offset);
                _offset += _have;
                _at = 0;
                if (_have == 0) return 0;
            }
            var n = Math.Min(buffer.Length, _have - _at);
            new ReadOnlySpan<byte>(_block + _at, n).CopyTo(buffer);
            _at += n;
            return n;
        }

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        protected override void Dispose(bool disposing)
        {
            if (_block is not null) { System.Runtime.InteropServices.NativeMemory.AlignedFree(_block); _block = null; }
            if (disposing) handle.Dispose();
            base.Dispose(disposing);
        }

        ~Reader() => Dispose(false);

        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => RandomAccess.GetLength(handle);
        public override long Position { get => _offset - _have + _at; set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
    }
}
