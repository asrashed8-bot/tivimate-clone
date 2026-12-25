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

String safe(String s) => s
    .replaceAll(RegExp(r'/(live|movie|series)/[^/]+/[^/]+/'), r'/$1/***/***/');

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
  // 0 مباشر، 1 أفلام، 2 مسلسلات
  int mode = 0;
  final cache = <int, List<Channel>>{};
  List<Channel> channels = [];
  List<String> groups = [];
  Set<String> favorites = {};
  String selectedGroup = 'الكل';
  String query = '';
  bool loading = false;
  bool fullscreen = false;
  String playerStatus = '';
  String base = '', user = '', pass = '';
  String? episodesTitle;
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
    favorites = (prefs.getStringList('favorites') ?? []).toSet();
    final url = prefs.getString('playlist_url');
    if (url != null) loadPlaylist(url);
  }

  Future<void> toggleFavorite(Channel ch) async {
    setState(() {
      if (favorites.contains(ch.url)) {
        favorites.remove(ch.url);
      } else {
        favorites.add(ch.url);
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('favorites', favorites.toList());
  }

  Future<dynamic> api(String action) async {
    final res = await http.get(
      Uri.parse('$base/player_api.php?username=$user&password=$pass&action=$action'),
      headers: headers,
    );
    if (res.statusCode != 200) throw Exception('السيرفر رد ${res.statusCode}');
    return jsonDecode(utf8.decode(res.bodyBytes));
  }

  Future<Map<String, String>> fetchCats(String action) async {
    final cats = <String, String>{};
    try {
      for (final c in await api(action) as List) {
        cats[c['category_id'].toString()] = c['category_name'].toString();
      }
    } catch (_) {}
    return cats;
  }

  Future<List<Channel>> fetchMode(int m) async {
    if (m == 0) {
      final cats = await fetchCats('get_live_categories');
      final list = <Channel>[];
      for (final s in await api('get_live_streams') as List) {
        list.add(Channel(
          s['name'].toString(),
          '$base/live/$user/$pass/${s['stream_id']}.m3u8',
          s['stream_icon']?.toString() ?? '',
          cats[s['category_id'].toString()] ?? 'عام',
        ));
      }
      return list;
    }
    if (m == 1) {
      final cats = await fetchCats('get_vod_categories');
      final list = <Channel>[];
      for (final s in await api('get_vod_streams') as List) {
        final ext = s['container_extension']?.toString() ?? 'mp4';
        list.add(Channel(
          s['name'].toString(),
          '$base/movie/$user/$pass/${s['stream_id']}.$ext',
          s['stream_icon']?.toString() ?? '',
          cats[s['category_id'].toString()] ?? 'عام',
        ));
      }
      return list;
    }
    final cats = await fetchCats('get_series_categories');
    final list = <Channel>[];
    for (final s in await api('get_series') as List) {
      list.add(Channel(
        s['name'].toString(),
        'series:${s['series_id']}',
        s['cover']?.toString() ?? '',
        cats[s['category_id'].toString()] ?? 'عام',
      ));
    }
    return list;
  }

  void showList(List<Channel> list) {
    channels = list;
    groups = ['المفضلة', 'الكل', ...list.map((e) => e.group).toSet()];
    selectedGroup = 'الكل';
  }

  Future<void> switchMode(int m) async {
    setState(() {
      mode = m;
      episodesTitle = null;
      query = '';
    });
    if (cache.containsKey(m)) {
      setState(() => showList(cache[m]!));
      return;
    }
    if (base.isEmpty) return;
    setState(() => loading = true);
    try {
      final list = await fetchMode(m);
      cache[m] = list;
      setState(() => showList(list));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم تحميل ${list.length}')),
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

  Future<void> loadPlaylist(String url) async {
    url = url.trim().replaceAll(' ', '');
    final uri = Uri.parse(url);
    user = uri.queryParameters['username'] ?? '';
    pass = uri.queryParameters['password'] ?? '';
    base = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    cache.clear();
    if (user.isEmpty || pass.isEmpty) {
      setState(() => loading = true);
      try {
        final res = await http.get(uri, headers: headers);
        final list = parseM3U(res.body);
        if (list.isEmpty) throw Exception('السيرفر رد ${res.statusCode} وصفر قناة');
        cache[0] = list;
        setState(() => showList(list));
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('خطأ: $e'), duration: const Duration(seconds: 8)),
          );
        }
      }
      setState(() => loading = false);
    } else {
      await switchMode(0);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('playlist_url', url);
  }

  Future<void> openSeries(Channel ch) async {
    setState(() => loading = true);
    try {
      final id = ch.url.split(':').last;
      final info = await api('get_series_info&series_id=$id');
      final episodes = <Channel>[];
      final seasons = info['episodes'] as Map? ?? {};
      seasons.forEach((season, eps) {
        for (final ep in eps as List) {
          final ext = ep['container_extension']?.toString() ?? 'mp4';
          episodes.add(Channel(
            'موسم $season - ${ep['title']}',
            '$base/series/$user/$pass/${ep['id']}.$ext',
            ch.logo,
            ch.name,
          ));
        }
      });
      setState(() {
        episodesTitle = ch.name;
        channels = episodes;
        groups = ['الكل'];
        selectedGroup = 'الكل';
      });
      if (episodes.isEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('المسلسل ده مفيهوش حلقات')),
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
    if (ch.url.startsWith('series:')) {
      openSeries(ch);
      return;
    }
    setState(() {
      current = ch;
      playerStatus = 'بفحص الرابط...';
    });
    try {
      final client = http.Client();
      final req = http.Request('GET', Uri.parse(ch.url));
      req.headers.addAll(headers);
      req.headers['Range'] = 'bytes=0-2047';
      req.followRedirects = false;
      final res = await client.send(req);
      final location = res.headers['location'];
      await res.stream.drain();
      client.close();
      if (location != null) {
        if (location.contains('blocked')) {
          setState(() => playerStatus = 'السيرفر حظر التشغيل');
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
          ? const Center(child: Text('اختر قناة أو فيلم للتشغيل', style: TextStyle(fontSize: 22)))
          : Video(controller: controller, controls: NoVideoControls),
    );
  }

  Widget modeButton(int m, String label, IconData icon) {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: ElevatedButton.icon(
          style: ElevatedButton.styleFrom(
            backgroundColor: mode == m ? Colors.blue : Colors.grey[800],
            padding: const EdgeInsets.symmetric(vertical: 12),
          ),
          onPressed: () => switchMode(m),
          icon: Icon(icon, size: 18),
          label: Text(label),
        ),
      ),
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
    var filtered = selectedGroup == 'الكل'
        ? channels
        : selectedGroup == 'المفضلة'
            ? channels.where((e) => favorites.contains(e.url)).toList()
            : channels.where((e) => e.group == selectedGroup).toList();
    if (query.isNotEmpty) {
      filtered = filtered
          .where((e) => e.name.toLowerCase().contains(query.toLowerCase()))
          .toList();
    }
    return Scaffold(
      body: Row(
        children: [
          Container(
            width: 220,
            color: const Color(0xFF1E293B),
            child: Column(
              children: [
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('TiviClone', style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
                ),
                Row(
                  children: [
                    modeButton(0, 'مباشر', Icons.live_tv),
                    modeButton(1, 'أفلام', Icons.movie),
                    modeButton(2, 'مسلسلات', Icons.video_library),
                  ],
                ),
                Expanded(
                  child: ListView.builder(
                    itemCount: groups.length,
                    itemBuilder: (_, i) => ListTile(
                      selected: selectedGroup == groups[i],
                      selectedTileColor: Colors.blue,
                      leading: groups[i] == 'المفضلة'
                          ? const Icon(Icons.star, color: Colors.amber)
                          : null,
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
            child: Column(
              children: [
                if (episodesTitle != null)
                  ListTile(
                    leading: const Icon(Icons.arrow_back),
                    title: Text(episodesTitle!, maxLines: 1),
                    subtitle: const Text('رجوع للمسلسلات'),
                    onTap: () => switchMode(2),
                  ),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: TextField(
                    decoration: const InputDecoration(
                      hintText: 'ابحث...',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setState(() => query = v),
                  ),
                ),
                Expanded(
                  child: loading
                      ? const Center(child: CircularProgressIndicator())
                      : ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, i) {
                            final ch = filtered[i];
                            final isFav = favorites.contains(ch.url);
                            return ListTile(
                              leading: ch.logo.isNotEmpty
                                  ? Image.network(ch.logo, width: 50, height: 50, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.tv))
                                  : const Icon(Icons.tv),
                              title: Text(ch.name, maxLines: 2),
                              subtitle: Text(ch.group),
                              trailing: IconButton(
                                icon: Icon(
                                  isFav ? Icons.star : Icons.star_border,
                                  color: isFav ? Colors.amber : Colors.grey,
                                ),
                                onPressed: () => toggleFavorite(ch),
                              ),
                              selected: current?.url == ch.url,
                              onTap: () => play(ch),
                            );
                          },
                        ),
                ),
              ],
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
