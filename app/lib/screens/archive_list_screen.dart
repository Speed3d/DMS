import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../core/arabic_search.dart';
import '../widgets/highlighted_text.dart';
import '../core/incoming_providers.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../models.dart';
import '../widgets/custom_card.dart';
import '../widgets/search_field.dart';
import 'archive_bulk_import_screen.dart';
import 'archive_form_screen.dart';
import 'archive_detail_screen.dart';
import 'incoming_detail_screen.dart';

/// Hint: شاشة قائمة الأرشيف - عرض المستندات بأسلوب جدول عصري وأنيق
class ArchiveListScreen extends ConsumerStatefulWidget {
  const ArchiveListScreen({super.key});
  @override
  ConsumerState<ArchiveListScreen> createState() => _ArchiveListScreenState();
}

class _ArchiveListScreenState extends ConsumerState<ArchiveListScreen> {
  late Future<List<ArchiveLensItem>> _future;
  final _search = TextEditingController();
  String? _searchIn;   // «البحث في» — null = الكل (ADR-067)

  /// فلاتر العدسة — `null` في أيٍّ منها = بلا تقييد.
  int? _year, _month, _departmentId;
  String? _source;

  bool get _hasFilters =>
      _year != null || _month != null || _departmentId != null || _source != null;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  /// Hint: تُجلب من **عدسة الأرشيف** لا من `/archive` وحدها — فالقسم يجمع مصدرين:
  /// الوارد المؤرشف (يبقى كتاباً وارداً، لا يُنقل) والأضابير الورقية القديمة.
  void _reload() {
    _future = ref.read(apiClientProvider).archiveLens(
          search: _search.text, searchIn: _searchIn, year: _year, month: _month,
          departmentId: _departmentId, source: _source,
        );
    setState(() {});
  }

  void _clearFilters() {
    _year = null; _month = null; _departmentId = null; _source = null;
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMobileScreen = MediaQuery.sizeOf(context).width < 600;

    return Scaffold(
      body: Padding(
        padding: EdgeInsets.all(isMobileScreen ? 16 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Hint: شريط الأدوات العلوي (بحث، فلترة، إضافة)
            LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final isSmall = width < 500;

                // 🔍 **يبحث وأنت تكتب** (بلاغ المالك) — والمهلة والتكرار داخل الودجة.
                final searchWidget = DebouncedSearchField(
                  controller: _search,
                  hintText: 'ابحث بالعنوان أو الرقم أو الجهة أو الملاحظات...',
                  fields: kArchiveSearchFields,
                  searchIn: _searchIn,
                  onSearchInChanged: (v) { _searchIn = v; _reload(); },
                  onChanged: (_) => _reload(),
                );

                final buttonWidget = SizedBox(
                  height: 48,
                  child: ElevatedButton.icon(
                    onPressed: () async {
                      final created = await Navigator.of(context).push<bool>(
                          MaterialPageRoute(builder: (_) => const ArchiveFormScreen()));
                      if (created == true) _reload();
                    },
                    icon: const Icon(Icons.add_rounded),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('أرشفة مستند جديد',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: isSmall ? 12.5 : 14)),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.action(context),
                      foregroundColor: AppColors.onAction(context),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      elevation: 8,
                      shadowColor: AppColors.action(context).withValues(alpha: 0.5),
                      padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 24),
                    ),
                  ),
                );

                // زرّ الاستيراد بالجملة — المدخل الوحيد لإدخال الأرشيف الورقي القديم
                // (آلاف الملفات؛ إدخالها فرادى لا يكتمل عملياً).
                final bulkWidget = SizedBox(
                  height: 48,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const ArchiveBulkImportScreen()));
                      _reload();
                    },
                    icon: const Icon(Icons.drive_folder_upload_rounded),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('استيراد دفعة',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: isSmall ? 12.5 : 14)),
                    ),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppColors.action(context),
                      side: BorderSide(color: AppColors.action(context).withValues(alpha: 0.5), width: 1.5),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 20),
                    ),
                  ),
                );

                if (isSmall) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      searchWidget,
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(child: bulkWidget),
                          const SizedBox(width: 10),
                          Expanded(child: buttonWidget),
                        ],
                      ),
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: searchWidget),
                    const SizedBox(width: 16),
                    bulkWidget,
                    const SizedBox(width: 12),
                    buttonWidget,
                  ],
                );
              }
            ),
            SizedBox(height: isMobileScreen ? 10 : 16),

            // شريط الفلاتر — الأرشيف يُقرأ بالسنة والشهر أساساً (المحور الزمني)،
            // والقسم والمصدر ثانويان. Wrap لا Row: العناصر خمسة وتلتفّ على الضيق.
            _filtersBar(theme),
            SizedBox(height: isMobileScreen ? 12 : 24),

            // Hint: عرض البيانات داخل CustomCard كجدول
            Expanded(
              child: CustomCard(
                padding: EdgeInsets.zero,
                child: SearchHighlight(query: _search.text, searchIn: _searchIn, child: FutureBuilder<List<ArchiveLensItem>>(
                  future: _future,
                  builder: (context, snap) {
                    if (snap.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator(color: AppColors.gold));
                    }
                    if (snap.hasError) {
                      return Center(child: Text('حدث خطأ أثناء تحميل البيانات: ${snap.error}', style: const TextStyle(color: AppColors.danger)));
                    }
                    final items = snap.data ?? [];
                    if (items.isEmpty) {
                      return _buildEmptyState();
                    }

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final minWidth = 900.0;
                        final needsScroll = constraints.maxWidth < minWidth;

                        Widget tableContent = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // ترويسة الجدول (Header)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                              decoration: BoxDecoration(
                                color: isDark ? AppColors.navyDeepDark : theme.colorScheme.surfaceContainerHighest,
                                border: Border(bottom: BorderSide(color: theme.dividerColor)),
                                borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                              ),
                              child: Row(
                                children: [
                                  _headerCell('الرقم والمصدر', flex: 2),
                                  _headerCell('العنوان', flex: 3),
                                  _headerCell('القسم', flex: 2),
                                  _headerCell('تاريخ الأرشفة', flex: 2),
                                  _headerCell('إجراءات', flex: 1, align: TextAlign.center),
                                ],
                              ),
                            ),
                            
                            // محتوى الجدول
                            Expanded(
                              child: ListView.separated(
                                itemCount: items.length,
                                separatorBuilder: (_, __) => Divider(height: 1, color: theme.dividerColor),
                                itemBuilder: (_, i) {
                                  final it = items[i];
                                  return InkWell(
                                    onTap: () => _open(it),
                                    hoverColor: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                      child: Row(
                                        crossAxisAlignment: CrossAxisAlignment.center,
                                        children: [
                                          // الرقم + شارة المصدر (وارد مؤرشف / أضبارة ورقية)
                                          Expanded(
                                            flex: 2,
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                HighlightedText(it.number, field: 'number', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5)),
                                                const SizedBox(height: 4),
                                                Container(
                                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: (it.isIncoming ? AppColors.success : AppColors.action(context)).withValues(alpha: 0.12),
                                                    borderRadius: BorderRadius.circular(4),
                                                  ),
                                                  child: Text(
                                                    it.isIncoming ? 'وارد مؤرشف' : 'أضبارة ورقية',
                                                    style: TextStyle(
                                                      fontSize: 11,
                                                      color: it.isIncoming ? AppColors.success : AppColors.action(context),
                                                      fontWeight: FontWeight.w700,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),

                                          // العنوان ونوع المستند
                                          Expanded(
                                            flex: 3,
                                            child: Column(
                                              crossAxisAlignment: CrossAxisAlignment.start,
                                              children: [
                                                HighlightedText(it.title, field: 'subject', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.5)),
                                                if (it.documentTypeName != null || it.entityName != null) ...[
                                                  const SizedBox(height: 4),
                                                  HighlightedText(
                                                    [it.documentTypeName, it.entityName].where((e) => e != null).join(' · '),
                                                    field: 'entity',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(fontSize: 11.5, color: theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.6)),
                                                  ),
                                                ],
                                                SearchMatchHint(it.matchHint),
                                              ],
                                            ),
                                          ),

                                          // القسم — قد يكون فارغاً أو متعدّداً (ADR-018)
                                          Expanded(
                                            flex: 2,
                                            child: Text(
                                              it.departmentNames.isEmpty ? 'بلا قسم' : it.departmentNames.join('، '),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: it.departmentNames.isEmpty ? FontWeight.normal : FontWeight.w600,
                                                color: it.departmentNames.isEmpty
                                                    ? theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.45)
                                                    : null,
                                              ),
                                            ),
                                          ),

                                          // تاريخ الأرشفة
                                          Expanded(
                                            flex: 2,
                                            child: Text(
                                              DateFormat('yyyy/MM/dd').format(it.archivedAt),
                                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                                            ),
                                          ),

                                          // إجراءات
                                          Expanded(
                                            flex: 1,
                                            child: Align(
                                              alignment: Alignment.center,
                                              child: IconButton(
                                                icon: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                                                color: theme.textTheme.bodyMedium?.color?.withValues(alpha: 0.4),
                                                onPressed: () => _open(it),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        );

                        if (needsScroll) {
                          return SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: minWidth,
                              height: constraints.maxHeight,
                              child: tableContent,
                            ),
                          );
                        }

                        return tableContent;
                      }
                    );
                  },
                )),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _headerCell(String title, {required int flex, TextAlign align = TextAlign.start}) {
    return Expanded(
      flex: flex,
      child: Text(
        title,
        textAlign: align,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF7F93B8)),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.inventory_2_rounded, size: 80, color: Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.1)),
          const SizedBox(height: 16),
          const Text('لا توجد مستندات في الأرشيف مطابقة لبحثك', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('انقر على زر "أرشفة مستند جديد" لإنشاء أول مستند لك', style: TextStyle(color: Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.5))),
        ],
      ),
    );
  }

  /// يفتح الصفّ في شاشته الصحيحة حسب مصدره.
  ///
  /// ⚠️ الكتاب المؤرشف يُفتح في **شاشة الوارد** لا في شاشة الأرشيف — لأنه لم يُنقل:
  /// مرفقاته وسجل حركته وربطه بالصادر كلها هناك. فتحُه في شاشة الأرشيف كان سيُظهر
  /// نصف الحقيقة.
  /// شريط فلاتر الأرشيف: السنة · الشهر · القسم · المصدر.
  Widget _filtersBar(ThemeData theme) {
    final thisYear = DateTime.now().year;

    Widget box(Widget child, {double width = 165}) => Container(
          width: width,
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: theme.dividerColor, width: 1.5),
          ),
          child: DropdownButtonHideUnderline(child: child),
        );

    return Wrap(
      spacing: 12,
      runSpacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        box(DropdownButton<int?>(
          value: _year,
          isExpanded: true,
          hint: const Text('السنة', style: TextStyle(fontSize: 13.5)),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('كل السنوات')),
            for (var y = thisYear; y >= thisYear - 30; y--)
              DropdownMenuItem<int?>(value: y, child: Text('$y')),
          ],
          onChanged: (v) { _year = v; _reload(); },
        )),
        box(DropdownButton<int?>(
          value: _month,
          isExpanded: true,
          hint: const Text('الشهر', style: TextStyle(fontSize: 13.5)),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('كل الأشهر')),
            for (var m = 1; m <= 12; m++)
              DropdownMenuItem<int?>(value: m, child: Text('شهر $m')),
          ],
          onChanged: (v) { _month = v; _reload(); },
        )),
        Consumer(builder: (context, ref, _) {
          final depts = ref.watch(departmentsListProvider).asData?.value ?? const <DepartmentModel>[];
          // ⚠️ الفرد الثالث من عائلة «قيمةٌ تسبق قائمتها» — نفس علاج شاشة الوارد.
          final safeDept = safeDropdownValue(_departmentId, depts.map((d) => d.departmentId));
          return box(DropdownButton<int?>(
            value: safeDept,
            isExpanded: true,
            hint: const Text('القسم', style: TextStyle(fontSize: 13.5)),
            icon: const Icon(Icons.keyboard_arrow_down_rounded),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('كل الأقسام')),
              ...depts.map((d) => DropdownMenuItem<int?>(value: d.departmentId, child: Text(d.name))),
            ],
            onChanged: (v) { _departmentId = v; _reload(); },
          ), width: 185);
        }),
        box(DropdownButton<String?>(
          value: _source,
          isExpanded: true,
          hint: const Text('المصدر', style: TextStyle(fontSize: 13.5)),
          icon: const Icon(Icons.keyboard_arrow_down_rounded),
          items: const [
            DropdownMenuItem<String?>(value: null, child: Text('الكل')),
            DropdownMenuItem<String?>(value: 'Incoming', child: Text('وارد مؤرشف')),
            DropdownMenuItem<String?>(value: 'Paper', child: Text('أضبارة ورقية')),
          ],
          onChanged: (v) { _source = v; _reload(); },
        ), width: 175),
        if (_hasFilters)
          TextButton.icon(
            onPressed: _clearFilters,
            icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
            label: const Text('مسح الفلاتر'),
          ),
      ],
    );
  }

  void _open(ArchiveLensItem it) async {
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => it.isIncoming
          ? IncomingDetailScreen(id: it.id)
          : ArchiveDetailScreen(id: it.id),
    ));
    _reload();
  }
}
