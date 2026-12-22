using System.Diagnostics;
using Dms.Domain;

namespace Dms.BackupTool;

internal static class Program
{
    [STAThread]
    private static int Main(string[] args)
    {
        // للاختبار الآليّ: DMS-Decrypt.exe <ملف> <مجلد الإخراج> <ملفّ فيه الكلمة>
        if (args.Length == 3)
        {
            try { Unsealer.Run(args[0], File.ReadAllText(args[2]).Trim(), args[1], (_, _) => { }); return 0; }
            catch (Exception) { return 1; }
        }
        ApplicationConfiguration.Initialize();
        Application.Run(new MainForm(args.FirstOrDefault()));
        return 0;
    }
}

/// <summary>نافذةٌ واحدة: الملف · الكلمة أو الرمز · زرّ. تقبل سحب الملف إليها.</summary>
internal sealed class MainForm : Form
{
    private readonly TextBox _file = new() { ReadOnly = true, Dock = DockStyle.Fill, RightToLeft = RightToLeft.No };
    private readonly TextBox _secret = new() { UseSystemPasswordChar = true, Dock = DockStyle.Fill };
    private readonly Label _info = new() { AutoSize = true, Dock = DockStyle.Fill, Padding = new(0, 4, 0, 8) };
    private readonly Label _status = new() { AutoSize = true, Dock = DockStyle.Fill, Padding = new(0, 8, 0, 0) };
    private readonly ProgressBar _bar = new() { Dock = DockStyle.Fill, Height = 18 };
    private readonly Button _go = new() { Text = "فكّ النسخة إلى مجلد…", AutoSize = true, Padding = new(14, 6, 14, 6), Enabled = false };
    private readonly Button _browse = new() { Text = "اختيار…", AutoSize = true };
    private readonly CheckBox _show = new() { Text = "إظهار ما أكتب", AutoSize = true };

    public MainForm(string? initial)
    {
        Text = "فكّ نسخة احتياطية مشفّرة — DMS";
        RightToLeft = RightToLeft.Yes;
        RightToLeftLayout = true;
        Font = new Font("Segoe UI", 11);
        ClientSize = new Size(620, 400);
        MinimumSize = new Size(560, 420);
        StartPosition = FormStartPosition.CenterScreen;
        AllowDrop = true;

        var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, Padding = new(20), AutoScroll = true };
        grid.ColumnStyles.Add(new(SizeType.Percent, 100));
        grid.ColumnStyles.Add(new(SizeType.AutoSize));
        void Wide(Control c) { grid.Controls.Add(c); grid.SetColumnSpan(c, 2); }
        Wide(new Label { Text = "ملف النسخة (.dmsb) — اختره أو اسحبه إلى هنا:", AutoSize = true });
        grid.Controls.Add(_file);
        grid.Controls.Add(_browse);
        Wide(_info);
        Wide(new Label { Text = "كلمة مرور النسخ، أو رمز الاسترداد المطبوع:", AutoSize = true });
        Wide(_secret);
        Wide(_show);
        Wide(_go);
        Wide(_bar);
        Wide(_status);
        Controls.Add(grid);
        AcceptButton = _go;

        _browse.Click += (_, _) =>
        {
            using var d = new OpenFileDialog { Filter = "نسخة مشفّرة|*.dmsb|كل الملفات|*.*" };
            if (d.ShowDialog(this) == DialogResult.OK) SetFile(d.FileName);
        };
        _show.CheckedChanged += (_, _) => _secret.UseSystemPasswordChar = !_show.Checked;
        _secret.TextChanged += (_, _) => Ready();
        _go.Click += async (_, _) => await RunAsync();
        DragEnter += (_, e) => e.Effect = e.Data?.GetDataPresent(DataFormats.FileDrop) == true ? DragDropEffects.Copy : DragDropEffects.None;
        DragDrop += (_, e) => { if (e.Data?.GetData(DataFormats.FileDrop) is string[] { Length: > 0 } f) SetFile(f[0]); };
        if (initial is not null) SetFile(initial);
    }

    private void Ready() => _go.Enabled = _file.TextLength > 0 && _secret.TextLength > 0;

    private void SetFile(string path)
    {
        try
        {
            var i = BackupCrypto.ReadHeader(path).Info;
            _file.Text = path;
            _info.Text = $"تاريخ البيانات: {i.CreatedAtUtc.ToLocalTime():yyyy-MM-dd HH:mm} · {(i.HasFiles ? "كاملة بالمرفقات" : "قاعدة البيانات فقط")} · الإصدار {i.AppVersion ?? "—"}";
            _status.Text = "";
        }
        catch (Exception e) when (e is SealedBackupException or IOException or UnauthorizedAccessException)
        {
            _file.Text = "";
            _info.Text = e.Message;
        }
        Ready();
    }

    private async Task RunAsync()
    {
        using var d = new FolderBrowserDialog { Description = "أين توضع محتويات النسخة؟ (ستكون مكشوفةً بلا تشفير)", UseDescriptionForTitle = true };
        if (d.ShowDialog(this) != DialogResult.OK) return;
        var (file, secret, output) = (_file.Text, _secret.Text, d.SelectedPath);
        SetBusy(true);
        try
        {
            var progress = new Progress<(string Stage, int Percent)>(p => { _status.Text = $"{p.Stage}… {p.Percent}%"; _bar.Value = Math.Clamp(p.Percent, 0, 100); });
            var last = -1;
            var folder = await Task.Run(() => Unsealer.Run(file, secret, output, (s, p) =>
            {
                if (p == last) return;
                last = p;
                ((IProgress<(string, int)>)progress).Report((s, p));
            }));
            _status.Text = "اكتمل. المحتويات مكشوفةٌ الآن بلا تشفير — احذف المجلد بعد الفراغ منه.";
            Process.Start(new ProcessStartInfo("explorer.exe", $"\"{folder}\""));
        }
        catch (Exception e) when (e is ValidationException or SealedBackupException or IOException or UnauthorizedAccessException or InvalidDataException)
        {
            _bar.Value = 0;
            _status.Text = e.Message;
            MessageBox.Show(this, e.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning,
                MessageBoxDefaultButton.Button1, MessageBoxOptions.RtlReading | MessageBoxOptions.RightAlign);
        }
        finally { SetBusy(false); }
    }

    private void SetBusy(bool busy)
    {
        _browse.Enabled = _secret.Enabled = _show.Enabled = AllowDrop = !busy;
        if (busy) _go.Enabled = false; else Ready();
    }
}
