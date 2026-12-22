import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models.dart';
import 'session.dart';

class StringNotifier extends Notifier<String> {
  @override String build() => '';
  @override set state(String value) => super.state = value;
}
final incomingSearchQueryProvider = NotifierProvider<StringNotifier, String>(StringNotifier.new);

class StringNullableNotifier extends Notifier<String?> {
  @override String? build() => null;
  @override set state(String? value) => super.state = value;
}
/// «البحث في» — `null` = الكل (ADR-067).
final incomingSearchInProvider = NotifierProvider<StringNullableNotifier, String?>(StringNullableNotifier.new);
final incomingStatusFilterProvider = NotifierProvider<StringNullableNotifier, String?>(StringNullableNotifier.new);

class IntNullableNotifier extends Notifier<int?> {
  @override int? build() => null;
  @override set state(int? value) => super.state = value;
}
final incomingEntityFilterProvider = NotifierProvider<IntNullableNotifier, int?>(IntNullableNotifier.new);
final incomingDocTypeFilterProvider = NotifierProvider<IntNullableNotifier, int?>(IntNullableNotifier.new);
final incomingReceiveMethodFilterProvider = NotifierProvider<IntNullableNotifier, int?>(IntNullableNotifier.new);
final incomingDepartmentFilterProvider = NotifierProvider<IntNullableNotifier, int?>(IntNullableNotifier.new);

class DateTimeNullableNotifier extends Notifier<DateTime?> {
  @override DateTime? build() => null;
  @override set state(DateTime? value) => super.state = value;
}
final incomingDateFromFilterProvider = NotifierProvider<DateTimeNullableNotifier, DateTime?>(DateTimeNullableNotifier.new);
final incomingDateToFilterProvider = NotifierProvider<DateTimeNullableNotifier, DateTime?>(DateTimeNullableNotifier.new);

// ----------------- الأقسام (لفلاتر الوارد وإحالته) -----------------
final departmentsListProvider = FutureProvider.autoDispose<List<DepartmentModel>>((ref) async {
  final session = ref.watch(sessionProvider);
  final auth = session.auth;
  if (auth == null) return <DepartmentModel>[];
  return ref.read(apiClientProvider).departments();
});

// ----------------- أنواع المستندات (لفلتر الوارد) -----------------
/// أنواع المستندات المُدارة من الإعدادات — تُستخدم في فلتر قائمة الوارد.
final documentTypesListProvider = FutureProvider.autoDispose<List<DocumentTypeModel>>((ref) async {
  final session = ref.watch(sessionProvider);
  if (session.auth == null) return <DocumentTypeModel>[];
  return ref.read(apiClientProvider).documentTypes();
});

// ----------------- قائمة الكتب الواردة -----------------
final incomingListProvider = FutureProvider.autoDispose<List<IncomingListItem>>((ref) async {
  final session = ref.watch(sessionProvider);
  final auth = session.auth;
  if (auth == null || !session.hasModule('Incoming')) return <IncomingListItem>[];
  
  final api = ref.watch(apiClientProvider);
  final search = ref.watch(incomingSearchQueryProvider);
  final searchIn = ref.watch(incomingSearchInProvider);
  final status = ref.watch(incomingStatusFilterProvider);
  final entityId = ref.watch(incomingEntityFilterProvider);
  final from = ref.watch(incomingDateFromFilterProvider);
  final to = ref.watch(incomingDateToFilterProvider);
  final docType = ref.watch(incomingDocTypeFilterProvider);
  final departmentId = ref.watch(incomingDepartmentFilterProvider);
  final receiveMethod = ref.watch(incomingReceiveMethodFilterProvider);

  return api.incomingList(
    search: search, searchIn: searchIn, status: status, entityId: entityId,
    from: from, to: to, documentTypeId: docType,
    departmentId: departmentId, receiveMethod: receiveMethod
  );
});

// ----------------- إشعارات الوارد -----------------
final pendingIncomingProvider = FutureProvider.autoDispose<List<IncomingListItem>>((ref) async {
  final session = ref.watch(sessionProvider);
  final auth = session.auth;
  if (auth == null || !session.hasModule('Incoming')) return <IncomingListItem>[];
  
  final items = await ref.read(apiClientProvider).incomingList();
  return items.where((e) => e.status == 'New' || e.status == 'InReview').toList();
});

/// عدد الوارد المعلّق (شارة الشريط الجانبي).
///
/// ⚠️ مشتقّ من `AsyncValue` مباشرةً لا عبر `await ref.watch(x.future)` — انظر التعليل
/// الكامل في `outgoing_providers.dart` (منع «setState called during build»).
/// 🔴 **دالّةٌ نقيّة لا مزوّدٌ مشتقّ** (بلاغ المالك 2026-09-09، وأُعيد إنتاجه في
/// `provider_resume_test.dart`): `Provider` يراقب `FutureProvider` ⇒ حين يُستأنَف اشتراكُ
/// قارئه **أثناء طور البناء** (تبدّل `TickerMode` مع كل انتقال مسار أو فتح حوار) يُفلَش
/// المصدر فيُبطل التابعُ نفسه ⇒ «setState() called during build» **ويتوقّف الرسم**.
///
/// 🔴 **وهذا يصحّح الدرس المسجَّل**: لم تكن العلّة «غيرُ متزامنٍ يراقب غيرَ متزامن» — بل
/// **أيُّ سلسلةِ `watch` بين مزوّدين**، ولو كان التابع متزامناً وبسيطاً كهذا.
/// **والعلاج: لا سلسلة — يقرأ القارئُ المصدرَ مباشرةً ويحسب بدالّة.**
AsyncValue<int> incomingCountOf(AsyncValue<List<IncomingListItem>> pending) =>
    pending.whenData((list) => list.length);

void invalidateIncoming(WidgetRef ref) {
  ref.invalidate(incomingListProvider);
  ref.invalidate(pendingIncomingProvider);
}

// ----------------- تفاصيل كتاب وارد -----------------
final incomingDetailProvider = FutureProvider.autoDispose.family<IncomingDetail, int>((ref, id) async {
  final api = ref.read(apiClientProvider);
  return await api.incomingGet(id);
});

// ----------------- المرفقات -----------------
final incomingAttachmentsProvider = FutureProvider.autoDispose.family<List<AttachmentModel>, int>((ref, id) async {
  final api = ref.read(apiClientProvider);
  return await api.incomingAttachments(id);
});

// ----------------- سجل الحركة -----------------
final incomingMovementsProvider = FutureProvider.autoDispose.family<List<MovementLogItem>, int>((ref, id) async {
  final api = ref.read(apiClientProvider);
  return await api.incomingMovements(id);
});
