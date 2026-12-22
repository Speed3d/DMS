import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../core/api_client.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../models.dart';
import '../widgets/password_field.dart';

/// أقلّ طولٍ لكلمة مرور النسخ — مرآةُ `BackupCrypto.MinPasswordLength`.
const kBackupPasswordMin = 12;

/// غلافُ شاشات التشفير — **شاشاتٌ كاملة لا حوارات**: حقولُ النصّ داخل حوارات Flutter على الويب تُسقطها
/// (قاعدة شاشة النسخ).
class _Page extends StatelessWidget {
  final String title;
  final List<Widget> children;
  const _Page({required this.title, required this.children});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title), centerTitle: true),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: ListView(padding: const EdgeInsets.all(24), shrinkWrap: true, children: children),
          ),
        ),
      );
}

Widget _error(String? e) => e == null
    ? const SizedBox.shrink()
    : Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(e, style: const TextStyle(color: AppColors.danger, height: 1.5)));

/// بطاقة تشفير النسخ (ADR-072): الحال · التفعيل · تجربة الكلمة · تغييرها · الإيقاف · ونسخة الفلاش.
class BackupEncryptionCard extends ConsumerStatefulWidget {
  /// نسخةٌ إلى الفلاش — تتابعها شاشة النسخ كأيّ عمليةٍ طويلة.
  final void Function(String root, bool full) onCopyToDrive;
  final bool busy;
  const BackupEncryptionCard({super.key, required this.onCopyToDrive, this.busy = false});

  @override
  ConsumerState<BackupEncryptionCard> createState() => _BackupEncryptionCardState();
}

class _BackupEncryptionCardState extends ConsumerState<BackupEncryptionCard> {
  BackupEncryptionInfo? _info;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final i = await ref.read(apiClientProvider).backupEncryption();
      if (mounted) setState(() => _info = i);
    } on ApiException {
      // خادمٌ أقدم أو انقطاع — تغيب البطاقة ولا تسقط الشاشة.
    }
  }

  Future<void> _open(Widget page) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));
    await _load();
  }

  Future<void> _flash() async {
    final pick = await Navigator.of(context)
        .push<({String root, bool full})>(MaterialPageRoute(builder: (_) => const FlashBackupPage()));
    if (pick != null) widget.onCopyToDrive(pick.root, pick.full);
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    if (i == null) return const SizedBox.shrink();
    final broken = i.problem != null;
    final (icon, color, text) = broken
        ? (Icons.error_rounded, AppColors.danger, i.problem!)
        : i.active
            ? (
                Icons.lock_rounded,
                AppColors.success,
                'يعمل منذ ${DateFormat('yyyy-MM-dd').format(i.keyCreatedAt!.toLocal())} — كلُّ نسخةٍ جديدة تُقفل بكلمة مرور النسخ.'
              )
            : (Icons.lock_open_rounded, AppColors.warn, 'متوقّف — مَن يصل إلى ملفّ نسخةٍ يفتح كلَّ ما فيه.');
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('تشفير النسخ ونسخة الفلاش', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: const TextStyle(height: 1.6))),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            if (!i.active)
              FilledButton.icon(
                key: const Key('encryption-setup'),
                onPressed: widget.busy ? null : () => _open(const EncryptionSetupPage()),
                icon: const Icon(Icons.enhanced_encryption_rounded, size: 18),
                label: Text(broken ? 'إعادة الإعداد' : 'تفعيل التشفير'),
              ),
            if (i.active) ...[
              FilledButton.icon(
                key: const Key('flash-copy'),
                onPressed: widget.busy ? null : _flash,
                icon: const Icon(Icons.usb_rounded, size: 18),
                label: const Text('نسخة إلى الفلاش'),
              ),
              OutlinedButton(
                key: const Key('encryption-test'),
                onPressed: () => _open(const SecretTestPage()),
                child: const Text('هل ما زلت أتذكّر الكلمة؟'),
              ),
              OutlinedButton(
                onPressed: () => _open(const BackupPasswordChangePage()),
                child: const Text('تغيير الكلمة'),
              ),
              OutlinedButton(
                onPressed: () => _open(const EncryptionSetupPage(renew: true)),
                child: const Text('ضاع الاثنان؟ مفاتيح جديدة'),
              ),
              TextButton(
                key: const Key('encryption-disable'),
                onPressed: () => _open(const EncryptionDisablePage()),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
                child: const Text('إيقاف التشفير'),
              ),
            ],
          ]),
          if (!i.active) ...[
            const SizedBox(height: 10),
            Text('نسخة الفلاش تتاح بعد التفعيل — الفلاش يضيع بسهولة، فلا تُكتب عليه نسخةٌ مكشوفة.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.6)),
          ],
        ]),
      ),
    );
  }
}

/// التفعيل بثلاث خطوات: الكلمة ⟵ رمز الاسترداد (مرّةً واحدة) ⟵ كتابةُ آخره دليلاً على حفظه.
class EncryptionSetupPage extends ConsumerStatefulWidget {
  /// مفاتيح جديدة مكان مفاتيح ضاع سرّاها.
  final bool renew;
  const EncryptionSetupPage({super.key, this.renew = false});

  @override
  ConsumerState<EncryptionSetupPage> createState() => _EncryptionSetupPageState();
}

class _EncryptionSetupPageState extends ConsumerState<EncryptionSetupPage> {
  final _account = TextEditingController(), _password = TextEditingController(), _again = TextEditingController();
  final _tail = TextEditingController();
  String? _code, _err;
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_account, _password, _again, _tail]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() op) async {
    setState(() => (_busy = true, _err = null));
    try {
      await op();
    } on ApiException catch (e) {
      _err = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  void _prepare() {
    if (_password.text.trim().length < kBackupPasswordMin) {
      setState(() => _err = 'كلمة مرور النسخ لا تقلّ عن $kBackupPasswordMin حرفاً.');
      return;
    }
    if (_password.text != _again.text) {
      setState(() => _err = 'الكلمتان غير متطابقتين.');
      return;
    }
    _run(() async => _code = await ref.read(apiClientProvider).backupEncryptionPrepare(_account.text, _password.text));
  }

  void _confirm() => _run(() async {
        await ref.read(apiClientProvider).backupEncryptionConfirm(_tail.text);
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('التشفير يعمل — كلُّ نسخةٍ بعد الآن مقفلة.')));
        Navigator.pop(context);
      });

  @override
  Widget build(BuildContext context) => _Page(
        title: widget.renew ? 'مفاتيح تشفيرٍ جديدة' : 'تفعيل تشفير النسخ',
        children: _code == null ? _first() : _second(),
      );

  List<Widget> _first() => [
        Text(
          '${widget.renew ? '⚠️ النسخ المشفّرة السابقة تبقى مقفلةً بكلمتها ورمزها القديمين. إن ضاع الاثنان فلن تُفتح أبداً — خُذ نسخةً جديدة فور الانتهاء.\n\n' : ''}'
          'اختر كلمة مرورٍ للنسخ — غير كلمة دخولك، و$kBackupPasswordMin حرفاً على الأقلّ. السيرفر لا يحفظها.\n'
          'بعدها يظهر رمز استردادٍ تكتبه على ورقة: أيُّ الاثنين يفتح النسخ.',
          style: const TextStyle(height: 1.8),
        ),
        const SizedBox(height: 20),
        PasswordField(
            key: const Key('setup-password'),
            controller: _password,
            decoration: const InputDecoration(labelText: 'كلمة مرور النسخ', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        PasswordField(
            key: const Key('setup-again'),
            controller: _again,
            decoration: const InputDecoration(labelText: 'أعِد كتابتها', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        PasswordField(
            key: const Key('setup-account'),
            controller: _account,
            onSubmitted: (_) => _prepare(),
            decoration: const InputDecoration(labelText: 'كلمة مرور حسابك (للتأكيد)', border: OutlineInputBorder())),
        _error(_err),
        const SizedBox(height: 20),
        FilledButton(
            key: const Key('setup-next'),
            onPressed: _busy ? null : _prepare,
            child: Text(_busy ? 'جارٍ صنع المفاتيح…' : 'التالي')),
      ];

  List<Widget> _second() => [
        const Text('رمز الاسترداد — يظهر الآن مرّةً واحدة',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900)),
        const SizedBox(height: 8),
        const Text(
            'اكتبه على ورقتين واحفظهما في مكانين مختلفين خارج السيرفر.\n'
            '🔴 إن ضاعت كلمة المرور وضاع الرمز ضاعت النسخ المشفّرة نهائياً — لا يفتحها أحد.',
            style: TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
              border: Border.all(color: AppColors.gold, width: 2), borderRadius: BorderRadius.circular(12)),
          // سطران بأربع مجموعات: يُنسخ باليد بلا ضياع موضع.
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Column(children: [
              for (final half in [_code!.substring(0, 19), _code!.substring(20)])
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SelectableText(half,
                      style: const TextStyle(
                          fontFamily: 'monospace', fontFamilyFallback: ['Cairo'], fontSize: 24, fontWeight: FontWeight.w800, letterSpacing: 2, height: 1.7)),
                ),
            ]),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
              onPressed: () => Clipboard.setData(ClipboardData(text: _code!)),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('نسخ')),
        ),
        const SizedBox(height: 12),
        const Text('للتأكّد من أنك حفظته، اكتب آخر ثمانية أحرفٍ منه من الورقة:'),
        const SizedBox(height: 8),
        TextField(
          key: const Key('setup-tail'),
          controller: _tail,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _confirm(),
          decoration: const InputDecoration(hintText: 'XXXX-XXXX', border: OutlineInputBorder()),
        ),
        _error(_err),
        const SizedBox(height: 20),
        FilledButton(
            key: const Key('setup-confirm'),
            onPressed: _busy || _tail.text.trim().length < 8 ? null : _confirm,
            child: const Text('حفظتُه — ابدأ التشفير')),
      ];
}

/// يطلب سرَّ نسخةٍ مشفّرة ويعيده — للاستعادة وللرفع.
class BackupSecretPage extends StatefulWidget {
  final String fileName;
  final String? error;
  const BackupSecretPage({super.key, required this.fileName, this.error});

  @override
  State<BackupSecretPage> createState() => _BackupSecretPageState();
}

class _BackupSecretPageState extends State<BackupSecretPage> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _done() => _c.text.trim().isEmpty ? null : Navigator.pop(context, _c.text);

  @override
  Widget build(BuildContext context) => _Page(title: 'نسخةٌ مشفّرة', children: [
        Text('«${widget.fileName}» مقفلة. اكتب كلمة مرور النسخ التي كانت يوم أُخذت، أو رمز الاسترداد.',
            style: const TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        PasswordField(
            key: const Key('backup-secret'),
            controller: _c,
            autofocus: true,
            onSubmitted: (_) => _done(),
            decoration: const InputDecoration(labelText: 'الكلمة أو الرمز', border: OutlineInputBorder())),
        _error(widget.error),
        const SizedBox(height: 20),
        FilledButton(key: const Key('backup-secret-ok'), onPressed: _done, child: const Text('متابعة')),
        const SizedBox(height: 6),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
      ]);
}

/// «هل ما زلت أتذكّر؟» — يُجرَّب اليوم لا يوم الكارثة.
class SecretTestPage extends ConsumerStatefulWidget {
  const SecretTestPage({super.key});
  @override
  ConsumerState<SecretTestPage> createState() => _SecretTestPageState();
}

class _SecretTestPageState extends ConsumerState<SecretTestPage> {
  final _c = TextEditingController();
  String? _ok, _err;
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _test() async {
    setState(() => (_busy = true, _ok = null, _err = null));
    try {
      final kind = await ref.read(apiClientProvider).backupEncryptionTest(_c.text);
      _ok = kind == 'recovery' ? '✅ هذا رمز الاسترداد الصحيح.' : '✅ هذه كلمة مرور النسخ الصحيحة.';
    } on ApiException catch (e) {
      _err = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => _Page(title: 'تجربة كلمة مرور النسخ', children: [
        const Text('جرّب الكلمة أو الرمز المكتوب على الورقة — بلا أيّ أثرٍ على النسخ. يُستحسن مرّةً كلَّ شهر.',
            style: TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        PasswordField(
            key: const Key('test-secret'),
            controller: _c,
            autofocus: true,
            onSubmitted: (_) => _test(),
            decoration: const InputDecoration(labelText: 'الكلمة أو الرمز', border: OutlineInputBorder())),
        if (_ok != null)
          Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_ok!, style: const TextStyle(fontWeight: FontWeight.w800))),
        _error(_err),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _test, child: const Text('تجربة')),
      ]);
}

class BackupPasswordChangePage extends ConsumerStatefulWidget {
  const BackupPasswordChangePage({super.key});
  @override
  ConsumerState<BackupPasswordChangePage> createState() => _BackupPasswordChangePageState();
}

class _BackupPasswordChangePageState extends ConsumerState<BackupPasswordChangePage> {
  final _current = TextEditingController(), _next = TextEditingController(), _again = TextEditingController();
  String? _err;
  bool _busy = false;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _again.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_next.text != _again.text) {
      setState(() => _err = 'الكلمتان غير متطابقتين.');
      return;
    }
    setState(() => (_busy = true, _err = null));
    try {
      await ref.read(apiClientProvider).backupEncryptionChangePassword(_current.text, _next.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('تغيّرت كلمة مرور النسخ.')));
      Navigator.pop(context);
      return;
    } on ApiException catch (e) {
      _err = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => _Page(title: 'تغيير كلمة مرور النسخ', children: [
        const Text(
            'الكلمة الجديدة للنسخ القادمة وحدها. النسخ السابقة تبقى بكلمتها القديمة — ورمز الاسترداد يفتح الجميع كما كان.',
            style: TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        PasswordField(
            controller: _current,
            decoration:
                const InputDecoration(labelText: 'الكلمة الحالية أو رمز الاسترداد', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        PasswordField(
            controller: _next,
            decoration: const InputDecoration(labelText: 'الكلمة الجديدة', border: OutlineInputBorder())),
        const SizedBox(height: 12),
        PasswordField(
            controller: _again,
            onSubmitted: (_) => _save(),
            decoration: const InputDecoration(labelText: 'أعِد كتابتها', border: OutlineInputBorder())),
        _error(_err),
        const SizedBox(height: 20),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('تغيير')),
      ]);
}

class EncryptionDisablePage extends ConsumerStatefulWidget {
  const EncryptionDisablePage({super.key});
  @override
  ConsumerState<EncryptionDisablePage> createState() => _EncryptionDisablePageState();
}

class _EncryptionDisablePageState extends ConsumerState<EncryptionDisablePage> {
  final _account = TextEditingController();
  String? _err;
  bool _busy = false;

  @override
  void dispose() {
    _account.dispose();
    super.dispose();
  }

  Future<void> _disable() async {
    setState(() => (_busy = true, _err = null));
    try {
      await ref.read(apiClientProvider).backupEncryptionDisable(_account.text);
      if (mounted) Navigator.pop(context);
      return;
    } on ApiException catch (e) {
      _err = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => _Page(title: 'إيقاف تشفير النسخ', children: [
        const Text(
            '⚠️ النسخ القادمة تُكتب مكشوفة، وتتوقّف نسخة الفلاش.\n'
            'والنسخ المشفّرة السابقة تبقى مقفلةً بكلمتها ورمزها — لا ترمِ الورقة.',
            style: TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        PasswordField(
            key: const Key('disable-account'),
            controller: _account,
            decoration: const InputDecoration(labelText: 'كلمة مرور حسابك (للتأكيد)', border: OutlineInputBorder())),
        _error(_err),
        const SizedBox(height: 20),
        FilledButton(
            key: const Key('disable-ok'),
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger, foregroundColor: Colors.white),
            onPressed: _busy ? null : _disable,
            child: const Text('إيقاف التشفير')),
      ]);
}

/// اختيار القرص الموصول **بالسيرفر** ونوع النسخة.
class FlashBackupPage extends ConsumerStatefulWidget {
  const FlashBackupPage({super.key});
  @override
  ConsumerState<FlashBackupPage> createState() => _FlashBackupPageState();
}

class _FlashBackupPageState extends ConsumerState<FlashBackupPage> {
  List<BackupDriveInfo>? _drives;
  String? _root, _err;
  bool _full = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => (_drives = null, _err = null));
    try {
      _drives = await ref.read(apiClientProvider).backupDrives();
      if (!_drives!.any((d) => d.root == _root)) _root = _drives!.length == 1 ? _drives!.first.root : null;
    } on ApiException catch (e) {
      _drives = const [];
      _err = e.message;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => _Page(title: 'نسخة إلى الفلاش', children: [
        const Text(
            'وصّل الفلاش بالسيرفر نفسه لا بحاسبتك. (من حاسبتك: نزّل النسخة من القائمة.)\n'
            'تُؤخذ نسخةٌ جديدة مشفّرة، ثم تُقرأ من الفلاش للتأكّد من سلامتها.',
            style: TextStyle(height: 1.8)),
        const SizedBox(height: 16),
        if (_drives == null) const Center(child: CircularProgressIndicator()),
        if (_drives?.isEmpty == true && _err == null)
          const Text('لا قرصَ موصولاً بالسيرفر.', style: TextStyle(fontWeight: FontWeight.w700)),
        RadioGroup<String>(
          groupValue: _root,
          onChanged: (v) => setState(() => _root = v),
          child: Column(children: [
            for (final d in _drives ?? const <BackupDriveInfo>[])
              Card(
                child: RadioListTile<String>(
                  key: Key('drive-${d.root}'),
                  value: d.root,
                  title: Text('${d.removable ? 'فلاش' : 'قرصٌ ثانٍ أو خارجيّ'} ${d.label.isEmpty ? '' : '«${d.label}» '}(${d.root})'),
                  subtitle: Text(
                    'المتاح ${backupSize(d.freeBytes)} من ${backupSize(d.totalBytes)}\n'
                    '${d.lastBackupAt == null ? 'لا نسخ عليه بعد' : 'آخر نسخة: ${DateFormat('yyyy-MM-dd HH:mm').format(d.lastBackupAt!.toLocal())} (${d.lastIsFull == true ? 'كاملة' : 'قاعدة فقط'}) — عددها ${d.backups}'}',
                    style: const TextStyle(height: 1.6),
                  ),
                ),
              ),
          ]),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          key: const Key('flash-full'),
          value: _full,
          onChanged: (v) => setState(() => _full = v),
          title: const Text('مع المرفقات والأرشيف'),
          subtitle: const Text('بدونها: قاعدة البيانات فقط — أسرع وأصغر.'),
        ),
        _error(_err),
        const SizedBox(height: 16),
        FilledButton.icon(
            key: const Key('flash-start'),
            onPressed: _root == null ? null : () => Navigator.pop(context, (root: _root!, full: _full)),
            icon: const Icon(Icons.usb_rounded),
            label: const Text('ابدأ النسخ')),
        TextButton.icon(onPressed: _load, icon: const Icon(Icons.refresh, size: 18), label: const Text('تحديث القائمة')),
      ]);
}
