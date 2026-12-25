import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const MyApp());
}

class Channel {
  final String name, url, logo, group;
  Channel(this.name, this.url, this.logo, this.group);
}

const headers = {
  'User-Agent': 'TiviMate/4.7.0 (Linux; Android 11) ExoPlayerLib/2.18.1',
  'Accept': '*/*',
};

String safe(String s) =>
    s.replaceAll(RegExp(r'/live/[^/]+/[^/]+/'), '/live/***/***/');

List<Channel> parseM3U(String content) {
  final list = <Channel>[];
  String name = '', logo = '', group = 'عام';
  for (var line in content.split('\n')) {
    line = line.trim();
    if (line.startsWith('#EXTINF')) {
      name = line.split(',').last.trim();
      logo = RegExp(r'tvg-logo="([^"]*)"').firstMatch(line)?.group(1) ?? '';
      group = RegExp(r'group-title="([^"]*)"').firstMatch(line)?.group(1) ?? 'عام';
    } else if (line.startsWith('http')) {
      list.add(Channel(name, line, logo, group));
    }
  }
  return list;
}

Future<List<Channel>> loadXtream(Uri uri) async {
  final user = uri.queryParameters['username'] ?? '';
  final pass = uri.queryParameters['password'] ?? '';
  final base = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
  if (user.isEmpty || pass.isEmpty) return [];

  final catRes = await http.get(
    Uri.parse('$base/player_api.php?username=$user&password=$pass&action=get_live_categories'),
    headers: headers,
  );
  final cats = <String, String>{};
  if (catRes.statusCode == 200) {
    for (final c in jsonDecode(utf8.decode(catRes.bodyBytes)) as List) {
      cats[c['category_id'].toString()] = c['category_name'].toString();
    }
  }

  final res = await http.get(
    Uri.parse('$base/player_api.php?username=$user&password=$pass&action=get_live_streams'),
    headers: headers,
  );
  if (res.statusCode != 200) {
    throw Exception('Xtream رد ${res.statusCode}');
  }
  final list = <Channel>[];
  for (final s in jsonDecode(utf8.decode(res.bodyBytes)) as List) {
    final id = s['stream_id'].toString();
    list.add(Channel(
      s['name'].toString(),
      '$base/live/$user/$pass/$id.m3u8',
      s['stream_icon']?.toString() ?? '',
      cats[s['category_id'].toString()] ?? 'عام',
    ));
  }
  return list;
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: const Color(0xFF0F172A)),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  List<Channel> channels = [];
  List<String> groups = [];
  String selectedGroup = 'الكل';
  bool loading = false;
  bool fullscreen = false;
  String playerStatus = '';
  final urlCtrl = TextEditingController();
  late final player = Player();
  late final controller = VideoController(player);
  Channel? current;

  @override
  void initState() {
    super.initState();
    player.stream.error.listen((e) {
      if (mounted) setState(() => playerStatus = 'خطأ تشغيل: ${safe(e)}');
    });
    player.stream.playing.listen((p) {
      if (mounted && p) setState(() => playerStatus = 'بيشتغل');
    });
    loadSaved();
  }

  Future<void> loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString('playlist_url');
    if (url != null) loadPlaylist(url);
  }

  Future<void> loadPlaylist(String url) async {
    url = url.trim().replaceAll(' ', '');
    setState(() => loading = true);
    try {
      final uri = Uri.parse(url);
      channels = await loadXtream(uri);
      if (channels.isEmpty) {
        final res = await http.get(uri, headers: headers);
        channels = parseM3U(res.body);
        if (channels.isEmpty) {
          throw Exception('السيرفر رد ${res.statusCode} وصفر قناة');
        }
      }
      groups = ['الكل', ...channels.map((e) => e.group).toSet()];
      selectedGroup = 'الكل';
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('playlist_url', url);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم تحميل ${channels.length} قناة')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('خطأ: $e'), duration: const Duration(seconds: 8)),
        );
      }
    }
    setState(() => loading = false);
  }

  Future<void> play(Channel ch) async {
    setState(() {
      current = ch;
      playerStatus = 'بفحص رابط القناة...';
    });
    try {
      final client = http.Client();
      final req = http.Request('GET', Uri.parse(ch.url));
      req.headers.addAll(headers);
      req.followRedirects = false;
      final res = await client.send(req);
      final location = res.headers['location'];
      await res.stream.drain();
      client.close();
      if (location != null) {
        if (location.contains('blocked')) {
          setState(() => playerStatus = 'السيرفر حظر القناة دي');
          return;
        }
        player.open(Media(location, httpHeaders: headers));
      } else {
        player.open(Media(ch.url, httpHeaders: headers));
      }
    } catch (e) {
      setState(() => playerStatus = 'خطأ فحص: ${safe(e.toString())}');
      player.open(Media(ch.url, httpHeaders: headers));
    }
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  Widget videoArea() {
    return GestureDetector(
      onTap: () {
        if (current != null) setState(() => fullscreen = !fullscreen);
      },
      child: current == null
          ? const Center(child: Text('اختر قناة للتشغيل', style: TextStyle(fontSize: 22)))
          : Video(controller: controller, controls: NoVideoControls),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (fullscreen) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SizedBox.expand(child: videoArea()),
      );
    }
    final filtered = selectedGroup == 'الكل'
        ? channels
        : channels.where((e) => e.group == selectedGroup).toList();
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 200,
            color: const Color(0xFF1E293B),
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('TiviClone', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: groups.length,
                    itemBuilder: (_, i) => ListTile(
                      autofocus: i == 0,
                      selected: selectedGroup == groups[i],
                      selectedTileColor: Colors.blue,
                      title: Text(groups[i]),
                      onTap: () => setState(() => selectedGroup = groups[i]),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: ElevatedButton(
                    onPressed: showAddDialog,
                    child: const Text('+ إضافة Playlist'),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 320,
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: filtered.length,
                    itemBuilder: (_, i) {
                      final ch = filtered[i];
                      return ListTile(
                        leading: ch.logo.isNotEmpty
                            ? Image.network(ch.logo, width: 50, height: 50, errorBuilder: (_, __, ___) => const Icon(Icons.tv))
                            : const Icon(Icons.tv),
                        title: Text(ch.name, maxLines: 1),
                        subtitle: Text(ch.group),
                        selected: current?.url == ch.url,
                        onTap: () => play(ch),
                      );
                    },
                  ),
          ),
          Expanded(
            child: Column(
              children: [
                Expanded(child: videoArea()),
                if (current != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    color: Colors.black54,
                    child: Text('${current!.name}\n$playerStatus\nدوس على الصورة لملء الشاشة', style: const TextStyle(fontSize: 18)),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void showAddDialog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('إضافة M3U / Xtream'),
        content: TextField(
          controller: urlCtrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'الصق رابط M3U هنا'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () {
              Navigator.pop(context);
              loadPlaylist(urlCtrl.text);
            },
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
  }
}
