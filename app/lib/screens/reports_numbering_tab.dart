import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../core/api_client.dart';
import '../core/downloader.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../models.dart';
import 'reports_screen.dart';

/// تبويب **الترقيم** — كلُّ رقمٍ وتفسيرُه (ADR-070): «أين الكتاب رقم 47؟».
class NumberingReportTab extends ConsumerStatefulWidget {
  const NumberingReportTab({super.key});
  @override
  ConsumerState<NumberingReportTab> createState() => _NumberingReportState();
}

class _NumberingReportState extends ConsumerState<NumberingReportTab> {
  late String _kind;
  int? _year; // null ⟵ سنة الخادم (بغداد)
  String _show = 'Attention';
  NumberingReport? _report;
  bool _busy = false;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _kind = ref.read(sessionProvider).numberingKinds.first;
    _run();
  }

  Future<void> _run() async {
    final mine = ++_request;
    setState(() {
      _busy = true;
      _error = null;
    });
    NumberingReport? report;
    String? error;
    try {
      report = await ref.read(apiClientProvider).numberingReport(kind: _kind, year: _year, show: _show);
    } on ApiException catch (e) {
      error = e.message;
    }
    // نقرتان سريعتان: الردُّ الأقدم لا يكتب فوق الأحدث.
    if (!mounted || mine != _request) return;
    setState(() {
      _busy = false;
      _report = report;
      _error = error;
    });
  }

  void _pick(VoidCallback change) {
    change();
    _run();
  }

  Future<void> _export(String format) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = await ref.read(apiClientProvider).numberingFile(format, kind: _kind, year: _year, show: _show);
      await downloadBytes(
          bytes, reportFileName('numbering-${_kind.toLowerCase()}-${_report!.year}', format), reportMime(format));
    } on ApiException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message), backgroundColor: AppColors.danger));
    }
  }

  @override
  Widget build(BuildContext context) {
    final kinds = ref.watch(sessionProvider).numberingKinds;
    final r = _report;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 12, runSpacing: 12, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final k in kinds)
            _chip('kind-$k', k == 'Outgoing' ? 'الصادر' : 'الوارد', _kind == k, () {
              _kind = k;
              if (k == 'Incoming' && _show == 'Manual') _show = 'Attention'; // لا ترقيمَ يدويّاً في الوارد
            }),
          SizedBox(
            width: 130,
            child: DropdownButtonFormField<int>(
              key: ValueKey('year-${r?.year}-${r?.years.length}'),
              initialValue: r?.year,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'السنة', isDense: true),
              items: [for (final y in r?.years ?? const <int>[]) DropdownMenuItem(value: y, child: Text('$y'))],
              onChanged: (v) => _pick(() => _year = v),
            ),
          ),
          if (r != null) ExportButtons(onExport: _export),
        ]),
        const SizedBox(height: 12),
        if (r != null) ...[
          Text(
              r.used == 0
                  ? 'لا كتب مرقّمة في سنة ${r.year}.'
                  : 'أوّل رقم: ${r.first} · آخر رقم: ${r.last} · المستعمل: ${fmtNum(r.used)}',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            _chip('show-Attention', 'ما يحتاج تفسيراً', _show == 'Attention', () => _show = 'Attention'),
            _chip('show-Gaps', 'فجوات (${fmtNum(r.gaps)})', _show == 'Gaps', () => _show = 'Gaps'),
            _chip('show-Deleted', 'محذوف (${fmtNum(r.deleted)})', _show == 'Deleted', () => _show = 'Deleted'),
            _chip('show-Reused', 'معاد استعماله (${fmtNum(r.reused)})', _show == 'Reused', () => _show = 'Reused'),
            if (_kind == 'Outgoing')
              _chip('show-Manual', 'يدوي (${fmtNum(r.manual)})', _show == 'Manual', () => _show = 'Manual'),
            _chip('show-All', 'كل الأرقام', _show == 'All', () => _show = 'All'),
          ]),
          const SizedBox(height: 12),
        ],
        if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.danger)),
        Expanded(child: _busy ? const Center(child: CircularProgressIndicator()) : _results(r)),
      ]),
    );
  }

  Widget _chip(String key, String label, bool selected, VoidCallback change) => ChoiceChip(
        key: Key(key),
        label: Text(label),
        selected: selected,
        onSelected: (_) => _pick(change),
        // لونٌ صريح: لونُ Material الافتراضي للمختار بنفسجيّ (ADR-041).
        selectedColor: AppColors.action(context),
        checkmarkColor: AppColors.onAction(context),
        labelStyle:
            TextStyle(color: selected ? AppColors.onAction(context) : Theme.of(context).textTheme.bodyMedium?.color),
        backgroundColor: Theme.of(context).cardColor,
      );

  Widget _results(NumberingReport? r) {
    if (r == null) return const SizedBox.shrink();
    if (r.rows.isEmpty) {
      return Center(
          child: Text(
              r.used == 0
                  ? 'لا شيء يُعرض لهذه السنة.'
                  : _show == 'Attention'
                      ? 'الترقيم متّصل — كلُّ رقمٍ له كتاب.'
                      : 'لا أرقام من هذا النوع.',
              style: const TextStyle(fontWeight: FontWeight.w700)));
    }
    return Column(children: [
      Expanded(
        child: ReportTable(
          minWidth: 1100,
          columns: const ['الرقم', 'الحالة', 'الموضوع', 'ملاحظة', 'مَن ومتى', 'الجهة', 'التاريخ'],
          rows: [
            for (final x in r.rows)
              [
                x.number,
                x.status,
                x.title ?? '—',
                x.note ?? '', // قبل البقيّة: هو التفسير، وآخرُ الأعمدة يقع خارج الشاشة الضيّقة
                [x.who, if (x.at != null) DateFormat('yyyy-MM-dd HH:mm').format(x.at!.toLocal())]
                    .whereType<String>()
                    .join(' · '),
                x.entityName ?? '—',
                x.date == null ? '—' : DateFormat('yyyy-MM-dd').format(x.date!),
              ],
          ],
        ),
      ),
      if (r.total > r.rows.length)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('يُعرض أوّل ${fmtNum(r.rows.length)} من ${fmtNum(r.total)} — وملفّا PDF وExcel فيهما الكلّ.')),
    ]);
  }
}
