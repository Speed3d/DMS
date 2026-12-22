using Dms.Documents.Images;
using Dms.Documents.Models;
using Dms.Documents.Pdf;
using Dms.Documents.Reports;
using Dms.Documents.Security;
using Dms.Documents.Word;
using Dms.Infrastructure.Documents;

namespace Dms.Tests;

/// <summary>
/// عيّنةٌ ثابتة من <b>كل</b> ما يطبعه النظام — للمقارنة قبل ترقية الإطار أو مكتبة PDF وبعدها (ADR-066).
/// </summary>
/// <remarks>
/// <para>الاستعمال: <c>DMS_GOLDEN_OUT=&lt;مجلد&gt;</c> قبل الترقية ثم بعدها، ثم
/// <c>python e2e/compare-golden.py &lt;قبل&gt; &lt;بعد&gt;</c> يقارن الصفحات <b>بالبكسل</b> وأجزاء Word وExcel بالمحتوى.</para>
/// <para>🔑 <b>لماذا؟</b> اختبارات المستندات تقول «ملفٌّ صالح وعدد صفحاته كذا»، وترقيةٌ تُزيح سطراً أو تبدّل حرفاً
/// تمرّ منها كلِّها — والكتاب الرسميّ لا يحتمل ذلك.</para>
/// </remarks>
public class GoldenDocumentsTests
{
    private static BookDocument Book(string body, PrintSignatureMode mode, bool pages) => new()
    {
        CompanyName = "أرض العرين للتجارة والمقاولات", Number = "DEN-2026-00124", Date = new DateOnly(2026, 6, 28),
        Entity = "وزارة الإعمار والإسكان والبلديات", Subject = "تجهيز ومدّ شبكة مياه", Body = body,
        HeaderPhrase = "إلى", SignatoryName = "المدير", SignatoryTitle = "المدير المفوض",
        Tables = BookTablePrintMapper.Map(body), SignatureMode = mode, PageNumbers = pages, PrintEntity = true, PrintSubject = true,
    };

    [Fact]
    public void EveryDocumentKind_Renders()
    {
        var dir = Environment.GetEnvironmentVariable("DMS_GOLDEN_OUT");
        var files = new Dictionary<string, byte[]>();
        var assets = new DocumentAssets(PlaceholderImages.CreateHeader(), PlaceholderImages.CreateFooter(),
            PlaceholderImages.CreateWatermark(), QrSigner.CreateQrPng("https://dms.example/v/test"));

        const string rich = "<p class=\"ql-align-center\"><strong><span style=\"font-size: 14pt; color: #C00000\">فاتورة</span></strong></p>"
            + "<p>تحية طيبة وبعد، <em>مائل</em> <u>تحته خط</u> <s>مشطوب</s> ١٢٣ 456 DEN-7.</p><ol><li>أولاً</li><li>ثانياً</li></ol><ul><li>نقطة</li></ul>";
        const string para = "<p>نحيطكم علماً بأن شركتنا أنجزت المرحلة الأولى من أعمال تجهيز ومدّ شبكة المياه وفق المواصفات الفنية المعتمدة، راجين الموافقة.</p>";
        var invoice = T.Tag(T.Invoice(out _, out _));
        var bodies = new Dictionary<string, string>
        {
            ["plain"] = para, ["rich"] = rich, ["invoice"] = rich + invoice + para,
            ["long"] = string.Concat(Enumerable.Repeat(para, 40)) + invoice,
        };
        var gen = new PdfGenerator();
        foreach (var (name, body) in bodies)
            foreach (var mode in Enum.GetValues<PrintSignatureMode>())
            {
                var book = Book(body, mode, pages: name != "plain");
                files[$"book-{name}-{mode}.pdf"] = gen.Render(book, assets).Pdf;
                files[$"book-{name}-{mode}.docx"] = new WordExporter().Generate(book, assets);
            }

        files["receipt-ar.pdf"] = SalaryReceiptPdf.Generate(new SalaryReceiptModel(
            "أرض العرين للتجارة والمقاولات", "موظف", "مهندس", "تموز", 2026, "1,200,000", null, "2026-08-01", English: false));
        files["receipt-en.pdf"] = SalaryReceiptPdf.Generate(new SalaryReceiptModel(
            "DEN LAND", "John Smith", "Engineer", "July", 2026, "917,000", "700 USD", "2026-08-01", English: true));
        files["payroll.pdf"] = PayrollSheetPdf.Generate(new PayrollSheetModel("أرض العرين", "تموز", 2026, "مسودة", "30", "1,310",
            [.. Enumerable.Range(1, 30).Select(i => new PayrollSheetLine($"موظف {i}", "مهندس", "د.ع", "1,200,000", "—", "—", "0", "0",
                "1,200,000", "1,200,000", "لم يُصرف", null, i % 3 == 0, false))], "36,000,000"));
        files["table.pdf"] = TableReportPdf.Generate(new TableReportModel("تقرير الصادر", "أرض العرين", "2026",
            [new("الرقم"), new("الموضوع", 4), new("الجهة", 3)],
            [.. Enumerable.Range(1, 60).Select(i => (IReadOnlyList<string>)[$"DEN-{i}", "تجهيز مواد", "وزارة النقل"])], ["عدد السجلات: 60"]));
        files["financial.pdf"] = FinancialReportPdf.Generate(new FinancialReportModel("أرض العرين", "2026",
            [.. Enumerable.Range(1, 40).Select(i => new FinancialReportLine("صادر", $"DEN-{i}", "2026-06-28", "وزارة", "1,000", "1,310,000"))], "52,400,000", 40));
        files["styled.xlsx"] = ExcelExporter.CreateStyled("كشف الرواتب", ["م", "الاسم", "الصافي"],
            [new(["1", "سنان", "1,200,000"]), new(["", "الإجمالي", "1,200,000"], ExcelRowStyle.Total)]);

        Assert.All(files, f => Assert.True(f.Value.Length > 1000, f.Key));

        if (string.IsNullOrEmpty(dir)) return;
        Directory.CreateDirectory(dir);
        foreach (var (name, bytes) in files) File.WriteAllBytes(Path.Combine(dir, name), bytes);
        File.WriteAllText(Path.Combine(dir, "_runtime.txt"), System.Runtime.InteropServices.RuntimeInformation.FrameworkDescription);
    }
}
