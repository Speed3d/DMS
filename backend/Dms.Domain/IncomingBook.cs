namespace Dms.Domain;

/// <summary>
/// كيان الكتاب الوارد.
/// Hint: يتم إنشاؤه بحالة New ويُمنح رقماً داخلياً فوراً بخلاف الصادر الذي يُرقم عند الاعتماد.
/// </summary>
public class IncomingBook
{
    public int IncomingId { get; set; }
    public int CompanyId { get; set; }

    // الترقيم الرسمي الداخلي
    public string? IncomingNumber { get; set; }     // DEN-IN-2026-00015
    public int? Year { get; set; }
    public int? SerialNo { get; set; }

    // تفاصيل الكتاب الخارجي (من الجهة المرسلة)
    public string? ExternalNumber { get; set; }
    public DateTime? ExternalDate { get; set; }

    // تفاصيل الاستلام
    public DateTime ReceivedDate { get; set; }
    public TimeSpan? ReceivedTime { get; set; }
    
    public int EntityId { get; set; } // الجهة المرسلة
    public string Subject { get; set; } = string.Empty;
    public int? DocumentTypeId { get; set; }
    
    public ReceiveMethod ReceiveMethod { get; set; }
    
    // الموظف الذي استلم الكتاب (Hint: القارئ/الموظف العادي يرى فقط الكتب التي استلمها هو)
    public int ReceivedByUserId { get; set; }
    
    public IncomingStatus Status { get; set; } = IncomingStatus.New;
    
    /// <summary>
    /// الأقسام المُحال إليها الكتاب — **قد تكون أكثر من واحد في آنٍ معاً** (ADR-018).
    /// </summary>
    /// <remarks>
    /// Hint: كان الكتاب يُحال لقسم **واحد** (<c>DepartmentId</c> مفرد يحلّ محلّ <c>FolderName</c>
    /// النصّي)، فتعذّر أن يعمل قسمان عليه بالتوازي — وكان لا بدّ من انتظار أحدهما ليُعيد إحالته.
    /// صار الإسناد علاقةً متعدّدة، ولكل إسناد **ملاحظته الخاصة** لأن توجيه المالية يختلف عن
    /// توجيه المتابعة. والإحالة **تراكمية**: تُضيف أقساماً ولا تُزيح الموجود (قرار المالك) —
    /// لأن الإزاحة الضمنية تُفقد قسماً كتابَه بلا أن يقصد أحد.
    /// </remarks>
    public ICollection<IncomingAssignment> Assignments { get; set; } = new List<IncomingAssignment>();

    public string? LastAction { get; set; } // وصف نصي لآخر إجراء تم
    public string? Keywords { get; set; }
    public string? Notes { get; set; }

    // الحقول المالية
    public decimal? Amount { get; set; }
    public Currency? Currency { get; set; }
    public decimal? ExchangeRate { get; set; }
    public decimal? AmountInIqd { get; set; } // يُحسب تلقائياً

    /// <summary>الكتب الصادرة التي ردّت على هذا الوارد — **واحدٌ أو أكثر** (ADR-045).</summary>
    /// <remarks>
    /// ⚠️ **حلّ محلّ `ReplyOutgoingId` المفرد**: الوارد يُجاب بردٍّ أوّليّ («وصلنا كتابكم وقيد
    /// الدراسة») ثم نهائيّ، وعمودٌ واحد كان يُجبر على اختيار أحدهما وإخفاء الآخر.
    /// </remarks>
    public ICollection<BookReply> Replies { get; set; } = new List<BookReply>();

    /// <summary>المعاملة التي ينتمي إليها هذا الكتاب — **واحدةٌ أو لا شيء** (ADR-045).</summary>
    /// <remarks>
    /// ⚠️ **واحدةٌ لا أكثر** (قرار المالك): وضمُّه لمعاملةٍ ثانية **ينقله**. والتعدّد كان
    /// يجعل فتحَ الكتاب يعرض خيطَي قضيّتين مختلطين، ويُلبس معنى «دمج المعاملتين».
    /// </remarks>
    public int? CaseFileId { get; set; }

    // بيانات تتبع الإنشاء والتعديل
    public int CreatedByUserId { get; set; }
    public DateTime CreatedAt { get; set; }
    public DateTime? UpdatedAt { get; set; }

    // حذف ناعم
    public bool IsDeleted { get; set; }
    public int? DeletedByUserId { get; set; }
    public DateTime? DeletedAt { get; set; }

    /// <summary>
    /// معرّفات الكتب الصادرة التي كان مرتبطاً بها <b>لحظة حذفه</b> — لتعود الروابط مع استعادته (ADR-068). فارغٌ لكل كتابٍ حيّ.
    /// </summary>
    public string? DeletedReplyLinks { get; set; }

    // العلاقات (Navigation Properties)
    public Entity? Entity { get; set; }
}
