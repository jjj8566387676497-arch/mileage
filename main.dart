import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

final red = ValueNotifier<bool>(true); // 紅光夜視模式

void main() => runApp(ValueListenableBuilder<bool>(
    valueListenable: red,
    builder: (_, isRed, __) {
      final c = isRed ? const Color(0xFFFF5A4D) : const Color(0xFFB8F25A);
      final base = ThemeData.dark();
      return MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: base.copyWith(
          scaffoldBackgroundColor: Colors.black,
          colorScheme: ColorScheme.dark(
              primary: c, onPrimary: Colors.black, surface: Colors.black),
          textTheme: base.textTheme.apply(bodyColor: c, displayColor: c),
          iconTheme: IconThemeData(color: c),
        ),
        home: const Home(),
      );
    }));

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
  String msg = '準備開跑';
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
    red.value = p.getBool('red') ?? true;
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
      setState(() => msg = '請開啟手機定位');
      return;
    }
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    if (p != LocationPermission.always && p != LocationPermission.whileInUse) {
      setState(() => msg = '請允許定位權限');
      return;
    }
    setState(() {
      meters = 0;
      saved = Duration.zero;
      since = DateTime.now();
      nextMark = step;
      last = null;
      paused = false;
      msg = '記錄中';
    });
    sub = Geolocator.getPositionStream(
      locationSettings: AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 5,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: '跑步記錄中',
          notificationText: '關閉螢幕仍會繼續',
          enableWakeLock: true,
        ),
      ),
    ).listen(onPosition, onError: (_) => setState(() => msg = '定位發生錯誤'));
    timer =
        Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    tts.speak('開始記錄');
  }

  void onPosition(Position p) {
    if (paused || p.accuracy > 30) return;
    if (last != null) {
      meters += Geolocator.distanceBetween(
          last!.latitude, last!.longitude, p.latitude, p.longitude);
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
      msg = paused ? '已暫停' : '記錄中';
    });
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
      msg = '已儲存';
    });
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
      setState(() => msg = '請輸入 0.05 到 100 公里');
      return;
    }
    setState(() {
      step = (km * 1000).round();
      nextMark = (meters ~/ step + 1) * step;
      msg = '每${label(step)}播報';
    });
    prefs?.setInt('step', step);
  }

  Widget big(String text, VoidCallback onTap) => Expanded(
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 72)),
            onPressed: () async {
              if (busy) return;
              busy = true;
              try {
                await Future.sync(onTap);
              } finally {
                busy = false;
              }
            },
            child: Text(text, style: const TextStyle(fontSize: 24)),
          ),
        ),
      );

  @override
  void dispose() {
    sub?.cancel();
    timer?.cancel();
    stepInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Row(children: [
            Expanded(child: Text(msg, style: const TextStyle(fontSize: 18))),
            TextButton(
              onPressed: () {
                red.value = !red.value;
                prefs?.setBool('red', red.value);
              },
              child: const Text('切換夜間色'),
            ),
          ]),
          FittedBox(
            child: Text((meters / 1000).toStringAsFixed(2),
                style: const TextStyle(
                    fontSize: 110, fontWeight: FontWeight.w800)),
          ),
          Text('公里\n$time',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 32)),
          const SizedBox(height: 16),
          Row(children: [
            if (!active) big('開始', start),
            if (active) big(paused ? '繼續' : '暫停', togglePause),
            if (active) big('結束儲存', finish),
          ]),
          TextButton(onPressed: reset, child: const Text('歸零')),
          TextField(
            controller: stepInput,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (_) => applyStep(),
            decoration: InputDecoration(
              labelText: '每幾公里語音播報',
              suffixIcon: TextButton(
                  onPressed: applyStep, child: const Text('套用')),
            ),
          ),
          const SizedBox(height: 24),
          const Text('跑步紀錄', style: TextStyle(fontSize: 20)),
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
