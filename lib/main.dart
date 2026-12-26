import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:printing/printing.dart' show Printing;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:syncfusion_flutter_pdfviewer/pdfviewer.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import 'package:webview_flutter/webview_flutter.dart';

late SharedPreferences prefs;
final theme = ValueNotifier(0);
final snow = ValueNotifier(true);
FirebaseFirestore get db => FirebaseFirestore.instance;
bool get owner => FirebaseAuth.instance.currentUser != null;
const sections = ['المواد', 'المحاضرات', 'أسئلة', 'الاختبارات', 'تسخيت', 'يوم الفاينل'];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  prefs = await SharedPreferences.getInstance();
  theme.value = prefs.getInt('theme') ?? 0;
  snow.value = prefs.getBool('snow') ?? true;
  loadFont();
  runApp(ValueListenableBuilder(
    valueListenable: theme,
    builder: (_, b, __) => MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF3F7FD0),
        brightness: b == 0 ? Brightness.dark : Brightness.light,
        scaffoldBackgroundColor: const [Color(0xFF07162E), Colors.white, Color(0xFFF3E9D7)][b],
      ),
      // خط عريض بكل الواجهات
      builder: (c, child) {
        final t = Theme.of(c);
        return Theme(
          data: t.copyWith(textTheme: t.textTheme.apply(fontFamily: 'Plex'), primaryTextTheme: t.primaryTextTheme.apply(fontFamily: 'Plex')),
          child: MediaQuery(data: MediaQuery.of(c).copyWith(boldText: true), child: child!),
        );
      },
      home: const Shell(),
    ),
  ));
}

// خط IBM Plex العريض للتطبيق، ينزل مرة واحدة (الموقع يضيفه web.yml)
Future<void> loadFont() async {
  if (kIsWeb) return;
  try {
    var data = prefs.getString('font');
    if (data == null) {
      final r = await http.get(Uri.parse('https://raw.githubusercontent.com/google/fonts/main/ofl/ibmplexsansarabic/IBMPlexSansArabic-Bold.ttf'));
      if (r.statusCode != 200) return;
      data = base64Encode(r.bodyBytes);
      await prefs.setString('font', data);
    }
    await (FontLoader('Plex')..addFont(Future.value(ByteData.sublistView(base64Decode(data))))).load();
  } catch (_) {}
}

void toast(BuildContext c, String m) {
  if (c.mounted) ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(m)));
}

Future<void> run(BuildContext c, Future Function() f) async {
  try {
    await f();
  } catch (e) {
    if (c.mounted) toast(c, 'صار خطأ: $e');
  }
}

Future<List<String>?> ask(BuildContext c, String title, List<String> labels, {bool secret = false, List<String> values = const []}) {
  final t = [for (var i = 0; i < labels.length; i++) TextEditingController(text: i < values.length ? values[i] : '')];
  return showDialog<List<String>>(
    context: c,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < labels.length; i++)
            TextField(controller: t[i], obscureText: secret && i == 1, decoration: InputDecoration(labelText: labels[i])),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('إلغاء')),
        FilledButton(
          onPressed: () {
            if (t.every((e) => e.text.trim().isNotEmpty)) {
              Navigator.pop(d, [for (final e in t) e.text.trim()]);
            }
          },
          child: const Text('موافق'),
        ),
      ],
    ),
  );
}

Widget live(Stream<QuerySnapshot<Map<String, dynamic>>> stream, Widget Function(List<QueryDocumentSnapshot<Map<String, dynamic>>>) build) =>
    StreamBuilder(
      stream: stream,
      builder: (_, s) {
        if (s.hasError) return const Center(child: Text('تعذر التحميل، تأكد من الإنترنت'));
        if (!s.hasData) return const Center(child: CircularProgressIndicator());
        final d = s.data!.docs.toList()
          ..sort((a, b) => ((a['t'] ?? 0) as int).compareTo((b['t'] ?? 0) as int));
        return build(d);
      },
    );

int get now => DateTime.now().millisecondsSinceEpoch;

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _Shell();
}

class _Shell extends State<Shell> {
  int i = 0;
  final pages = GlobalKey(); // يبقي الصفحة كما هي عند تدوير الجهاز

  Future<void> account() async {
    await run(context, () async {
      if (owner) {
        await FirebaseAuth.instance.signOut();
      } else {
        final r = await ask(context, 'دخول المالك', ['الإيميل', 'كلمة السر'], secret: true);
        if (r == null) return;
        await FirebaseAuth.instance.signInWithEmailAndPassword(email: r[0], password: r[1]);
      }
    });
    if (mounted) setState(() {});
  }

  Widget content() => Stack(key: pages, children: [
        IndexedStack(index: i, children: [
          const Home(),
          for (final s in sections) Section(s, key: ValueKey('$s$owner')),
          if (i == sections.length + 1) const Downloads() else const SizedBox(),
        ]),
        Positioned.fill(
          child: IgnorePointer(
            child: ValueListenableBuilder(valueListenable: snow, builder: (_, on, __) => on ? const Snow() : const SizedBox()),
          ),
        ),
      ]);

  @override
  Widget build(BuildContext context) {
    const icons = [Icons.home, Icons.book, Icons.school, Icons.help, Icons.quiz, Icons.local_fire_department, Icons.flag, Icons.download_for_offline];
    final names = ['الرئيسية', ...sections, 'التحميلات'];
    // الحاسبة والآيباد بالعرض: قائمة جانبية. الهاتف: قائمة أسفل
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 900 && size.height >= 600;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        // دخول المالك: ضغطة مطوّلة على عنوان الصفحة
        title: GestureDetector(onLongPress: account, child: Text(names[i])),
        actions: [
          IconButton(
            icon: const Icon(Icons.palette),
            onPressed: () {
              theme.value = (theme.value + 1) % 3;
              prefs.setInt('theme', theme.value);
            },
          ),
          ValueListenableBuilder(
            valueListenable: snow,
            builder: (_, on, __) => IconButton(
              icon: Icon(Icons.ac_unit, color: on ? null : Colors.grey),
              onPressed: () {
                snow.value = !on;
                prefs.setBool('snow', !on);
              },
            ),
          ),
          if (owner) IconButton(icon: const Icon(Icons.logout), onPressed: account),
        ],
      ),
      body: wide
          ? Row(children: [
              NavigationRail(
                selectedIndex: i,
                labelType: NavigationRailLabelType.all,
                onDestinationSelected: (v) => setState(() => i = v),
                destinations: [
                  for (var n = 0; n < names.length; n++) NavigationRailDestination(icon: Icon(icons[n]), label: Text(names[n])),
                ],
              ),
              const VerticalDivider(width: 1),
              Expanded(child: Align(alignment: Alignment.topCenter, child: SizedBox(width: 900, height: double.infinity, child: content()))),
            ])
          : content(),
      bottomNavigationBar: wide ? null : BottomNavigationBar(
        type: BottomNavigationBarType.fixed,
        currentIndex: i,
        selectedFontSize: 10,
        unselectedFontSize: 9,
        onTap: (v) => setState(() => i = v),
        items: [
          for (var n = 0; n < names.length; n++)
            BottomNavigationBarItem(icon: Icon(icons[n]), label: '${names[n]}\n${const ['Home', 'Subjects', 'Lectures', 'Questions', 'Exams', 'Taskheet', 'Final Day', 'Downloads'][n]}'),
        ],
      ),
    );
  }
}

class Snow extends StatefulWidget {
  const Snow({super.key});
  @override
  State<Snow> createState() => _Snow();
}

class _Snow extends State<Snow> with SingleTickerProviderStateMixin {
  late final a = AnimationController(vsync: this, duration: const Duration(seconds: 14))..repeat();
  @override
  void dispose() {
    a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(child: CustomPaint(painter: Flakes(a, Theme.of(context).brightness == Brightness.light)));
}

class Flakes extends CustomPainter {
  Flakes(this.a, this.light) : super(repaint: a);
  final Animation<double> a;
  final bool light;
  @override
  void paint(Canvas c, Size s) {
    final r = Random(7);
    final p = Paint()
      ..color = const Color(0xDDFFFFFF)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1);
    final edge = Paint()
      ..color = const Color(0x55789BC0)
      ..style = PaintingStyle.stroke;
    for (var i = 0; i < 25; i++) {
      final x = r.nextDouble() * s.width;
      final o = Offset(x, (r.nextDouble() + a.value) % 1 * s.height);
      final size = 2 + r.nextDouble() * 2;
      c.drawCircle(o, size, p);
      if (light) c.drawCircle(o, size, edge);
    }
  }

  @override
  bool shouldRepaint(Flakes old) => old.light != light;
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _Home();
}

class _Home extends State<Home> {
  int study = 0;
  bool on = false;
  late final Timer t;
  @override
  void initState() {
    super.initState();
    t = Timer.periodic(const Duration(seconds: 1), (_) {
      setState(() {
        if (on) study++;
      });
    });
  }

  @override
  void dispose() {
    t.cancel();
    super.dispose();
  }

  String two(int n) => n.toString().padLeft(2, '0');

  @override
  Widget build(BuildContext context) {
    final d = DateTime.now();
    const small = TextStyle(fontSize: 14, fontWeight: FontWeight.bold);
    return ListView(padding: const EdgeInsets.all(16), children: [
      const Text('❄ WINTER EDITION 🎄', textAlign: TextAlign.center),
      const Text('تقنيات الذكاء الاصطناعي B', textAlign: TextAlign.center, style: small),
      const Text('Artificial Intelligence Techniques', textAlign: TextAlign.center, style: small),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            const Text('⏰ عداد الوقت'),
            Text('${two(d.hour)}:${two(d.minute)}:${two(d.second)}', style: const TextStyle(fontSize: 36)),
            Text('⏱️ وقت المذاكرة: ${two(study ~/ 3600)}:${two(study ~/ 60 % 60)}:${two(study % 60)}'),
            Wrap(spacing: 8, children: [
              FilledButton(onPressed: () => setState(() => on = !on), child: Text(on ? '⏸ إيقاف' : '▶️ ابدأ المذاكرة')),
              OutlinedButton(onPressed: () => setState(() { study = 0; on = false; }), child: const Text('↺ تصفير')),
            ]),
          ]),
        ),
      ),
      Banner2('quotes', 'الصورة', ratio: 3, key: ValueKey('wide$owner')),
      Banner2('banner', 'الجدول', key: ValueKey('table$owner')),
    ]);
  }
}

class Banner2 extends StatefulWidget {
  const Banner2(this.collection, this.name, {this.ratio, super.key});
  final String collection, name;
  final double? ratio;
  @override
  State<Banner2> createState() => _Banner2();
}

class _Banner2 extends State<Banner2> {
  late final stream = db.collection(widget.collection).snapshots();

  Future<void> change(List<QueryDocumentSnapshot<Map<String, dynamic>>> old) => run(context, () async {
        final url = await upload(context, 'image');
        if (url == null) return;
        await db.collection(widget.collection).add({'url': url, 't': now});
        for (final x in old) {
          if (mounted) await removeFile(context, x['url']);
          await x.reference.delete();
        }
      });

  Future<void> remove(List<QueryDocumentSnapshot<Map<String, dynamic>>> old) async {
    if (!await sure(context) || !mounted) return;
    run(context, () async {
      for (final x in old) {
        if (mounted) await removeFile(context, x['url']);
        await x.reference.delete();
      }
    });
  }

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: stream,
        builder: (_, s) {
          // الاقتباسات القديمة ليس فيها رابط فلا تظهر
          final l = s.data?.docs.where((x) => x.data()['url'] != null).toList() ?? [];
          l.sort((a, b) => ((a['t'] ?? 0) as int).compareTo((b['t'] ?? 0) as int));
          return Column(children: [
            if (l.isNotEmpty)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Picture(l.last['url'], widget.name, ratio: widget.ratio),
              ),
            if (owner)
              Wrap(spacing: 8, children: [
                FilledButton(onPressed: () => change(l), child: Text(l.isEmpty ? '+ إضافة صورة' : 'تغيير الصورة')),
                if (l.isNotEmpty) IconButton(icon: const Icon(Icons.delete), onPressed: () => remove(l)),
              ]),
          ]);
        },
      );
}

class Downloads extends StatefulWidget {
  const Downloads({super.key});
  @override
  State<Downloads> createState() => _Downloads();
}

class _Downloads extends State<Downloads> {
  @override
  Widget build(BuildContext context) {
    final all = prefs.getStringList('downloads') ?? [];
    if (all.isEmpty) return const Center(child: Text('ماكو تحميلات داخل التطبيق'));
    return ListView(children: [
      for (final raw in all.reversed) item(Map<String, dynamic>.from(jsonDecode(raw)), raw, all),
    ]);
  }

  Widget item(Map<String, dynamic> d, String raw, List<String> all) {
    final String name = d['name'], ext = d['ext'], url = d['url'];
    return Card(
      child: ListTile(
        leading: Icon(ext == 'pdf' ? Icons.picture_as_pdf : ext == 'mp4' ? Icons.movie : Icons.image),
        title: Text(name),
        onTap: () {
          final f = local(url);
          if (f == null) return toast(context, 'الملف غير موجود');
          Navigator.push(context, MaterialPageRoute(builder: (_) => ext == 'pdf'
              ? Viewer(name, url)
              : ext == 'mp4' ? Video(name, url) : Scaffold(appBar: AppBar(title: Text(name)), body: InteractiveViewer(child: Center(child: Image.file(f))))));
        },
        trailing: IconButton(
          icon: const Icon(Icons.delete),
          onPressed: () async {
            if (!await sure(context)) return;
            final f = local(url);
            if (f != null) await f.delete();
            await prefs.remove('dl_$url');
            await prefs.setStringList('downloads', [...all]..remove(raw));
            if (mounted) setState(() {});
          },
        ),
      ),
    );
  }
}

Future<bool> sure(BuildContext c) async =>
    await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(title: const Text('متأكد من الحذف؟'), actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('لا')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('حذف')),
      ]),
    ) ??
    false;

class Section extends StatelessWidget {
  const Section(this.name, {super.key});
  final String name;
  @override
  Widget build(BuildContext context) => Column(children: [
        if (owner)
          FilledButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('إضافة مادة'),
            onPressed: () async {
              final r = await ask(context, 'مادة جديدة', ['اسم المادة بالعربي', 'اسم المادة بالإنكليزي']);
              if (r != null && context.mounted) {
                run(context, () => db.collection('subjects').add({'section': name, 'name': r[0], 'en': r[1], 'count': 0, 't': now}));
              }
            },
          ),
        Expanded(
          child: live(db.collection('subjects').where('section', isEqualTo: name).snapshots(), (l) => ListView(children: [
                if (name == 'تسخيت') const Warmup(),
                for (final s in l)
                  Card(
                    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    child: ListTile(
                      title: Text(s['name']),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (s.data()['en'] != null) Text(s.data()['en'], textDirection: TextDirection.ltr),
                        Text('عدد الملفات: ${s['count']}'),
                      ]),
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Files(s.id, s['name'], name))),
                      trailing: owner
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                              icon: const Icon(Icons.edit),
                              onPressed: () async {
                                final r = await ask(context, 'تعديل اسم المادة', ['اسم المادة بالعربي', 'اسم المادة بالإنكليزي'],
                                    values: [s['name'], s.data()['en'] ?? '']);
                                if (r != null && context.mounted) run(context, () => s.reference.update({'name': r[0], 'en': r[1]}));
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete),
                              onPressed: () async {
                                if (!await sure(context) || !context.mounted) return;
                                run(context, () async {
                                  final items = await db.collection('items').where('subject', isEqualTo: s.id).get();
                                  for (final x in items.docs) {
                                    if (context.mounted) await removeFile(context, x['url']);
                                    await x.reference.delete();
                                  }
                                  await s.reference.delete();
                                });
                              },
                            )
                          ])
                          : null,
                    ),
                  ),
              ])),
        ),
      ]);
}

String? driveId(String u) =>
    RegExp(r'drive(?:\.usercontent)?\.google\.com/(?:file/d/|open\?id=|uc\?.*?id=|download\?id=)([\w-]+)').firstMatch(u)?[1];

String direct(String u) {
  final id = driveId(u);
  return id == null ? u : 'https://drive.usercontent.google.com/download?id=$id&export=download&confirm=t';
}

Future<void> open(BuildContext c, String u) => run(c, () async {
      if (!await launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication)) throw 'تعذر فتح الرابط';
    });

// ضع رابط مشروع Supabase والمفتاح العام فقط (anon / publishable)
const supaUrl = 'https://iiwcmyjkcmrylzlpfkgj.supabase.co';
const supaKey = 'sb_publishable_Vs0GSIhS-1Cy2QQAyIbkXw_T78EbObl';
String? supaToken;

Future<bool> supaLogin(BuildContext c) async {
  if (supaUrl.isEmpty || supaKey.isEmpty) throw 'أضف رابط Supabase والمفتاح في main.dart أولاً';
  if (supaToken != null) return true;
  final r = await ask(c, 'دخول Supabase', ['الإيميل', 'كلمة السر'], secret: true);
  if (r == null) return false;
  final res = await http.post(Uri.parse('$supaUrl/auth/v1/token?grant_type=password'),
      headers: {'apikey': supaKey, 'Content-Type': 'application/json'},
      body: jsonEncode({'email': r[0], 'password': r[1]}));
  if (res.statusCode != 200) throw 'فشل دخول Supabase';
  supaToken = jsonDecode(res.body)['access_token'];
  return true;
}

Map<String, String> supaHeaders() => {'apikey': supaKey, 'Authorization': 'Bearer $supaToken'};

// يرجع رابط الملف بعد رفعه، أو null إذا ألغى المستخدم
Future<String?> upload(BuildContext c, String kind) async {
  if (!await supaLogin(c)) return null;
  final path = await FlutterFileDialog.pickFile(params: const OpenFileDialogParams());
  if (path == null) return null;
  final ext = path.split('.').last.toLowerCase();
  final types = {
    'pdf': {'pdf': 'application/pdf'},
    'image': {'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'webp': 'image/webp'},
    'video': {'mp4': 'video/mp4', 'mov': 'video/quicktime', 'webm': 'video/webm'},
  }[kind]!;
  if (!types.containsKey(ext)) throw 'نوع الملف غير مناسب';
  final file = File(path);
  if (await file.length() > 50 * 1024 * 1024) throw 'الملف أكبر من 50 MB';
  if (c.mounted) toast(c, 'جاري الرفع...');
  final name = '$now.$ext';
  final res = await http.post(Uri.parse('$supaUrl/storage/v1/object/files/$name'),
      headers: {...supaHeaders(), 'Content-Type': types[ext]!}, body: await file.readAsBytes());
  if (res.statusCode != 200) {
    supaToken = null;
    throw 'فشل الرفع (${res.statusCode})';
  }
  return '$supaUrl/storage/v1/object/public/files/$name';
}

Future<void> removeFile(BuildContext c, String u) async {
  final prefix = '$supaUrl/storage/v1/object/public/files/';
  if (supaUrl.isEmpty || !u.startsWith(prefix) || !await supaLogin(c)) return;
  final res = await http.delete(Uri.parse('$supaUrl/storage/v1/object/files/${u.substring(prefix.length)}'), headers: supaHeaders());
  if (res.statusCode != 200) throw 'تعذر حذف الملف من السيرفر';
}

// يحفظ نسخة من الملف حتى يفتح فوراً بالمرة الجاية (لا يعمل شيئاً في الموقع)
void Function(String, Uint8List) keep = (_, __) {};

// الملف المحفوظ داخل التطبيق إن وجد
File? local(String u) {
  keep = (url, bytes) async {
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/c_$now.pdf');
      await f.writeAsBytes(bytes);
      await prefs.setString('c_$url', f.path);
    } catch (_) {}
  };
  for (final key in ['dl_$u', 'c_$u']) {
    final p = prefs.getString(key);
    if (p != null && File(p).existsSync()) return File(p);
  }
  return null;
}

Future<void> save(BuildContext c, String u, String name, String ext) => run(c, () async {
      final inside = await showDialog<bool>(
        context: c,
        builder: (d) => SimpleDialog(title: const Text('وين تريد التنزيل؟'), children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(d, true), child: const Text('📲 داخل التطبيق')),
          SimpleDialogOption(onPressed: () => Navigator.pop(d, false), child: const Text('📁 على الهاتف')),
        ]),
      );
      if (inside == null || !c.mounted) return;
      toast(c, 'جاري التنزيل...');
      var bytes = await local(u)?.readAsBytes();
      if (bytes == null) {
        final r = await http.get(Uri.parse(u));
        if (r.statusCode != 200 || (r.headers['content-type'] ?? '').contains('text/html')) {
          throw 'الرابط لا يعطي ملفًا مباشرًا';
        }
        bytes = r.bodyBytes;
      }
      if (inside) {
        final dir = await getApplicationDocumentsDirectory();
        final f = File('${dir.path}/$now.$ext');
        await f.writeAsBytes(bytes);
        await prefs.setString('dl_$u', f.path);
        final list = (prefs.getStringList('downloads') ?? []).where((x) => jsonDecode(x)['url'] != u).toList();
        await prefs.setStringList('downloads', [...list, jsonEncode({'name': name, 'ext': ext, 'url': u})]);
      } else {
        final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final path = await FlutterFileDialog.saveFile(params: SaveFileDialogParams(data: bytes, fileName: '$safe.$ext'));
        if (path == null) return;
      }
      if (c.mounted) toast(c, 'تم الحفظ ✅');
    });

String? youtubeId(String u) =>
    RegExp(r'(?:youtu\.be/|youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|live/|embed/))([\w-]{11})').firstMatch(u)?[1];

class Rotate extends StatefulWidget {
  const Rotate({super.key});
  @override
  State<Rotate> createState() => _Rotate();
}

class _Rotate extends State<Rotate> {
  bool wide = false;
  @override
  void dispose() {
    SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
        icon: const Icon(Icons.screen_rotation),
        onPressed: () {
          wide = !wide;
          SystemChrome.setPreferredOrientations(wide
              ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
              : [DeviceOrientation.portraitUp]);
        },
      );
}

class YouTube extends StatefulWidget {
  const YouTube(this.title, this.id, {super.key});
  final String title, id;
  @override
  State<YouTube> createState() => _YouTube();
}

class _YouTube extends State<YouTube> {
  late final web = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..setBackgroundColor(Colors.black)
    ..loadHtmlString(
      '<meta name="viewport" content="width=device-width,initial-scale=1">'
      '<body style="margin:0;background:#000"><iframe width="100%" height="100%" style="border:0" '
      'src="https://www.youtube.com/embed/${widget.id}?playsinline=1" referrerpolicy="strict-origin-when-cross-origin" '
      'allow="autoplay; encrypted-media"></iframe></body>',
      baseUrl: 'https://com.aitech.b',
    );
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: const [Rotate()]),
        body: Center(child: AspectRatio(aspectRatio: 16 / 9, child: WebViewWidget(controller: web))),
      );
}

class Video extends StatefulWidget {
  const Video(this.title, this.url, {super.key});
  final String title, url;
  @override
  State<Video> createState() => _Video();
}

class _Video extends State<Video> {
  late final v = local(widget.url) != null
      ? VideoPlayerController.file(local(widget.url)!)
      : VideoPlayerController.networkUrl(Uri.parse(widget.url));
  late final ready = v.initialize().then((_) => v.play());
  @override
  void dispose() {
    v.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          PopupMenuButton<double>(
            icon: const Icon(Icons.speed),
            onSelected: v.setPlaybackSpeed,
            itemBuilder: (_) => [for (final x in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]) PopupMenuItem(value: x, child: Text('${x}x'))],
          ),
          const Rotate(),
        ]),
        body: FutureBuilder(
          future: ready,
          builder: (_, s) {
            if (s.hasError) return const Center(child: Text('تعذر تشغيل الفيديو'));
            if (s.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Flexible(child: AspectRatio(aspectRatio: v.value.aspectRatio, child: VideoPlayer(v))),
                VideoProgressIndicator(v, allowScrubbing: true),
                ValueListenableBuilder(
                  valueListenable: v,
                  builder: (_, x, __) => IconButton(
                    iconSize: 40,
                    icon: Icon(x.isPlaying ? Icons.pause : Icons.play_arrow),
                    onPressed: () => x.isPlaying ? v.pause() : v.play(),
                  ),
                ),
              ]),
            );
          },
        ),
      );
}

class Files extends StatelessWidget {
  const Files(this.id, this.title, this.section, {super.key});
  final String id, title, section;

  Future<void> add(BuildContext c, String kind, String label, [List<String> labels = const ['العنوان', 'الرابط']]) async {
    final r = await ask(c, label, labels);
    if (r == null || !c.mounted) return;
    if (const ['pdf', 'link', 'image'].contains(kind) && !r[1].startsWith('https://')) return toast(c, 'الرابط لازم يبدي بـ https://');
    await run(c, () {
      final b = db.batch()
        ..set(db.collection('items').doc(), {'subject': id, 'name': r[0], 'url': r[1], 'wrong': r.sublist(2), 'kind': kind, 't': now})
        ..update(db.collection('subjects').doc(id), {'count': FieldValue.increment(1)});
      return b.commit();
    });
  }

  Future<void> addFile(BuildContext c, String kind) => run(c, () async {
        final r = await ask(c, 'عنوان الملف', ['العنوان']);
        if (r == null || !c.mounted) return;
        final url = await upload(c, kind);
        if (url == null) return;
        final b = db.batch()
          ..set(db.collection('items').doc(), {'subject': id, 'name': r[0], 'url': url, 'wrong': <String>[], 'kind': kind, 't': now})
          ..update(db.collection('subjects').doc(id), {'count': FieldValue.increment(1)});
        await b.commit();
        if (c.mounted) toast(c, 'تم الرفع ✅');
      });

  Future<void> addQuiz(BuildContext c) async {
    final t = [for (var i = 0; i < 4; i++) TextEditingController()];
    var right = 0;
    final ok = await showDialog<bool>(
      context: c,
      builder: (d) => StatefulBuilder(
        builder: (_, set) => AlertDialog(
          title: const Text('سؤال اختبار'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: t[0], decoration: const InputDecoration(labelText: 'السؤال')),
              for (var i = 0; i < 3; i++)
                Row(children: [
                  Radio<int>(value: i, groupValue: right, onChanged: (v) => set(() => right = v!)),
                  Expanded(child: TextField(controller: t[i + 1], decoration: InputDecoration(labelText: 'الاختيار ${i + 1} ${right == i ? '🟢' : '🔴'}'))),
                ]),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('إلغاء')),
            FilledButton(
              onPressed: () {
                final v = [for (final e in t) e.text.trim()];
                if (v.every((e) => e.isNotEmpty) && v.sublist(1).toSet().length == 3) Navigator.pop(d, true);
              },
              child: const Text('موافق'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !c.mounted) return;
    final options = [for (var i = 1; i < 4; i++) t[i].text.trim()];
    await run(c, () {
      final b = db.batch()
        ..set(db.collection('items').doc(), {'subject': id, 'name': t[0].text.trim(), 'url': options[right], 'wrong': [for (var i = 0; i < 3; i++) if (i != right) options[i]], 'options': options, 'kind': 'quiz', 't': now})
        ..update(db.collection('subjects').doc(id), {'count': FieldValue.increment(1)});
      return b.commit();
    });
  }

  Widget? del(BuildContext context, QueryDocumentSnapshot<Map<String, dynamic>> f) => !owner
      ? null
      : IconButton(
          icon: const Icon(Icons.delete),
          onPressed: () async {
            if (!await sure(context) || !context.mounted) return;
            run(context, () async {
              await removeFile(context, f['url']);
              final b = db.batch()
                ..delete(f.reference)
                ..update(db.collection('subjects').doc(id), {'count': FieldValue.increment(-1)});
              return b.commit();
            });
          },
        );

  Widget item(BuildContext context, QueryDocumentSnapshot<Map<String, dynamic>> f) {
    final String kind = f['kind'], name = f['name'], url = f['url'];
    final d = del(context, f);
    if (kind == 'qa') {
      return Card(child: ExpansionTile(title: Text(name), children: [Padding(padding: const EdgeInsets.all(12), child: SelectableText(url)), if (d != null) d]));
    }
    if (kind == 'quiz') {
      final saved = f.data()['options'];
      return Card(child: Column(children: [Quiz(name, url, List<String>.from(f['wrong']), saved == null ? null : List<String>.from(saved)), if (d != null) d]));
    }
    final download = IconButton(icon: const Icon(Icons.download), onPressed: () => save(context, direct(url), name, kind == 'pdf' ? 'pdf' : kind == 'video' ? 'mp4' : 'jpg'));
    if (kind == 'image') {
      return Card(
        child: Column(children: [
          Text(name),
          local(direct(url)) != null
              ? Image.file(local(direct(url))!)
              : Image.network(direct(url), errorBuilder: (_, __, ___) => const Text('تعذر تحميل الصورة')),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [download, if (d != null) d]),
        ]),
      );
    }
    return Card(
      child: ListTile(
        title: Text(name),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          IconButton(
            icon: Text(kind == 'pdf' ? '👁' : '▶', style: const TextStyle(fontSize: 20)),
            onPressed: () {
              final yt = youtubeId(url);
              if (kind == 'link' && yt == null) {
                open(context, url);
                return;
              }
              Navigator.push(context, MaterialPageRoute(builder: (_) => kind == 'pdf'
                  ? Viewer(name, direct(url))
                  : kind == 'video' ? Video(name, url) : YouTube(name, yt!)));
            },
          ),
          if (kind != 'link') download,
          if (d != null) d,
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Column(children: [
          if (owner)
            Wrap(spacing: 8, children: [
              if (section == 'أسئلة' || section == 'يوم الفاينل') FilledButton(onPressed: () => add(context, 'qa', 'سؤال وجواب', ['السؤال', 'الجواب']), child: const Text('+ سؤال وجواب')),
              if (section == 'الاختبارات' || section == 'يوم الفاينل')
                FilledButton(onPressed: () => addQuiz(context), child: const Text('+ سؤال اختبار')),
              if (section == 'تسخيت') FilledButton(onPressed: () => addFile(context, 'image'), child: const Text('+ صورة من الجهاز')),
              if (section != 'الاختبارات') FilledButton(onPressed: () => add(context, 'pdf', 'رابط PDF'), child: const Text('+ رابط PDF')),
              if (section != 'الاختبارات') FilledButton(onPressed: () => addFile(context, 'pdf'), child: const Text('+ PDF من الجهاز')),
              if (section == 'المحاضرات' || section == 'يوم الفاينل')
                FilledButton(onPressed: () => add(context, 'link', 'فيديو أو رابط يوتيوب'), child: const Text('+ رابط يوتيوب')),
              if (section == 'المحاضرات' || section == 'يوم الفاينل')
                FilledButton(onPressed: () => addFile(context, 'video'), child: const Text('+ فيديو من الجهاز')),
            ]),
          Expanded(
            child: live(db.collection('items').where('subject', isEqualTo: id).snapshots(), (l) => ListView(children: [for (final f in l) item(context, f)])),
          ),
        ]),
      );
}

// صورة تنفتح بملء الشاشة ويمكن تنزيلها
class Picture extends StatelessWidget {
  const Picture(this.url, this.name, {this.ratio, super.key});
  final String url, name;
  final double? ratio;
  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(
            builder: (c) => Scaffold(
              appBar: AppBar(title: Text(name), actions: [
                IconButton(icon: const Icon(Icons.download), onPressed: () => save(c, url, name, 'jpg')),
              ]),
              body: InteractiveViewer(maxScale: 6, child: Center(child: Image.network(url))),
            ),
          ),
        ),
        child: ratio == null ? small() : AspectRatio(aspectRatio: ratio!, child: small()),
      );

  Widget small() => Image.network(url,
      width: double.infinity, fit: ratio == null ? BoxFit.contain : BoxFit.cover, errorBuilder: (_, __, ___) => const Text('تعذر تحميل الصورة'));
}

class Warmup extends StatefulWidget {
  const Warmup({super.key});
  @override
  State<Warmup> createState() => _Warmup();
}

class _Warmup extends State<Warmup> {
  final stream = db.collection('items').where('subject', isEqualTo: 'warmup').snapshots();

  Future<void> add() => run(context, () async {
        final url = await upload(context, 'image');
        if (url == null) return;
        await db.collection('items').add({'subject': 'warmup', 'name': 'تسخيت', 'url': url, 'wrong': <String>[], 'kind': 'image', 't': now});
        if (mounted) toast(context, 'تم الرفع ✅');
      });

  @override
  Widget build(BuildContext context) => StreamBuilder(
        stream: stream,
        builder: (_, s) {
          final l = s.data?.docs.toList() ?? [];
          l.sort((a, b) => ((a['t'] ?? 0) as int).compareTo((b['t'] ?? 0) as int));
          return Column(children: [
            if (owner) FilledButton.icon(icon: const Icon(Icons.image), label: const Text('إضافة صورة'), onPressed: add),
            for (final f in l)
              Card(
                margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Column(children: [
                  Picture(f['url'], 'تسخيت'),
                  if (owner)
                    IconButton(
                      icon: const Icon(Icons.delete),
                      onPressed: () async {
                        if (!await sure(context) || !mounted) return;
                        run(context, () async {
                          await removeFile(context, f['url']);
                          await f.reference.delete();
                        });
                      },
                    ),
                ]),
              ),
          ]);
        },
      );
}

class Quiz extends StatefulWidget {
  const Quiz(this.question, this.right, this.wrong, this.fixed, {super.key});
  final List<String>? fixed;
  final String question, right;
  final List<String> wrong;
  @override
  State<Quiz> createState() => _Quiz();
}

class _Quiz extends State<Quiz> {
  late final options = widget.fixed ?? ([widget.right, ...widget.wrong]..shuffle());
  String? picked;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.question),
          for (final o in options)
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                backgroundColor: picked == null ? null : o == widget.right ? Colors.green : o == picked ? Colors.red : null,
              ),
              onPressed: () => setState(() => picked ??= o),
              child: Text(picked == null ? o : o == widget.right ? '🟢 $o' : o == picked ? '🔴 $o' : o),
            ),
        ]),
      );
}

class Viewer extends StatefulWidget {
  const Viewer(this.title, this.url, {super.key});
  final String title, url;
  @override
  State<Viewer> createState() => _Viewer();
}

class _Viewer extends State<Viewer> {
  final pdf = PdfViewerController();
  final tts = FlutterTts();
  late final Future<Uint8List> data = load();
  double rate = prefs.getDouble('rate') ?? 0.4;

  Future<Uint8List> load() async {
    final saved = local(widget.url);
    if (saved != null) return saved.readAsBytes();
    final r = await http.get(Uri.parse(widget.url));
    if (r.statusCode != 200 || r.bodyBytes.length < 4 || String.fromCharCodes(r.bodyBytes.take(4)) != '%PDF') {
      throw 'مو ملف PDF';
    }
    keep(widget.url, r.bodyBytes);
    return r.bodyBytes;
  }

  @override
  void dispose() {
    tts.stop();
    super.dispose();
  }

  // أسطر الصفحة الحالية بدون حقوق الطبع والتذييل
  Future<List<String>> pageLines() async {
    final doc = PdfDocument(inputBytes: await data);
    final p = max(0, pdf.pageNumber - 1);
    final height = doc.pages[p].size.height;
    final skip = RegExp(r'©|copyright|all rights reserved|حقوق (الطبع|النشر)|جميع الحقوق|study year|^\s*(page\s*\|?\s*)?\d+\s*$', caseSensitive: false);
    final raw = [
      for (final l in PdfTextExtractor(doc).extractTextLines(startPageIndex: p, endPageIndex: p))
        if (l.text.trim().isNotEmpty && l.bounds.top < height * 0.91 && !skip.hasMatch(l.text)) l
    ];
    // نجمع الأسطر المقطوعة حتى تترجم كل جملة كاملة
    final widest = raw.fold<double>(0, (w, l) => max(w, l.bounds.width));
    final list = <String>[];
    var part = '';
    void flush() {
      for (final x in part.trim().split(RegExp(r'(?<!\b(?:Dr|Mr|Mrs|Prof|Eng|Fig|e\.g|i\.e)\.)(?<=[.!?؟])\s+'))) {
        if (x.isNotEmpty) list.add(x);
      }
      part = '';
    }

    for (final l in raw) {
      final t = l.text.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (RegExp(r'^([•▪●*-]|\d+[.)])\s').hasMatch(t)) flush();
      part = '$part $t';
      if (l.bounds.width < widest * 0.75) flush();
    }
    flush();
    doc.dispose();
    // الصفحة صورة: نقرأ النص الإنكليزي منها
    if (list.join().length < 40) {
      if (mounted) toast(context, 'جاري قراءة النص من الصورة...');
      final scanned = await ocr(p, skip);
      if (scanned.isNotEmpty) return scanned;
    }
    if (list.isEmpty) throw 'ماكو نص بهاي الصفحة';
    return list;
  }

  Future<List<String>> ocr(int p, RegExp skip) async {
    final page = await Printing.raster(await data, pages: [p], dpi: 220).first;
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/ocr.png');
    await file.writeAsBytes(await page.toPng());
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final result = await recognizer.processImage(InputImage.fromFilePath(file.path));
      // نهمل الحروف المشوهة الناتجة من العمود العربي
      final word = RegExp(r'''^[("“'‘]*([A-Z]?[a-z]+([’'\-][A-Za-z]+)*|[A-Z]{1,5}|\d+([.\-]\d+)*)[.,:;?!)"”'’]*$''');
      bool english(String t) {
        final w = t.split(RegExp(r'\s+'));
        return t.contains(RegExp(r'[A-Za-z]{2}')) && w.where(word.hasMatch).length >= w.length * 0.6;
      }

      final list = <String>[];
      for (final b in result.blocks) {
        final text = b.lines
            .where((l) => l.boundingBox.top < page.height * 0.91 && !skip.hasMatch(l.text) && english(l.text))
            .map((l) => l.text.trim())
            .join(' ');
        for (final x in text.split(RegExp(r'(?<!\b(?:Dr|Mr|Mrs|Prof|Eng|Fig|e\.g|i\.e)\.)(?<=[.!?])\s+'))) {
          if (x.isNotEmpty) list.add(x);
        }
      }
      return list;
    } finally {
      await recognizer.close();
    }
  }

  Future<void> reader({bool translate = false, bool play = false}) => run(context, () async {
        final lines = await pageLines();
        await tts.stop();
        if (!mounted) return;
        await Navigator.push(context, MaterialPageRoute(builder: (_) => Reader(lines, translate, play)));
      });

  Future<void> speak() => reader(play: true);

  Future<void> translate() => run(context, () async {
        final under = await showDialog<bool>(
          context: context,
          builder: (d) => SimpleDialog(title: const Text('نوع الترجمة'), children: [
            SimpleDialogOption(onPressed: () => Navigator.pop(d, false), child: const Text('📄 قائمة كاملة')),
            SimpleDialogOption(onPressed: () => Navigator.pop(d, true), child: const Text('↕️ تحت كل سطر')),
          ]),
        );
        if (under == null || !mounted) return;
        if (under) return reader(translate: true);
        final parts = await pageLines();
        if (!mounted) return;
        toast(context, 'جاري الترجمة...');
        final out = (await translateAll(parts)).join('\n\n');
        if (!mounted) return;
        showModalBottomSheet(
          context: context,
          builder: (_) => SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(out)),
        );
      });

  Future<void> voices() => run(context, () async {
        final all = (await tts.getVoices as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .where((v) => '${v['locale']}'.startsWith('ar') || '${v['locale']}'.startsWith('en'))
            .toList();
        if (!mounted) return;
        showModalBottomSheet(
          context: context,
          builder: (d) => ListView(children: [
            for (final v in all)
              ListTile(
                title: Text('${accent('${v['locale']}')}  •  ${v['name']}'),
                onTap: () async {
                  final ar = '${v['locale']}'.startsWith('ar');
                  prefs.setStringList('voice_${ar ? 'ar' : 'en'}', ['${v['name']}', '${v['locale']}']);
                  Navigator.pop(d);
                  await tts.setVoice({'name': '${v['name']}', 'locale': '${v['locale']}'});
                  await tts.speak(ar ? 'هذا هو الصوت المختار' : 'This is the selected voice');
                },
              ),
          ]),
        );
      });

  // بالموقع: المتصفح يمنع قراءة ملفات Drive داخل الصفحة، فتفتح في Drive
  bool get external => kIsWeb && driveId(widget.url) != null;

  Widget openButton() => Center(
        child: FilledButton.icon(
          icon: const Icon(Icons.picture_as_pdf),
          label: const Text('فتح الملف'),
          onPressed: () => open(context, 'https://drive.google.com/file/d/${driveId(widget.url)}/view'),
        ),
      );

  @override
  Widget build(BuildContext context) => external
      ? Scaffold(appBar: AppBar(title: Text(widget.title)), body: openButton())
      : Scaffold(
        appBar: AppBar(title: Text(widget.title), actions: [
          IconButton(icon: const Icon(Icons.translate), onPressed: translate),
          IconButton(icon: const Icon(Icons.volume_up), onPressed: speak),
          IconButton(icon: const Icon(Icons.stop), onPressed: tts.stop),
          IconButton(icon: const Icon(Icons.record_voice_over), onPressed: voices),
        ]),
        body: FutureBuilder(
          future: data,
          builder: (_, s) {
            if (s.hasError) return const Center(child: Text('تعذر فتح الملف. تأكد من الإنترنت وأن الرابط متاح للجميع'));
            if (!s.hasData) return const Center(child: CircularProgressIndicator());
            // الصفحة بعرض الشاشة، وعلى الشاشات الكبيرة بحد أقصى مريح
            return Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: min(MediaQuery.sizeOf(context).width, 1000.0),
                height: double.infinity,
                child: SfPdfViewer.memory(s.data!, controller: pdf, pageLayoutMode: PdfPageLayoutMode.continuous, pageSpacing: 4),
              ),
            );
          },
        ),
        bottomNavigationBar: SafeArea(
          child: SizedBox(height: 56, child: Row(children: [
            const Padding(padding: EdgeInsets.all(8), child: Text('السرعة')),
            Expanded(
              child: Slider(
                value: rate,
                min: 0.2,
                max: 0.8,
                onChanged: (v) => setState(() => rate = v),
                onChangeEnd: (v) => prefs.setDouble('rate', v),
              ),
            ),
          ])),
        ),
      );
}

bool isArabic(String s) => RegExp(r'[\u0600-\u06FF\uFB50-\uFEFF]').hasMatch(s);

String accent(String l) {
  final x = l.replaceAll('_', '-').toUpperCase();
  if (x.endsWith('-IQ')) return 'عربي عراقي';
  if (['-SA', '-AE', '-KW', '-QA', '-BH', '-OM'].any(x.endsWith)) return 'عربي خليجي';
  if (x.startsWith('AR')) return 'عربي';
  if (x.endsWith('-GB')) return 'إنجليزي بريطاني';
  if (x.endsWith('-US')) return 'إنجليزي أمريكي';
  return 'إنجليزي ($l)';
}

Future<List<String>> translateAll(List<String> texts) async {
  final m = OnDeviceTranslatorModelManager();
  for (final l in [TranslateLanguage.arabic, TranslateLanguage.english]) {
    if (!await m.isModelDownloaded(l.bcpCode)) await m.downloadModel(l.bcpCode, isWifiRequired: false);
  }
  final en = OnDeviceTranslator(sourceLanguage: TranslateLanguage.english, targetLanguage: TranslateLanguage.arabic);
  final ar = OnDeviceTranslator(sourceLanguage: TranslateLanguage.arabic, targetLanguage: TranslateLanguage.english);
  final out = [for (final t in texts) await (isArabic(t) ? ar : en).translateText(t)];
  await en.close();
  await ar.close();
  return out;
}

class Reader extends StatefulWidget {
  const Reader(this.lines, this.translate, this.play, {super.key});
  final List<String> lines;
  final bool translate, play;
  @override
  State<Reader> createState() => _Reader();
}

class _Reader extends State<Reader> {
  final tts = FlutterTts();
  late final keys = [for (final _ in widget.lines) GlobalKey()];
  List<String>? tr;
  int line = 0, from = 0, to = 0, session = 0, offset = 0;
  bool playing = false;
  double rate = prefs.getDouble('rate') ?? 0.4;

  @override
  void initState() {
    super.initState();
    tts.setProgressHandler((_, a, b, __) {
      if (mounted && playing) {
        setState(() {
          from = offset + a;
          to = offset + b;
        });
      }
    });
    if (widget.translate) {
      run(context, () async {
        final r = await translateAll(widget.lines);
        if (mounted) setState(() => tr = r);
      });
    }
    if (widget.play) WidgetsBinding.instance.addPostFrameCallback((_) => play(0));
  }

  @override
  void dispose() {
    session++;
    tts.stop();
    super.dispose();
  }

  Future<void> stop() async {
    session++;
    await tts.stop();
    if (mounted) setState(() => playing = false);
  }

  // يقرأ من السطر المحدد، ويبدل الصوت حسب لغة كل مقطع
  Future<void> play(int start) => run(context, () async {
        await stop();
        final mine = session;
        await tts.awaitSpeakCompletion(true);
        if (!mounted || mine != session) return;
        setState(() => playing = true);
        for (var i = start; i < widget.lines.length; i++) {
          final text = widget.lines[i];
          final runs = RegExp(r'[\u0600-\u06FF\uFB50-\uFEFF][^A-Za-z]*|[^\u0600-\u06FF\uFB50-\uFEFF]+').allMatches(text);
          for (final part in runs) {
            if (!mounted || mine != session) return;
            final piece = part[0]!;
            if (piece.trim().isEmpty) continue;
            final ar = isArabic(piece);
            await tts.setLanguage(ar ? 'ar' : 'en-US');
            final v = prefs.getStringList('voice_${ar ? 'ar' : 'en'}');
            if (v != null) await tts.setVoice({'name': v[0], 'locale': v[1]});
            await tts.setSpeechRate(rate);
            setState(() {
              line = i;
              offset = part.start;
              from = to = 0;
            });
            final c = keys[i].currentContext;
            if (c != null && c.mounted) Scrollable.ensureVisible(c, alignment: 0.3, duration: const Duration(milliseconds: 300));
            await tts.speak(piece);
          }
        }
        if (mounted && mine == session) setState(() => playing = false);
      });

  Widget english(int i) {
    final t = widget.lines[i];
    const style = TextStyle(fontSize: 18);
    if (!playing || i != line || to <= from || to > t.length) {
      return Text(t, style: style, textDirection: isArabic(t) ? TextDirection.rtl : TextDirection.ltr);
    }
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: t.substring(0, from)),
        TextSpan(text: t.substring(from, to), style: const TextStyle(backgroundColor: Colors.amber, color: Colors.black)),
        TextSpan(text: t.substring(to)),
      ]),
      style: style,
      textDirection: isArabic(t) ? TextDirection.rtl : TextDirection.ltr,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('القراءة والترجمة'), actions: [
          IconButton(icon: Icon(playing ? Icons.stop : Icons.play_arrow), onPressed: () => playing ? stop() : play(line)),
        ]),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (widget.translate && tr == null) const LinearProgressIndicator(),
            for (var i = 0; i < widget.lines.length; i++)
              InkWell(
                key: keys[i],
                onTap: () => play(i),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    english(i),
                    if (tr != null)
                      Text(tr![i], textDirection: isArabic(tr![i]) ? TextDirection.rtl : TextDirection.ltr, style: TextStyle(color: Theme.of(context).colorScheme.primary)),
                  ]),
                ),
              ),
          ]),
        ),
        bottomNavigationBar: SafeArea(
          child: SizedBox(
            height: 56,
            child: Row(children: [
              const Padding(padding: EdgeInsets.all(8), child: Text('سرعة القراءة')),
              Expanded(
                child: Slider(value: rate, min: 0.2, max: 0.8, onChanged: (v) => setState(() => rate = v), onChangeEnd: (v) => prefs.setDouble('rate', v)),
              ),
            ]),
          ),
        ),
      );
}
