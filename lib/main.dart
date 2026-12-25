import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(const MyApp());
}

class Channel {
  final String name, url, logo, group;
  Channel(this.name, this.url, this.logo, this.group);
}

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
  final urlCtrl = TextEditingController();
  late final player = Player();
  late final controller = VideoController(player);
  Channel? current;

  @override
  void initState() {
    super.initState();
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
      final res = await http.get(Uri.parse(url), headers: {
        'User-Agent': 'TiviMate/4.7.0 (Linux; Android 11)',
        'Accept': '*/*',
      });
      channels = parseM3U(res.body);
      groups = ['الكل', ...channels.map((e) => e.group).toSet()];
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('playlist_url', url);
      if (mounted) {
        final msg = channels.isEmpty
            ? 'السيرفر رد ${res.statusCode} بس صفر قناة: ${res.body.length > 150 ? res.body.substring(0, 150) : res.body}'
            : 'تم تحميل ${channels.length} قناة';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(msg), duration: const Duration(seconds: 8)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('خطأ: $e')));
      }
    }
    setState(() => loading = false);
  }

  void play(Channel ch) {
    setState(() => current = ch);
    player.open(Media(ch.url, httpHeaders: {
      'User-Agent': 'TiviMate/4.7.0 (Linux; Android 11)',
    }));
  }

  @override
  void dispose() {
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
                Expanded(
                  child: current == null
                      ? const Center(child: Text('اختر قناة للتشغيل', style: TextStyle(fontSize: 22)))
                      : Video(controller: controller, controls: NoVideoControls),
                ),
                if (current != null)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    color: Colors.black54,
                    child: Text(current!.name, style: const TextStyle(fontSize: 20)),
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
