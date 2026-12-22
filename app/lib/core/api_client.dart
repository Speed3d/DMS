// ignore_for_file: prefer_initializing_formals
import 'dart:typed_data';
import 'package:dio/dio.dart';
import '../models.dart';
import 'job_watcher.dart';

class ApiException implements Exception {
  final int? status;
  final String message;
  final bool isNetworkError;

  /// الخادم متوقّف للصيانة (503 بعلامة `maintenance`) — استعادةٌ أو إيقافٌ يدويّ (ADR-050).
  /// **انتظارٌ لا خطأ**: تعرض الطبقةُ رسالته وتعود الشاشة وحدها.
  final bool isMaintenance;

  ApiException(this.status, this.message, {this.isNetworkError = false, this.isMaintenance = false});
  @override
  String toString() => message;
}

/// عميل الـ API: يرفق الـ JWT وترويسة الشركة الفعّالة، يجدّد التوكن تلقائياً عند 401،
/// ويحوّل الأخطاء لرسائل عربية.
class ApiClient {
  final Dio _dio;
  final String? Function() _token;
  final int? Function() _companyId;
  final String? Function()? _refreshToken;
  final Future<void> Function(AuthResult)? _onRefreshed;
  final Future<void> Function()? _onRefreshFailed;

  /// يُنادى حين يعود طلبٌ بصيانة أو انقطاع — فتسأل طبقةُ الحالة الخادمَ **فوراً** بدل
  /// انتظار استطلاعها التالي (ADR-050).
  final void Function()? _onSystemSignal;

  /// عاد طلبٌ لأن **عنوان الجهاز خارج الشبكة المسموح لها** (ADR-071) — لا جلسةٌ منتهية ولا صلاحيةٌ ناقصة.
  final void Function(String message)? _onNetworkBlocked;

  /// طلب تجديد واحد مشترك يمنع تكرار التجديد عند تزامن عدة طلبات فاشلة (401).
  Future<_RefreshOutcome>? _refreshing;

  ApiClient({
    required String baseUrl,
    required String? Function() token,
    required int? Function() companyId,
    String? Function()? refreshToken,
    Future<void> Function(AuthResult)? onRefreshed,
    Future<void> Function()? onRefreshFailed,
    void Function()? onSystemSignal,
    void Function(String message)? onNetworkBlocked,
  })  : _token = token,
        _companyId = companyId,
        _refreshToken = refreshToken,
        _onRefreshed = onRefreshed,
        _onRefreshFailed = onRefreshFailed,
        _onSystemSignal = onSystemSignal,
        _onNetworkBlocked = onNetworkBlocked,
        _dio = Dio(BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 30),
        )) {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (options, handler) {
        final t = _token();
        if (t != null) options.headers['Authorization'] = 'Bearer $t';
        final c = _companyId();
        if (c != null) options.headers['X-Company-Id'] = '$c';
        handler.next(options);
      },
      onError: (e, handler) async {
        final path = e.requestOptions.path;
        final isAuthCall = path.contains('/auth/login') || path.contains('/auth/refresh');
        final alreadyRetried = e.requestOptions.extra['__retried'] == true;

        // 401 على طلب مصادَق (غير login/refresh) ⇒ حاول تجديد التوكن مرة واحدة ثم أعد الطلب.
        if (e.response?.statusCode == 401 && !isAuthCall && !alreadyRetried && _refreshToken != null) {
          final outcome = await _refreshAccessToken();
          final newToken = outcome.token;
          if (newToken != null) {
            try {
              final opts = e.requestOptions;
              opts.extra['__retried'] = true;
              opts.headers['Authorization'] = 'Bearer $newToken';
              final res = await _dio.fetch(opts);
              return handler.resolve(res);
            } on DioException catch (retryErr) {
              return handler.next(retryErr);
            }
          } else if (outcome.transient != null) {
            // 🔴 **الخادم لا يجيب أو متوقّف للصيانة — ليست الجلسة منتهية** (ADR-050).
            //    كان كلُّ فشلٍ في التجديد يُخرج المستخدم: إعادةُ تشغيل السيرفر لحظةَ انتهاء
            //    الرمز كانت تُغلق كلَّ ما على الشاشة. نمرّر سببَ الفشل الحقيقيّ فتعرضه الطبقة
            //    انتظاراً، والجلسةُ باقية ليجدّدها أوّلُ طلبٍ بعد العودة.
            return handler.next(outcome.transient!);
          } else {
            // رفضٌ صريح من الخادم ⇒ الجلسة منتهية فعلاً.
            final onFail = _onRefreshFailed;
            if (onFail != null) await onFail();
          }
        }
        handler.next(e);
      },
    ));
  }

  /// يجدّد التوكن عبر refresh token المخزّن (طلب واحد مشترك عند التزامن). يعيد الـ access الجديد أو null.
  Future<_RefreshOutcome> _refreshAccessToken() {
    return _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);
  }

  Future<_RefreshOutcome> _doRefresh() async {
    final rt = _refreshToken?.call();
    if (rt == null || rt.isEmpty) return const _RefreshOutcome();
    try {
      // Dio منفصل بلا interceptors لتفادي حلقة التجديد.
      final bare = Dio(BaseOptions(baseUrl: _dio.options.baseUrl));
      final res = await bare.post('/auth/refresh', data: {'refreshToken': rt});
      final auth = AuthResult.fromJson(res.data);
      final onOk = _onRefreshed;
      if (onOk != null) await onOk(auth);
      return _RefreshOutcome(token: auth.accessToken);
    } on DioException catch (e) {
      return refreshFailureIsTransient(e.response?.statusCode)
          ? _RefreshOutcome(transient: e)
          : const _RefreshOutcome();
    } catch (_) {
      return const _RefreshOutcome();
    }
  }

  /// هل فشلُ التجديد **عابرٌ** (الخادم لا يجيب أو متوقّف) لا رفضٌ للجلسة؟
  ///
  /// 🔴 **4xx وحدها تعني «الجلسة انتهت»** — رمزٌ ملغى أو حسابٌ معطّل. أما غيابُ الردّ (انقطاع)
  /// و5xx (خادمٌ يُعاد تشغيله · صيانة · Cloudflare 502/524/530) **فانتظار**: الجلسة سليمة
  /// والخادم هو الغائب. (ADR-050)
  static bool refreshFailureIsTransient(int? status) =>
      status == null || status >= 500;

  // ---------- المصادقة ----------
  Future<AuthResult> login(String username, String password) async {
    final data = await _post('/auth/login', {'username': username, 'password': password});
    return AuthResult.fromJson(data);
  }

  /// يغيّر الكلمة ويعيد **رمزاً جديداً** بلا علامة «يجب التغيير» (G19).
  Future<AuthResult> changePassword(String current, String next) async => AuthResult.fromJson(
      await _post('/auth/change-password', {'currentPassword': current, 'newPassword': next}));

  /// يفتح شاشةً أقفلها الخمول (ADR-069) — والخطأ يُحسب ضمن محاولات القفل الخمس.
  Future<void> unlockScreen(String password) => _post('/auth/unlock', {'password': password});

  // ---------- القوائم المرجعية ----------
  /// الشركات — **النشِطة وحدها افتراضاً** (ADR-047).
  ///
  /// 🔴 **ولا يمرَّر `includeInactive` إلا من شاشة الإعدادات**: مُبدّل الشركات يجب ألّا
  /// يعرض شركةً معطَّلة، وإلا صار «التعطيل» إخفاءً في مكانٍ وظهوراً في آخر.
  Future<List<Company>> companies({bool includeInactive = false}) async =>
      (await _get('/companies',
              query: includeInactive ? {'includeInactive': 'true'} : null) as List)
          .map((e) => Company.fromJson(e))
          .toList();

  /// بيانُ ما سيُحذف مع الشركة — يُقرأ **قبل** عرض حوار التأكيد (ADR-047).
  Future<CompanyDeletePreview> companyDeletePreview(int id) async =>
      CompanyDeletePreview.fromJson(await _get('/companies/$id/delete-preview'));

  Future<Company> createCompany(String name, String prefix, {String? defaultSignatoryName, String? defaultSignatoryTitle}) async =>
      Company.fromJson(await _post('/companies', {'name': name, 'prefix': prefix, 'isActive': true, 'defaultSignatoryName': defaultSignatoryName, 'defaultSignatoryTitle': defaultSignatoryTitle}));

  Future<Company> updateCompany(int id, String name, String prefix, bool isActive, {String? defaultSignatoryName, String? defaultSignatoryTitle}) async =>
      Company.fromJson(await _put('/companies/$id', {'name': name, 'prefix': prefix, 'isActive': isActive, 'defaultSignatoryName': defaultSignatoryName, 'defaultSignatoryTitle': defaultSignatoryTitle}));

  Future<Company> getCompany(int id) async => Company.fromJson(await _get('/companies/$id'));
  
  /// حذف الشركة — **بتأكيدٍ بكتابة اسمها** (ADR-047).
  ///
  /// ⚠️ **الخادم يفرض التأكيد لا الواجهة** — فحوارٌ يُلتفّ عليه لا يحذف شيئاً.
  ///
  /// ⚙️ **يبدأ في الخلفية** — يأخذ نسخةً كاملة قبل الحذف، وهي أطول من مهلة أيّ طلب.
  /// والموانع (لم تُعطَّل · فيها سجلّات · تأكيدٌ خاطئ) تعود 409 **فوراً** قبل أن يبدأ شيء.
  Future<JobInfo> deleteCompany(int id, {required String confirm}) async {
    try {
      final res = await _dio.delete('/companies/$id', queryParameters: {'confirm': confirm});
      return JobInfo.fromJson(res.data as Map<String, dynamic>);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// تصفير قاعدة البيانات بالكامل — محصور بالسوبر أدمن ويتطلّب كلمة مروره الفعلية وكلمة التأكيد «تصفير».
  /// Hint: يرسل كلمة المرور للتحقّق على الخادم قبل مسح أيّ شيء، ويبقى حساب السوبر أدمن وحده فعّالاً.
  Future<void> resetDb({required String password, String confirmation = 'تصفير'}) async =>
      _post('/system/reset-db', {'password': password, 'confirmation': confirmation});

  Future<List<EntityModel>> entities() async =>
      (await _get('/entities') as List).map((e) => EntityModel.fromJson(e)).toList();

  /// حذف جهة — يرفضه الخادم بـ 409 إن كانت مستخدَمة في صادر/وارد/أرشيف.
  Future<void> deleteEntity(int id) => _delete('/entities/$id');

  /// [idempotencyKey] (ADR-051): الجهة الجديدة تُنشأ قبل الكتاب، فمسوّدةٌ أُعيد إرسالها بعد
  /// انقطاعٍ كانت تُنشئ الجهة مرّتين — والمفتاح يعيد الأولى.
  Future<EntityModel> createEntity(String name, String kind, {String? idempotencyKey}) async =>
      EntityModel.fromJson(
          await _post('/entities', {'name': name, 'kind': kind}, idempotencyKey: idempotencyKey));

  // ---------- الأقسام ----------
  /// أقسام الشركة الفعّالة، أو أقسام شركة بعينها عبر [companyId] — يتطلب صلاحية
  /// المانح (سوبر أدمن/رئيس شركة)، ويلزم لملء نموذج المستخدم متعدد الشركات (ADR-017).
  Future<List<DepartmentModel>> departments({int? companyId}) async =>
      (await _get('/departments${companyId == null ? '' : '?companyId=$companyId'}') as List)
          .map((e) => DepartmentModel.fromJson(e))
          .toList();

  Future<DepartmentModel> createDepartment(String name) async =>
      DepartmentModel.fromJson(await _post('/departments', {'name': name}));

  Future<DepartmentModel> updateDepartment(int id, String name, bool isActive) async =>
      DepartmentModel.fromJson(await _put('/departments/$id', {'name': name, 'isActive': isActive}));

  /// حذف قسم — يرفضه الخادم بـ 409 إن كان محالاً إليه كتب واردة.
  Future<void> deleteDepartment(int id) => _delete('/departments/$id');

  Future<List<TemplateModel>> templates() async =>
      (await _get('/templates') as List).map((e) => TemplateModel.fromJson(e)).toList();

  Future<TemplateModel> getTemplate(int id) async =>
      TemplateModel.fromJson(await _get('/templates/$id'));

  Future<TemplateModel> createTemplate(String name) async =>
      TemplateModel.fromJson(await _post('/templates', {
        'name': name, 'watermarkOpacity': 8,
        'marginTop': 24, 'marginRight': 40, 'marginBottom': 24, 'marginLeft': 40,
        'pageSize': 'A4', 'fontFamily': 'Amiri', 'isActive': true,
      }));

  Future<TemplateModel> updateTemplate(int id, Map<String, dynamic> body) async =>
      TemplateModel.fromJson(await _put('/templates/$id', body));

  Future<int> getTemplateUsage(int id) async {
    final res = await _get('/templates/$id/usage');
    return res['count'] ?? 0;
  }

  Future<void> deleteTemplate(int id) => _delete('/templates/$id');

  Future<void> uploadCompanyLogo(int id, Uint8List bytes, String filename) async {
    final isPng = filename.toLowerCase().endsWith('.png');
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes,
          filename: filename,
          contentType: DioMediaType('image', isPng ? 'png' : 'jpeg')),
    });
    try {
      await _dio.post('/companies/$id/logo', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// رفع صورة قالب (kind: header/footer/watermark) كـ multipart.
  Future<void> uploadTemplateImage(int id, String kind, Uint8List bytes, String filename) async {
    final isPng = filename.toLowerCase().endsWith('.png');
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes,
          filename: filename,
          contentType: DioMediaType('image', isPng ? 'png' : 'jpeg')),
    });
    try {
      await _dio.post('/templates/$id/images/$kind', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// جلب صورة قالب (null إن لم توجد).
  Future<Uint8List?> getTemplateImage(int id, String kind) async {
    try {
      final res = await _dio.get<List<int>>('/templates/$id/images/$kind',
          options: Options(responseType: ResponseType.bytes));
      return res.data == null ? null : Uint8List.fromList(res.data!);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return null;
      throw _map(e);
    }
  }

  /// مسح صورة قالب (تفريغ الحقل وحذف الملف).
  Future<void> deleteTemplateImage(int id, String kind) => _delete('/templates/$id/images/$kind');

  Future<List<ExchangeRateModel>> exchangeRates() async =>
      (await _get('/exchange-rates') as List).map((e) => ExchangeRateModel.fromJson(e)).toList();

  Future<void> createRate(String currency, num rate) =>
      _post('/exchange-rates', {'currency': currency, 'rate': rate, 'effectiveDate': DateTime.now().toIso8601String()});

  // ---------- الصادر ----------
  Future<List<OutgoingListItem>> outgoingList({String? status, String? search, int? typeId, String? searchIn}) async {
    final q = <String, dynamic>{};
    if (status != null) q['status'] = status;
    if (typeId != null) q['typeId'] = typeId;   // فلتر نوع الكتاب (ADR-057)
    if (search != null && search.isNotEmpty) q['search'] = search;
    if (search != null && search.isNotEmpty && searchIn != null) q['searchIn'] = searchIn;   // ADR-067
    return (await _get('/outgoing', query: q) as List).map((e) => OutgoingListItem.fromJson(e)).toList();
  }

  Future<OutgoingDetail> outgoingGet(int id) async =>
      OutgoingDetail.fromJson(await _get('/outgoing/$id'));

  /// [idempotencyKey] (ADR-051): الطلب نفسه مرّتين يعيد الكتاب الأوّل لا يُنشئ ثانياً.
  Future<OutgoingDetail> createOutgoing(Map<String, dynamic> body, {String? idempotencyKey}) async =>
      OutgoingDetail.fromJson(await _post('/outgoing', body, idempotencyKey: idempotencyKey));

  Future<Uint8List> previewOutgoing(Map<String, dynamic> body) async {
    try {
      final res = await _dio.post<List<int>>('/outgoing/preview', data: body, options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<OutgoingDetail> updateOutgoing(int id, Map<String, dynamic> body) async =>
      OutgoingDetail.fromJson(await _put('/outgoing/$id', body));

  /// اعتماد الصادر — ومعه **اختيارياً** الواردات التي يردّ عليها (ADR-045).
  ///
  /// ⚠️ **الربط عند الاعتماد لا عند حفظ المسودّة**: الربط يُعلن ردّاً رسمياً وينقل الوارد
  /// إلى «تم الرد»، ومسودّةٌ لم تُعتمد ليست ردّاً بعد.
  Future<OutgoingDetail> approve(int id, {List<int>? replyToIncomingIds, int? manualSerial}) async {
    final body = <String, dynamic>{};
    if (replyToIncomingIds != null && replyToIncomingIds.isNotEmpty) {
      body['replyToIncomingIds'] = replyToIncomingIds;
    }
    if (manualSerial != null && manualSerial > 0) {
      body['manualSerial'] = manualSerial;
    }
    return OutgoingDetail.fromJson(await _post(
      '/outgoing/$id/approve',
      body.isEmpty ? null : body,
    ));
  }

  /// فحص توفر تسلسل يدوي قبل الاعتماد (ADR-064).
  Future<CheckSerialModel> checkOutgoingSerial(int serial, {int? year}) async {
    final query = <String, dynamic>{'serial': serial.toString()};
    if (year != null) query['year'] = year.toString();
    final data = await _get('/outgoing/check-serial', query: query);
    return CheckSerialModel.fromJson(data as Map<String, dynamic>);
  }

  /// معلومات الترقيم الحالي والتسلسل التلقائي المقترح (ADR-064).
  Future<NumberingInfoModel> getOutgoingNumberingInfo({int? year}) async {
    final query = <String, dynamic>{};
    if (year != null) query['year'] = year.toString();
    final data = await _get('/outgoing/numbering-info', query: query.isEmpty ? null : query);
    return NumberingInfoModel.fromJson(data as Map<String, dynamic>);
  }

  Future<OutgoingDetail> editApproved(int id, Map<String, dynamic> body) async =>
      OutgoingDetail.fromJson(await _put('/outgoing/$id/edit-approved', body));

  Future<void> deleteOutgoing(int id) => _delete('/outgoing/$id');

  Future<List<VersionModel>> versions(int id) async =>
      (await _get('/outgoing/$id/versions') as List).map((e) => VersionModel.fromJson(e)).toList();

  /// المبلغ بالحروف لخلية «كتابة بالحروف» (ADR-057) — **التفقيط في الخادم وحده** فلا تتباعد صياغتان.
  Future<String> numberWords(num value, String currency) async =>
      ((await _get('/outgoing/number-words', query: {'value': value.toString(), 'currency': currency}))
          as Map<String, dynamic>)['words'] as String? ?? '';

  // ---------- أنواع الصادر (ADR-057) ----------
  Future<List<OutgoingBookTypeModel>> outgoingBookTypes() async =>
      (await _get('/outgoing-book-types') as List).map((e) => OutgoingBookTypeModel.fromJson(e)).toList();

  Future<void> createOutgoingBookType(String name) => _post('/outgoing-book-types', {'name': name});

  Future<void> updateOutgoingBookType(int id, String name) => _put('/outgoing-book-types/$id', {'name': name});

  /// يفشل بـ409 إن كان النوع مستعملاً في كتابٍ صادر (الخادم يذكر العدد).
  Future<void> deleteOutgoingBookType(int id) => _delete('/outgoing-book-types/$id');

  // ---------- أنواع المستندات ----------
  Future<List<DocumentTypeModel>> documentTypes() async =>
      (await _get('/document-types') as List).map((e) => DocumentTypeModel.fromJson(e)).toList();

  Future<void> createDocumentType(String name) => _post('/document-types', {'name': name});

  Future<void> updateDocumentType(int id, String name) => _put('/document-types/$id', {'name': name});

  /// يفشل بـ409 إن كان النوع مستخدَماً في وارد أو أرشيف (الخادم يذكر العدد).
  Future<void> deleteDocumentType(int id) => _delete('/document-types/$id');

  // ---------- سلة المحذوفات (ADR-068) ----------
  Future<RecyclePage> recycleBin({String? kind, String? search}) async => RecyclePage.fromJson(
      await _get('/recycle-bin', query: {
        'kind': ?kind,
        if (search != null && search.trim().isNotEmpty) 'search': search,
      }) as Map<String, dynamic>);

  /// يعيد رسالة الخادم — وهي تقول هل عاد برقمه أم مسودّةً بلا رقم.
  Future<String> restoreDeleted(String kind, int id, String reason) async =>
      ((await _post('/recycle-bin/$kind/$id/restore', {'reason': reason})) as Map<String, dynamic>)['message'] as String;

  // ---------- الوارد ----------
  Future<List<IncomingListItem>> incomingList({
    String? search, String? status, int? entityId,
    DateTime? from, DateTime? to, int? documentTypeId,
    int? departmentId, int? receiveMethod, String? searchIn,
  }) async {
    final q = <String, dynamic>{};
    if (search != null && search.isNotEmpty) q['search'] = search;
    if (search != null && search.isNotEmpty && searchIn != null) q['searchIn'] = searchIn;   // ADR-067
    if (status != null && status.isNotEmpty) q['status'] = status;
    if (entityId != null) q['entityId'] = entityId;
    if (from != null) q['from'] = from.toIso8601String();
    if (to != null) q['to'] = to.toIso8601String();
    if (documentTypeId != null) q['documentTypeId'] = documentTypeId;
    if (departmentId != null) q['departmentId'] = departmentId;
    if (receiveMethod != null) q['receiveMethod'] = receiveMethod;
    return (await _get('/incoming', query: q) as List).map((e) => IncomingListItem.fromJson(e)).toList();
  }

  Future<IncomingDetail> incomingGet(int id) async =>
      IncomingDetail.fromJson(await _get('/incoming/$id'));

  /// [idempotencyKey] (ADR-051): الطلب نفسه مرّتين يعيد الوارد الأوّل.
  Future<IncomingDetail> createIncoming(Map<String, dynamic> body, {String? idempotencyKey}) async =>
      IncomingDetail.fromJson(await _post('/incoming', body, idempotencyKey: idempotencyKey));

  Future<IncomingDetail> updateIncoming(int id, Map<String, dynamic> body) async =>
      IncomingDetail.fromJson(await _put('/incoming/$id', body));

  /// تغيير الحالة — يُرجِع `null` إن نجحت العملية و**لم يعُد المستخدم يرى الكتاب** بعدها
  /// (مثال: أرشفة تُخرجه من نطاقه). الخادم يردّ حينها `204` بلا جسم.
  Future<IncomingDetail?> changeIncomingStatus(int id, String status, String? note) async =>
      _detailOrGone(await _post('/incoming/$id/status', {'status': status, 'note': note}));

  /// إحالة إلى **قسم واحد أو أكثر معاً**، لكل قسم ملاحظته، مع ملاحظة عامة اختيارية (ADR-018).
  ///
  /// الإحالة **تراكمية**: تُضيف الأقسام ولا تُزيح الموجود، وإعادة الإحالة لقسم موجود
  /// **تُحدّث ملاحظته** ولا تُكرّره.
  ///
  /// تُرجِع `null` في الحالة النادرة التي تُخرج فيها العمليةُ الكتابَ من رؤية المُحيل.
  /// (نادرة الآن لأن «مَن أحال يبقى يرى» — انظر IncomingService.Query.)
  Future<IncomingDetail?> forwardIncoming(
    int id,
    List<({int departmentId, String? note})> departments, {
    String? generalNote,
  }) async =>
      _detailOrGone(await _post('/incoming/$id/forward', {
        'departments': [
          for (final d in departments) {'departmentId': d.departmentId, 'note': d.note}
        ],
        'generalNote': generalNote,
      }));

  /// Hint: كان الخادم يُنهي هذه العمليات بقراءة الكتاب، فيردّ **404 بعد نجاح العملية وحفظها**
  /// إن أخرجته من رؤية المنفِّذ — فيرى المستخدم فشلاً لعملٍ تمّ. صار يردّ `204`، ونترجمها هنا
  /// إلى «تمّت ولم يعُد الكتاب لديك».
  IncomingDetail? _detailOrGone(dynamic body) =>
      body is Map<String, dynamic> ? IncomingDetail.fromJson(body) : null;

  Future<IncomingDetail> linkIncoming(int id, int outgoingId) async =>
      IncomingDetail.fromJson(await _post('/incoming/$id/link/$outgoingId', null));

  /// فكّ ربط **ردٍّ بعينه** — المعرّف إلزاميّ منذ ADR-045 (الوارد قد يحمل ردوداً).
  Future<IncomingDetail> unlinkIncomingReply(int id, int outgoingId) async =>
      IncomingDetail.fromJson(await _deleteReturnData('/incoming/$id/link/$outgoingId'));

  Future<void> deleteIncoming(int id) => _delete('/incoming/$id');

  // ─────────────────────── المعاملات (ADR-045) ───────────────────────

  Future<List<CaseFileListItem>> caseFiles({String? search}) async {
    final q = <String, dynamic>{};
    if (search != null && search.isNotEmpty) q['search'] = search;
    return (await _get('/case-files', query: q) as List)
        .map((e) => CaseFileListItem.fromJson(e))
        .toList();
  }

  Future<CaseFileDetail> caseFileGet(int id) async =>
      CaseFileDetail.fromJson(await _get('/case-files/$id'));

  Future<CaseFileDetail> caseFileCreate(String title, {String? notes}) async =>
      CaseFileDetail.fromJson(
          await _post('/case-files', {'title': title, 'notes': notes}));

  Future<CaseFileDetail> caseFileRename(int id, String title, {String? notes}) async =>
      CaseFileDetail.fromJson(
          await _put('/case-files/$id', {'title': title, 'notes': notes}));

  Future<void> caseFileDelete(int id) => _delete('/case-files/$id');

  Future<CaseFileDetail> caseFileAddMember(int id, CaseMemberKind kind, int bookId) async =>
      CaseFileDetail.fromJson(await _post(
          '/case-files/$id/members', {'kind': kind.wire, 'bookId': bookId}));

  /// ⚠️ **قد تُطوى المعاملة بخروج آخر كتاب** فيردّ الخادم `204` — و`null` هنا تعني ذلك.
  Future<CaseFileDetail?> caseFileRemoveMember(
      int id, CaseMemberKind kind, int bookId) async {
    final body = await _deleteReturnData('/case-files/$id/members/${kind.wire}/$bookId');
    return body is Map<String, dynamic> ? CaseFileDetail.fromJson(body) : null;
  }

  Future<CaseFileDetail> caseFileMerge(int targetId, int sourceId) async =>
      CaseFileDetail.fromJson(await _post('/case-files/$targetId/merge/$sourceId', null));

  /// 🔑 «يخصّ كتاباً سابقاً» — يُنشئ أو يضمّ أو يدمج بحسب حالة الطرفين.
  Future<CaseFileDetail> caseFileRelate({
    required CaseMemberKind kind,
    required int bookId,
    required CaseMemberKind otherKind,
    required int otherBookId,
    String? title,
  }) async =>
      CaseFileDetail.fromJson(await _post('/case-files/relate', {
        'kind': kind.wire,
        'bookId': bookId,
        'otherKind': otherKind.wire,
        'otherBookId': otherBookId,
        'title': title,
      }));

  /// بطاقة «الكتب المرتبطة» — `null` إن لم يكن الكتاب في معاملة (الخادم يردّ `204`).
  Future<CaseFileDetail?> caseFileRelated(CaseMemberKind kind, int bookId) async {
    final body = await _get('/case-files/related/${kind.wire}/$bookId');
    return body is Map<String, dynamic> ? CaseFileDetail.fromJson(body) : null;
  }

  /// سجلّ حركة الصادر (ADR-056) — لكل الأدوار عدا القارئ.
  Future<List<OutgoingMovementItem>> outgoingMovements(int id) async =>
      (await _get('/outgoing/$id/movements') as List).map((e) => OutgoingMovementItem.fromJson(e)).toList();

  Future<List<MovementLogItem>> incomingMovements(int id) async =>
      (await _get('/incoming/$id/movements') as List).map((e) => MovementLogItem.fromJson(e)).toList();

  Future<List<AttachmentModel>> incomingAttachments(int id) async =>
      (await _get('/incoming/$id/attachments') as List).map((e) => AttachmentModel.fromJson(e)).toList();

  Future<AttachmentModel> uploadIncomingAttachment(int id, Uint8List bytes, String filename) async {
    final form = FormData.fromMap({'file': MultipartFile.fromBytes(bytes, filename: filename)});
    try {
      final res = await _dio.post('/incoming/$id/attachments', data: form);
      return AttachmentModel.fromJson(res.data);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// [inline] يطلب الملف **للعرض** لا للتنزيل.
  ///
  /// ⚠️ بدونه يردّ الخادم بترويسة «ملف للتنزيل» (`Content-Disposition: attachment`)، فيختطف
  /// مديرُ التحميل (IDM وأمثاله) الطلبَ **حتى حين نجلبه بـXHR للمعاينة** — فلا يصل ردّ إلى
  /// Dio ويظهر الخطأ كأنه انقطاع شبكة، بينما يبدأ الملف بالتنزيل. وهذا ما كان يُفشل زر
  /// العين لكل المستخدمين بلا استثناء.
  Future<Uint8List> downloadIncomingAttachment(int id, int attachmentId, {bool inline = false}) async {
    try {
      final res = await _dio.get<List<int>>(
        '/incoming/$id/attachments/$attachmentId/download',
        queryParameters: inline ? const {'inline': 'true'} : null,
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<void> deleteIncomingAttachment(int id, int attachmentId) => _delete('/incoming/$id/attachments/$attachmentId');

  /// حذف نسخة احتياطية — يرفضه الخادم بـ 409 إن كانت النسخة الناجحة الوحيدة.
  Future<void> backupDelete(int id) => _delete('/backup/$id');

  /// ملفات نسخٍ على القرص لا يعرفها النظام (ADR-059) — والإعادة إلى القائمة والحذف بقرار السوبر أدمن.
  Future<List<UnrecordedBackupModel>> backupUnrecorded() async =>
      (await _get('/backup/unrecorded') as List).map((e) => UnrecordedBackupModel.fromJson(e)).toList();

  Future<void> backupAdoptUnrecorded(String fileName) async =>
      await _post('/backup/unrecorded/${Uri.encodeComponent(fileName)}/adopt', null);

  Future<void> backupDeleteUnrecorded(String fileName) => _delete('/backup/unrecorded/${Uri.encodeComponent(fileName)}');

  // ---------- الأرشيف ----------

  /// **عدسة الأرشيف** — الوارد المؤرشف + الأضابير الورقية في قائمة واحدة.
  ///
  /// Hint: الدمج يتم في الخادم لا هنا — ليبقى العميل رفيعاً، ولأن قاعدة رؤية الوارد
  /// (ADR-015 + ADR-018) لا يجوز أن تُنسخ في العميل حيث لا تُفرض أصلاً.
  Future<List<ArchiveLensItem>> archiveLens({
    String? search, int? year, int? month, int? departmentId, String? source, String? searchIn,
  }) async {
    final q = <String, dynamic>{};
    if (search != null && search.isNotEmpty) q['search'] = search;
    if (search != null && search.isNotEmpty && searchIn != null) q['searchIn'] = searchIn;   // ADR-067
    if (year != null) q['year'] = year;
    if (month != null) q['month'] = month;
    if (departmentId != null) q['departmentId'] = departmentId;
    if (source != null) q['source'] = source;
    return (await _get('/archive/lens', query: q) as List)
        .map((e) => ArchiveLensItem.fromJson(e))
        .toList();
  }

  /// **استيراد دفعة أرشيف ورقي** — ملفات متعدّدة ببيانات وصفية مشتركة.
  ///
  /// Hint: الفشل **جزئي** — الخادم يُعالج كل ملف على حدة ويردّ نتيجته، فملفٌ تالف
  /// لا يُبطل الدفعة. سقف الدفعة 50 ملفاً (يُرفع الأرشيف شهراً شهراً).
  Future<BulkImportResult> archiveBulkImport({
    required List<({String name, Uint8List bytes})> files,
    int? year, int? month, int? departmentId, int? fromEntityId, int? documentTypeId,
    String? keywords,
  }) async {
    final form = FormData();
    for (final f in files) {
      form.files.add(MapEntry('files', MultipartFile.fromBytes(f.bytes, filename: f.name)));
    }
    if (year != null) form.fields.add(MapEntry('year', '$year'));
    if (month != null) form.fields.add(MapEntry('month', '$month'));
    if (departmentId != null) form.fields.add(MapEntry('departmentId', '$departmentId'));
    if (fromEntityId != null) form.fields.add(MapEntry('fromEntityId', '$fromEntityId'));
    if (documentTypeId != null) form.fields.add(MapEntry('documentTypeId', '$documentTypeId'));
    if (keywords != null && keywords.isNotEmpty) form.fields.add(MapEntry('keywords', keywords));

    try {
      final res = await _dio.post('/archive/bulk', data: form);
      return BulkImportResult.fromJson(res.data as Map<String, dynamic>);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<List<ArchiveListItem>> archiveList({String? search, DateTime? from, DateTime? to, int? documentTypeId, int? entityId}) async {
    final q = <String, dynamic>{};
    if (search != null && search.isNotEmpty) q['search'] = search;
    if (from != null) q['from'] = from.toIso8601String();
    if (to != null) q['to'] = to.toIso8601String();
    if (documentTypeId != null) q['documentTypeId'] = documentTypeId;
    if (entityId != null) q['entityId'] = entityId;
    return (await _get('/archive', query: q) as List).map((e) => ArchiveListItem.fromJson(e)).toList();
  }

  Future<ArchiveDetail> archiveGet(int id) async =>
      ArchiveDetail.fromJson(await _get('/archive/$id'));

  Future<ArchiveDetail> createArchive(Map<String, dynamic> body) async =>
      ArchiveDetail.fromJson(await _post('/archive', body));

  Future<ArchiveDetail> updateArchive(int id, Map<String, dynamic> body) async =>
      ArchiveDetail.fromJson(await _put('/archive/$id', body));

  Future<void> deleteArchive(int id) => _delete('/archive/$id');

  // ---------- المرفقات ----------
  Future<List<AttachmentModel>> archiveAttachments(int id) async =>
      (await _get('/archive/$id/attachments') as List).map((e) => AttachmentModel.fromJson(e)).toList();

  Future<AttachmentModel> uploadArchiveAttachment(int id, Uint8List bytes, String filename) async {
    final form = FormData.fromMap({'file': MultipartFile.fromBytes(bytes, filename: filename)});
    try {
      final res = await _dio.post('/archive/$id/attachments', data: form);
      return AttachmentModel.fromJson(res.data);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// [inline] للعرض داخل البرنامج — انظر [downloadIncomingAttachment].
  Future<Uint8List> downloadAttachment(int id, {bool inline = false}) async {
    try {
      final res = await _dio.get<List<int>>(
        '/attachments/$id',
        queryParameters: inline ? const {'inline': 'true'} : null,
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<void> deleteAttachment(int id) => _delete('/attachments/$id');

  // ---------- التقارير ----------
  Map<String, dynamic> _reportQuery(DateTime? from, DateTime? to, int? entityId, String source) {
    final q = <String, dynamic>{'source': source};
    if (from != null) q['from'] = from.toIso8601String();
    if (to != null) q['to'] = to.toIso8601String();
    if (entityId != null) q['entityId'] = entityId;
    return q;
  }

  Future<FinancialReport> financialReport({DateTime? from, DateTime? to, int? entityId, String source = 'All'}) async =>
      FinancialReport.fromJson(await _get('/reports/financial', query: _reportQuery(from, to, entityId, source)));

  Future<Uint8List> financialReportFile(String format, {DateTime? from, DateTime? to, int? entityId, String source = 'All'}) async {
    try {
      final res = await _dio.get<List<int>>('/reports/financial/$format',
          queryParameters: _reportQuery(from, to, entityId, source),
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// يومٌ بلا وقت — عقد التقارير يعامل `from`/`to` **يومين لا لحظتين**، وإرسال الوقت
  /// معهما يجعل «من اليوم» تعني «من هذه اللحظة» فيختفي عملُ الصباح.
  ///
  /// 🔴 **وتستعمله المهام كذلك لمواعيدها** (ADR-037): `dueDate` **يومٌ لا لحظة**، و
  /// `toIso8601String()` على تاريخٍ محليّ يُلحق إزاحةً فيقرؤه الخادم لحظةً ويحوّلها —
  /// **فينزلق اليوم**. وهذه الصيغة بلا وقتٍ أصلاً، فلا منطقةَ تُلحق بها.
  String _dayOnly(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  // ---------- تقرير النشاط (ADR-031) ----------
  //
  // ⚠️ **رئيس الشركة فأعلى فقط** — الخادم يردّ 403 لغيرهم مهما ملكوا من أقسام. والواجهة
  //    تُخفي التبويب بالحارس نفسه (`canSeeActivityReport`) لئلا يُقاد المستخدم إلى شاشة تردّ 403.

  Map<String, dynamic> _activityQuery(
      DateTime? from, DateTime? to, int? userId, String? action, String? entityType, int take) {
    final q = <String, dynamic>{'take': take};
    if (from != null) q['from'] = _dayOnly(from);
    if (to != null) q['to'] = _dayOnly(to);
    if (userId != null) q['userId'] = userId;
    if (action != null && action.isNotEmpty) q['action'] = action;
    if (entityType != null && entityType.isNotEmpty) q['entityType'] = entityType;
    return q;
  }

  Future<ActivityReport> activityReport(
          {DateTime? from, DateTime? to, int? userId, String? action, String? entityType, int take = 500}) async =>
      ActivityReport.fromJson(
          await _get('/reports/activity', query: _activityQuery(from, to, userId, action, entityType, take)));

  Future<Uint8List> activityReportFile(String format,
      {DateTime? from, DateTime? to, int? userId, String? action, String? entityType, int take = 500}) async {
    try {
      final res = await _dio.get<List<int>>('/reports/activity/$format',
          queryParameters: _activityQuery(from, to, userId, action, entityType, take),
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<AuditVocabulary> auditVocabulary() async =>
      AuditVocabulary.fromJson(await _get('/reports/activity/vocabulary'));

  // ---------- التقارير التفصيلية ----------

  Map<String, dynamic> _outgoingDetailQuery(DateTime? from, DateTime? to, int? entityId, String? status) {
    final q = <String, dynamic>{};
    if (from != null) q['from'] = _dayOnly(from);
    if (to != null) q['to'] = _dayOnly(to);
    if (entityId != null) q['entityId'] = entityId;
    if (status != null && status.isNotEmpty) q['status'] = status;
    return q;
  }

  /// تقرير الترقيم (ADR-070) — [show]: `Attention` · `Gaps` · `Deleted` · `Reused` · `Manual` · `All`.
  Future<NumberingReport> numberingReport({required String kind, int? year, String show = 'Attention'}) async =>
      NumberingReport.fromJson(await _get('/reports/numbering', query: {'kind': kind, 'year': ?year, 'show': show}));

  Future<Uint8List> numberingFile(String format, {required String kind, int? year, String show = 'Attention'}) async {
    try {
      final res = await _dio.get<List<int>>('/reports/numbering/$format',
          queryParameters: {'kind': kind, 'year': ?year, 'show': show},
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<OutgoingDetailReport> outgoingDetailReport(
          {DateTime? from, DateTime? to, int? entityId, String? status}) async =>
      OutgoingDetailReport.fromJson(
          await _get('/reports/outgoing-detail', query: _outgoingDetailQuery(from, to, entityId, status)));

  Future<Uint8List> outgoingDetailFile(String format,
      {DateTime? from, DateTime? to, int? entityId, String? status}) async {
    try {
      final res = await _dio.get<List<int>>('/reports/outgoing-detail/$format',
          queryParameters: _outgoingDetailQuery(from, to, entityId, status),
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Map<String, dynamic> _archiveDetailQuery(String? search, int? year, int? month, int? departmentId, String? source) {
    final q = <String, dynamic>{};
    if (search != null && search.isNotEmpty) q['search'] = search;
    if (year != null) q['year'] = year;
    if (month != null) q['month'] = month;
    if (departmentId != null) q['departmentId'] = departmentId;
    if (source != null && source.isNotEmpty && source != 'All') q['source'] = source;
    return q;
  }

  Future<ArchiveDetailReport> archiveDetailReport(
          {String? search, int? year, int? month, int? departmentId, String? source}) async =>
      ArchiveDetailReport.fromJson(await _get('/reports/archive-detail',
          query: _archiveDetailQuery(search, year, month, departmentId, source)));

  Future<Uint8List> archiveDetailFile(String format,
      {String? search, int? year, int? month, int? departmentId, String? source}) async {
    try {
      final res = await _dio.get<List<int>>('/reports/archive-detail/$format',
          queryParameters: _archiveDetailQuery(search, year, month, departmentId, source),
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  // ---------- النسخ الاحتياطي ----------
  Future<BackupScheduleModel> backupSchedule() async =>
      BackupScheduleModel.fromJson(await _get('/backup/schedule'));

  Future<BackupScheduleModel> updateBackupSchedule(String frequency, bool enabled, int hour) async =>
      BackupScheduleModel.fromJson(await _put('/backup/schedule', {'frequency': frequency, 'enabled': enabled, 'hour': hour}));

  Future<List<BackupRecordModel>> backupList() async =>
      (await _get('/backup') as List).map((e) => BackupRecordModel.fromJson(e)).toList();

  // ⚙️ **العمليات الطويلة تبدأ ولا تنتظر** (حدّ Cloudflare ~100 ثانية): كلٌّ منها يعود
  //    **فوراً** بحالة عمليةٍ خلفية، والشاشة تتابعها بـ`watchJob`. ولهذا لم تعد هنا مهلٌ
  //    بالساعات — كانت تنتظر ردّاً يقطعه Cloudflare قبلها بكثير.

  /// يبدأ نسخةً احتياطية **كاملة** في الخلفية.
  Future<JobInfo> backupRun() async => JobInfo.fromJson(await _post('/backup/run', null));

  /// يبدأ استعادة نسخةٍ في الخلفية — عملية تدميرية.
  /// Hint: الخادم يأخذ نسخة أمان تلقائياً ثم يدخل وضع صيانة، فتُرفض بقية الطلبات بـ 503.
  ///       **كلمة التأكيد تُفحص فوراً** — الخطأ فيها يعود 400 قبل أن يبدأ شيء.
  Future<JobInfo> backupRestore(int id, {String? secret}) async => JobInfo.fromJson(
      await _post('/backup/$id/restore', {'confirmation': kRestoreConfirmation, 'secret': ?secret}));

  /// حالة عمليةٍ خلفية.
  Future<JobInfo> job(String id) async => JobInfo.fromJson(await _get('/system/jobs/$id'));

  /// العملية الجارية الآن (إن وُجدت) — لتستأنف الشاشة متابعتها بعد إعادة التحميل.
  Future<JobInfo?> currentJob() async {
    final data = await _get('/system/jobs/current');
    return data is Map<String, dynamic> ? JobInfo.fromJson(data) : null;
  }

  /// هل الخادم في وضع الصيانة؟ — **نقطةٌ عامّة بلا رمز** عمداً (انظر `watchJob`).
  Future<bool> isUnderMaintenance() async {
    final data = await _get('/system/status');
    return data is Map && data['maintenance'] == true;
  }

  // ---------- إيقاف النظام وشريط الإعلان (ADR-050) ----------

  /// حالة النظام — عامّةٌ بلا رمز، والشريط فيها للمصادَق وحده.
  Future<SystemStatusInfo> systemStatus() async =>
      SystemStatusInfo.fromJson(await _get('/system/status') as Map<String, dynamic>);

  /// «حول النظام» — إصدار الخادم والـcommit وآخر مهاجرة (ADR-054). للمصادَق.
  Future<SystemAboutInfo> systemAbout() async =>
      SystemAboutInfo.fromJson(await _get('/system/about') as Map<String, dynamic>);

  /// لوحة التحكّم — للسوبر أدمن.
  Future<SystemControlInfo> systemControl() async =>
      SystemControlInfo.fromJson(await _get('/system/control') as Map<String, dynamic>);

  Future<SystemControlInfo> setLockdown({required bool active, String? message}) async =>
      SystemControlInfo.fromJson(
          await _put('/system/lockdown', {'active': active, 'message': message}) as Map<String, dynamic>);

  Future<SystemControlInfo> setAnnouncement(
          {required bool visible, String? text, required AnnouncementKind kind}) async =>
      SystemControlInfo.fromJson(await _put('/system/announcement',
          {'visible': visible, 'text': text, 'kind': announcementKindWire(kind)}) as Map<String, dynamic>);

  /// القائمة البيضاء (ADR-071) — للسوبر أدمن.
  Future<NetworkAccessInfo> networkAccess() async =>
      NetworkAccessInfo.fromJson(await _get('/system/network') as Map<String, dynamic>);

  Future<NetworkAccessInfo> setNetworkAccess(
          {required String mode, required List<NetworkEntryInfo> entries, required List<String> remoteUsers,
          bool? autoOffice}) async =>
      NetworkAccessInfo.fromJson(await _put('/system/network', {
        'mode': mode,
        'entries': [for (final e in entries) {'value': e.value, 'note': e.note}],
        'remoteUsers': remoteUsers,
        if (autoOffice != null) 'autoOffice': autoOffice,
      }) as Map<String, dynamic>);

  /// مدّة قفل الشاشة العامّة بالدقائق — `0` يوقفه (ADR-069).
  Future<SystemControlInfo> setIdleLock(int minutes) async => SystemControlInfo.fromJson(
      await _put('/system/idle-lock', {'minutes': minutes}) as Map<String, dynamic>);

  /// [lockdown] يختار القائمة: نصوص الإيقاف أو نصوص الشريط (منفصلتان).
  Future<SystemControlInfo> addSavedText({required bool lockdown, required String text}) async =>
      SystemControlInfo.fromJson(await _post('/system/saved-texts',
          {'kind': lockdown ? 'Lockdown' : 'Announcement', 'text': text}) as Map<String, dynamic>);

  Future<SystemControlInfo> removeSavedText({required bool lockdown, required String text}) async {
    try {
      final res = await _dio.delete('/system/saved-texts',
          queryParameters: {'kind': lockdown ? 'Lockdown' : 'Announcement', 'text': text});
      return SystemControlInfo.fromJson(res.data as Map<String, dynamic>);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<Uint8List> backupDownload(int id) async {
    try {
      // ⚠️ **مهلةٌ واسعة للتنزيل**: الخادم يرسل الملف **تدفّقاً** الآن، فالزمن زمنُ حجمه
      //    على سرعة الاتصال — ومهلة الـ30 ثانية الافتراضية تقطع نسخةً كبيرة في منتصفها.
      final res = await _dio.get<List<int>>('/backup/$id/download',
          options: Options(responseType: ResponseType.bytes, receiveTimeout: const Duration(hours: 2)));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// تغطية النسخ — عمر آخر نسخة **كاملة** ومدى إلحاح أخذ واحدة (ADR-020).
  Future<BackupCoverage> backupCoverage() async =>
      BackupCoverage.fromJson(await _get('/backup/coverage') as Map<String, dynamic>);

  /// يبدأ **مرآةً كاملة** إلى مسار على السيرفر (قرص خارجي عادةً) — تُضيف ولا تُكرّر.
  /// والمسار يُفحص فوراً (مسارٌ مرفوض ⇒ 400 قبل أن يبدأ شيء).
  Future<JobInfo> backupMirror(String targetPath) async =>
      JobInfo.fromJson(await _post('/backup/mirror', {'targetPath': targetPath}));

  /// يبدأ الاستعادة من مرآة — تدميرية، بنفس كلمة تأكيد الاستعادة العادية.
  // ── استعادة نسخةٍ من جهاز المستخدم (ADR-055): رفعٌ بقطع ثم فحصٌ خلفيّ ──

  /// يبدأ الرفع — الخادم يفحص الاسم والحجم ومساحة القرص **قبل** أوّل بايت.
  Future<BackupUploadSession> backupUploadStart(String fileName, int sizeBytes) async =>
      BackupUploadSession.fromJson(
          await _post('/backup/uploads', {'fileName': fileName, 'sizeBytes': sizeBytes}) as Map<String, dynamic>);

  /// قطعةٌ بالترتيب — بايتاتٌ خامّ. ⚠️ **مهلةٌ طويلة لهذا الطلب وحده**: 32 ميغا على خطٍّ بطيء
  /// تتجاوز الافتراض (30 ثانية) فيُقطع رفعٌ سليم.
  Future<BackupUploadSession> backupUploadChunk(String uploadId, int index, Uint8List bytes) async {
    try {
      final res = await _dio.put('/backup/uploads/$uploadId/chunks/$index',
          data: bytes,
          options: Options(
            contentType: 'application/octet-stream',
            sendTimeout: const Duration(minutes: 10),
            receiveTimeout: const Duration(minutes: 10),
          ));
      return BackupUploadSession.fromJson(res.data as Map<String, dynamic>);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// اكتمل الرفع — الفحص يجري في الخلفية ويُتابَع كغيره (ADR-049).
  Future<JobInfo> backupUploadComplete(String uploadId, {String? secret}) async => JobInfo.fromJson(
      await _post('/backup/uploads/$uploadId/complete', secret == null ? null : {'secret': secret}));

  // ---------- تشفير النسخ والفلاش (ADR-072) ----------
  Future<BackupEncryptionInfo> backupEncryption() async =>
      BackupEncryptionInfo.fromJson(await _get('/backup/encryption') as Map<String, dynamic>);

  /// يعيد رمز الاسترداد — **مرّةً واحدة**؛ ولا يبدأ التشفير حتى [backupEncryptionConfirm].
  Future<String> backupEncryptionPrepare(String accountPassword, String password) async =>
      (await _post('/backup/encryption/prepare', {'accountPassword': accountPassword, 'password': password})
          as Map<String, dynamic>)['recoveryCode'] as String;

  Future<void> backupEncryptionConfirm(String codeTail) => _post('/backup/encryption/confirm', {'codeTail': codeTail});

  Future<void> backupEncryptionChangePassword(String currentSecret, String newPassword) =>
      _post('/backup/encryption/password', {'currentSecret': currentSecret, 'newPassword': newPassword});

  /// `password` أو `recovery` — ويرمي إن كان خاطئاً.
  Future<String> backupEncryptionTest(String secret) async =>
      (await _post('/backup/encryption/test', {'secret': secret}) as Map<String, dynamic>)['kind'] as String;

  Future<void> backupEncryptionDisable(String accountPassword) =>
      _post('/backup/encryption/disable', {'accountPassword': accountPassword});

  Future<List<BackupDriveInfo>> backupDrives() async =>
      [for (final d in await _get('/backup/drives') as List) BackupDriveInfo.fromJson(d)];

  Future<JobInfo> backupCopyToDrive(String root, {required bool full}) async =>
      JobInfo.fromJson(await _post('/backup/drives/copy', {'root': root, 'full': full}));

  /// يُلغي رفعاً — أفضل جهد (الخادم يحذف المتروك بعد يومٍ أيضاً).
  Future<void> backupUploadAbort(String uploadId) => _delete('/backup/uploads/$uploadId');

  Future<JobInfo> backupRestoreFromMirror(String sourcePath) async => JobInfo.fromJson(
      await _post('/backup/mirror/restore', {'sourcePath': sourcePath, 'confirmation': kRestoreConfirmation}));

  // ---------- المستخدمون والتفويض ----------
  Future<List<UserModel>> users() async =>
      (await _get('/users') as List).map((e) => UserModel.fromJson(e)).toList();

  Future<UserModel> createUser(Map<String, dynamic> body) async =>
      UserModel.fromJson(await _post('/users', body));

  Future<UserModel> updateUser(int id, Map<String, dynamic> body) async =>
      UserModel.fromJson(await _put('/users/$id', body));

  Future<void> resetPassword(int id, String newPassword) =>
      _post('/users/$id/reset-password', {'newPassword': newPassword});

  Future<List<DelegationModel>> delegations() async =>
      (await _get('/delegations') as List).map((e) => DelegationModel.fromJson(e)).toList();

  Future<void> createDelegation(int toUserId, DateTime start, DateTime? end) =>
      _post('/delegations', {
        'toUserId': toUserId,
        'startDate': start.toIso8601String(),
        'endDate': end?.toIso8601String(),
      });

  Future<void> revokeDelegation(int id) => _delete('/delegations/$id');

  /// تصدير الكتاب إلى Word (‎.docx‎) — يعمل للمسودّة والمعتمد معاً
  /// (المسودّة تُصدَّر بالرقم «(مسودّة)» بدل الرقم الرسمي).
  Future<Uint8List> outgoingWord(int id) async {
    try {
      final res = await _dio.get<List<int>>('/outgoing/$id/word',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<Uint8List> outgoingPdf(int id) async {
    try {
      final res = await _dio.get<List<int>>('/outgoing/$id/pdf',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<Uint8List> previewDraftPdf(int id) async {
    try {
      final res = await _dio.get<List<int>>('/outgoing/$id/preview-draft',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  // ---------- الموظفون (ADR-023) ----------
  Future<List<EmployeeListItem>> employees({bool? activeOnly, String? search}) async {
    final q = <String, dynamic>{};
    if (activeOnly != null) q['activeOnly'] = activeOnly;
    if (search != null && search.isNotEmpty) q['search'] = search;
    return (await _get('/employees', query: q) as List)
        .map((e) => EmployeeListItem.fromJson(e)).toList();
  }

  Future<EmployeeDetail> employee(int id) async =>
      EmployeeDetail.fromJson(await _get('/employees/$id'));

  Future<EmployeeDetail> createEmployee(
          Map<String, dynamic> profile, Map<String, dynamic> employment) async =>
      EmployeeDetail.fromJson(
          await _post('/employees', {'profile': profile, 'employment': employment}));

  Future<EmployeeDetail> updateEmployee(int id, Map<String, dynamic> profile) async =>
      EmployeeDetail.fromJson(await _put('/employees/$id', profile));

  /// إسناد الموظف للشركة **الفعّالة** أو تحديث شروط عمله فيها.
  Future<void> saveEmployment(int id, Map<String, dynamic> employment) =>
      _put('/employees/$id/employment', employment);

  Future<void> terminateEmployee(int id, DateTime date, String reason, String? notes) =>
      _post('/employees/$id/terminate', {
        'terminationDate': date.toIso8601String(),
        'reason': reason,
        'notes': notes,
      });

  Future<void> deleteEmployee(int id) => _delete('/employees/$id');

  /// شروط عمله في شركةٍ أخرى لتعبئة نموذج الإسناد — `null` إن لم توجد (ADR-028).
  Future<EmploymentTemplate?> employmentTemplate(int id) async {
    final data = jsonObjectOrNull(await _get('/employees/$id/employment-template'));
    return data == null ? null : EmploymentTemplate.fromJson(data);
  }

  /// **فكّ إسناده عن الشركة الفعّالة** — لا حذفَ ملفّه (ADR-028).
  Future<void> unlinkEmployee(int id, {String? notes}) =>
      _delete('/employees/$id/employment'
          '${notes != null && notes.trim().isNotEmpty ? '?notes=${Uri.encodeQueryComponent(notes.trim())}' : ''}');

  /// مَن فُكّ إسنادهم عن الشركة الفعّالة.
  Future<List<EmployeeListItem>> unlinkedEmployees() async =>
      (await _get('/employees/unlinked') as List)
          .map((e) => EmployeeListItem.fromJson(e)).toList();

  /// البحث عن موظف قائم قبل إنشاء ملفّ ثانٍ له — يعيد `null` إن لم يوجد.
  Future<ExistingEmployeeHint?> lookupEmployee(String nationalId) async {
    final data = jsonObjectOrNull(await _get('/employees/lookup', query: {'nationalId': nationalId}));
    return data == null ? null : ExistingEmployeeHint.fromJson(data);
  }

  /// سجلّ رواتبه — [year] غير فارغة ⇒ **أشهر تلك السنة كاملةً** بلا قصّ (الدفعة د).
  Future<List<SalaryHistoryItem>> salaryHistory(int id, {int take = 12, int? year}) async =>
      (await _get('/employees/$id/salary-history',
              query: {'take': take, if (year != null) 'year': year}) as List)
          .map((e) => SalaryHistoryItem.fromJson(e)).toList();

  /// سنوات رواتبه — الأحدث أولاً، لأزرار الفلترة.
  Future<List<int>> salaryYears(int id) async =>
      (await _get('/employees/$id/salary-years') as List).map((e) => e as int).toList();

  /// صورة الموظف بالتوكن — الويب لا يمرّر الترويسات مع `Image.network`، فتُجلب بايتاتٍ.
  Future<Uint8List> employeePhoto(int id) async {
    try {
      final res = await _dio.get<List<int>>('/employees/$id/photo',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<void> uploadEmployeePhoto(int id, String fileName, List<int> bytes) async {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });
    try {
      await _dio.post('/employees/$id/photo', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// مستمسكات الموظف (هوية · عقد · شهادات) — `OwnerType.Employee`.
  Future<List<AttachmentModel>> employeeAttachments(int id) async =>
      (await _get('/employees/$id/attachments') as List)
          .map((e) => AttachmentModel.fromJson(e)).toList();

  Future<void> uploadEmployeeAttachment(int id, String fileName, List<int> bytes) async {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });
    try {
      await _dio.post('/employees/$id/attachments', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// بايتات مستمسكٍ للعرض داخل البرنامج — `inline` بالنوع الحقيقي (مبدأ ADR-019).
  Future<Uint8List> employeeAttachmentBytes(int id, int attachmentId) async {
    try {
      final res = await _dio.get<List<int>>(
        '/employees/$id/attachments/$attachmentId/download',
        queryParameters: {'inline': true},
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  // ---------- الرواتب ----------
  Future<List<PayrollYear>> payrollYears() async =>
      (await _get('/payroll/years') as List).map((e) => PayrollYear.fromJson(e)).toList();

  Future<List<PayrollMonth>> payrollMonths(int year) async =>
      (await _get('/payroll/years/$year/months') as List)
          .map((e) => PayrollMonth.fromJson(e)).toList();

  /// الكشف، أو `null` إن لم يُنشأ بعد.
  Future<PayrollPeriodModel?> payrollPeriod(int year, int month) async {
    final data = jsonObjectOrNull(await _get('/payroll/periods/$year/$month'));
    return data == null ? null : PayrollPeriodModel.fromJson(data);
  }

  /// توليد **تراكميّ**: يضيف الناقص ولا يمسّ سطراً قائماً → `{added, existing, skipped}`.
  /// توليد/إضافة موظفين — و[amendmentReason] إلزاميّ إن كان الشهر مُسدَّداً (ADR-026).
  Future<Map<String, dynamic>> generatePayroll(int year, int month,
          {String? amendmentReason}) async =>
      Map<String, dynamic>.from(await _post('/payroll/periods/$year/$month',
          {'amendmentReason': amendmentReason}));

  Future<PayrollPeriodModel> updatePayrollSettings(
    int year, int month, {
    required String rowVersion,
    double? exchangeRate,
    required String workingDaysMode,
    required int workingDays,
    String? notes,
    String? amendmentReason,
  }) async =>
      PayrollPeriodModel.fromJson(await _put('/payroll/periods/$year/$month', {
        'rowVersion': rowVersion,
        'exchangeRate': exchangeRate,
        'workingDaysMode': workingDaysMode,
        'workingDays': workingDays,
        'amendmentReason': amendmentReason,
        'notes': notes,
      }));

  /// حفظ السطور دفعةً. ⚠️ **بلا صافٍ** — الخادم يحسبه ويتجاهل ما يرسله العميل.
  Future<PayrollPeriodModel> savePayrollEntries(
          int year, int month, String rowVersion, List<Map<String, dynamic>> entries,
          {String? amendmentReason}) async =>
      PayrollPeriodModel.fromJson(await _put('/payroll/periods/$year/$month/entries', {
        'rowVersion': rowVersion,
        'entries': entries,
        'amendmentReason': amendmentReason,
      }));

  Future<void> payPayroll(
    int year, int month, {
    required String rowVersion,
    required DateTime paidAt,
    int? outgoingBookId,
    String? manualBookNumber,
    String? notes,
  }) =>
      _post('/payroll/periods/$year/$month/pay', {
        'rowVersion': rowVersion,
        'paidAt': paidAt.toIso8601String(),
        'outgoingBookId': outgoingBookId,
        'manualBookNumber': manualBookNumber,
        'notes': notes,
      });

  /// إجازاتٌ محسومة تنتظر البتّ في كشف الشهر (ADR-036).
  Future<List<LeaveDeductionHint>> leaveDeductions(int year, int month) async =>
      (await _get('/payroll/periods/$year/$month/leave-deductions') as List)
          .map((e) => LeaveDeductionHint.fromJson(e))
          .toList();

  /// يطبّق الحسم على سطر الراتب — الأيام تبقى قابلةً للتعديل بعده.
  Future<void> applyLeaveDeduction(int year, int month, LeaveDeductionHint h) =>
      _post('/payroll/periods/$year/$month/leave-deductions/apply',
          {'leaveId': h.leaveId, 'leaveYear': h.leaveYear, 'leaveMonth': h.leaveMonth});

  /// صرف النظر عن الحسم — بتٌّ صريح لا يمسّ رقماً.
  Future<void> waiveLeaveDeduction(int year, int month, LeaveDeductionHint h, String? notes) =>
      _post('/payroll/periods/$year/$month/leave-deductions/waive', {
        'leaveId': h.leaveId,
        'leaveYear': h.leaveYear,
        'leaveMonth': h.leaveMonth,
        'notes': notes,
      });

  Future<void> deletePayrollPeriod(int year, int month) =>
      _delete('/payroll/periods/$year/$month');

  Future<void> deletePayrollYear(int year) => _delete('/payroll/years/$year');

  /// مَن صُرف راتبه من شركة أخرى هذا الشهر (ADR-024) — قراءة خالصة.
  Future<List<ExternalPaymentHint>> externalPayments(int year, int month) async =>
      (await _get('/payroll/periods/$year/$month/external-payments') as List)
          .map((e) => ExternalPaymentHint.fromJson(e)).toList();

  Future<void> confirmExternalPayment(int entryId) =>
      _post('/payroll/entries/$entryId/confirm-external', null);

  /// كل مَن يعمل في أكثر من شركة في هذا الكشف — **لا مَن صُرف له فقط** (ADR-028).
  Future<List<DualCompanyRow>> dualCompany(int year, int month) async =>
      (await _get('/payroll/periods/$year/$month/dual-company') as List)
          .map((e) => DualCompanyRow.fromJson(e)).toList();

  /// قرار: يُصرف من هذه الشركة رغم عمله في شركةٍ أخرى.
  Future<void> confirmPayHere(int entryId) =>
      _post('/payroll/entries/$entryId/confirm-here', null);

  /// ملفّ من مخرجات الكشف: `excel` · `pdf` · `receipts`.
  Future<Uint8List> payrollFile(int year, int month, String kind, {int? employeeId}) async {
    try {
      final res = await _dio.get<List<int>>('/payroll/periods/$year/$month/$kind',
          queryParameters: employeeId != null ? {'employeeId': employeeId} : null,
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  // ---------- الإجازات وسجلّ التغييرات ونهاية الخدمة (الدفعة ٢) ----------
  Future<List<LeaveModel>> leaves(int employeeId) async =>
      (await _get('/employees/$employeeId/leaves') as List)
          .map((e) => LeaveModel.fromJson(e)).toList();

  Future<LeaveModel> addLeave(int employeeId, Map<String, dynamic> body) async =>
      LeaveModel.fromJson(await _post('/employees/$employeeId/leaves', body));

  /// ⚠️ `deductFromSalary` **يُرسل فقط حين يُقرَّر** (ADR-033): `null` تُبقي المسجَّل كما
  /// هو — وهو الصواب لسطرٍ أدخله كاتب الشؤون بقراره. والطلب الذاتيّ وحده يحتاج القرار.
  Future<LeaveModel> reviewLeave(int leaveId, bool approve, String? notes,
          {bool? deductFromSalary}) async =>
      LeaveModel.fromJson(await _patch('/employees/leaves/$leaveId', {
        'approve': approve,
        'notes': notes,
        if (deductFromSalary != null) 'deductFromSalary': deductFromSalary,
      }));

  Future<void> deleteLeave(int leaveId) => _delete('/employees/leaves/$leaveId');

  Future<List<EmployeeLogItem>> employeeLog(int employeeId) async =>
      (await _get('/employees/$employeeId/log') as List)
          .map((e) => EmployeeLogItem.fromJson(e)).toList();

  /// مكافآت نهاية الخدمة **المقترَحة** لمن انتهت خدمتهم في هذا الشهر.
  Future<List<EndOfServiceSuggestion>> endOfServiceSuggestions(int year, int month) async =>
      (await _get('/payroll/periods/$year/$month/end-of-service') as List)
          .map((e) => EndOfServiceSuggestion.fromJson(e)).toList();

  // ---------- إعدادات الموظفين ----------
  Future<HrSettingsModel> hrSettings() async =>
      HrSettingsModel.fromJson(await _get('/hr/settings'));

  Future<HrSettingsModel> updateHrSettings(
    String mode,
    int days, {
    bool endOfServiceEnabled = false,
    String endOfServiceRatio = 'MonthPerYear',
    int? endOfServiceCustomDays,
  }) async =>
      HrSettingsModel.fromJson(await _put('/hr/settings', {
        'defaultWorkingDaysMode': mode,
        'defaultWorkingDays': days,
        'endOfServiceEnabled': endOfServiceEnabled,
        'endOfServiceRatio': endOfServiceRatio,
        'endOfServiceCustomDays': endOfServiceCustomDays,
      }));

  Future<HrSummary> hrSummary() async => HrSummary.fromJson(await _get('/hr/summary'));

  /// الإجازات المعلّقة في الشركة الفعّالة **مع أصحابها** — تجيب «مَن ينتظر؟».
  // ── تعديل الشهر المُسدَّد وإيصالاته الموقَّعة (ADR-026) ──

  /// سجلّ تعديلات الشهر بعد التسديد — الأحدث أولاً.
  Future<List<PayrollAmendment>> payrollAmendments(int year, int month) async =>
      (await _get('/payroll/periods/$year/$month/amendments') as List)
          .map((e) => PayrollAmendment.fromJson(e)).toList();

  Future<List<SignedReceipt>> signedReceipts(int entryId) async =>
      (await _get('/payroll/entries/$entryId/receipts') as List)
          .map((e) => SignedReceipt.fromJson(e)).toList();

  Future<void> uploadSignedReceipt(int entryId, String fileName, List<int> bytes) async {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });
    try {
      await _dio.post('/payroll/entries/$entryId/receipts', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// «رفض»: تعديل الشهر لا يمسّ هذا الموظف، وإيصاله باقٍ صحيحاً.
  Future<void> acknowledgeReceipt(int entryId) =>
      _post('/payroll/entries/$entryId/receipts/acknowledge', null);

  Future<Uint8List> signedReceiptBytes(int entryId, int attachmentId) async {
    try {
      final res = await _dio.get<List<int>>(
        '/payroll/entries/$entryId/receipts/$attachmentId/download',
        queryParameters: {'inline': true},
        options: Options(responseType: ResponseType.bytes),
      );
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<List<PendingLeave>> pendingLeaves() async =>
      (await _get('/hr/leaves/pending') as List)
          .map((e) => PendingLeave.fromJson(e)).toList();

  // ---------- ربط البطاقة بحساب النظام (ADR-033) ----------

  Future<List<LinkableUser>> linkableUsers() async =>
      (await _get('/employees/linkable-users') as List)
          .map((e) => LinkableUser.fromJson(e)).toList();

  Future<EmployeeDetail> linkEmployeeUser(int employeeId, int userId) async =>
      EmployeeDetail.fromJson(
          await _put('/employees/$employeeId/user', {'userId': userId}));

  Future<EmployeeDetail> unlinkEmployeeUser(int employeeId) async =>
      EmployeeDetail.fromJson(await _deleteReturnData('/employees/$employeeId/user'));

  // ---------- البروفايل الشخصي (ADR-033) ----------

  Future<MyProfile> myProfile() async => MyProfile.fromJson(await _get('/profile'));

  /// صورتي بالتوكن — نظير `employeePhoto`؛ الويب لا يمرّر الترويسات مع `Image.network`.
  Future<Uint8List> myPhoto() async {
    try {
      final res = await _dio.get<List<int>>('/profile/photo',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// أُغيّر صورتي بنفسي (ADR-035) — **بلا معرّف**: الخادم يشتقّ بطاقتي من جلستي.
  Future<void> uploadMyPhoto(String fileName, List<int> bytes) async {
    final form = FormData.fromMap({
      'file': MultipartFile.fromBytes(bytes, filename: fileName),
    });
    try {
      await _dio.post('/profile/photo', data: form);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<List<LeaveModel>> myLeaves() async =>
      (await _get('/profile/leaves') as List).map((e) => LeaveModel.fromJson(e)).toList();

  /// ⚠️ **بلا `requiresApproval` وبلا `deductFromSalary`** — الخادم يفرض الأولى والمراجع
  /// يقرّر الثانية. إرسالُهما من هنا كان سيعني أن الموظف يمنح نفسه إجازةً بلا حسم.
  Future<LeaveModel> requestLeave(Map<String, dynamic> body) async =>
      LeaveModel.fromJson(await _post('/profile/leaves', body));

  Future<void> cancelMyLeave(int leaveId) => _delete('/profile/leaves/$leaveId');

  Future<List<MyPayslip>> myPayslips({int? year}) async =>
      (await _get('/profile/payslips',
              query: year == null ? null : {'year': year}) as List)
          .map((e) => MyPayslip.fromJson(e)).toList();

  Future<Uint8List> myReceipt(int periodId) async {
    try {
      final res = await _dio.get<List<int>>('/profile/payslips/$periodId/receipt',
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  // ---------- المهام (ADR-037) ----------

  /// قائمة المهام مع فلاترها وترقيم صفحاتها.
  Future<TaskPage> tasks({
    String? status, String? priority, int? departmentId, int? assignedTo, int? createdBy,
    DateTime? dueFrom, DateTime? dueTo, bool? isOverdue, bool mineOnly = false,
    String? search, int page = 1, int pageSize = 25,
  }) async {
    final q = <String, dynamic>{'page': page, 'pageSize': pageSize};
    if (status != null) q['status'] = status;
    if (priority != null) q['priority'] = priority;
    if (departmentId != null) q['departmentId'] = departmentId;
    if (assignedTo != null) q['assignedTo'] = assignedTo;
    if (createdBy != null) q['createdBy'] = createdBy;
    if (dueFrom != null) q['dueFrom'] = _dayOnly(dueFrom);
    if (dueTo != null) q['dueTo'] = _dayOnly(dueTo);
    if (isOverdue != null) q['isOverdue'] = isOverdue;
    if (mineOnly) q['mineOnly'] = true;
    if (search != null && search.isNotEmpty) q['search'] = search;
    return TaskPage.fromJson(await _get('/tasks', query: q) as Map<String, dynamic>);
  }

  /// فلتر تقرير المهام — **نفسُ فلتر القائمة** بلا تقسيم صفحات (الدفعة ٧).
  Map<String, dynamic> _taskReportQuery(
      String? status, String? priority, int? departmentId, int? assignedTo,
      DateTime? dueFrom, DateTime? dueTo, bool? isOverdue, String? search) {
    final q = <String, dynamic>{};
    if (status != null) q['status'] = status;
    if (priority != null) q['priority'] = priority;
    if (departmentId != null) q['departmentId'] = departmentId;
    if (assignedTo != null) q['assignedTo'] = assignedTo;
    if (dueFrom != null) q['dueFrom'] = _dayOnly(dueFrom);
    if (dueTo != null) q['dueTo'] = _dayOnly(dueTo);
    if (isOverdue != null) q['isOverdue'] = isOverdue;
    if (search != null && search.isNotEmpty) q['search'] = search;
    return q;
  }

  Future<TaskDetailReport> tasksDetailReport({
    String? status, String? priority, int? departmentId, int? assignedTo,
    DateTime? dueFrom, DateTime? dueTo, bool? isOverdue, String? search,
  }) async =>
      TaskDetailReport.fromJson(await _get('/reports/tasks-detail',
          query: _taskReportQuery(status, priority, departmentId, assignedTo,
              dueFrom, dueTo, isOverdue, search)) as Map<String, dynamic>);

  Future<Uint8List> tasksDetailFile(String format, {
    String? status, String? priority, int? departmentId, int? assignedTo,
    DateTime? dueFrom, DateTime? dueTo, bool? isOverdue, String? search,
  }) async {
    try {
      final res = await _dio.get<List<int>>('/reports/tasks-detail/$format',
          queryParameters: _taskReportQuery(status, priority, departmentId, assignedTo,
              dueFrom, dueTo, isOverdue, search),
          options: Options(responseType: ResponseType.bytes));
      return Uint8List.fromList(res.data ?? <int>[]);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<TaskPage> myTasks({int page = 1, int pageSize = 25}) async =>
      TaskPage.fromJson(await _get('/tasks/my',
          query: {'page': page, 'pageSize': pageSize}) as Map<String, dynamic>);

  Future<List<TaskListItem>> overdueTasks() async =>
      (await _get('/tasks/overdue') as List).map((e) => TaskListItem.fromJson(e)).toList();

  Future<TaskSummaryModel> taskSummary() async =>
      TaskSummaryModel.fromJson(await _get('/tasks/summary') as Map<String, dynamic>);

  Future<List<AssignableUser>> assignableUsers() async =>
      (await _get('/tasks/assignable-users') as List)
          .map((e) => AssignableUser.fromJson(e)).toList();

  Future<TaskModel> task(int id) async =>
      TaskModel.fromJson(await _get('/tasks/$id') as Map<String, dynamic>);

  Future<List<TaskUpdateModel>> taskUpdates(int id) async =>
      (await _get('/tasks/$id/updates') as List)
          .map((e) => TaskUpdateModel.fromJson(e)).toList();

  /// ⚠️ **التواريخ تُرسَل يوماً بلا منطقةٍ زمنية** — انظر [_dayOnly].
  Future<TaskModel> createTask({
    required String title, String? description,
    required String taskType, required String priority,
    required DateTime dueDate, DateTime? startDate,
    int? departmentId, int? assignedToUserId,
    int? relatedIncomingId, int? relatedOutgoingId,
    bool isRecurring = false, String? recurrencePattern,
    int? recurrenceInterval, DateTime? recurrenceEndDate, String? notes,
    String? idempotencyKey,
  }) async =>
      TaskModel.fromJson(await _post('/tasks', idempotencyKey: idempotencyKey, {
        'title': title,
        'description': description,
        'taskType': taskType,
        'priority': priority,
        'dueDate': _dayOnly(dueDate),
        'startDate': startDate == null ? null : _dayOnly(startDate),
        'departmentId': departmentId,
        'assignedToUserId': assignedToUserId,
        'relatedIncomingId': relatedIncomingId,
        'relatedOutgoingId': relatedOutgoingId,
        'isRecurring': isRecurring,
        'recurrencePattern': recurrencePattern,
        'recurrenceInterval': recurrenceInterval,
        'recurrenceEndDate': recurrenceEndDate == null ? null : _dayOnly(recurrenceEndDate),
        'notes': notes,
      }) as Map<String, dynamic>);

  Future<TaskModel> updateTask(
    int id, {
    required String title, String? description, required String priority,
    required DateTime dueDate, DateTime? startDate,
    int? departmentId, int? relatedIncomingId, int? relatedOutgoingId,
    String? notes, required String rowVersion, String? reason,
  }) async =>
      TaskModel.fromJson(await _put('/tasks/$id', {
        'title': title,
        'description': description,
        'priority': priority,
        'dueDate': _dayOnly(dueDate),
        'startDate': startDate == null ? null : _dayOnly(startDate),
        'departmentId': departmentId,
        'relatedIncomingId': relatedIncomingId,
        'relatedOutgoingId': relatedOutgoingId,
        'notes': notes,
        'rowVersion': rowVersion,
        'reason': reason,
      }) as Map<String, dynamic>);

  Future<void> deleteTask(int id) => _delete('/tasks/$id');

  Future<TaskModel> changeTaskStatus(int id, String newStatus, {String? reason}) async =>
      TaskModel.fromJson(await _post('/tasks/$id/status',
          {'newStatus': newStatus, 'reason': reason}) as Map<String, dynamic>);

  /// ⚠️ [reason] **إلزاميّ عند تقليل النسبة** — والخادم يرفض بـ400 بدونه.
  Future<TaskModel> updateTaskProgress(int id, int percent,
          {String? comment, String? reason}) async =>
      TaskModel.fromJson(await _post('/tasks/$id/progress',
          {'percent': percent, 'comment': comment, 'reason': reason})
          as Map<String, dynamic>);

  /// ⚠️ [keepPreviousAsParticipant] **الافتراض `true`**: مَن عمل على مهمةٍ يبقى اسمُه في
  /// سجلّها، ونزعُ رؤيته يجعله يقرأ اسمه في مكانٍ لا يبلغه — فالنزع **قرارٌ يُتّخذ**.
  Future<TaskModel> reassignTask(int id, int assignedToUserId,
          {bool keepPreviousAsParticipant = true}) async =>
      TaskModel.fromJson(await _post('/tasks/$id/reassign', {
        'assignedToUserId': assignedToUserId,
        'keepPreviousAsParticipant': keepPreviousAsParticipant,
      }) as Map<String, dynamic>);

  Future<List<TaskParticipant>> taskParticipants(int id) async =>
      (await _get('/tasks/$id/participants') as List)
          .map((e) => TaskParticipant.fromJson(e)).toList();

  /// ⚠️ **مستخدمٌ أو قسم، لا الاثنان** — والخادم يرفض غير ذلك بـ400.
  Future<List<TaskParticipant>> addTaskParticipant(int id,
          {int? userId, int? departmentId, String? note}) async =>
      (await _post('/tasks/$id/participants',
              {'userId': userId, 'departmentId': departmentId, 'note': note}) as List)
          .map((e) => TaskParticipant.fromJson(e)).toList();

  Future<void> removeTaskParticipant(int id, int participantId) =>
      _delete('/tasks/$id/participants/$participantId');

  Future<TaskModel> reopenTask(int id, String reason) async =>
      TaskModel.fromJson(await _post('/tasks/$id/reopen',
          {'reason': reason}) as Map<String, dynamic>);

  Future<TaskUpdateModel> addTaskComment(int id, String text) async =>
      TaskUpdateModel.fromJson(await _post('/tasks/$id/comment',
          {'text': text}) as Map<String, dynamic>);

  Future<List<AttachmentModel>> taskAttachments(int id) async =>
      (await _get('/tasks/$id/attachments') as List)
          .map((e) => AttachmentModel.fromJson(e)).toList();

  Future<AttachmentModel> uploadTaskAttachment(
      int id, String fileName, List<int> bytes) async {
    try {
      final form = FormData.fromMap({
        'file': MultipartFile.fromBytes(bytes, filename: fileName),
      });
      final res = await _dio.post('/tasks/$id/attachments', data: form);
      return AttachmentModel.fromJson(res.data);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  /// ⚠️ `inline: true` ⇒ **بلا اسم ملف** فلا يختطفها مدير التحميل (مبدأ ADR-019).
  Future<List<int>> taskAttachmentBytes(int taskId, int attachmentId,
      {bool inline = true}) async {
    try {
      final res = await _dio.get<List<int>>(
        '/tasks/$taskId/attachments/$attachmentId/download',
        queryParameters: {'inline': inline},
        options: Options(responseType: ResponseType.bytes),
      );
      return res.data ?? const [];
    } on DioException catch (e) {
      throw _map(e);
    }
  }


  // ---------- الإشعارات (ADR-038) ----------

  Future<NotificationPage> notifications(
          {int page = 1, int pageSize = 25, bool unreadOnly = false}) async =>
      NotificationPage.fromJson(await _get('/notifications', query: {
        'page': page,
        'pageSize': pageSize,
        'unreadOnly': unreadOnly,
      }) as Map<String, dynamic>);

  Future<int> unreadNotificationCount() async =>
      (await _get('/notifications/unread-count')) as int;

  Future<void> markNotificationRead(int id) => _post('/notifications/$id/read', {});

  Future<int> markAllNotificationsRead() async =>
      (await _post('/notifications/read-all', {})) as int;

  // ---------- مساعدات ----------
  /// التحقق من ختم QR — **نقطةٌ عامّة** لكنها تُستدعى هنا من جلسةٍ داخلية (ADR-043).
  ///
  /// ⚠️ **تقبل المحتوى الخامّ أو الرابط**: من يلصق `https://…/v/<token>` لا يعرف الفرق،
  /// **والرفضُ لأنه لصق رابطاً بدل نصّ حارسٌ يخدم الآلة لا المستخدم** — فيُستخرج ما بعد
  /// `/v/` إن وُجد. (والخادم يفهم المحتوى الموقّع، والرمز يُفتح بصفحته العامة.)
  Future<VerifyResult> verifyQr(String input) async =>
      VerifyResult.fromJson(
          await _post('/verify', {'qrContent': input.trim()}) as Map<String, dynamic>);

  Future<dynamic> _get(String path, {Map<String, dynamic>? query}) async {
    try {
      return (await _dio.get(path, queryParameters: query)).data;
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<dynamic> _post(String path, Object? body, {String? idempotencyKey}) async {
    try {
      return (await _dio.post(path,
              data: body,
              options: idempotencyKey == null
                  ? null
                  : Options(headers: {'Idempotency-Key': idempotencyKey})))
          .data;
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<dynamic> _put(String path, Object? body) async {
    try {
      return (await _dio.put(path, data: body)).data;
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<dynamic> _patch(String path, Object? body) async {
    try {
      return (await _dio.patch(path, data: body)).data;
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<void> _delete(String path, {Map<String, dynamic>? query}) async {
    try {
      await _dio.delete(path, queryParameters: query);
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  Future<dynamic> _deleteReturnData(String path) async {
    try {
      return (await _dio.delete(path)).data;
    } on DioException catch (e) {
      throw _map(e);
    }
  }

  ApiException _map(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    String message = 'تعذّر الاتصال بالخادم.';
    bool isNet = false;
    final isMaintenance = status == 503 && data is Map && data['maintenance'] == true;
    if (data is Map && data['error'] != null) {
      message = data['error'].toString();
    } else if (status == 401) {
      message = 'الجلسة منتهية. سجّل الدخول مجدداً.';
    } else if (status == 403) {
      message = 'غير مصرح لك للقيام بهذه العملية.';
    } else if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout || e.type == DioExceptionType.unknown) {
      message = 'تعذّر الوصول إلى الخادم أو لا يوجد اتصال بالإنترنت.';
      isNet = true;
    } else if (isGatewayUnreachable(status, data)) {
      // 🔴 **عبر Cloudflare لا يأتي «انقطاع» أبداً** — حين يتوقّف الخادم يردّ الوسيط بصفحة
      //    HTML ورمز 502/530. فكان يُعامَل خطأً عادياً: لا تُحفظ مسوّدة ولا تُعرض طبقةُ الانتظار. (ADR-050)
      message = 'تعذّر الوصول إلى الخادم — قد يكون قيد التحديث.';
      isNet = true;
    }
    if (data is Map && data['network'] == true) _onNetworkBlocked?.call(message);
    if ((isNet || isMaintenance) && !e.requestOptions.path.contains('/system/status')) {
      _onSystemSignal?.call();
    }
    return ApiException(status, message, isNetworkError: isNet, isMaintenance: isMaintenance);
  }

  /// ردٌّ **لم يأتِ من خادمنا** بل من الوسيط أمامه: 502/504 أو رموز Cloudflare (520–530)،
  /// أو 5xx بلا جسم JSON منّا. (خادمُنا يردّ دائماً JSON فيه `error`.)
  static bool isGatewayUnreachable(int? status, Object? data) {
    if (status == null) return false;
    if (status == 502 || status == 504) return true;
    if (status >= 520 && status <= 530) return true;
    return status >= 500 && !(data is Map && data['error'] != null);
  }
}

/// نتيجة محاولة التجديد: رمزٌ جديد · أو فشلٌ **عابر** يُمرَّر كما هو · أو رفضٌ (كلاهما `null`).
class _RefreshOutcome {
  final String? token;
  final DioException? transient;
  const _RefreshOutcome({this.token, this.transient});
}
