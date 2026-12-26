import 'dart:async';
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

String fmt(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:$m:$s' : '$m:$s';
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
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(textScaler: const TextScaler.linear(1.0)),
          child: child!,
        );
      },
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
  int mode = 0;
  int expanded = 0;
  final cache = <int, List<Channel>>{};
  List<Channel> channels = [];
  String? selectedCategory;
  Set<String> favorites = {};
  String query = '';
  bool loading = false;
  bool fullscreen = false;
  bool showControls = true;
  bool isPlaying = false;
  double volume = 100;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Timer? hideTimer;
  String playerStatus = '';
  String base = '', user = '', pass = '';
  String? episodesTitle;
  final urlCtrl = TextEditingController();
  late final player = Player();
  late final controller = VideoController(player);
  Channel? current;

  static const sectionNames = ['المباشر', 'الأفلام', 'المسلسلات', 'المفضلة'];
  static const sectionIcons = [
    Icons.live_tv,
    Icons.movie,
    Icons.video_library,
    Icons.star,
  ];

  bool get isLive => current?.url.contains('/live/') ?? false;

  @override
  void initState() {
    super.initState();
    player.stream.error.listen((e) {
      if (mounted) setState(() => playerStatus = 'خطأ تشغيل: ${safe(e)}');
    });
    player.stream.playing.listen((p) {
      if (mounted) {
        setState(() {
          isPlaying = p;
          if (p) playerStatus = 'بيشتغل';
        });
      }
    });
    player.stream.position.listen((p) {
      if (mounted && fullscreen && showControls && !isLive) {
        setState(() => position = p);
      }
    });
    player.stream.duration.listen((d) {
      if (mounted) setState(() => duration = d);
    });
    loadSaved();
  }

  KeyEventResult handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.browserBack ||
        k == LogicalKeyboardKey.escape) {
      if (fullscreen) {
        setState(() => fullscreen = false);
        return KeyEventResult.handled;
      }
      if (episodesTitle != null) {
        switchMode(2);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (fullscreen) {
      if (k == LogicalKeyboardKey.select ||
          k == LogicalKeyboardKey.enter ||
          k == LogicalKeyboardKey.space) {
        if (showControls) {
          player.playOrPause();
        }
        pokeControls();
        return KeyEventResult.handled;
      }
      if (!isLive && k == LogicalKeyboardKey.arrowRight) {
        player.seek(position + const Duration(seconds: 10));
        pokeControls();
        return KeyEventResult.handled;
      }
      if (!isLive && k == LogicalKeyboardKey.arrowLeft) {
        player.seek(position - const Duration(seconds: 10));
        pokeControls();
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowUp) {
        volume = (volume + 10).clamp(0, 100);
        player.setVolume(volume);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.arrowDown) {
        volume = (volume - 10).clamp(0, 100);
        player.setVolume(volume);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.mediaPlayPause) {
        player.playOrPause();
        pokeControls();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  void pokeControls() {
    setState(() => showControls = true);
    hideTimer?.cancel();
    hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && isPlaying) setState(() => showControls = false);
    });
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
      if (mode == 3) channels = favoriteItems();
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('favorites', favorites.toList());
  }

  List<Channel> favoriteItems() {
    final seen = <String>{};
    final list = <Channel>[];
    for (final items in cache.values) {
      for (final ch in items) {
        if (favorites.contains(ch.url) && seen.add(ch.url)) list.add(ch);
      }
    }
    return list;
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

  Future<void> switchMode(int m) async {
    setState(() {
      mode = m;
      expanded = m;
      episodesTitle = null;
      selectedCategory = null;
      query = '';
    });
    if (base.isEmpty && m != 3) return;
    setState(() => loading = true);
    try {
      if (m == 3) {
        for (final i in [0, 1, 2]) {
          if (!cache.containsKey(i) && base.isNotEmpty) {
            cache[i] = await fetchMode(i);
          }
        }
        setState(() => channels = favoriteItems());
      } else {
        cache[m] ??= await fetchMode(m);
        setState(() => channels = cache[m]!);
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
        setState(() => channels = list);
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
        selectedCategory = null;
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
      position = Duration.zero;
      duration = Duration.zero;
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
    hideTimer?.cancel();
    player.dispose();
    super.dispose();
  }

  Widget videoLayer() {
    return GestureDetector(
      onTap: () {
        if (current == null) return;
        if (!fullscreen) {
          setState(() => fullscreen = true);
          pokeControls();
        } else if (showControls) {
          setState(() => showControls = false);
        } else {
          pokeControls();
        }
      },
      child: Container(
        color: Colors.black,
        child: current == null
            ? const Center(
                child: Text('اختر قناة أو فيلم', style: TextStyle(fontSize: 16)),
              )
            : Video(controller: controller, controls: NoVideoControls),
      ),
    );
  }

  Widget backButton() {
    if (!fullscreen) return const SizedBox.shrink();
    return Positioned(
      top: 12,
      left: 12,
      child: Material(
        color: Colors.black54,
        shape: const CircleBorder(),
        child: IconButton(
          icon: const Icon(Icons.arrow_back, size: 30, color: Colors.white),
          onPressed: () => setState(() => fullscreen = false),
        ),
      ),
    );
  }

  Widget controlsOverlay() {
    if (!fullscreen || !showControls) return const SizedBox.shrink();
    final maxSec = duration.inSeconds.toDouble();
    final posSec = position.inSeconds.toDouble().clamp(0.0, maxSec > 0 ? maxSec : 1.0).toDouble();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        color: Colors.black54,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const SizedBox(width: 56),
                Expanded(
                  child: Text(current?.name ?? '', maxLines: 1, style: const TextStyle(fontSize: 16)),
                ),
              ],
            ),
            if (!isLive && maxSec > 0)
              Row(
                children: [
                  Text(fmt(position)),
                  Expanded(
                    child: Slider(
                      value: posSec,
                      max: maxSec,
                      onChanged: (v) {
                        pokeControls();
                        setState(() => position = Duration(seconds: v.toInt()));
                      },
                      onChangeEnd: (v) =>
                          player.seek(Duration(seconds: v.toInt())),
                    ),
                  ),
                  Text(fmt(duration)),
                ],
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!isLive)
                  IconButton(
                    icon: const Icon(Icons.replay_10, size: 32),
                    onPressed: () {
                      pokeControls();
                      player.seek(position - const Duration(seconds: 10));
                    },
                  ),
                IconButton(
                  icon: Icon(isPlaying ? Icons.pause_circle : Icons.play_circle, size: 50),
                  onPressed: () {
                    player.playOrPause();
                    pokeControls();
                  },
                ),
                if (!isLive)
                  IconButton(
                    icon: const Icon(Icons.forward_10, size: 32),
                    onPressed: () {
                      pokeControls();
                      player.seek(position + const Duration(seconds: 10));
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget sectionBlock(int m) {
    final isOpen = expanded == m;
    final cats = m == 3
        ? <String>[]
        : (cache[m]?.map((e) => e.group).toSet().toList() ?? <String>[]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: true,
          autofocus: m == 0,
          focusColor: Colors.orange,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          selected: mode == m && selectedCategory == null,
          selectedTileColor: Colors.blue,
          leading: Icon(
            sectionIcons[m],
            size: 20,
            color: m == 3 ? Colors.amber : null,
          ),
          title: Text(
            sectionNames[m],
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          onTap: () => switchMode(m),
        ),
        if (isOpen && m != 3)
          ...cats.map(
            (cat) => Padding(
              padding: const EdgeInsets.only(right: 16),
              child: ListTile(
                dense: true,
                focusColor: Colors.orange,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                selected: mode == m && selectedCategory == cat,
                selectedTileColor: Colors.blueGrey,
                title: Text(cat, maxLines: 1, style: const TextStyle(fontSize: 12)),
                onTap: () => setState(() {
                  mode = m;
                  episodesTitle = null;
                  channels = cache[m] ?? [];
                  selectedCategory = cat;
                }),
              ),
            ),
          ),
      ],
    );
  }

  Widget sectionsPanel(double w) {
    return Container(
      width: w * 0.18,
      color: const Color(0xFF1E293B),
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('TiviClone', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  sectionBlock(0),
                  sectionBlock(1),
                  sectionBlock(2),
                  sectionBlock(3),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: ElevatedButton(
              onPressed: showAddDialog,
              child: const Text('+ Playlist', style: TextStyle(fontSize: 13)),
            ),
          ),
        ],
      ),
    );
  }

  Widget listPanel(double w, List<Channel> filtered) {
    return Container(
      width: w * 0.34,
      color: const Color(0xFF0F172A),
      child: Column(
        children: [
          if (episodesTitle != null)
            ListTile(
              dense: true,
              focusColor: Colors.orange,
              leading: const Icon(Icons.arrow_back, size: 18),
              title: Text(episodesTitle!, maxLines: 1, style: const TextStyle(fontSize: 13)),
              subtitle: const Text('رجوع للمسلسلات', style: TextStyle(fontSize: 11)),
              onTap: () => switchMode(2),
            ),
          Padding(
            padding: const EdgeInsets.all(6),
            child: TextField(
              style: const TextStyle(fontSize: 13),
              decoration: const InputDecoration(
                hintText: 'ابحث...',
                prefixIcon: Icon(Icons.search, size: 18),
                border: OutlineInputBorder(),
                isDense: true,
              ),
              onChanged: (v) => setState(() => query = v),
            ),
          ),
          Expanded(
            child: loading
                ? const Center(child: CircularProgressIndicator())
                : filtered.isEmpty
                    ? const Center(child: Text('مفيش محتويات هنا'))
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (_, i) {
                          final ch = filtered[i];
                          final isFav = favorites.contains(ch.url);
                          return ListTile(
                            dense: true,
                            focusColor: Colors.orange,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                            leading: ch.logo.isNotEmpty
                                ? Image.network(ch.logo, width: 36, height: 36, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.tv, size: 20))
                                : const Icon(Icons.tv, size: 20),
                            title: Text(ch.name, maxLines: 1, style: const TextStyle(fontSize: 13)),
                            subtitle: Text(ch.group, maxLines: 1, style: const TextStyle(fontSize: 10)),
                            trailing: IconButton(
                              icon: Icon(
                                isFav ? Icons.star : Icons.star_border,
                                size: 18,
                                color: isFav ? Colors.amber : Colors.grey,
                              ),
                              onPressed: () => toggleFavorite(ch),
                            ),
                            selected: current?.url == ch.url,
                            selectedTileColor: Colors.blue,
                            onTap: () => play(ch),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = MediaQuery.of(context).size.width;
    var filtered = selectedCategory == null
        ? channels
        : channels.where((e) => e.group == selectedCategory).toList();
    if (query.isNotEmpty) {
      filtered = filtered
          .where((e) => e.name.toLowerCase().contains(query.toLowerCase()))
          .toList();
    }
    // ignore: deprecated_member_use
    return WillPopScope(
      onWillPop: () async {
        if (fullscreen) {
          setState(() => fullscreen = false);
          return false;
        }
        if (episodesTitle != null) {
          switchMode(2);
          return false;
        }
        return true;
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: handleKey,
        child: Scaffold(
          body: Row(
            children: [
              if (!fullscreen) sectionsPanel(w),
              if (!fullscreen) listPanel(w, filtered),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    videoLayer(),
                    if (!fullscreen && current != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          color: Colors.black54,
                          child: Text(
                            '${current!.name}\n$playerStatus\nدوس على الصورة لملء الشاشة',
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                      ),
                    controlsOverlay(),
                    backButton(),
                  ],
                ),
              ),
            ],
          ),
        ),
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
