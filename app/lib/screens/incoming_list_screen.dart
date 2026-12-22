import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../core/arabic_search.dart';
import '../widgets/highlighted_text.dart';
import '../core/theme.dart';
import '../core/incoming_providers.dart';
import '../models.dart';
import '../widgets/custom_card.dart';
import '../widgets/search_field.dart';
import '../widgets/status_pill.dart';
import '../widgets/task_badges.dart';
import 'incoming_form_screen.dart';
import 'incoming_detail_screen.dart';
import 'case_files_screen.dart';

/// Hint: شاشة عرض قائمة الكتب الواردة
class IncomingListScreen extends ConsumerWidget {
  const IncomingListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isMobileScreen = MediaQuery.sizeOf(context).width < 600;
    
    final asyncList = ref.watch(incomingListProvider);

    return Scaffold(
      body: Padding(
        padding: EdgeInsets.all(isMobileScreen ? 16 : 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // شريط الأدوات العلوي
            LayoutBuilder(builder: (context, constraints) {
              final width = constraints.maxWidth;
              final isSmall = width < 500;
              final isMedium = width < 800;

              // 🔍 **يبحث وأنت تكتب** (بلاغ المالك) — والمهلة والتكرار داخل الودجة.
              final searchWidget = DebouncedSearchField(
                hintText: 'ابحث بالرقم أو الموضوع أو الجهة أو الملاحظات...',
                initialText: ref.read(incomingSearchQueryProvider),
                fields: kIncomingSearchFields,
                searchIn: ref.watch(incomingSearchInProvider),
                onSearchInChanged: (v) => ref.read(incomingSearchInProvider.notifier).state = v,
                onChanged: (val) =>
                    ref.read(incomingSearchQueryProvider.notifier).state = val,
              );

              final filterWidget = Container(
                height: 48,
                padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.dividerColor, width: 1.5),
                ),
                child: DropdownButtonHideUnderline(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final status = ref.watch(incomingStatusFilterProvider);
                      return DropdownButton<String?>(
                        value: status,
                        isExpanded: true,
                        hint: const Text('حالة الكتاب', style: TextStyle(fontSize: 14)),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        // Hint: تُبنى من الثوابت المشتركة لتشمل كل الحالات دائماً (بما فيها «مغلق»)
                        items: [
                          const DropdownMenuItem<String?>(value: null, child: Text('جميع الحالات')),
                          ...kIncomingStatuses.entries.map(
                              (e) => DropdownMenuItem<String?>(value: e.key, child: Text(e.value))),
                        ],
                        onChanged: (v) {
                          ref.read(incomingStatusFilterProvider.notifier).state = v;
                        },
                      );
                    },
                  ),
                ),
              );

              // فلتر القسم — يعرض الأقسام المحال إليها، ليتابع المدير عمل كل قسم.
              final deptFilterWidget = Container(
                height: 48,
                padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.dividerColor, width: 1.5),
                ),
                child: DropdownButtonHideUnderline(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final deptsAsync = ref.watch(departmentsListProvider);
                      final selected = ref.watch(incomingDepartmentFilterProvider);
                      final depts = deptsAsync.asData?.value ?? const <DepartmentModel>[];
                      // ⚠️ القيمة قد تسبق قائمتها (تحميلٌ غير متزامن) أو يُحذف قسمُها.
                      final safe = safeDropdownValue(selected, depts.map((d) => d.departmentId));
                      return DropdownButton<int?>(
                        value: safe,
                        isExpanded: true,
                        hint: const Text('القسم', style: TextStyle(fontSize: 14)),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        items: [
                          const DropdownMenuItem<int?>(value: null, child: Text('كل الأقسام')),
                          ...depts.map((d) => DropdownMenuItem<int?>(value: d.departmentId, child: Text(d.name))),
                        ],
                        onChanged: (v) => ref.read(incomingDepartmentFilterProvider.notifier).state = v,
                      );
                    },
                  ),
                ),
              );

              // فلتر نوع المستند — كان المزوّد والـAPI موصولين بالكامل **بلا عنصر تحكّم**،
              // فتعذّر البحث بالنوع رغم أن كل ما تحته جاهز.
              final typeFilterWidget = Container(
                height: 48,
                padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: theme.dividerColor, width: 1.5),
                ),
                child: DropdownButtonHideUnderline(
                  child: Consumer(
                    builder: (context, ref, _) {
                      final typesAsync = ref.watch(documentTypesListProvider);
                      final selected = ref.watch(incomingDocTypeFilterProvider);
                      final types = typesAsync.asData?.value ?? const <DocumentTypeModel>[];
                      // 🔴 هنا وقع بلاغ المالك: القيمة 7 والقائمة فارغة بعدُ.
                      final safe = safeDropdownValue(selected, types.map((t) => t.documentTypeId));
                      return DropdownButton<int?>(
                        value: safe,
                        isExpanded: true,
                        hint: const Text('نوع المستند', style: TextStyle(fontSize: 14)),
                        icon: const Icon(Icons.keyboard_arrow_down_rounded),
                        items: [
                          const DropdownMenuItem<int?>(value: null, child: Text('كل الأنواع')),
                          ...types.map((t) => DropdownMenuItem<int?>(value: t.documentTypeId, child: Text(t.name))),
                        ],
                        onChanged: (v) => ref.read(incomingDocTypeFilterProvider.notifier).state = v,
                      );
                    },
                  ),
                ),
              );

              final buttonWidget = SizedBox(
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: () async {
                    final created = await Navigator.of(context).push<bool>(
                        MaterialPageRoute(builder: (_) => const IncomingFormScreen()));
                    if (created == true) {
                      invalidateIncoming(ref);
                    }
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('تسجيل وارد جديد',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: isSmall ? 13 : 14)),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.gold,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    elevation: 8,
                    shadowColor: AppColors.gold.withValues(alpha: 0.5),
                    padding: EdgeInsets.symmetric(horizontal: isSmall ? 12 : 24),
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
                        Expanded(child: filterWidget),
                        const SizedBox(width: 10),
                        Expanded(child: deptFilterWidget),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(child: typeFilterWidget),
                        const SizedBox(width: 10),
                        Expanded(child: buttonWidget),
                      ],
                    ),
                  ],
                );
              } else if (isMedium) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    searchWidget,
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Expanded(child: filterWidget),
                        const SizedBox(width: 16),
                        Expanded(child: deptFilterWidget),
                        const SizedBox(width: 16),
                        Expanded(child: typeFilterWidget),
                      ],
                    ),
                    const SizedBox(height: 16),
                    buttonWidget,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(flex: 3, child: searchWidget),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: filterWidget),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: deptFilterWidget),
                  const SizedBox(width: 16),
                  Expanded(flex: 2, child: typeFilterWidget),
                  const SizedBox(width: 16),
                  buttonWidget,
                ],
              );
            }),
            SizedBox(height: isMobileScreen ? 16 : 32),

            // محتوى الجدول
            Expanded(
              child: CustomCard(
                padding: EdgeInsets.zero,
                child: SearchHighlight(
                  query: ref.watch(incomingSearchQueryProvider),
                  searchIn: ref.watch(incomingSearchInProvider),
                  child: asyncList.when(
                  loading: () => const Center(child: CircularProgressIndicator(color: AppColors.gold)),
                  error: (err, _) => Center(
                      child: Text('حدث خطأ أثناء تحميل البيانات: $err',
                          style: const TextStyle(color: AppColors.danger))),
                  data: (items) {
                    if (items.isEmpty) return _buildEmptyState(context);

                    return LayoutBuilder(builder: (context, constraints) {
                      final minWidth = 900.0;
                      final needsScroll = constraints.maxWidth < minWidth;

                      Widget tableContent = Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // الترويسة
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.navyDeepDark
                                  : theme.colorScheme.surfaceContainerHighest,
                              border: Border(bottom: BorderSide(color: theme.dividerColor)),
                              borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
                            ),
                            child: Row(
                              children: [
                                _headerCell('رقم وتاريخ الوارد', flex: 2),
                                _headerCell('جهة الإصدار', flex: 2),
                                _headerCell('الموضوع', flex: 3),
                                _headerCell('القسم المحال إليه', flex: 2),
                                _headerCell('الحالة', flex: 1),
                                _headerCell('إجراءات', flex: 1, align: TextAlign.center),
                              ],
                            ),
                          ),
                          // القائمة
                          Expanded(
                            child: ListView.separated(
                              itemCount: items.length,
                              separatorBuilder: (_, __) =>
                                  Divider(height: 1, color: theme.dividerColor),
                              itemBuilder: (_, i) {
                                final it = items[i];
                                return InkWell(
                                  onTap: () async {
                                    await Navigator.of(context).push(MaterialPageRoute(
                                        builder: (_) => IncomingDetailScreen(id: it.incomingId)));
                                    invalidateIncoming(ref);
                                  },
                                  hoverColor: theme.colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.5),
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      children: [
                                        // الرقم والتاريخ
                                        Expanded(
                                          flex: 2,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              HighlightedText(it.incomingNumber ?? 'بلا رقم',
                                                  field: 'number',
                                                  style: const TextStyle(
                                                      fontWeight: FontWeight.bold, fontSize: 13.5)),
                                              const SizedBox(height: 4),
                                              Text(DateFormat('yyyy/MM/dd').format(it.receivedDate),
                                                  style: TextStyle(
                                                      color: theme.textTheme.bodyMedium?.color
                                                          ?.withValues(alpha: 0.6),
                                                      fontSize: 12)),
                                            ],
                                          ),
                                        ),

                                        // الجهة المرسلة
                                        Expanded(
                                          flex: 2,
                                          child: Row(
                                            children: [
                                              Container(
                                                padding: const EdgeInsets.all(6),
                                                decoration: BoxDecoration(
                                                    color:
                                                        AppColors.gold.withValues(alpha: 0.15),
                                                    borderRadius: BorderRadius.circular(6)),
                                                child: const Icon(Icons.business_rounded,
                                                    size: 16, color: AppColors.gold),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                  child: HighlightedText(it.entityName,
                                                      field: 'entity',
                                                      style: const TextStyle(
                                                          fontSize: 13,
                                                          fontWeight: FontWeight.w600),
                                                      maxLines: 1,
                                                      overflow: TextOverflow.ellipsis)),
                                            ],
                                          ),
                                        ),

                                        // الموضوع
                                        Expanded(
                                          flex: 3,
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              HighlightedText(it.subject,
                                                  field: 'subject',
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                  style: const TextStyle(fontSize: 13, height: 1.5)),
                                              SearchMatchHint(it.matchHint),
                                            ],
                                          ),
                                        ),

                                        // الأقسام المحال إليها — قد تكون أكثر من واحد (ADR-018)
                                        Expanded(
                                          flex: 2,
                                          child: Text(
                                            it.departmentNames.isEmpty
                                                ? 'غير محال'
                                                : it.departmentNames.join('، '),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                                fontWeight: FontWeight.w600,
                                                fontSize: 13,
                                                color: it.departmentNames.isEmpty
                                                    ? Colors.grey
                                                    : theme.textTheme.bodyMedium?.color),
                                          ),
                                        ),

                                        // الحالة
                                        Expanded(
                                          flex: 1,
                                          child: Row(
                                            mainAxisAlignment: MainAxisAlignment.end,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              // ⚠️ **الشارة قبل الحالة ومقاسُها صغير**:
                                              //    الخلية `flex: 1` ضيّقة، و`MainAxisSize.min`
                                              //    يمنع الفيض حين تغيب الشارة.
                                              CaseFileBadge(
                                                caseFileId: it.caseFileId,
                                                onTap: it.caseFileId == null
                                                    ? null
                                                    : () => Navigator.of(context).push(
                                                        MaterialPageRoute(
                                                            builder: (_) => CaseFileDetailScreen(
                                                                id: it.caseFileId!))),
                                              ),
                                              if (it.caseFileId != null) const SizedBox(width: 6),
                                              Flexible(child: StatusPill(status: it.status)),
                                            ],
                                          ),
                                        ),

                                        // الإجراءات
                                        Expanded(
                                          flex: 1,
                                          child: Align(
                                            alignment: Alignment.center,
                                            child: IconButton(
                                              icon: const Icon(Icons.arrow_forward_ios_rounded,
                                                  size: 16),
                                              color: theme.textTheme.bodyMedium?.color
                                                  ?.withValues(alpha: 0.4),
                                              onPressed: () async {
                                                await Navigator.of(context).push(
                                                    MaterialPageRoute(
                                                        builder: (_) => IncomingDetailScreen(
                                                            id: it.incomingId)));
                                                invalidateIncoming(ref);
                                              },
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
                    });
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
        style: const TextStyle(
            fontSize: 12, fontWeight: FontWeight.bold, color: Color(0xFF7F93B8)),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.inbox_rounded,
              size: 80,
              color: Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.1)),
          const SizedBox(height: 16),
          const Text('لا توجد كتب واردة مطابقة لبحثك',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('انقر على زر "تسجيل وارد جديد" لإضافة كتاب',
              style: TextStyle(
                  color: Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.5))),
        ],
      ),
    );
  }
}
