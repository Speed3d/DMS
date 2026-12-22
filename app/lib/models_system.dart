// نماذج إيقاف النظام وشريط الإعلان (ADR-050).
// يُعاد تصديرها من `models.dart` فيصل إليها كل من يستورده كالمعتاد.

// استيرادٌ عكسيّ مقصود (سابقة `models_tasks.dart`): `parseInstant` من مصدرها الواحد.
import 'models.dart' show parseInstant;

/// نوع الشريط — يحدّد لونه فقط.
enum AnnouncementKind { info, warning }

AnnouncementKind _kindFrom(Object? raw) =>
    raw?.toString() == 'Warning' ? AnnouncementKind.warning : AnnouncementKind.info;

String announcementKindWire(AnnouncementKind k) => k == AnnouncementKind.warning ? 'Warning' : 'Info';

/// حالة الإيقاف. [byName] يصل للسوبر أدمن وحده.
class LockdownInfo {
  final bool active;
  final String? message;
  final DateTime? since;
  final String? byName;

  const LockdownInfo({required this.active, this.message, this.since, this.byName});

  static const off = LockdownInfo(active: false);

  factory LockdownInfo.fromJson(Map<String, dynamic>? j) => j == null
      ? off
      : LockdownInfo(
          active: j['active'] == true,
          message: j['message']?.toString(),
          since: j['since'] == null ? null : parseInstant(j['since'].toString()),
          byName: j['byName']?.toString(),
        );
}

/// شريط الإعلان.
class AnnouncementInfo {
  final bool visible;
  final String? text;
  final AnnouncementKind kind;
  final DateTime? updatedAt;

  const AnnouncementInfo({required this.visible, this.text, this.kind = AnnouncementKind.info, this.updatedAt});

  static const hidden = AnnouncementInfo(visible: false);

  factory AnnouncementInfo.fromJson(Map<String, dynamic>? j) => j == null
      ? hidden
      : AnnouncementInfo(
          visible: j['visible'] == true,
          text: j['text']?.toString(),
          kind: _kindFrom(j['kind']),
          updatedAt: j['updatedAt'] == null ? null : parseInstant(j['updatedAt'].toString()),
        );

  /// يظهر فعلاً؟ — مرئيٌّ **وله نصّ**.
  bool get shows => visible && (text?.trim().isNotEmpty ?? false);
}

/// ردّ `GET /system/status` — عامٌّ بلا رمز.
class SystemStatusInfo {
  /// صيانة الاستعادة — تحجب الجميع.
  final bool maintenance;
  final String? reason;
  final LockdownInfo lockdown;

  /// `null` لغير المصادَق.
  final AnnouncementInfo announcement;

  /// إصدار الخادم (`0.9.0`) — **للمصادَق وحده** (ADR-054)، و`null` لغيره.
  final String? serverVersion;

  /// مدّة قفل الشاشة العامّة بالدقائق (ADR-069) — `0` متوقّف، و`null` لغير المصادَق.
  final int? idleLockMinutes;

  /// هل هذا الجهاز ممنوعٌ بعنوانه (ADR-071)؟ `null` = **لا يُعرف** (رمزٌ منتهٍ، أو خادمٌ أقدم).
  final bool? networkBlocked;
  final String? clientAddress;

  const SystemStatusInfo({
    required this.maintenance,
    this.reason,
    this.lockdown = LockdownInfo.off,
    this.announcement = AnnouncementInfo.hidden,
    this.serverVersion,
    this.idleLockMinutes,
    this.networkBlocked,
    this.clientAddress,
  });

  factory SystemStatusInfo.fromJson(Map<String, dynamic> j) => SystemStatusInfo(
        maintenance: j['maintenance'] == true,
        reason: j['reason']?.toString(),
        lockdown: LockdownInfo.fromJson(j['lockdown'] as Map<String, dynamic>?),
        announcement: AnnouncementInfo.fromJson(j['announcement'] as Map<String, dynamic>?),
        serverVersion: (j['version'] as String?)?.trim(),
        idleLockMinutes: j['idleLockMinutes'] as int?,
        networkBlocked: j['networkBlocked'] as bool?,
        clientAddress: j['clientAddress'] as String?,
      );
}

/// «حول النظام» (`GET /system/about`) — ما يعمل على الخادم الآن (ADR-054).
class SystemAboutInfo {
  final String version;
  final String? commit;
  final DateTime? builtAt;

  /// آخر مهاجرةٍ في الكود — و[appliedMigration] آخرُ ما طُبّق على القاعدة.
  final String? latestMigration;
  final String? appliedMigration;
  final int migrationCount;

  const SystemAboutInfo({
    required this.version,
    this.commit,
    this.builtAt,
    this.latestMigration,
    this.appliedMigration,
    this.migrationCount = 0,
  });

  /// المهاجرات كلُّها مطبَّقة؟ — اختلافُهما يعني تحديثاً لم يكتمل.
  bool get migrationsUpToDate => latestMigration == appliedMigration;

  factory SystemAboutInfo.fromJson(Map<String, dynamic> j) => SystemAboutInfo(
        version: (j['version'] ?? '').toString(),
        commit: j['commit'] as String?,
        builtAt: j['builtAtUtc'] == null ? null : DateTime.tryParse(j['builtAtUtc'].toString())?.toLocal(),
        latestMigration: j['latestMigration'] as String?,
        appliedMigration: j['appliedMigration'] as String?,
        migrationCount: (j['migrationCount'] as num?)?.toInt() ?? 0,
      );
}

/// لوحة التحكّم للسوبر أدمن (`GET /system/control`).
class SystemControlInfo {
  final LockdownInfo lockdown;
  final AnnouncementInfo announcement;
  final List<String> savedLockdownTexts;
  final List<String> savedAnnouncementTexts;

  /// مدّة قفل الشاشة العامّة — `0` متوقّف (ADR-069).
  final int idleLockMinutes;

  const SystemControlInfo({
    required this.lockdown,
    required this.announcement,
    this.savedLockdownTexts = const [],
    this.savedAnnouncementTexts = const [],
    this.idleLockMinutes = 15,
  });

  factory SystemControlInfo.fromJson(Map<String, dynamic> j) => SystemControlInfo(
        lockdown: LockdownInfo.fromJson(j['lockdown'] as Map<String, dynamic>?),
        announcement: AnnouncementInfo.fromJson(j['announcement'] as Map<String, dynamic>?),
        savedLockdownTexts: [for (final t in (j['savedLockdownTexts'] as List? ?? const [])) t.toString()],
        savedAnnouncementTexts: [for (final t in (j['savedAnnouncementTexts'] as List? ?? const [])) t.toString()],
        idleLockMinutes: j['idleLockMinutes'] as int? ?? 15,
      );
}

// ─────────────── القائمة البيضاء (ADR-071) ───────────────

class NetworkEntryInfo {
  final String value;
  final String? note;
  const NetworkEntryInfo(this.value, this.note);
}

class NetworkAttempt {
  final String address;
  final String? username, fullName;
  final DateTime lastAt;
  final int days;

  /// مُنع فعلاً — وإلا سُجّل في وضع المراقبة.
  final bool blocked;
  NetworkAttempt.fromJson(Map<String, dynamic> j)
      : address = j['address'] ?? '', username = j['username'], fullName = j['fullName'],
        lastAt = parseInstant(j['lastAt']), days = j['days'] ?? 1, blocked = j['blocked'] == true;
}

class LanAccessInfo {
  final int port;
  final String host;

  /// عناوين السيرفر داخل المكتب — تُكتب في الراوتر.
  final List<String> addresses;

  /// `null` حتى تصدر الشهادة.
  final DateTime? expiresAt;
  final String? lastError;

  LanAccessInfo.fromJson(Map<String, dynamic> j)
      : port = j['port'] ?? 443,
        host = j['host'] ?? '',
        addresses = List<String>.from(j['addresses'] ?? const []),
        expiresAt = j['expiresAt'] == null ? null : parseInstant(j['expiresAt']),
        lastError = j['lastError'];
}

class NetworkAccessInfo {
  /// `Off` · `Watch` · `Enforce`.
  final String mode;
  final List<NetworkEntryInfo> entries;
  final List<String> remoteUsers;
  final String clientAddress;
  final bool clientListed;

  /// ما يُضاف للسماح بهذا الجهاز — `null` على السيرفر نفسه (مسموحٌ دائماً).
  final String? suggestion;
  final List<({String username, String fullName, String role})> users;
  final List<NetworkAttempt> recent;

  /// السيرفر يعرف عنوان المكتب وحده ويحدّثه (ADR-073).
  final bool autoOffice;
  final List<String> officeAddresses;
  final DateTime? officeChangedAt, officeSeenAt;

  /// الدخول المباشر من شبكة المكتب — `null` ما لم يُشغَّل على السيرفر.
  final LanAccessInfo? lan;

  NetworkAccessInfo.fromJson(Map<String, dynamic> j)
      : mode = j['mode'] ?? 'Off',
        entries = [for (final e in (j['entries'] as List? ?? const [])) NetworkEntryInfo(e['value'], e['note'])],
        remoteUsers = List<String>.from(j['remoteUsers'] ?? const []),
        clientAddress = j['clientAddress'] ?? '', clientListed = j['clientListed'] == true, suggestion = j['suggestion'],
        users = [
          for (final u in (j['users'] as List? ?? const []))
            (username: u['username'] as String, fullName: u['fullName'] as String, role: u['role'] as String)
        ],
        recent = [for (final r in (j['recent'] as List? ?? const [])) NetworkAttempt.fromJson(r)],
        autoOffice = j['autoOffice'] == true,
        officeAddresses = List<String>.from(j['officeAddresses'] ?? const []),
        officeChangedAt = j['officeChangedAt'] == null ? null : parseInstant(j['officeChangedAt']),
        officeSeenAt = j['officeSeenAt'] == null ? null : parseInstant(j['officeSeenAt']),
        lan = j['lan'] == null ? null : LanAccessInfo.fromJson(j['lan']);
}
