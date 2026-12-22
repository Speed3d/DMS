import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dms_app/core/api_client.dart';
import 'package:dms_app/core/backup_providers.dart';
import 'package:dms_app/core/backup_upload.dart';
import 'package:dms_app/core/session.dart';
import 'package:dms_app/core/job_watcher.dart';
import 'package:dms_app/models.dart';
import 'package:dms_app/screens/backup_encryption.dart';
import 'package:dms_app/screens/backup_screen.dart';

/// حرّاس تشفير النسخ في الواجهة (ADR-072).
class _Api extends ApiClient {
  _Api({this.active = false, this.problem}) : super(baseUrl: 'http://test', token: () => null, companyId: () => 1);
  bool active;
  String? problem;
  final calls = <String>[];
  static const code = '0123-4567-89AB-CDEF-GHJK-MNPQ-RSTV-WXYZ';

  @override
  Future<BackupEncryptionInfo> backupEncryption() async => BackupEncryptionInfo.fromJson(
      {'active': active, 'keyCreatedAt': active ? '2026-12-22T09:00:00Z' : null, 'problem': problem});
  @override
  Future<String> backupEncryptionPrepare(String accountPassword, String password) async {
    calls.add('prepare');
    return code;
  }

  @override
  Future<void> backupEncryptionConfirm(String codeTail) async {
    calls.add('confirm:$codeTail');
    if (codeTail != 'RSTV-WXYZ') throw ApiException(400, 'غير صحيحة');
    active = true;
  }

  static const _done = JobInfo(id: 'j', kind: 'restore', title: 't', state: 'Succeeded', message: 'تمّت');
  @override
  Future<JobInfo> backupRestore(int id, {String? secret}) async {
    calls.add('restore:$secret');
    if (secret != 'right') throw ApiException(400, 'خاطئة');
    return _done;
  }

  @override
  Future<JobInfo> job(String id) async => _done;
  @override
  Future<JobInfo?> currentJob() async => null;
  @override
  Future<List<UnrecordedBackupModel>> backupUnrecorded() async => [];
  @override
  Future<BackupScheduleModel> backupSchedule() async =>
      BackupScheduleModel.fromJson({'frequency': 'Off', 'enabled': false, 'hour': 2});
  @override
  Future<List<BackupRecordModel>> backupList() async => [
        BackupRecordModel(1, DateTime(2026, 12, 22), 'backup-20261222-120000.dmsb', 9, 'Manual', 'Full', 'Manual', 'Success', null,
            encrypted: true),
      ];

  @override
  Future<List<BackupDriveInfo>> backupDrives() async => [
        BackupDriveInfo.fromJson({
          'root': r'E:\', 'label': 'DMS', 'removable': true, 'freeBytes': 8 << 30, 'totalBytes': 16 << 30, 'backups': 2,
          'lastBackupAtUtc': '2026-12-01T09:00:00Z', 'lastIsFull': true,
        }),
      ];
  @override
  Future<BackupUploadSession> backupUploadStart(String fileName, int sizeBytes) async =>
      BackupUploadSession.fromJson({'uploadId': 'u', 'chunkSize': 10, 'totalBytes': sizeBytes, 'receivedBytes': 0, 'nextIndex': 0});
  @override
  Future<BackupUploadSession> backupUploadChunk(String uploadId, int index, Uint8List bytes) async {
    calls.add('chunk');
    return backupUploadStart('', 0);
  }

  @override
  Future<void> backupUploadAbort(String uploadId) async => calls.add('abort');
  @override
  Future<JobInfo> backupUploadComplete(String uploadId, {String? secret}) async {
    calls.add('complete:$secret');
    if (secret != 'right') throw ApiException(400, 'خاطئة');
    return JobInfo.fromJson({'id': 'j', 'kind': 'k', 'title': 't', 'state': 'Succeeded', 'startedAt': '2026-12-22T09:00:00Z'});
  }
}

void main() {
  Future<void> pump(WidgetTester t, _Api api, {double width = 900, void Function(String, bool)? onCopy}) async {
    t.view.physicalSize = Size(width, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: BackupEncryptionCard(onCopyToDrive: onCopy ?? (_, _) {}))),
        builder: (_, c) => Directionality(textDirection: TextDirection.rtl, child: c!),
      ),
    ));
    await t.pumpAndSettle();
  }

  testWidgets('🔴 الإعداد: لا يعمل حتى يُكتب آخر الرمز صحيحاً', (t) async {
    final api = _Api();
    await pump(t, api);
    expect(find.byKey(const Key('flash-copy')), findsNothing, reason: 'لا فلاش بلا تشفير');
    await t.tap(find.byKey(const Key('encryption-setup')));
    await t.pumpAndSettle();

    await t.enterText(find.byKey(const Key('setup-password')), 'قصيرة');
    await t.tap(find.byKey(const Key('setup-next')));
    await t.pump();
    expect(api.calls, isEmpty);
    await t.enterText(find.byKey(const Key('setup-password')), 'كلمة طويلة كافية');
    await t.enterText(find.byKey(const Key('setup-again')), 'كلمة طويلة كافيه');
    await t.tap(find.byKey(const Key('setup-next')));
    await t.pump();
    expect(find.text('الكلمتان غير متطابقتين.'), findsOneWidget);
    await t.enterText(find.byKey(const Key('setup-again')), 'كلمة طويلة كافية');
    await t.tap(find.byKey(const Key('setup-next')));
    await t.pumpAndSettle();
    expect(find.text('0123-4567-89AB-CDEF'), findsOneWidget);
    expect(find.text('GHJK-MNPQ-RSTV-WXYZ'), findsOneWidget);

    await t.enterText(find.byKey(const Key('setup-tail')), 'XXXX-XXXX');
    await t.pump();
    await t.tap(find.byKey(const Key('setup-confirm')));
    await t.pumpAndSettle();
    expect(find.text('غير صحيحة'), findsOneWidget);
    await t.enterText(find.byKey(const Key('setup-tail')), 'RSTV-WXYZ');
    await t.pump();
    await t.tap(find.byKey(const Key('setup-confirm')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('flash-copy')), findsOneWidget, reason: 'البطاقة تحدّثت');
  });

  testWidgets('الفلاش: تاريخ آخر نسخةٍ ظاهر، والاختيار يعود', (t) async {
    ({String root, bool full})? got;
    await pump(t, _Api(active: true), onCopy: (r, f) => got = (root: r, full: f));
    await t.tap(find.byKey(const Key('flash-copy')));
    await t.pumpAndSettle();
    expect(find.textContaining('آخر نسخة: 2026-12-01'), findsOneWidget);
    await t.tap(find.byKey(const Key('flash-full')));
    await t.pump();
    await t.tap(find.byKey(const Key('flash-start')));
    await t.pumpAndSettle();
    expect(got, (root: r'E:\', full: false));
  });

  testWidgets('إعدادٌ تالف يُقال سببُه ويُعاد', (t) async {
    await pump(t, _Api(problem: 'تعذّرت القراءة'));
    expect(find.text('تعذّرت القراءة'), findsOneWidget);
    expect(find.text('إعادة الإعداد'), findsOneWidget);
  });

  testWidgets('لا فيضَ على الهاتف', (t) async {
    await pump(t, _Api(active: true), width: 320);
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const Key('flash-copy')));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  test('🔴 رفعُ المشفّرة: السرّ الخاطئ يُعاد طلبُه بلا رفعٍ ثانٍ، والإلغاء يحذف ما رُفع', () async {
    final api = _Api();
    final errors = <String?>[];
    final answers = ['wrong', 'right'];
    await uploadBackupFile(api,
        fileName: 'a.dmsb', sizeBytes: 5, content: Stream.value([1, 2, 3, 4, 5]),
        askSecret: (e) async { errors.add(e); return answers.removeAt(0); });
    expect(api.calls, ['chunk', 'complete:wrong', 'complete:right']);
    expect(errors, [null, 'خاطئة']);

    api.calls.clear();
    await expectLater(
        uploadBackupFile(api, fileName: 'a.dmsb', sizeBytes: 1, content: Stream.value([1]), askSecret: (_) async => null),
        throwsA(isA<ApiException>()));
    expect(api.calls.last, 'abort');
  });

  testWidgets('🔴 استعادة المشفّرة من القائمة: الخاطئ يُعاد طلبُه، والصحيح يبدأ مرّةً واحدة', (t) async {
    t.view.physicalSize = const Size(1200, 3000);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final api = _Api(active: true);
    await t.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        backupCoverageProvider.overrideWith((ref) async => BackupCoverage(urgency: 'Ok', message: '', maxAgeDays: 30, fullUrgency: 'Ok')),
      ],
      child: MaterialApp(
        home: const Scaffold(body: BackupScreen()),
        builder: (_, c) => Directionality(textDirection: TextDirection.rtl, child: c!),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('استعادة هذه النسخة'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'استعادة');
    await t.pump();
    await t.tap(find.text('استعادة الآن'));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('backup-secret')), 'wrong');
    await t.tap(find.byKey(const Key('backup-secret-ok')));
    await t.pumpAndSettle();
    expect(find.text('خاطئة'), findsOneWidget);
    await t.enterText(find.byKey(const Key('backup-secret')), 'right');
    await t.tap(find.byKey(const Key('backup-secret-ok')));
    await t.pumpAndSettle();
    expect(api.calls, ['restore:wrong', 'restore:right']);
    expect(find.text('تمّت'), findsOneWidget);
  });

  test('القفل يُقرأ من الخادم، والأقدم لا يرسله', () {
    Map<String, dynamic> j(Object? e) => {'backupRecordId': 1, 'createdAt': '2026-12-22T09:00:00Z', 'encrypted': ?e};
    expect(BackupRecordModel.fromJson(j(true)).encrypted, isTrue);
    expect(BackupRecordModel.fromJson(j(null)).encrypted, isFalse);
  });
}
