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

class Playlist {
  String name, type, url, username, password, mac;
  Playlist(this.name, this.type, this.url,
      {this.username = '', this.password = '', this.mac = ''});
  Map<String, dynamic> toJson() => {
        'name': name,
        'type': type,
        'url': url,
        'username': username,
        'password': password,
        'mac': mac,
      };
  factory Playlist.fromJson(Map<String, dynamic> j) => Playlist(
        j['name'] ?? 'Playlist',
        j['type'] ?? 'm3u',
        j['url'] ?? '',
        username: j['username'] ?? '',
        password: j['password'] ?? '',
        mac: j['mac'] ?? '',
      );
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
    final controlsFocus = FocusNode();
  bool isPlaying = false;
  double volume = 100;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  Timer? hideTimer;
  String playerStatus = '';
  String base = '', user = '', pass = '';
  String? episodesTitle;
  List<Playlist> playlists = [];
  int activePlaylist = -1;
  String stalkerToken = '';
  late final player = Player();
  late final controller = VideoController(player);
  Channel? current;
  late final player2 = Player();
  late final controller2 = VideoController(player2);
  Channel? current2;
  bool multi = false;
  int multiFocus = 0;
  static const sectionNames = ['المباشر', 'الأفلام', 'المسلسلات', 'المفضلة'];
  static const sectionIcons = [
    Icons.live_tv,
    Icons.movie,
    Icons.video_library,
    Icons.star,
  ];

  bool get isLive =>
      (current?.url.contains('/live/') ?? false) ||
      (current?.url.startsWith('stalker:itv:') ?? false);
  Playlist? get active =>
      (activePlaylist >= 0 && activePlaylist < playlists.length)
          ? playlists[activePlaylist]
          : null;
  bool get isStalker => active?.type == 'mag';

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

  Future<void> seekBy(int seconds) async {
    pokeControls();
    var target = position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    await player.seek(target);
    await player.play();
  }

    KeyEventResult handleKey(FocusNode node, KeyEvent event) {
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      return KeyEventResult.ignored;
    }
      if (event is KeyRepeatEvent) {
      if (fullscreen &&
          (event.logicalKey == LogicalKeyboardKey.select ||
              event.logicalKey == LogicalKeyboardKey.enter)) {
        pokeControls();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.goBack ||
        k == LogicalKeyboardKey.browserBack ||
        k == LogicalKeyboardKey.escape) {
      if (fullscreen && showControls) {
        setState(() => showControls = false);
        return KeyEventResult.handled;
      }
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
            final activePlayer = multiFocus == 1 ? player2 : player;
      if ((k == LogicalKeyboardKey.select ||
              k == LogicalKeyboardKey.enter) &&
          !showControls) {
        return KeyEventResult.handled;
      }
      if (!showControls && !isLive && k == LogicalKeyboardKey.arrowRight) {
        seekBy(10);
        return KeyEventResult.handled;
      }
      if (!showControls && !isLive && k == LogicalKeyboardKey.arrowLeft) {
        seekBy(-10);
        return KeyEventResult.handled;
      }
      if (!showControls && k == LogicalKeyboardKey.arrowUp) {
        volume = (volume + 10).clamp(0, 100);
        activePlayer.setVolume(volume);
        return KeyEventResult.handled;
      }
      if (!showControls && k == LogicalKeyboardKey.arrowDown) {
        volume = (volume - 10).clamp(0, 100);
        activePlayer.setVolume(volume);
        return KeyEventResult.handled;
      }
      if (k == LogicalKeyboardKey.mediaPlayPause) {
        activePlayer.playOrPause();
        pokeControls();
        return KeyEventResult.handled;
      }
        if (!showControls && current2 != null && k == LogicalKeyboardKey.arrowRight) {
        setState(() => multiFocus = 1);
        player.setVolume(0);
        player2.setVolume(volume);
        return KeyEventResult.handled;
      }
      if (!showControls && current2 != null && k == LogicalKeyboardKey.arrowLeft) {
        setState(() => multiFocus = 0);
        player2.setVolume(0);
        player.setVolume(volume);
        return KeyEventResult.handled;
      }
    }
    final dir = {
      LogicalKeyboardKey.arrowDown: TraversalDirection.down,
      LogicalKeyboardKey.arrowUp: TraversalDirection.up,
      LogicalKeyboardKey.arrowRight: TraversalDirection.right,
      LogicalKeyboardKey.arrowLeft: TraversalDirection.left,
    }[k];
    if (dir != null) {
      final node = FocusManager.instance.primaryFocus;
      final moved = node?.focusInDirection(dir) ?? false;
      if (!moved) {
        if (dir == TraversalDirection.up ||
            dir == TraversalDirection.left) {
          node?.previousFocus();
        } else {
          node?.nextFocus();
        }
      }
      if (fullscreen && showControls) pokeControls();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.select || k == LogicalKeyboardKey.enter) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx != null) Actions.maybeInvoke(ctx, const ActivateIntent());
      return KeyEventResult.handled;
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

  Future<void> savePlaylists() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        'playlists', jsonEncode(playlists.map((p) => p.toJson()).toList()));
    await prefs.setInt('active_playlist', activePlaylist);
  }

  Future<void> loadSaved() async {
    final prefs = await SharedPreferences.getInstance();
    favorites = (prefs.getStringList('favorites') ?? []).toSet();
    final raw = prefs.getString('playlists');
    if (raw != null) {
      playlists = (jsonDecode(raw) as List)
          .map((e) => Playlist.fromJson(Map<String, dynamic>.from(e)))
          .toList();
      activePlaylist = prefs.getInt('active_playlist') ?? 0;
    } else {
      final old = prefs.getString('playlist_url');
      if (old != null) {
        playlists = [Playlist('اشتراكي', 'm3u', old)];
        activePlaylist = 0;
        await savePlaylists();
      }
    }
    if (active != null) loadPlaylist(activePlaylist);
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

  String portalBase() {
    var u = active!.url.trim().replaceAll(' ', '');
    if (!u.startsWith('http')) u = 'http://$u';
    if (u.contains('portal.php')) {
      return u.substring(0, u.indexOf('portal.php'));
    }
    if (!u.endsWith('/')) u = '$u/';
    if (!u.endsWith('/c/')) u = '${u}c/';
    return u;
  }

  Map<String, String> stalkerHeaders() => {
        'User-Agent':
            'Mozilla/5.0 (QtEmbedded; U; Linux; C) AppleWebKit/533.3 (KHTML, like Gecko) MAG200 stbapp ver: 2 rev: 250 Safari/533.3',
        'X-User-Agent': 'Model: MAG250; Link: WiFi',
        'Cookie':
            'mac=${active!.mac.trim()}; stb_lang=en; timezone=Africa/Cairo',
        if (stalkerToken.isNotEmpty)
          'Authorization': 'Bearer $stalkerToken',
      };

  Future<dynamic> stalkerApi(String type, String action,
      [String extra = '']) async {
    if (stalkerToken.isEmpty) {
      final hs = await http.get(
        Uri.parse(
            '${portalBase()}portal.php?type=stb&action=handshake&token=&JsHttpRequest=1-xml'),
        headers: stalkerHeaders(),
      );
      final js = jsonDecode(utf8.decode(hs.bodyBytes))['js'];
      stalkerToken = js?['token']?.toString() ?? '';
      if (stalkerToken.isEmpty) {
        throw Exception('الماك مرفوض من البورتال (${hs.statusCode})');
      }
      await http.get(
        Uri.parse(
            '${portalBase()}portal.php?type=stb&action=get_profile&hd=1&ver=ImageDescription:%200.2.18-r14-pub-250;%20ImageDate:%20Fri%20Jan%2015%2015:20:44%20EET%202016;%20PORTAL%20version:%205.6.1;%20API%20Version:%20JS%20API%20version:%20328;%20STB%20API%20version:%20134;%20Player%20Engine%20version:%200x566&num_banks=2&sn=0000000000000&stb_type=MAG250&image_version=218&video_out=hdmi&device_id=&device_id2=&signature=&auth_second_step=1&hw_version=1.7-BD-00&not_valid_token=0&metrics=%7B%22mac%22%3A%22${Uri.encodeComponent(active!.mac.trim())}%22%2C%22sn%22%3A%220000000000000%22%2C%22type%22%3A%22STB%22%2C%22model%22%3A%22MAG250%22%2C%22uid%22%3A%22%22%2C%22random%22%3A%22%22%7D&hw_version_2=292ba53f644a34f98373ad8cf9c43a93c5714d6d&api_signature=262&prehash=&JsHttpRequest=1-xml'),
        headers: stalkerHeaders(),
      );
    }
    final res = await http.get(
      Uri.parse(
          '${portalBase()}portal.php?type=$type&action=$action$extra&JsHttpRequest=1-xml'),
      headers: stalkerHeaders(),
    );
    if (res.statusCode != 200) {
      throw Exception('البورتال رد ${res.statusCode}');
    }
    return jsonDecode(utf8.decode(res.bodyBytes))['js'];
  }

  String stalkerLogo(dynamic logo) {
    final l = logo?.toString() ?? '';
    if (l.isEmpty || l.startsWith('http')) return l;
    final uri = Uri.parse(portalBase());
    return '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}/$l';
  }

  Future<List<Channel>> fetchStalkerMode(int m) async {
    if (m == 0) {
      final genres = <String, String>{};
      try {
        for (final g in await stalkerApi('itv', 'get_genres') as List) {
          genres[g['id'].toString()] = g['title'].toString();
        }
      } catch (_) {}
      final data = await stalkerApi('itv', 'get_all_channels');
      final list = <Channel>[];
      for (final c in (data['data'] as List? ?? [])) {
        list.add(Channel(
          c['name'].toString(),
          'stalker:itv:${c['cmd']}',
          stalkerLogo(c['logo']),
          genres[c['tv_genre_id'].toString()] ?? 'عام',
        ));
      }
      return list;
    }
    final type = m == 1 ? 'vod' : 'series';
    final cats = <String, String>{};
    try {
      for (final c in await stalkerApi(type, 'get_categories') as List) {
        cats[c['id'].toString()] = c['title'].toString();
      }
    } catch (_) {}
    final list = <Channel>[];
    for (var p = 1; p <= 30; p++) {
      final data = await stalkerApi(type, 'get_ordered_list',
          '&genre=*&category=*&fav=0&sortby=added&hd=0&p=$p');
      final items = data['data'] as List? ?? [];
      if (items.isEmpty) break;
      for (final c in items) {
        list.add(Channel(
          c['name'].toString(),
          'stalker:$type:${c['cmd']}',
          stalkerLogo(c['screenshot_uri'] ?? c['logo']),
          cats[c['category_id'].toString()] ?? 'عام',
        ));
      }
      final total = int.tryParse(data['total_items'].toString()) ?? 0;
      if (total > 0 && list.length >= total) break;
    }
    return list;
  }

  Future<List<Channel>> fetchMode(int m) async {
    if (isStalker) return fetchStalkerMode(m);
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
    if (active == null && m != 3) return;
    if (!isStalker && base.isEmpty && m != 3) return;
    setState(() => loading = true);
    try {
      if (m == 3) {
        for (final i in [0, 1, 2]) {
          if (!cache.containsKey(i) && active != null) {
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

  Future<void> loadPlaylist(int index) async {
    setState(() => activePlaylist = index);
    await savePlaylists();
    final p = playlists[index];
    cache.clear();
    stalkerToken = '';
    base = '';
    user = '';
    pass = '';
    if (p.type == 'mag') {
      await switchMode(0);
      return;
    }
    var url = p.url.trim().replaceAll(' ', '');
    if (!url.startsWith('http')) url = 'http://$url';
    if (p.type == 'xtream') {
      final uri = Uri.parse(url);
      base = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
      user = p.username.trim();
      pass = p.password.trim();
      await switchMode(0);
      return;
    }
    final uri = Uri.parse(url);
    user = uri.queryParameters['username'] ?? '';
    pass = uri.queryParameters['password'] ?? '';
    base = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    if (user.isEmpty || pass.isEmpty) {
      base = '';
      setState(() => loading = true);
      try {
        final res = await http.get(uri, headers: headers);
        final list = parseM3U(utf8.decode(res.bodyBytes));
        if (list.isEmpty) throw Exception('السيرفر رد ${res.statusCode} وصفر قناة');
        cache[0] = list;
        setState(() {
          mode = 0;
          expanded = 0;
          channels = list;
        });
      } catch (e) {٨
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
  }

  Future<void> deletePlaylist(int index) async {
    final wasActive = index == activePlaylist;
    setState(() => playlists.removeAt(index));
    if (playlists.isEmpty) {
      activePlaylist = -1;
      cache.clear();
      setState(() => channels = []);
      await savePlaylists();
    } else if (wasActive) {
      await loadPlaylist(0);
    } else {
      if (index < activePlaylist) activePlaylist--;
      await savePlaylists();
    }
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
    final targetSecond = multi && multiFocus == 1;
    setState(() {
      if (targetSecond) {
        current2 = ch;
      } else {
        current = ch;
        position = Duration.zero;
        duration = Duration.zero;
      }
      playerStatus = 'بفحص الرابط...';
    });
    var playUrl = ch.url;
    if (ch.url.startsWith('stalker:')) {
      try {
        final parts = ch.url.split(':');
        final type = parts[1];
        final cmd = ch.url.substring('stalker:$type:'.length);
        final js = await stalkerApi(type, 'create_link',
            '&cmd=${Uri.encodeComponent(cmd)}&series=0&forced_storage=undefined&disable_ad=0&download=0');
        final link = js?['cmd']?.toString() ?? '';
        playUrl = RegExp(r'https?://\S+').firstMatch(link)?.group(0) ?? '';
        if (playUrl.isEmpty) throw Exception('البورتال مرجعش رابط تشغيل');
      } catch (e) {
        setState(() => playerStatus = 'خطأ بورتال: $e');
        return;
      }
    }
    try {
      final client = http.Client();
      final req = http.Request('GET', Uri.parse(playUrl));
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
        (targetSecond ? player2 : player)
            .open(Media(location, httpHeaders: headers));
      } else {
        (targetSecond ? player2 : player)
            .open(Media(playUrl, httpHeaders: headers));
      }
    } catch (e) {
      setState(() => playerStatus = 'خطأ فحص: ${safe(e.toString())}');
      (targetSecond ? player2 : player)
          .open(Media(playUrl, httpHeaders: headers));
    }
    if (multi) {
      player.setVolume(multiFocus == 0 ? volume : 0);
      player2.setVolume(multiFocus == 1 ? volume : 0);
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
          setState(() {
            fullscreen = true;
            showControls = false;
          });
        } else if (showControls) {
          setState(() => showControls = false);
        }
      },
      onLongPress: () {
        if (current == null) return;
        if (!fullscreen) setState(() => fullscreen = true);
        pokeControls();
      },
      child: Container(
        color: Colors.black,
        child: current == null
            ? const Center(
                child: Text('اختر قناة أو فيلم', style: TextStyle(fontSize: 16)),
              )
                : !multi || fullscreen
                ? Video(controller: multi && multiFocus == 1 && current2 != null ? controller2 : controller, controls: NoVideoControls)
                : Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setState(() => multiFocus = 0);
                            player.setVolume(volume);
                            player2.setVolume(0);
                          },
                          onLongPress: pokeControls,
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: multiFocus == 0 ? Colors.blue : Colors.transparent,
                                width: 2,
                              ),
                            ),
                            child: Video(controller: controller, controls: NoVideoControls),
                          ),
                        ),
                      ),
                      Expanded(
                        child: GestureDetector(
                          onTap: () {
                            setState(() => multiFocus = 1);
                            player.setVolume(0);
                            player2.setVolume(volume);
                          },
                          onLongPress: pokeControls,
                          child: Container(
                            decoration: BoxDecoration(
                              border: Border.all(
                                color: multiFocus == 1 ? Colors.blue : Colors.transparent,
                                width: 2,
                              ),
                            ),
                            child: current2 == null
                                ? const Center(child: Text('اختر قناة تانية'))
                                : Video(controller: controller2, controls: NoVideoControls),
                          ),
                        ),
                      ),
                    ],
                  ),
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
    if (fullscreen && !showControls) return const SizedBox.shrink();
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
                  child: Text(current?.name ?? '',
                      maxLines: 1, style: const TextStyle(fontSize: 16)),
                ),
                if (!isLive && duration > Duration.zero)
                  Text('${fmt(position)} / ${fmt(duration)}'),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (!isLive)
                  IconButton(
                    focusColor: const Color(0xFFFB923C),
                    icon: const Icon(Icons.replay_10, size: 36),
                    onPressed: () => seekBy(-10),
                  ),
                IconButton(
                  focusNode: controlsFocus,
                  focusColor: const Color(0xFFFB923C),
                  icon: Icon(
                      isPlaying ? Icons.pause_circle : Icons.play_circle,
                      size: 56),
                  onPressed: () {
                    player.playOrPause();
                    pokeControls();
                  },
                ),
                IconButton(
                  focusColor: const Color(0xFFFB923C),
                  icon: Icon(
                      fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                      size: 40),
                  onPressed: () => setState(() {
                    fullscreen = !fullscreen;
                    if (fullscreen) showControls = false;
                  }),
                ),
                IconButton(
                  focusColor: const Color(0xFFFB923C),
                  icon: const Icon(Icons.grid_view, size: 36),
                  onPressed: () => showMultiViewDialog(),
                ),
                if (!isLive)
                  IconButton(
                    focusColor: const Color(0xFFFB923C),
                    icon: const Icon(Icons.forward_10, size: 36),
                    onPressed: () => seekBy(10),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

    void showMultiViewDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('الشاشات المتعددة', textAlign: TextAlign.center),
        content: const Text('اختار عدد الشاشات'),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() {
                multi = false;
                current2 = null;
                multiFocus = 0;
              });
              player2.stop();
              player.setVolume(volume);
            },
            child: const Text('شاشة واحدة'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              setState(() => multi = true);
              pickSecondChannel();
            },
            child: const Text('شاشتين'),
          ),
        ],
      ),
    );
  }

    void pickSecondChannel() {
    var q = '';
    String? grp;
    final groups = channels
        .map((c) => c.group)
        .where((g) => g.isNotEmpty)
        .toSet()
        .toList()
      ..sort();
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final list = channels
              .where((c) =>
                  !c.name.contains('NO EVENT') &&
                  !c.name.startsWith('#') &&
                  (grp == null || c.group == grp) &&
                  (q.isEmpty || c.name.contains(q)))
              .take(500)
              .toList();
          return AlertDialog(
            title: const Text('القناة التانية'),
            content: SizedBox(
              width: 400,
              height: 420,
              child: Column(
                children: [
                  DropdownButton<String?>(
                    isExpanded: true,
                    value: grp,
                    hint: const Text('اختر مجموعة'),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('كل المجموعات'),
                      ),
                      ...groups.map(
                        (g) => DropdownMenuItem<String?>(
                          value: g,
                          child: Text(g, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                    onChanged: (v) => setLocal(() => grp = v),
                  ),
                  TextField(
                    decoration: const InputDecoration(hintText: 'ابحث'),
                    onChanged: (v) => setLocal(() => q = v),
                  ),
                  Expanded(
                    child: ListView.builder(
                      itemCount: list.length,
                      itemBuilder: (_, i) => ListTile(
                        autofocus: i == 0,
                        title: Text(list[i].name),
                        onTap: () {
                          Navigator.pop(ctx);
                          setState(() => current2 = list[i]);
                          player2.open(Media(list[i].url));
                          player2.setVolume(multiFocus == 1 ? volume : 0);
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
  int? _focusedSection;
  String? _focusedCat;
    Widget sectionBlock(int m) {
    final isOpen = expanded == m;
    final cats = m == 3
        ? <String>[]
        : (cache[m]?.map((e) => e.group).toSet().toList() ?? <String>[]);
    const hi = Color(0xFFB388FF);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Focus(
          canRequestFocus: false,
          onFocusChange: (f) =>
              setState(() => _focusedSection = f ? m : null),
          child: ListTile(
            dense: true,
            autofocus: m == 0,
            focusColor: const Color(0x337C4DFF),
            contentPadding: const EdgeInsets.symmetric(horizontal: 10),
            selected: mode == m && selectedCategory == null,
            selectedTileColor: const Color(0x337C4DFF),
            leading: Icon(
              sectionIcons[m],
              size: 22,
              color: m == 3
                  ? Colors.amber
                  : (_focusedSection == m ? hi : null),
            ),
            title: Text(
              sectionNames[m],
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: _focusedSection == m ||
                        (mode == m && selectedCategory == null)
                    ? hi
                    : Colors.white,
              ),
            ),
            onTap: () => switchMode(m),
          ),
        ),
        if (isOpen && m != 3)
          ...cats.map((cat) {
            final key = '$m|$cat';
            final active = _focusedCat == key ||
                (mode == m && selectedCategory == cat);
            return Padding(
              padding: const EdgeInsets.only(right: 20),
              child: Focus(
                canRequestFocus: false,
                onFocusChange: (f) =>
                    setState(() => _focusedCat = f ? key : null),
                child: ListTile(
                  dense: true,
                  focusColor: const Color(0x337C4DFF),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  selected: mode == m && selectedCategory == cat,
                  selectedTileColor: const Color(0x337C4DFF),
                  title: Text(
                    cat,
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          active ? FontWeight.bold : FontWeight.normal,
                      color: active ? hi : Colors.white,
                    ),
                  ),
                  onTap: () => setState(() {
                    mode = m;
                    episodesTitle = null;
                    channels = cache[m] ?? [];
                    selectedCategory = cat;
                  }),
                ),
              ),
            );
          }),
      ],
    );
    }

  Widget sectionsPanel(double w) {
    return Container(
      width: w * 0.24,
      color: const Color(0xFF1E293B),
      child: Column(
        children: [
           Padding(
            padding: EdgeInsets.all(10),
            child: ClipRRect(borderRadius: BorderRadius.circular(16), child: Image.asset('logo.png', height: 90, fit: BoxFit.contain)),
          ),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  sectionBlock(0),
                  sectionBlock(1),
                  sectionBlock(2),
                  sectionBlock(3),
                  const Divider(),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text('الاشتراكات',
                          style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                    ),
                  ),
                  ...playlists.asMap().entries.map(
                        (e) => ListTile(
                          dense: true,
                          focusColor: Colors.orange,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                          selected: e.key == activePlaylist,
                          selectedTileColor: Colors.blueGrey,
                          leading: Icon(
                            e.key == activePlaylist
                                ? Icons.check_circle
                                : Icons.playlist_play,
                            size: 20,
                            color: e.key == activePlaylist ? Colors.green : null,
                          ),
                          title: Text(e.value.name,
                              maxLines: 1, style: const TextStyle(fontSize: 13)),
                          subtitle: Text(
                            e.value.type == 'mag'
                                ? 'MAG / Stalker'
                                : e.value.type == 'xtream'
                                    ? 'Xtream API'
                                    : 'M3U Link',
                            style: const TextStyle(fontSize: 10),
                          ),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete, size: 18),
                            onPressed: () => deletePlaylist(e.key),
                          ),
                          onTap: () => loadPlaylist(e.key),
                        ),
                      ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: ElevatedButton(
              onPressed: showAddDialog,
              child: const Text('+ Playlist', style: TextStyle(fontSize: 14)),
            ),
          ),
        ],
      ),
    );
  }

  Widget listPanel(double w, List<Channel> filtered) {
    return Container(
      width: w * 0.32,
      color: const Color(0xFF0F172A),
      child: Column(
        children: [
          if (episodesTitle != null)
            ListTile(
              dense: true,
              focusColor: const Color(0xFFFB923C),
              leading: const Icon(Icons.arrow_back, size: 18),
              title: Text(episodesTitle!, maxLines: 1, style: const TextStyle(fontSize: 13)),
              subtitle: const Text('رجوع للمسلسلات', style: TextStyle(fontSize: 11)),
              onTap: () => switchMode(2),
            ),
          Padding(
            padding: const EdgeInsets.all(6),
            child: TextField(
            focusNode: FocusNode(skipTraversal: true),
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
                            focusNode: FocusNode(skipTraversal: true),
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

    Widget bigChoice(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: SizedBox(
        width: 280,
        height: 52,
        child: ElevatedButton(
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.white,
            foregroundColor: Colors.black,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16)),
          ),
          onPressed: onTap,
          child: Text(label,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        ),
      ),
    );
  }

  void showAddDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة Playlist', textAlign: TextAlign.center),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            bigChoice('MAG / STALKER', () {
              Navigator.pop(ctx);
              showFormDialog('mag');
            }),
            bigChoice('XTREAM API', () {
              Navigator.pop(ctx);
              showFormDialog('xtream');
            }),
            bigChoice('M3U LINK', () {
              Navigator.pop(ctx);
              showFormDialog('m3u');
            }),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء')),
        ],
      ),
          ),
    );
  }
  
  void showFormDialog(String type) {
    final nameCtrl = TextEditingController();
    final urlCtrl = TextEditingController();
    final userCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final macCtrl = TextEditingController();
    final title = type == 'mag'
        ? 'MAG / Stalker'
        : type == 'xtream'
            ? 'Xtream API'
            : 'M3U Link';
    Widget field(TextEditingController c, String hint,
        {bool obscure = false, bool autofocus = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: c,
          obscureText: obscure,
          autofocus: autofocus,
          decoration: InputDecoration(
            hintText: hint,
            border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12)),
          ),
        ),
      );
    }

    showDialog(
      context: context,
      builder: (ctx) => Focus(
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
            FocusScope.of(ctx).nextFocus();
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
            FocusScope.of(ctx).previousFocus();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: AlertDialog(
          title: Text(title, textAlign: TextAlign.center),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  field(nameCtrl, 'Portal Name', autofocus: true),
                  field(urlCtrl, 'Portal URL / Short Code'),
                  if (type == 'mag') field(macCtrl, 'Mac Address'),
                  if (type == 'xtream') field(userCtrl, 'Username'),
                  if (type == 'xtream')
                    field(passCtrl, 'Password', obscure: true),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () async {
                final url = urlCtrl.text.trim();
                if (url.isEmpty) return;
                var name = nameCtrl.text.trim();
                if (name.isEmpty) {
                  name = Uri.tryParse(
                              url.startsWith('http') ? url : 'http://$url')
                          ?.host ??
                      'Playlist';
                }
                final p = Playlist(name, type, url,
                    username: userCtrl.text.trim(),
                    password: passCtrl.text.trim(),
                    mac: macCtrl.text.trim());
                setState(() => playlists.add(p));
                Navigator.pop(ctx);
                await loadPlaylist(playlists.length - 1);
              },
              child: const Text('LOGIN'),
            ),
          ],
        ),
      ),
    );
  }
}
