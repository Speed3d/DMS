// ignore: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;

/// حدثُ `input` من المتصفّح نفسه — لوحةُ مفاتيح الهاتف لا ترسل ضغطات مفاتيح، فكان مَن يكتب كتاباً
/// طويلاً على هاتفه سيُقفل عليه وهو يكتب.
void Function() listenBrowserInput(void Function() onInput) {
  void handler(html.Event _) => onInput();
  html.window.addEventListener('input', handler, true);
  return () => html.window.removeEventListener('input', handler, true);
}
