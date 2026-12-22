// كتابةٌ لا تصل Flutter كضغطة مفتاح (لوحة مفاتيح الهاتف) — عبر الاستيراد الشرطي (ADR-069).
export 'idle_input_io.dart' if (dart.library.html) 'idle_input_web.dart';
