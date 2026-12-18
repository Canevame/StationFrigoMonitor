import 'dart:async';
import 'dart:convert';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const defaultBaseUrl = 'http://10.3.141.1:9090';
const sensorDefaults = [
  SensorConfig(idx: 15, name: 'NODE 2 Lora Temp 1'),
  SensorConfig(idx: 16, name: 'NODE 2 Lora Temp 2'),
  SensorConfig(idx: 17, name: 'NODE 2 Lora Temp 3'),
];

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.instance.initialize();
  runApp(const StationFrigoApp());
}

class SensorConfig {
  final int idx;
  final String name;
  const SensorConfig({required this.idx, required this.name});
}

class SensorReading {
  final int idx;
  final String name;
  final double? temperature;
  final String status;
  final DateTime updated;
  final List<FlSpot> history;
  const SensorReading({
    required this.idx, required this.name, required this.temperature,
    required this.status, required this.updated, this.history = const [],
  });
}

class DomoticzService {
  String baseUrl;
  String username;
  String password;
  DomoticzService({required this.baseUrl, this.username = '', this.password = ''});

  Future<Map<String, dynamic>> getDevice(int idx) async {
    final uri = Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/json.htm')
        .replace(queryParameters: {'type': 'devices', 'rid': '$idx'});
    final headers = <String, String>{};
    if (username.isNotEmpty) {
      headers['authorization'] = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    }
    final response = await http.get(uri, headers: headers).timeout(const Duration(seconds: 8));
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) throw Exception('Réponse Domoticz invalide');
    final result = decoded['result'];
    if (result is! List || result.isEmpty || result.first is! Map) {
      throw Exception('Capteur IDX $idx introuvable');
    }
    return Map<String, dynamic>.from(result.first as Map);
  }

  Future<List<FlSpot>> getHistory(int idx) async {
    final uri = Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/json.htm')
        .replace(queryParameters: {
      'type': 'graph', 'sensor': 'counter', 'idx': '$idx', 'range': 'day'
    });
    final headers = <String, String>{};
    if (username.isNotEmpty) {
      headers['authorization'] = 'Basic ${base64Encode(utf8.encode('$username:$password'))}';
    }
    final response = await http.get(uri, headers: headers).timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) throw Exception('Historique HTTP ${response.statusCode}');
    final decoded = jsonDecode(response.body);
    final raw = decoded is Map ? (decoded['result'] ?? decoded['data']) : null;
    if (raw is! List) return [];
    final spots = <FlSpot>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is Map) {
        final y = _number(item['te'] ?? item['temperature'] ?? item['v'] ?? item['value']);
        if (y != null) spots.add(FlSpot(i.toDouble(), y));
      }
    }
    return spots;
  }

  static double? _number(dynamic value) {
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value.replaceAll(',', '.'));
    return null;
  }
}

class NotificationService {
  NotificationService._();
  static final instance = NotificationService._();
  final plugin = FlutterLocalNotificationsPlugin();

  Future<void> initialize() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    await plugin.initialize(const InitializationSettings(android: android));
    await plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  Future<void> show(int idx, String title, String body) async {
    const details = NotificationDetails(
      android: AndroidNotificationDetails(
        'station_frigo_alerts', 'Alertes StationFrigo',
        channelDescription: 'Alertes de température des capteurs',
        importance: Importance.max, priority: Priority.high,
      ),
    );
    await plugin.show(idx, title, body, details);
  }
}

class StationFrigoApp extends StatelessWidget {
  const StationFrigoApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'StationFrigo Monitor',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF16A6A1), brightness: Brightness.dark),
      scaffoldBackgroundColor: const Color(0xFF101820), useMaterial3: true),
    home: const DashboardPage(),
  );
}

class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});
  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  String baseUrl = defaultBaseUrl;
  String username = '';
  String password = '';
  final Map<int, double> low = {15: 0, 16: 0, 17: 0};
  final Map<int, double> high = {15: 8, 16: 8, 17: 8};
  final Map<int, SensorReading> readings = {};
  final Map<int, bool> alertEnabled = {15: true, 16: true, 17: true};
  Timer? timer;
  bool loading = true;
  String? error;
  DateTime? lastRefresh;

  DomoticzService get api => DomoticzService(baseUrl: baseUrl, username: username, password: password);

  @override
  void initState() {
    super.initState();
    _loadSettings().then((_) { _refresh(); timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh()); });
  }

  Future<void> _loadSettings() async {
    final p = await SharedPreferences.getInstance();
    setState(() {
      baseUrl = p.getString('url') ?? defaultBaseUrl;
      username = p.getString('username') ?? '';
      password = p.getString('password') ?? '';
      for (final s in sensorDefaults) {
        low[s.idx] = p.getDouble('low_${s.idx}') ?? 0;
        high[s.idx] = p.getDouble('high_${s.idx}') ?? 8;
        alertEnabled[s.idx] = p.getBool('enabled_${s.idx}') ?? true;
      }
    });
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    try {
      final service = api;
      for (final sensor in sensorDefaults) {
        final data = await service.getDevice(sensor.idx);
        final temp = DomoticzService._number(data['Temp'] ?? data['Temperature'] ?? data['Data']);
        final name = (data['Name'] ?? sensor.name).toString();
        final status = (data['Status'] ?? 'OK').toString();
        List<FlSpot> history = [];
        try { history = await service.getHistory(sensor.idx); } catch (_) {}
        final previous = readings[sensor.idx]?.temperature;
        readings[sensor.idx] = SensorReading(idx: sensor.idx, name: name,
          temperature: temp, status: status, updated: DateTime.now(), history: history);
        if (temp != null && previous != null && alertEnabled[sensor.idx] == true) {
          final crossedLow = previous >= low[sensor.idx]! && temp < low[sensor.idx]!;
          final crossedHigh = previous <= high[sensor.idx]! && temp > high[sensor.idx]!;
          if (crossedLow) {
            await NotificationService.instance.show(sensor.idx, '$name : température basse', '$temp °C (seuil ${low[sensor.idx]} °C)');
          } else if (crossedHigh) {
            await NotificationService.instance.show(sensor.idx, '$name : température élevée', '$temp °C (seuil ${high[sensor.idx]} °C)');
          }
        }
      }
      if (mounted) setState(() { loading = false; error = null; lastRefresh = DateTime.now(); });
    } catch (e) {
      if (mounted) setState(() { loading = false; error = e.toString(); });
    }
  }

  Future<void> _settings() async {
    final url = TextEditingController(text: baseUrl);
    final user = TextEditingController(text: username);
    final pass = TextEditingController(text: password);
    await showDialog(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Connexion Domoticz'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(controller: url, decoration: const InputDecoration(labelText: 'Adresse du serveur')),
        TextField(controller: user, decoration: const InputDecoration(labelText: 'Utilisateur (facultatif)')),
        TextField(controller: pass, obscureText: true, decoration: const InputDecoration(labelText: 'Mot de passe (facultatif)')),
        const SizedBox(height: 8),
        const Text('IDX des capteurs : 15, 16 et 17', style: TextStyle(color: Colors.white70)),
      ])),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
        FilledButton(onPressed: () async {
          final p = await SharedPreferences.getInstance();
          await p.setString('url', url.text.trim());
          await p.setString('username', user.text);
          await p.setString('password', pass.text);
          if (mounted) setState(() { baseUrl = url.text.trim(); username = user.text; password = pass.text; });
          if (ctx.mounted) Navigator.pop(ctx);
          _refresh();
        }, child: const Text('Enregistrer')],
      ),
    ));
  }

  Future<void> _sensorSettings(SensorConfig sensor) async {
    final lo = TextEditingController(text: low[sensor.idx]!.toString());
    final hi = TextEditingController(text: high[sensor.idx]!.toString());
    bool enabled = alertEnabled[sensor.idx] ?? true;
    await showDialog(context: context, builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) => AlertDialog(
      title: Text('Alertes - ${sensor.name}'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        SwitchListTile(value: enabled, title: const Text('Activer les alertes'), onChanged: (v) => setLocal(() => enabled = v)),
        TextField(controller: lo, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Seuil minimum (°C)')),
        TextField(controller: hi, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Seuil maximum (°C)')),
      ]),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Annuler')),
        FilledButton(onPressed: () async {
          final a = double.tryParse(lo.text.replaceAll(',', '.'));
          final b = double.tryParse(hi.text.replaceAll(',', '.'));
          if (a == null || b == null || a >= b) return;
          final p = await SharedPreferences.getInstance();
          await p.setDouble('low_${sensor.idx}', a); await p.setDouble('high_${sensor.idx}', b);
          await p.setBool('enabled_${sensor.idx}', enabled);
          if (mounted) setState(() { low[sensor.idx] = a; high[sensor.idx] = b; alertEnabled[sensor.idx] = enabled; });
          if (ctx.mounted) Navigator.pop(ctx);
        }, child: const Text('Enregistrer')],
      ),
    )));
  }

  @override
  void dispose() { timer?.cancel(); super.dispose(); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('StationFrigo Monitor'), actions: [
      IconButton(onPressed: _refresh, icon: const Icon(Icons.refresh), tooltip: 'Actualiser'),
      IconButton(onPressed: _settings, icon: const Icon(Icons.settings), tooltip: 'Configuration'),
    ]),
    body: RefreshIndicator(onRefresh: _refresh, child: ListView(
      padding: const EdgeInsets.all(16), children: [
        Card(color: const Color(0xFF1B2A36), child: ListTile(
          leading: Icon(error == null ? Icons.cloud_done : Icons.cloud_off, color: error == null ? Colors.greenAccent : Colors.redAccent),
          title: Text(error == null ? 'Domoticz connecté' : 'Erreur de connexion'),
          subtitle: Text(error ?? baseUrl),
          trailing: loading ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator()) : null,
        )),
        if (error != null) Padding(padding: const EdgeInsets.all(8), child: Text(error!, style: const TextStyle(color: Colors.orangeAccent))),
        const SizedBox(height: 8),
        for (final sensor in sensorDefaults) _sensorCard(sensor),
        if (lastRefresh != null) Center(child: Text('Dernière mise à jour : ${TimeOfDay.fromDateTime(lastRefresh!).format(context)}', style: const TextStyle(color: Colors.white54))),
      ],
    )),
  );

  Widget _sensorCard(SensorConfig sensor) {
    final r = readings[sensor.idx];
    final t = r?.temperature;
    final out = t != null && (t < low[sensor.idx]! || t > high[sensor.idx]!);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(r?.name ?? sensor.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
          IconButton(onPressed: () => _sensorSettings(sensor), icon: const Icon(Icons.tune), tooltip: 'Régler les alertes'),
        ]),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text(t == null ? '--' : t.toStringAsFixed(1), style: TextStyle(fontSize: 38, fontWeight: FontWeight.bold, color: out ? Colors.orangeAccent : Colors.cyanAccent)),
          const Padding(padding: EdgeInsets.only(bottom: 6, left: 4), child: Text('°C', style: TextStyle(fontSize: 18))),
          const Spacer(),
          Text(out ? 'HORS SEUIL' : (r?.status ?? 'En attente'), style: TextStyle(color: out ? Colors.orangeAccent : Colors.greenAccent)),
        ]),
        Text('Limites : ${low[sensor.idx]} à ${high[sensor.idx]} °C', style: const TextStyle(color: Colors.white60)),
        const SizedBox(height: 14),
        SizedBox(height: 115, child: r == null || r.history.length < 2
          ? const Center(child: Text('Historique indisponible', style: TextStyle(color: Colors.white38)))
          : LineChart(LineChartData(
              gridData: const FlGridData(show: true, drawVerticalLine: false),
              titlesData: const FlTitlesData(show: false),
              borderData: FlBorderData(show: false),
              lineBarsData: [LineChartBarData(spots: r.history, isCurved: true, dotData: const FlDotData(show: false), belowBarData: BarAreaData(show: true))],
            ))),
      ])),
    );
  }
}
