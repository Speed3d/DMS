import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../core/api_client.dart';
import '../core/case_file_providers.dart';
import '../core/incoming_providers.dart';
import '../core/outgoing_providers.dart';
import '../core/session.dart';
import '../core/task_providers.dart';
import '../core/theme.dart';
import '../models.dart';
import '../widgets/custom_card.dart';
import '../widgets/highlighted_text.dart';
import '../widgets/search_field.dart';

/// أسماء أنواع السلة — المفاتيح يعرفها الخادم (`RecycleKind`).
const kRecycleKinds = {'Outgoing': 'الصادر', 'Incoming': 'الوارد', 'Archive': 'الأرشيف', 'Task': 'المهام'};

/// 🔐 مرآةُ حارس الخادم (ADR-068): المدير فأعلى، ويملك قسماً واحداً على الأقلّ له سلة.
bool canSeeRecycleBin(bool managerOrAbove, List<String> modules) =>
    managerOrAbove && const ['Outgoing', 'Incoming', 'Archive', 'Tasks'].any(modules.contains);

/// **سلة المحذوفات** — تعرض المحذوف وتستعيده بسببٍ مسجَّل. ولا حذفَ نهائيّ فيها عمداً (ADR-068).
class RecycleBinScreen extends ConsumerStatefulWidget {
  const RecycleBinScreen({super.key});

  @override
  ConsumerState<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends ConsumerState<RecycleBinScreen> {
  String? _kind; // null ⟵ أوّل قسمٍ يملكه المستخدم (الخادم يختاره)
  final _search = TextEditingController();
  late Future<RecyclePage> _future;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<RecyclePage> _load() => ref.read(apiClientProvider).recycleBin(kind: _kind, search: _search.text);

  void _reload() => setState(() {
        _future = _load();
      });

  Future<void> _restore(RecycleItem it) async {
    final reason = await showDialog<String>(context: context, builder: (_) => RestoreDialog(item: it));
    if (reason == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final message = await ref.read(apiClientProvider).restoreDeleted(it.kind, it.id, reason);
      messenger.showSnackBar(SnackBar(
          content: Text(message), backgroundColor: AppColors.success, duration: const Duration(seconds: 8)));
      // القوائم والشارات محفوظةٌ في الذاكرة — وبلا هذا يعود الكتاب ولا يظهر في قائمته.
      invalidateOutgoing(ref);
      invalidateIncoming(ref);
      invalidateTasks(ref);
      invalidateCaseFiles(ref);
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message), backgroundColor: AppColors.danger));
    }
    if (!mounted) return;
    _busy = false;
    _reload(); // وبعد الفشل أيضاً: قد يكون غيرُه سبقه
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.sizeOf(context).width < 600;
    final muted = Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.65);

    return Padding(
      padding: EdgeInsets.all(isMobile ? 16 : 32),
      child: FutureBuilder<RecyclePage>(
        future: _future,
        builder: (context, snap) {
          final page = snap.data;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DebouncedSearchField(
                controller: _search,
                hintText: 'ابحث في المحذوف بالرقم أو الموضوع أو الجهة...',
                onChanged: (_) => _reload(),
              ),
              const SizedBox(height: 14),
              if (page != null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in page.counts)
                      ChoiceChip(
                        key: Key('bin-${c.kind}'),
                        label: Text('${kRecycleKinds[c.kind] ?? c.kind} (${c.count})'),
                        selected: page.kind == c.kind,
                        // لونٌ صريح: لونُ Material الافتراضي للمختار بنفسجيّ (ADR-041).
                        selectedColor: AppColors.action(context),
                        checkmarkColor: AppColors.onAction(context),
                        labelStyle: TextStyle(
                            color: page.kind == c.kind
                                ? AppColors.onAction(context)
                                : Theme.of(context).textTheme.bodyMedium?.color),
                        backgroundColor: Theme.of(context).cardColor,
                        onSelected: (_) {
                          _kind = c.kind;
                          _reload();
                        },
                      ),
                  ],
                ),
              const SizedBox(height: 10),
              Text('المحذوف يبقى هنا ولا يُمحى. والاستعادة تُسجَّل باسمك وبسببها.',
                  style: TextStyle(fontSize: 12.5, color: muted)),
              const SizedBox(height: 14),
              Expanded(child: _body(snap, muted)),
            ],
          );
        },
      ),
    );
  }

  Widget _body(AsyncSnapshot<RecyclePage> snap, Color? muted) {
    if (snap.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator(color: AppColors.gold));
    }
    if (snap.hasError) {
      final e = snap.error;
      return Center(
          child: Text(e is ApiException ? e.message : 'تعذّر جلب المحذوفات.',
              style: const TextStyle(color: AppColors.danger)));
    }
    final page = snap.data!;
    if (page.items.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.delete_outline_rounded, size: 56, color: muted),
          const SizedBox(height: 12),
          Text(_search.text.trim().isEmpty ? 'لا شيء محذوف في هذا القسم.' : 'لا محذوفَ يطابق بحثك.',
              style: TextStyle(fontWeight: FontWeight.w700, color: muted)),
        ]),
      );
    }
    return SearchHighlight(
      query: _search.text,
      child: ListView.separated(
        itemCount: page.items.length + 1,
        separatorBuilder: (_, _) => const SizedBox(height: 10),
        itemBuilder: (_, i) {
          if (i == page.items.length) {
            // القصُّ يُعلَن — وإلا ظُنّ أن ما لا يظهر لا وجود له.
            return page.total > page.items.length
                ? Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text('يُعرض أحدث ${page.items.length} من ${page.total} — استعمل البحث للوصول إلى الباقي.',
                        textAlign: TextAlign.center, style: TextStyle(fontSize: 12.5, color: muted)))
                : const SizedBox.shrink();
          }
          return _RecycleRow(item: page.items[i], onRestore: _busy ? null : () => _restore(page.items[i]));
        },
      ),
    );
  }
}

class _RecycleRow extends StatelessWidget {
  const _RecycleRow({required this.item, required this.onRestore});
  final RecycleItem item;
  final VoidCallback? onRestore;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodyMedium?.color?.withValues(alpha: 0.65);
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HighlightedText(item.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14, height: 1.4)),
        const SizedBox(height: 4),
        HighlightedText([item.number ?? 'بلا رقم', if (item.entityName != null) item.entityName!].join(' · '),
            style: TextStyle(fontSize: 12.5, color: muted)),
        const SizedBox(height: 4),
        Text('حذفه ${item.deletedBy} · ${DateFormat('yyyy/MM/dd HH:mm').format(item.deletedAt.toLocal())}',
            style: TextStyle(fontSize: 12, color: muted)),
        for (final n in [item.note, item.blocked])
          if (n != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Icon(Icons.info_outline_rounded, size: 15, color: AppColors.gold),
                const SizedBox(width: 6),
                Expanded(child: Text(n, style: const TextStyle(fontSize: 12, height: 1.4))),
              ]),
            ),
      ],
    );
    // 🔐 الممنوع بلا زرّ — والسببُ ظاهرٌ مكانه.
    final button = item.blocked != null
        ? null
        : OutlinedButton.icon(
            key: Key('restore-${item.kind}-${item.id}'),
            onPressed: onRestore,
            icon: const Icon(Icons.restore_rounded, size: 18),
            label: const Text('استعادة'),
            style: OutlinedButton.styleFrom(foregroundColor: AppColors.action(context)),
          );
    return CustomCard(
      child: LayoutBuilder(
        builder: (_, c) => c.maxWidth < 420
            ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                details,
                if (button != null) ...[const SizedBox(height: 10), button],
              ])
            : Row(children: [
                Expanded(child: details),
                if (button != null) ...[const SizedBox(width: 14), button],
              ]),
      ),
    );
  }
}

/// حوار الاستعادة — يعرض **ما سيتغيّر** قبل التأكيد، ولا يُفعَّل بلا سبب.
class RestoreDialog extends StatefulWidget {
  const RestoreDialog({super.key, required this.item});
  final RecycleItem item;

  @override
  State<RestoreDialog> createState() => _RestoreDialogState();
}

class _RestoreDialogState extends State<RestoreDialog> {
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final it = widget.item;
    return AlertDialog(
      title: const Text('استعادة من سلة المحذوفات'),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('«${it.title}»${it.number == null ? '' : ' — ${it.number}'}', style: const TextStyle(height: 1.5)),
            if (it.note != null)
              Container(
                margin: const EdgeInsets.only(top: 12),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: AppColors.gold.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(10)),
                child: Text(it.note!, style: const TextStyle(fontWeight: FontWeight.w600, height: 1.5)),
              ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('restore-reason'),
              controller: _reason,
              autofocus: true,
              maxLength: 300,
              minLines: 1,
              maxLines: 3,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'سبب الاستعادة (إلزاميّ)', border: OutlineInputBorder()),
            ),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
        FilledButton(
          key: const Key('restore-confirm'),
          onPressed: _reason.text.trim().length < 3 ? null : () => Navigator.pop(context, _reason.text.trim()),
          child: const Text('استعادة'),
        ),
      ],
    );
  }
}
