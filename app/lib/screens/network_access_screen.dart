import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../core/api_client.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../models.dart';
import '../widgets/custom_card.dart';

const kNetworkModes = {'Off': 'متوقّفة', 'Watch': 'مراقبة', 'Enforce': 'منع'};

/// القائمة البيضاء (ADR-071) — للسوبر أدمن: الوضع · العناوين · المصرّح لهم من أيّ مكان · مَن حاول من الخارج.
///
/// ⚠️ **كلُّ تغييرٍ يُحفظ فوراً ويعود من الخادم** — فما يُعرض هو النافذ، لا مسوّدةٌ ظنّها المالك محفوظة.
/// والخادم يرفض ما يُخرج حافظَه، فتبقى الشاشة على ما كان.
class NetworkAccessScreen extends ConsumerStatefulWidget {
  const NetworkAccessScreen({super.key});
  @override
  ConsumerState<NetworkAccessScreen> createState() => _NetworkAccessScreenState();
}

class _NetworkAccessScreenState extends ConsumerState<NetworkAccessScreen> {
  NetworkAccessInfo? _info;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final i = await ref.read(apiClientProvider).networkAccess();
      if (mounted) setState(() => (_info = i, _error = null));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<bool> _save({String? mode, List<NetworkEntryInfo>? entries, List<String>? users, bool? autoOffice, required String done}) async {
    final i = _info!;
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      final next = await ref.read(apiClientProvider).setNetworkAccess(
          mode: mode ?? i.mode, entries: entries ?? i.entries, remoteUsers: users ?? i.remoteUsers, autoOffice: autoOffice);
      if (mounted) setState(() => _info = next);
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(done)));
      return true;
    } on ApiException catch (e) {
      // سببُ الرفض لا ينتظر خلف رسالةٍ سابقة.
      messenger
        ..clearSnackBars()
        ..showSnackBar(
            SnackBar(content: Text(e.message), backgroundColor: AppColors.danger, duration: const Duration(seconds: 8)));
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setMode(String mode) async {
    final i = _info!;
    if (mode == i.mode) return;
    if (mode == 'Enforce') {
      final hasSuper = i.users.any((u) => u.role == 'SuperAdmin' && i.remoteUsers.contains(u.username));
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('تفعيل المنع؟'),
          content: Text(
            'يُمنع فوراً كلُّ جهازٍ عنوانه ليس في القائمة (${i.entries.length} سطر${i.autoOffice ? '، وعنوان المكتب' : ''})، '
            'إلا المصرّح لهم من أيّ مكان (${i.remoteUsers.length}).\n'
            '${i.recent.isEmpty ? '' : '\n⚠️ محاولاتٌ من خارج القائمة لم تُعالَج بعد: ${i.recent.length}.\n'}'
            '${hasSuper || i.autoOffice ? '' : '\n⚠️ لا سوبر أدمن بين المصرّح لهم من أيّ مكان: إن تغيّر عنوان إنترنت المكتب '
                'فلن تدخل حتى تشغّل أمر الإيقاف على السيرفر.\n'}'
            '\nالتحقق من ختم الكتب لا يتأثّر.',
            style: const TextStyle(height: 1.7),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('إلغاء')),
            FilledButton(
                key: const Key('confirm-enforce'),
                onPressed: () => Navigator.pop(c, true),
                child: const Text('تفعيل المنع')),
          ],
        ),
      );
      if (ok != true) return;
    }
    await _save(
        mode: mode,
        done: switch (mode) {
          'Enforce' => 'المنع يعمل الآن.',
          'Watch' => 'المراقبة تعمل — لا يُمنع أحد، ويُسجَّل مَن كان سيُمنع.',
          _ => 'أُوقفت القائمة — الدخول من أيّ مكان.',
        });
  }

  Future<void> _addEntry({String value = '', String note = ''}) async {
    final entry = await showDialog<NetworkEntryInfo>(
        context: context, builder: (_) => _EntryDialog(value: value, note: note));
    if (entry == null) return;
    await _save(entries: [..._info!.entries, entry], done: 'أُضيف ${entry.value}.');
  }

  Future<void> _addUser() async {
    final i = _info!;
    final name = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(title: const Text('مَن يدخل من أيّ مكان؟'), children: [
        for (final u in i.users)
          if (!i.remoteUsers.contains(u.username))
            SimpleDialogOption(
                onPressed: () => Navigator.pop(c, u.username), child: Text('${u.fullName} (${u.username})')),
      ]),
    );
    if (name != null) await _allowUser(name);
  }

  Future<void> _allowUser(String name) =>
      _save(users: [..._info!.remoteUsers, name], done: 'صار «$name» يدخل من أيّ مكان.');

  String _nameOf(String username) {
    for (final u in _info!.users) {
      if (u.username == username) return '${u.fullName} ($username)';
    }
    return username;
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    return Scaffold(
      appBar: AppBar(title: const Text('القائمة البيضاء للعناوين')),
      body: i == null
          ? Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : Text(_error!, style: const TextStyle(color: AppColors.danger)))
          : Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: ListView(padding: const EdgeInsets.all(16), children: [
                  _modeCard(i),
                  const SizedBox(height: 14),
                  _officeCard(i),
                  const SizedBox(height: 14),
                  if (i.lan != null) ...[_lanCard(i.lan!), const SizedBox(height: 14)],
                  _entriesCard(i),
                  const SizedBox(height: 14),
                  _usersCard(i),
                  const SizedBox(height: 14),
                  _recentCard(i),
                ]),
              ),
            ),
    );
  }

  Widget _title(String t, String sub) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(t, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w900)),
        const SizedBox(height: 4),
        Text(sub, style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.6)),
        const SizedBox(height: 12),
      ]);

  Widget _modeCard(NetworkAccessInfo i) => CustomCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _title('الوضع', 'ابدأ بـ«مراقبة» أياماً: لا يُمنع أحد، وترى أدناه مَن كان سيُمنع. ثم فعّل «منع».'),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in kNetworkModes.entries)
              ChoiceChip(
                key: Key('mode-${m.key}'),
                label: Text(m.value),
                selected: i.mode == m.key,
                onSelected: _busy ? null : (_) => _setMode(m.key),
                // لونٌ صريح: لونُ Material الافتراضي للمختار بنفسجيّ (ADR-041).
                selectedColor: AppColors.action(context),
                checkmarkColor: AppColors.onAction(context),
                labelStyle: TextStyle(
                    color: i.mode == m.key ? AppColors.onAction(context) : Theme.of(context).textTheme.bodyMedium?.color),
                backgroundColor: Theme.of(context).cardColor,
              ),
          ]),
          const SizedBox(height: 14),
          Text(
              i.suggestion == null
                  ? 'أنت على السيرفر نفسه — وهو مسموحٌ دائماً.'
                  : 'عنوان جهازك الآن: ${i.clientAddress} — ${i.clientListed ? 'في القائمة' : 'ليس في القائمة'}.',
              style: const TextStyle(fontWeight: FontWeight.w700)),
          if (i.suggestion != null && !i.clientListed) ...[
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('add-mine'),
              onPressed: _busy ? null : () => _addEntry(value: i.suggestion!, note: 'المكتب'),
              icon: const Icon(Icons.add_location_alt_outlined),
              label: const Text('إضافة عنواني الحاليّ'),
            ),
          ],
        ]),
      );

  Widget _officeCard(NetworkAccessInfo i) {
    String at(DateTime d) => DateFormat('yyyy/MM/dd HH:mm').format(d.toLocal());
    return CustomCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SwitchListTile(
          key: const Key('auto-office'),
          contentPadding: EdgeInsets.zero,
          title: const Text('السماح للمكتب بعنوانه المتغيّر', style: TextStyle(fontWeight: FontWeight.w900)),
          subtitle: const Text(
              'السيرفر داخل المكتب، فيعرف عنوان إنترنته ويحدّثه وحده خلال دقيقة من تغيّره، ويصلك إشعار. '
              'ويشمل مَن يدخل من شبكة المكتب مباشرةً.',
              style: TextStyle(height: 1.6)),
          value: i.autoOffice,
          onChanged: _busy
              ? null
              : (v) => _save(autoOffice: v, done: v ? 'المكتب مسموحٌ بعنوانه الحاليّ وما يليه.' : 'أُوقف التعرّف على عنوان المكتب.'),
        ),
        if (i.autoOffice) ...[
          const SizedBox(height: 6),
          Text('عنوان المكتب الآن: ${i.officeAddresses.join(' · ')}',
              key: const Key('office-now'), style: const TextStyle(fontWeight: FontWeight.w700)),
          if (i.officeChangedAt != null || i.officeSeenAt != null)
            Text(
                [
                  if (i.officeChangedAt != null) 'منذ ${at(i.officeChangedAt!)}',
                  if (i.officeSeenAt != null) 'آخر تأكّد ${at(i.officeSeenAt!)}',
                ].join(' · '),
                style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 6),
          Text('إن كان خطّك مشتركاً (CGNAT) فالعنوان لزبائن آخرين أيضاً — استعمل معه Cloudflare Access.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.6)),
        ],
      ]),
    );
  }

  Widget _lanCard(LanAccessInfo l) => CustomCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _title('الدخول المباشر من شبكة المكتب',
              'حاسبات المكتب تصل السيرفر بلا إنترنت، بالعنوان نفسه https://${l.host}.'),
          Text(
              l.expiresAt == null
                  ? 'الشهادة لم تصدر بعد — الدخول عبر الإنترنت يعمل كالمعتاد.'
                  : 'يعمل. الشهادة حتى ${DateFormat('yyyy/MM/dd').format(l.expiresAt!.toLocal())} وتتجدّد وحدها.',
              key: const Key('lan-state'),
              style: TextStyle(fontWeight: FontWeight.w700, color: l.expiresAt == null ? AppColors.danger : null)),
          if (l.lastError != null) ...[
            const SizedBox(height: 6),
            Text('آخر محاولة لم تنجح: ${l.lastError}', style: const TextStyle(color: AppColors.danger, height: 1.6)),
          ],
          const SizedBox(height: 8),
          Text('في الراوتر: اجعل ${l.host} يشير إلى ${l.addresses.join(' أو ')}، واحجز هذا العنوان للسيرفر.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.6)),
        ]),
      );

  Widget _entriesCard(NetworkAccessInfo i) => CustomCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _title('العناوين المسموح لها',
              'عبر الإنترنت تظهر حاسبات المكتب كلُّها بعنوان خطّها الواحد. وعناوينها الداخلية (192.168…) تظهر مع الدخول المباشر وحده.'),
          if (i.entries.isEmpty) const Text('لا عناوين بعد.'),
          for (final e in i.entries)
            _row(
              e.value,
              e.note,
              key: Key('del-${e.value}'),
              tooltip: 'إزالة',
              onDelete: () => _save(entries: [for (final x in i.entries) if (x != e) x], done: 'أُزيل ${e.value}.'),
            ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
                key: const Key('add-entry'),
                onPressed: _busy ? null : _addEntry,
                icon: const Icon(Icons.add),
                label: const Text('إضافة عنوان')),
          ),
        ]),
      );

  Widget _usersCard(NetworkAccessInfo i) => CustomCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _title('مصرّحٌ لهم من أيّ مكان', 'لمن يعمل خارج المكتب أو من هاتفه — عنوانه يتغيّر فلا يُضبط في القائمة.'),
          if (i.remoteUsers.isEmpty) const Text('لا أحد بعد.'),
          for (final u in i.remoteUsers)
            _row(
              _nameOf(u),
              null,
              key: Key('del-user-$u'),
              tooltip: 'سحب التصريح',
              onDelete: () =>
                  _save(users: [for (final x in i.remoteUsers) if (x != u) x], done: 'سُحب تصريح «$u» من خارج الشبكة.'),
            ),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
                key: const Key('add-user'),
                onPressed: _busy ? null : _addUser,
                icon: const Icon(Icons.person_add_alt_rounded),
                label: const Text('إضافة مستخدم')),
          ),
        ]),
      );

  Widget _row(String title, String? sub, {required Key key, required String tooltip, required VoidCallback onDelete}) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: sub == null ? null : Text(sub),
        trailing: IconButton(
            key: key, tooltip: tooltip, icon: const Icon(Icons.close_rounded), onPressed: _busy ? null : onDelete),
      );

  Widget _recentCard(NetworkAccessInfo i) => CustomCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _title('محاولاتٌ من خارج القائمة — آخر 14 يوماً', 'ما تسمح به يختفي من هنا.'),
          if (i.recent.isEmpty)
            Text(i.mode == 'Off' ? 'شغّل «مراقبة» لتُسجَّل المحاولات.' : 'لا محاولات من خارج القائمة.'),
          for (final a in i.recent)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Wrap(
                spacing: 12,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(a.address, style: const TextStyle(fontWeight: FontWeight.w800)),
                  Text(a.username == null ? 'دخولٌ فاشل — لم يُعرف صاحبه' : '${a.fullName ?? ''} (${a.username})'),
                  Text(
                      '${a.blocked ? 'مُنع' : 'مراقبة'} · ${DateFormat('MM/dd HH:mm').format(a.lastAt.toLocal())}'
                      '${a.days > 1 ? ' · في ${a.days} أيام' : ''}',
                      style: Theme.of(context).textTheme.bodySmall),
                  // عنوانٌ لم يُعرف صاحبه قد يكون مهاجماً — لا زرَّ يسمح له بنقرة.
                  if (a.username != null) ...[
                    TextButton(
                        onPressed: _busy ? null : () => _addEntry(value: a.address, note: a.fullName ?? ''),
                        child: const Text('اسمح لهذا العنوان')),
                    TextButton(
                        onPressed: _busy ? null : () => _allowUser(a.username!),
                        child: const Text('اسمح لصاحبه من أيّ مكان')),
                  ],
                ],
              ),
            ),
        ]),
      );
}

class _EntryDialog extends StatefulWidget {
  const _EntryDialog({required this.value, required this.note});
  final String value, note;
  @override
  State<_EntryDialog> createState() => _EntryDialogState();
}

class _EntryDialogState extends State<_EntryDialog> {
  late final _value = TextEditingController(text: widget.value);
  late final _note = TextEditingController(text: widget.note);

  @override
  void dispose() {
    _value.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('إضافة عنوان'),
        content: SizedBox(
          width: 400,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                key: const Key('entry-value'),
                controller: _value,
                autofocus: true,
                textDirection: TextDirection.ltr,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'العنوان',
                    helperText: 'مفرد 5.6.7.8 · مدى 5.6.7.10 - 5.6.7.20 · نطاق 5.6.7.0/24',
                    helperMaxLines: 2,
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _note,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'الوصف', hintText: 'خطّ المكتب', border: OutlineInputBorder()),
              ),
            ]),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
          FilledButton(
            key: const Key('entry-save'),
            onPressed: _value.text.trim().isEmpty
                ? null
                : () => Navigator.pop(context, NetworkEntryInfo(_value.text.trim(), _note.text.trim())),
            child: const Text('إضافة'),
          ),
        ],
      );
}
