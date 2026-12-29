import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

final night = ValueNotifier<bool>(false); // 夜跑模式：黑底白字

void main() => runApp(ValueListenableBuilder<bool>(
    valueListenable: night,
    builder: (_, isNight, __) {
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: isNight
            ? ThemeData(
                colorScheme: const ColorScheme.dark(
                    primary: Colors.white,
                    onPrimary: Colors.black,
                    surface: Colors.black,
                    onSurface: Colors.white,
                    onSurfaceVariant: Colors.white))
            : ThemeData(colorSchemeSeed: Colors.teal),
        builder: (context, child) {
          // 全 App 文字至少放大 1.4 倍
          final mq = MediaQuery.of(context);
          final scale = mq.textScaler.scale(10) / 10;
          return MediaQuery(
              data: mq.copyWith(
                  textScaler: TextScaler.linear(scale < 1.4 ? 1.4 : scale)),
              child: child!);
        },
        home: const Splash(),
      );
    }));

class Splash extends StatefulWidget {
  const Splash({super.key});
  @override
  State<Splash> createState() => _SplashState();
}

class _SplashState extends State<Splash> {
  Timer? wait;
  bool left = false;

  @override
  void initState() {
    super.initState();
    wait = Timer(const Duration(seconds: 10), leave);
  }

  void leave() {
    if (left || !mounted) return;
    left = true;
    wait?.cancel();
    Navigator.of(context)
        .pushReplacement(MaterialPageRoute(builder: (_) => const Home()));
  }

  @override
  void dispose() {
    wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF030C18),
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: leave,
          child: Stack(fit: StackFit.expand, children: [
            Image.asset('splash.jpg', fit: BoxFit.cover),
            const SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('點一下跳過',
                      style: TextStyle(color: Colors.white70, fontSize: 16)),
                ),
              ),
            ),
          ]),
        ),
      );
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final tts = FlutterTts();
  final stepInput = TextEditingController(text: '1');
  SharedPreferences? prefs;
  StreamSubscription<Position>? sub;
  Timer? timer;
  Position? last;
  DateTime? since; // 目前這段開始時間，暫停時為 null
  Duration saved = Duration.zero;
  double meters = 0;
  int step = 1000, nextMark = 1000;
  bool paused = false, busy = false;
  String msg = '';
  Timer? msgTimer;

  // 提示訊息 5 秒後自動消失
  void say(String text) {
    if (!mounted) return;
    msgTimer?.cancel();
    setState(() => msg = text);
    msgTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => msg = '');
    });
  }
  List<String> history = [];

  bool get active => sub != null;
  Duration get elapsed =>
      saved + (since == null ? Duration.zero : DateTime.now().difference(since!));
  String get time => elapsed.toString().split('.').first;
  String label(int m) =>
      m < 1000 ? '$m公尺' : '${m % 1000 == 0 ? m ~/ 1000 : m / 1000}公里';

  @override
  void initState() {
    super.initState();
    setup();
  }

  Future<void> setup() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    night.value = p.getBool('night') ?? false;
    setState(() {
      prefs = p;
      history = p.getStringList('trips') ?? [];
      step = nextMark = p.getInt('step') ?? 1000;
      stepInput.text = '${step % 1000 == 0 ? step ~/ 1000 : step / 1000}';
    });
    await tts.setLanguage('zh-TW');
  }

  Future<void> start() async {
    if (!await Geolocator.isLocationServiceEnabled()) {
      say('請開啟手機定位');
      return;
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    if (p != LocationPermission.always && p != LocationPermission.whileInUse) {
      say('請允許定位權限');
      return;
    }
    // 鎖屏記錄需要的權限
    await Permission.notification.request();
    await Permission.locationAlways.request();
    await Permission.ignoreBatteryOptimizations.request();
    if (!mounted) return;
    setState(() {
      meters = 0;
      saved = Duration.zero;
      since = DateTime.now();
      nextMark = step;
      last = null;
      paused = false;
    });
    say('記錄中');
    sub = Geolocator.getPositionStream(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 0,
        intervalDuration: const Duration(seconds: 1),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: '跑步記錄中',
          notificationText: '關閉螢幕仍會繼續',
          enableWakeLock: true,
          setOngoing: true,
        ),
      ),
    ).listen(onPosition, onError: (_) => say('定位發生錯誤'));
    timer =
        Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    tts.speak('開始記錄');
  }

  void onPosition(Position p) {
    if (paused || p.accuracy > 30) return;
    if (last != null) {
      final d = Geolocator.distanceBetween(
          last!.latitude, last!.longitude, p.latitude, p.longitude);
      if (d < 5) return;
      meters += d;
    }
    last = p;
    if (meters >= nextMark) {
      final mark = meters ~/ step * step;
      tts.speak('已完成${label(mark)}，用時${elapsed.inHours}小時'
          '${elapsed.inMinutes % 60}分${elapsed.inSeconds % 60}秒');
      nextMark = mark + step;
    }
    setState(() {});
  }

  void togglePause() {
    setState(() {
      if (paused) {
        since = DateTime.now();
      } else {
        saved = elapsed;
        since = null;
      }
      paused = !paused;
      last = null; // 暫停期間移動的距離不計
    });
    say(paused ? '已暫停' : '記錄中');
    tts.speak(paused ? '暫停' : '繼續');
  }

  Future<void> finish() async {
    saved = elapsed;
    since = null;
    await sub?.cancel();
    sub = null;
    timer?.cancel();
    final km = (meters / 1000).toStringAsFixed(2);
    history.insert(
        0, '${DateTime.now().toString().substring(0, 16)}\n$km 公里　$time');
    await prefs?.setStringList('trips', history);
    tts.speak('記錄結束，總共$km公里');
    setState(() {
      paused = false;
      meters = 0; // 儲存後自動歸零
      saved = Duration.zero;
      nextMark = step;
      last = null;
    });
    say('已儲存');
  }

  Future<bool> confirm(String title) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(title: Text(title), actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('確定')),
        ]),
      ) ??
      false;

  Future<void> reset() async {
    if (!await confirm('歸零目前的距離和時間？')) return;
    setState(() {
      meters = 0;
      saved = Duration.zero;
      since = active && !paused ? DateTime.now() : null;
      nextMark = step;
      last = null;
    });
  }

  Future<void> remove(int i) async {
    final item = history[i];
    if (!await confirm('刪除這筆紀錄？\n$item')) return;
    setState(() => history.remove(item));
    await prefs?.setStringList('trips', history);
  }

  void applyStep() {
    final km = double.tryParse(stepInput.text.trim().replaceAll(',', '.'));
    FocusScope.of(context).unfocus();
    if (km == null || km < 0.05 || km > 100) {
      say('請輸入 0.05 到 100 公里');
      return;
    }
    setState(() {
      step = (km * 1000).round();
      nextMark = (meters ~/ step + 1) * step;
    });
    say('每${label(step)}播報');
    prefs?.setInt('step', step);
  }

  Widget button(String text, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.all(4),
        child: FilledButton(
          onPressed: () async {
            if (busy) return;
            busy = true;
            try {
              await Future.sync(onTap);
            } finally {
              busy = false;
            }
          },
          child: Text(text, style: const TextStyle(fontSize: 22)),
        ),
      );

  @override
  void dispose() {
    sub?.cancel();
    timer?.cancel();
    msgTimer?.cancel();
    stepInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('里程記錄'), actions: [
        TextButton(
          onPressed: () {
            night.value = !night.value;
            prefs?.setBool('night', night.value);
            setState(() {}); // 按鈕文字立即更新
          },
          child: Text(night.value ? '日間模式' : '夜跑模式'),
        ),
      ]),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Column(children: [
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text((meters / 1000).toStringAsFixed(2),
                  style: const TextStyle(
                      fontSize: 90, fontWeight: FontWeight.bold)),
            ),
            const Text('公里', style: TextStyle(fontSize: 24)),
            Text(time, style: const TextStyle(fontSize: 36)),
            Text(msg, style: const TextStyle(fontSize: 22)),
            const SizedBox(height: 12),
            Wrap(alignment: WrapAlignment.center, children: [
              if (!active) button('開始', start),
              if (active) button(paused ? '繼續' : '暫停', togglePause),
              if (active) button('停止並儲存', finish),
            ]),
            OutlinedButton(onPressed: reset, child: const Text('歸零')),
            Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
              const Text('語音播報：每 '),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: stepInput,
                  textAlign: TextAlign.center,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  onSubmitted: (_) => applyStep(),
                ),
              ),
              const Text(' 公里 '),
              TextButton(onPressed: applyStep, child: const Text('套用')),
            ]),
          ]),
          const Divider(height: 32),
          for (var i = 0; i < history.length; i++)
            ListTile(
              title: Text(history[i]),
              trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => remove(i)),
            ),
        ]),
      ),
    );
  }
}
