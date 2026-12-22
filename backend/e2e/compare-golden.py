# يقارن مجلدَي عيّنات GoldenDocumentsTests: الـPDF صفحةً صفحةً بالبكسل، وWord/Excel جزءاً جزءاً (ADR-066).
# الاستعمال: python e2e/compare-golden.py <قبل> <بعد>        يحتاج: pip install pymupdf
import re, sys, zipfile
from pathlib import Path
import fitz

a, b = Path(sys.argv[1]), Path(sys.argv[2])
sys.stdout.reconfigure(encoding="utf-8")
print("قبل:", (a / "_runtime.txt").read_text(), "· بعد:", (b / "_runtime.txt").read_text())
names = sorted({p.name for d in (a, b) for p in d.iterdir() if not p.name.startswith("_")})
bad = pages = parts = 0


def fail(msg):
    global bad
    bad += 1
    print("  [فرق]", msg)


# ما يتغيّر مع كل توليدٍ لا مع الإطار: لحظة الإنشاء ومعرّفات عشوائية.
# والصورة تُقارن ببكسلاتها: ضغط PNG نفسه يتغيّر مع الإطار (‎.NET 10 كتب ختم QR بـ533 بايتاً بدل 501) والرسم واحد.
def norm(x):
    if x.startswith(b"\x89PNG"):
        im = fitz.Pixmap(x)
        return f"PNG {im.width}x{im.height}x{im.n}".encode() + im.samples
    x = re.sub(rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z?", b"T", x)
    return re.sub(rb"R[0-9a-f]{16,32}", b"RID", x)


for n in names:
    fa, fb = a / n, b / n
    if not (fa.exists() and fb.exists()):
        fail(f"{n}: موجودٌ في جهةٍ واحدة")
        continue
    if n.endswith(".pdf"):
        da, db = fitz.open(fa), fitz.open(fb)
        if len(da) != len(db):
            fail(f"{n}: الصفحات {len(da)} ⟵ {len(db)}")
            continue
        for i in range(len(da)):
            pages += 1
            if da[i].get_pixmap(dpi=110).samples != db[i].get_pixmap(dpi=110).samples:
                fail(f"{n} ص{i + 1}: الرسم مختلف")
            if da[i].get_text() != db[i].get_text():
                fail(f"{n} ص{i + 1}: النصّ مختلف")
    else:
        za, zb = zipfile.ZipFile(fa), zipfile.ZipFile(fb)
        # أسماء الأجزاء والعلاقات قد تحمل معرّفاً عشوائياً ⟵ تُقارن المحتويات مرتّبةً.
        ca = sorted(norm(za.read(x)) for x in za.namelist())
        cb = sorted(norm(zb.read(x)) for x in zb.namelist())
        parts += len(ca)
        if len(ca) != len(cb):
            fail(f"{n}: الأجزاء {len(ca)} ⟵ {len(cb)}")
        elif ca != cb:
            fail(f"{n}: {sum(x != y for x, y in zip(ca, cb))} جزءاً مختلفاً")
print(f"{len(names)} ملفاً · {pages} صفحة PDF · {parts} جزء Word/Excel · {bad} فرقاً")
sys.exit(1 if bad else 0)
