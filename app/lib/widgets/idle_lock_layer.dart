import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/idle_input.dart';
import '../core/idle_lock.dart';
import '../core/session.dart';
import '../core/system_status.dart';
import '../core/theme.dart';
import 'custom_card.dart';
import 'password_field.dart';

/// يلتقط كلَّ نشاطٍ في التطبيق — فوق الملّاح فيشمل الحوارات (ADR-069).
class IdleActivityListener extends ConsumerStatefulWidget {
  final Widget child;
  const IdleActivityListener({super.key, required this.child});

  @override
  ConsumerState<IdleActivityListener> createState() => _IdleActivityListenerState();
}

class _IdleActivityListenerState extends ConsumerState<IdleActivityListener> {
  late final void Function() _stopInput;

  void _active() => ref.read(idleLockProvider.notifier).activity();

  bool _onKey(KeyEvent _) {
    _active();
    return false; // نسمع ولا نستهلك
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _stopInput = listenBrowserInput(_active);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _stopInput();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _active(),
        onPointerMove: (_) => _active(),
        onPointerSignal: (_) => _active(),
        // المتصفّح قد يرسل حركةً والفأرةُ ساكنة.
        onPointerHover: (e) => e.delta == Offset.zero ? null : _active(),
        child: widget.child,
      );
}

/// التنبيه قبل القفل بدقيقة — أيُّ حركةٍ تُخفيه.
class IdleWarning extends StatelessWidget {
  final int seconds;
  const IdleWarning({super.key, required this.seconds});

  @override
  Widget build(BuildContext context) => Center(
        child: Material(
          color: AppColors.action(context),
          elevation: 6,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.lock_clock_rounded, color: AppColors.onAction(context), size: 20),
              const SizedBox(width: 10),
              Flexible(
                child: Text('ستُقفل الشاشة بعد $seconds ثانية — حرّك الفأرة أو المس الشاشة للبقاء.',
                    style: TextStyle(color: AppColors.onAction(context), fontWeight: FontWeight.w700, height: 1.5)),
              ),
            ]),
          ),
        ),
      );
}

/// شاشة القفل — **فوق النموذج المفتوح لا بدله**، وصمّاء لا يُرى ما تحتها.
class IdleLockScreen extends ConsumerStatefulWidget {
  const IdleLockScreen({super.key});

  @override
  ConsumerState<IdleLockScreen> createState() => _IdleLockScreenState();
}

class _IdleLockScreenState extends ConsumerState<IdleLockScreen> {
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;
  int _attempt = 0; // يُعيد المؤشّر إلى الحقل بعد كلمةٍ خاطئة

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (_busy) return;
    if (_password.text.isEmpty) {
      setState(() => _error = 'اكتب كلمة المرور.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(idleLockProvider.notifier).unlock(_password.text);
    } on ApiException catch (e) {
      _password.clear();
      _attempt++;
      _error = e.message;
    }
    if (mounted) setState(() => _busy = false);
  }

  void _logout() {
    // 🔴 الشاشات المفتوحة فوق الرئيسية تُغلق مع الخروج — وإلا بقيت فوق شاشة الدخول لمن بعده.
    //    وما كُتب فيها محفوظٌ في مسوّدات صاحبه منذ لحظة القفل.
    appNavigatorKey.currentState?.popUntil((r) => r.isFirst);
    ref.read(sessionProvider.notifier).logout();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final auth = ref.watch(sessionProvider).auth;
    // حالةُ القفل لم تُقرأ بعد (لحظةَ التحميل) ⟵ غطاءٌ بلا نموذج.
    final known = ref.watch(idleLockProvider).locked;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: !known
          ? const Center(child: CircularProgressIndicator())
          // الطبقة فوق الملّاح، وحقلُ النصّ يحتاج `Overlay` فوقه.
          : Overlay.wrap(
              child: SafeArea(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 400),
                      child: CustomCard(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Icon(Icons.lock_rounded, size: 48, color: AppColors.action(context)),
                            const SizedBox(height: 12),
                            Text('الشاشة مقفلة',
                                textAlign: TextAlign.center,
                                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900)),
                            const SizedBox(height: 6),
                            Text('${auth?.fullName ?? ''} — عملك باقٍ كما تركته.',
                                textAlign: TextAlign.center, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
                            const SizedBox(height: 20),
                            KeyedSubtree(
                              key: ValueKey(_attempt),
                              child: PasswordField(
                                key: const Key('unlock-password'),
                                controller: _password,
                                autofocus: true,
                                onSubmitted: (_) => _unlock(),
                                decoration: InputDecoration(
                                  labelText: 'كلمة المرور',
                                  border: const OutlineInputBorder(),
                                  errorText: _error,
                                  errorMaxLines: 3,
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            FilledButton(
                              key: const Key('unlock-submit'),
                              onPressed: _busy ? null : _unlock,
                              child: Text(_busy ? 'جارٍ التحقّق…' : 'فتح'),
                            ),
                            const SizedBox(height: 6),
                            TextButton(
                              key: const Key('unlock-logout'),
                              onPressed: _busy ? null : _logout,
                              child: const Text('خروج والدخول بحسابٍ آخر'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}

/// اختيار المستخدم على هذا الجهاز — **مدّةٌ أقصر لا أطول**. في «ملفّي الشخصي».
class IdlePersonalPicker extends ConsumerWidget {
  const IdlePersonalPicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final policy = ref.watch(systemStatusProvider).idleLockMinutes ?? kIdleLockDefault;
    final options = [for (final m in kIdleLockOptions) if (policy <= 0 || m < policy) m];
    final own = ref.watch(idleLockProvider).personalMinutes;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(
        policy <= 0
            ? 'القفل العامّ متوقّف. تستطيع تفعيله لنفسك على هذا الجهاز.'
            : 'تُقفل شاشتك بعد ${idleMinutesLabel(policy)} بلا نشاط. تستطيع اختيار مدّةٍ أقصر على هذا الجهاز.',
        style: const TextStyle(height: 1.6),
      ),
      if (options.isNotEmpty) ...[
        const SizedBox(height: 12),
        DropdownButtonFormField<int>(
          key: Key('idle-personal-$own-$policy'),
          initialValue: options.contains(own) ? own : 0,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'مدّتي على هذا الجهاز', border: OutlineInputBorder()),
          items: [
            DropdownMenuItem(value: 0, child: Text(policy <= 0 ? 'بلا قفل' : 'كما ضبطها النظام')),
            for (final m in options) DropdownMenuItem(value: m, child: Text(idleMinutesLabel(m))),
          ],
          onChanged: (v) => ref.read(idleLockProvider.notifier).setPersonal(v == null || v == 0 ? null : v),
        ),
      ],
    ]);
  }
}
