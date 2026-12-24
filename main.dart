import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(MaterialApp(
    theme: ThemeData(colorSchemeSeed: Colors.teal), home: const Home()));

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final tts = FlutterTts();
  final stepInput = TextEditingController(text: '1');
  StreamSubscription<Position>? sub;
  Timer? timer;
  Position? last;
  DateTime? start, stopAt;
  int step = 1000; // 語音間隔（公尺）
  int nextMark = 1000;
  double meters = 0;
  bool busy = false;
  String msg = '按「開始」記錄';
  List<String> history = [];

  Duration get elapsed =>
      start == null
      ? Duration.zero
      : (stopAt ?? DateTime.now()).difference(start!);

  @override
  void initState() {
    super.initState();
    setup();
  }

  Future<void> setup() async {
    final p = await SharedPreferences.getInstance();
    if (mounted) {
      setState(() {
        history = p.getStringList('trips') ?? [];
        step = p.getInt('step') ?? 1000;
        nextMark = step;
        stepInput.text = '${step % 1000 == 0 ? step ~/ 1000 : step / 1000}';
      });
    }
    await tts.setLanguage('zh-TW');
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      await tts.setSharedInstance(true);
      await tts.setIosAudioCategory(IosTextToSpeechAudioCategory.playback, [
        IosTextToSpeechAudioCategoryOptions.mixWithOthers,
        IosTextToSpeechAudioCategoryOptions.duckOthers,
      ]);
    }
  }

  LocationSettings settings() {
    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: LocationAccuracy.best,
        distanceFilter: 5,
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: '里程記錄中',
          notificationText: 'App 正在背景記錄距離',
          enableWakeLock: true,
        ),
      );
    }
    return AppleSettings(
      accuracy: LocationAccuracy.best,
      distanceFilter: 5,
      activityType: ActivityType.fitness,
      pauseLocationUpdatesAutomatically: false,
      allowBackgroundLocationUpdates: true,
      showBackgroundLocationIndicator: true,
    );
  }

  Future<bool> allowed() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) {
      p = await Geolocator.requestPermission();
    }
    return p == LocationPermission.always ||
        p == LocationPermission.whileInUse;
  }

  Future<void> begin() async {
    if (!await allowed()) {
      setState(() => msg = '請開啟定位服務並允許權限');
      return;
    }
    setState(() {
      meters = 0;
      nextMark = step;
      stopAt = null;
      last = null;
      start = DateTime.now();
      msg = '記錄中';
    });
    sub = Geolocator.getPositionStream(locationSettings: settings())
        .listen(onPosition, onError: (_) => setState(() => msg = '定位發生錯誤'));
    timer = Timer.periodic(
        const Duration(seconds: 1), (_) => setState(() {}));
    tts.speak('開始記錄');
  }

  void onPosition(Position p) {
    if (p.accuracy > 30) return; // 忽略不準的點
    if (last != null) {
      meters += Geolocator.distanceBetween(
          last!.latitude, last!.longitude, p.latitude, p.longitude);
    }
    last = p;
    if (meters >= nextMark) {
      final mark = meters ~/ step * step;
      tts.speak('已完成${label(mark)}，用時'
          '${elapsed.inHours}小時${elapsed.inMinutes % 60}分${elapsed.inSeconds % 60}秒');
      nextMark = mark + step;
    }
    setState(() {});
  }

  String label(int m) =>
      m < 1000 ? '$m公尺' : '${m % 1000 == 0 ? m ~/ 1000 : m / 1000}公里';

  Future<void> setStep(int v) async {
    setState(() {
      step = v;
      nextMark = (meters ~/ v + 1) * v;
    });
    final p = await SharedPreferences.getInstance();
    await p.setInt('step', v);
  }

  void applyStep() {
    final km = double.tryParse(stepInput.text.trim().replaceAll(',', '.'));
    final ok = km != null && km >= 0.05 && km <= 100;
    if (ok) setStep((km * 1000).round());
    FocusScope.of(context).unfocus();
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? '已設定每${label((km * 1000).round())}播報'
            : '請輸入 0.05 到 100 之間的公里數')));
  }

  Future<void> reset() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('歸零目前的距離和時間？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(c, true), child: const Text('歸零')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() {
      meters = 0;
      nextMark = step;
      last = null;
      start = sub == null ? null : DateTime.now();
      stopAt = null;
    });
  }

  Future<void> end() async {
    await sub?.cancel();
    sub = null;
    timer?.cancel();
    stopAt = DateTime.now();
    final km = (meters / 1000).toStringAsFixed(2);
    final date = start!.toString().substring(0, 16);
    history.insert(0, '$date　$km 公里　${elapsed.toString().split('.').first}');
    final p = await SharedPreferences.getInstance();
    await p.setStringList('trips', history);
    await tts.speak('記錄結束，總共$km公里');
    setState(() => msg = '已儲存');
  }

  Future<void> toggle() async {
    if (busy) return;
    busy = true;
    try {
      await (sub == null ? begin() : end());
    } finally {
      busy = false;
    }
  }

  @override
  void dispose() {
    sub?.cancel();
    timer?.cancel();
    tts.stop();
    stepInput.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final time = elapsed.toString().split('.').first;
    return Scaffold(
      appBar: AppBar(title: const Text('里程記錄')),
      body: SafeArea(
        child: Column(children: [
          const SizedBox(height: 24),
          Text((meters / 1000).toStringAsFixed(2),
              style: const TextStyle(fontSize: 72, fontWeight: FontWeight.bold)),
          const Text('公里'),
          Text(time, style: const TextStyle(fontSize: 32)),
          Text(msg),
          const SizedBox(height: 16),
          FilledButton(
              onPressed: toggle, child: Text(sub == null ? '開始' : '停止並儲存')),
          OutlinedButton(onPressed: reset, child: const Text('歸零')),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Text('語音播報：每 '),
            SizedBox(
              width: 80,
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
          const Divider(height: 32),
          Expanded(
            child: ListView(
                children: [for (final t in history) ListTile(title: Text(t))]),
          ),
        ]),
      ),
    );
  }
}
