import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:saf_stream/saf_stream.dart';
import 'package:saf_util/saf_util.dart';
import 'package:saf_util/saf_util_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() => runApp(const PhotoGridApp());

const kColors = [
  Color(0xFFE4572E),
  Color(0xFF17A398),
  Color(0xFFF2B134),
  Color(0xFF7B61FF),
  Color(0xFF2E86DE),
  Color(0xFFE84393),
  Color(0xFF6AB04C),
  Color(0xFF8395A7),
];
const imgExt = {'jpg', 'jpeg', 'png', 'webp', 'gif', 'bmp'};
const vidExt = {'mp4', 'mov', 'mkv', '3gp', 'webm', 'avi'};
const metaName = 'photogrid_meta.json';

String extOf(String n) {
  final i = n.lastIndexOf('.');
  return i < 0 ? '' : n.substring(i + 1).toLowerCase();
}

bool isImg(SafDocumentFile f) => imgExt.contains(extOf(f.name));
bool isVid(SafDocumentFile f) => vidExt.contains(extOf(f.name));
String two(int n) => n.toString().padLeft(2, '0');

class PhotoGridApp extends StatelessWidget {
  const PhotoGridApp({super.key});

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF2457D6);
    return MaterialApp(
      title: '九宮格分類',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: seed, useMaterial3: true),
      darkTheme: ThemeData(
          colorSchemeSeed: seed,
          brightness: Brightness.dark,
          useMaterial3: true),
      home: const HomePage(),
    );
  }
}

class _Undo {
  final String uri; // moved file's current uri
  final String parent; // folder it is in now
  final String origin; // folder it came from
  final String label;
  _Undo(this.uri, this.parent, this.origin, this.label);
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _util = SafUtil();
  final _stream = SafStream();

  SafDocumentFile? _root;
  String? _curUri;
  List<SafDocumentFile> _folders = [];
  List<SafDocumentFile> _files = [];
  Map<String, Map<String, dynamic>> _meta = {};
  String _mode = 'all';
  int _gi = 0, _pi = 0, _page = 0;
  final List<_Undo> _undo = [];
  final Map<String, Future<Uint8List>> _cache = {};
  bool _busy = false, _loading = true;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final uri = prefs.getString('root');
      if (uri != null) {
        final ok = await _util.hasPersistedPermission(uri,
            checkRead: true, checkWrite: true);
        if (ok) {
          final d = await _util.documentFileFromUri(uri, true);
          if (d != null) {
            _root = d;
            _curUri = d.uri;
            await _loadMeta();
            await _refresh();
          }
        }
      }
    } catch (_) {}
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _pickRoot() async {
    final d = await _util.pickDirectory(
        writePermission: true, persistablePermission: true);
    if (d == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('root', d.uri);
    _undo.clear();
    _cache.clear();
    _root = d;
    _curUri = d.uri;
    _gi = 0;
    _pi = 0;
    _page = 0;
    await _loadMeta();
    await _refresh();
  }

  Future<void> _loadMeta() async {
    _meta = {};
    try {
      final list = await _util.list(_root!.uri);
      final m = list.where((f) => !f.isDir && f.name == metaName).toList();
      if (m.isEmpty) return;
      final b = await _stream.readFileBytes(m.first.uri);
      final j = jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
      j.forEach((k, v) {
        _meta[k] = Map<String, dynamic>.from(v as Map);
      });
    } catch (_) {}
  }

  Future<void> _saveMeta() async {
    try {
      await _stream.writeFileBytes(
        _root!.uri,
        metaName,
        'application/json',
        Uint8List.fromList(utf8.encode(jsonEncode(_meta))),
        overwrite: true,
      );
    } catch (_) {}
  }

  Future<void> _refresh() async {
    try {
      final rootList = await _util.list(_root!.uri);
      final folders = rootList.where((f) => f.isDir).toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      final cur = _curUri == _root!.uri ? rootList : await _util.list(_curUri!);
      final files = cur.where((f) => !f.isDir && (isImg(f) || isVid(f))).toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      if (!mounted) return;
      setState(() {
        _folders = folders;
        _files = files;
      });
    } catch (e) {
      _toast('讀取資料夾失敗：$e');
    }
  }

  void _toast(String t) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
          SnackBar(content: Text(t), duration: const Duration(seconds: 2)));
  }

  int _colorIdx(String name) {
    final c = _meta[name]?['c'];
    if (c is int) return c % kColors.length;
    return name.codeUnits.fold<int>(0, (a, b) => a + b) % kColors.length;
  }

  String _tagOf(String name) => (_meta[name]?['t'] as String?) ?? '';

  String _uniqueName(String base) {
    final names = _folders.map((f) => f.name).toSet();
    if (!names.contains(base)) return base;
    var i = 2;
    while (names.contains('$base$i')) {
      i++;
    }
    return '$base$i';
  }

  String _dateOf(SafDocumentFile f) {
    if (f.lastModified <= 0) return '未知日期';
    final d = DateTime.fromMillisecondsSinceEpoch(f.lastModified);
    return '${d.year}/${two(d.month)}/${two(d.day)}';
  }

  String _sizeStr(int n) {
    if (n < 0) return '';
    if (n < 1024 * 1024) return '${(n / 1024).round()} KB';
    return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  List<MapEntry<String, List<SafDocumentFile>>> _groups() {
    final m = <String, List<SafDocumentFile>>{};
    for (final f in _files) {
      final k = _mode == 'date'
          ? _dateOf(f)
          : _mode == 'type'
              ? (isVid(f) ? '影片' : '照片')
              : '全部';
      (m[k] ??= []).add(f);
    }
    return m.entries.toList()..sort((a, b) => a.key.compareTo(b.key));
  }

  Future<Uint8List> _bytes(String uri) {
    if (_cache.length > 8) _cache.remove(_cache.keys.first);
    return _cache.putIfAbsent(uri, () => _stream.readFileBytes(uri));
  }

  // ---------- actions ----------

  Future<void> _move(SafDocumentFile file, SafDocumentFile target) async {
    if (_busy) return;
    setState(() => _busy = true);
    final from = _curUri!;
    try {
      SafDocumentFile moved;
      try {
        moved = await _util.moveTo(file.uri, false, from, target.uri);
      } catch (_) {
        final c = await _util.copyTo(file.uri, false, target.uri);
        if (file.length >= 0 && c.length >= 0 && c.length != file.length) {
          await _util.delete(c.uri, false);
          throw Exception('複製後大小不一致，已保留原檔');
        }
        await _util.delete(file.uri, false);
        moved = c;
      }
      _undo.add(_Undo(moved.uri, target.uri, from, target.name));
      _toast('已移到「${target.name}」');
    } catch (e) {
      _toast('搬移失敗：$e');
    }
    _cache.remove(file.uri);
    if (mounted) setState(() => _busy = false);
    await _refresh();
  }

  Future<void> _dropOnAdd(SafDocumentFile file) async {
    try {
      final d = await _util.mkdirp(_root!.uri, [_uniqueName('新資料夾')]);
      await _move(file, d);
    } catch (e) {
      _toast('無法建立資料夾：$e');
    }
  }

  Future<void> _undoLast() async {
    if (_undo.isEmpty || _busy) return;
    final u = _undo.removeLast();
    try {
      await _util.moveTo(u.uri, false, u.parent, u.origin);
      _toast('已從「${u.label}」復原');
    } catch (e) {
      _toast('復原失敗：$e');
    }
    await _refresh();
  }

  Future<void> _goFolder(SafDocumentFile f) async {
    _curUri = _curUri == f.uri ? _root!.uri : f.uri;
    _gi = 0;
    _pi = 0;
    await _refresh();
  }

  Future<void> _editFolder(SafDocumentFile? f) async {
    final nameC = TextEditingController(text: f?.name ?? '');
    final tagC = TextEditingController(text: f == null ? '' : _tagOf(f.name));
    var ci = f == null ? _folders.length % kColors.length : _colorIdx(f.name);
    final res = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Padding(
          padding: EdgeInsets.fromLTRB(
              16, 16, 16, 16 + MediaQuery.of(ctx).viewInsets.bottom),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(f == null ? '新增資料夾' : '編輯資料夾',
                  style: Theme.of(ctx).textTheme.titleMedium),
              const SizedBox(height: 12),
              TextField(
                  controller: nameC,
                  decoration: const InputDecoration(
                      labelText: '名稱', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(
                  controller: tagC,
                  decoration: const InputDecoration(
                      labelText: '分類標籤（例如：人物、文件）',
                      border: OutlineInputBorder())),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < kColors.length; i++)
                    GestureDetector(
                      onTap: () => setS(() => ci = i),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: kColors[i],
                          shape: BoxShape.circle,
                          border: Border.all(
                              width: 3,
                              color: ci == i
                                  ? Theme.of(ctx).colorScheme.onSurface
                                  : Colors.transparent),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  if (f != null)
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, {'a': 'del'}),
                      child: Text('刪除',
                          style:
                              TextStyle(color: Theme.of(ctx).colorScheme.error)),
                    ),
                  const Spacer(),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('取消')),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, {
                      'a': 'save',
                      'n': nameC.text.trim(),
                      't': tagC.text.trim(),
                      'c': ci,
                    }),
                    child: const Text('儲存'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (res == null || !mounted) return;
    try {
      if (res['a'] == 'del' && f != null) {
        final kids = await _util.list(f.uri);
        if (kids.isNotEmpty) {
          _toast('資料夾裡還有檔案，請先清空才能刪除');
          return;
        }
        await _util.delete(f.uri, true);
        _meta.remove(f.name);
        if (_curUri == f.uri) _curUri = _root!.uri;
        await _saveMeta();
      } else if (res['a'] == 'save') {
        final n = res['n'] as String;
        if (n.isEmpty || n.contains('/')) {
          _toast('名稱不能是空的，也不能包含 /');
          return;
        }
        var key = n;
        if (f == null) {
          if (_folders.any((x) => x.name == n)) {
            _toast('已經有同名的資料夾');
            return;
          }
          await _util.mkdirp(_root!.uri, [n]);
        } else if (n != f.name) {
          if (_folders.any((x) => x.name == n)) {
            _toast('已經有同名的資料夾');
            return;
          }
          final r = await _util.rename(f.uri, true, n);
          key = r.name;
          if (_curUri == f.uri) _curUri = r.uri;
          _meta.remove(f.name);
        }
        _meta[key] = {'c': res['c'], 't': res['t']};
        await _saveMeta();
      }
    } catch (e) {
      _toast('操作失敗：$e');
    }
    await _refresh();
  }

  // ---------- widgets ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _root == null
                ? _welcome()
                : _main(),
      ),
    );
  }

  Widget _welcome() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.grid_view_rounded, size: 64),
            const SizedBox(height: 16),
            Text('九宮格分類', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('選擇要整理的資料夾（手機或隨身碟都可以），授權一次之後就會記住。',
                textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton.icon(
                onPressed: _pickRoot,
                icon: const Icon(Icons.folder_open),
                label: const Text('選擇資料夾')),
          ],
        ),
      ),
    );
  }

  Widget _main() {
    final g = _groups();
    if (g.isNotEmpty) {
      _gi = _gi.clamp(0, g.length - 1).toInt();
      _pi = _pi.clamp(0, g[_gi].value.length - 1).toInt();
    }
    final pages = ((_folders.length + 1) / 8).ceil();
    _page = _page.clamp(0, pages - 1).toInt();
    final atRoot = _curUri == _root!.uri;
    final curFolder = atRoot
        ? null
        : _folders.where((f) => f.uri == _curUri).toList().firstOrNull;
    final where = curFolder == null ? '未分類（${_root!.name}）' : curFolder.name;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: Text('$where　${_files.length} 個檔案',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall),
              ),
              IconButton(
                  tooltip: '上一步',
                  onPressed: _undo.isEmpty ? null : _undoLast,
                  icon: const Icon(Icons.undo)),
              IconButton(
                  tooltip: '重新整理',
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh)),
              IconButton(
                  tooltip: '換資料夾',
                  onPressed: _pickRoot,
                  icon: const Icon(Icons.folder_open)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final m in const [
                ['all', '全部'],
                ['date', '同日期'],
                ['type', '同類型'],
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(m[1]),
                    selected: _mode == m[0],
                    onSelected: (_) => setState(() {
                      _mode = m[0];
                      _gi = 0;
                      _pi = 0;
                    }),
                  ),
                ),
              const Spacer(),
              if (_mode != 'all' && g.length > 1) ...[
                IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                          _gi = (_gi - 1 + g.length) % g.length;
                          _pi = 0;
                        }),
                    icon: const Icon(Icons.chevron_left)),
                Text('${g[_gi].key}（${_gi + 1}/${g.length}）',
                    style: Theme.of(context).textTheme.bodySmall),
                IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() {
                          _gi = (_gi + 1) % g.length;
                          _pi = 0;
                        }),
                    icon: const Icon(Icons.chevron_right)),
              ],
              if (pages > 1) ...[
                IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '上一頁資料夾',
                    onPressed: () =>
                        setState(() => _page = (_page - 1 + pages) % pages),
                    icon: const Icon(Icons.keyboard_arrow_up)),
                Text('${_page + 1}/$pages',
                    style: Theme.of(context).textTheme.bodySmall),
                IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '下一頁資料夾',
                    onPressed: () =>
                        setState(() => _page = (_page + 1) % pages),
                    icon: const Icon(Icons.keyboard_arrow_down)),
              ],
            ],
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
            child: _grid(g),
          ),
        ),
      ],
    );
  }

  Widget _grid(List<MapEntry<String, List<SafDocumentFile>>> g) {
    final items = <SafDocumentFile?>[..._folders, null];
    Widget cell(int i) {
      final k = _page * 8 + i;
      if (k >= items.length) return const SizedBox.shrink();
      final f = items[k];
      return f == null ? _addCell() : _folderCell(f);
    }

    const gap = SizedBox(width: 8, height: 8);
    return Column(
      children: [
        Expanded(
          flex: 10,
          child: Row(children: [
            Expanded(flex: 10, child: cell(0)),
            gap,
            Expanded(flex: 17, child: cell(1)),
            gap,
            Expanded(flex: 10, child: cell(2)),
          ]),
        ),
        gap,
        Expanded(
          flex: 17,
          child: Row(children: [
            Expanded(flex: 10, child: cell(3)),
            gap,
            Expanded(flex: 17, child: _centerCard(g)),
            gap,
            Expanded(flex: 10, child: cell(4)),
          ]),
        ),
        gap,
        Expanded(
          flex: 10,
          child: Row(children: [
            Expanded(flex: 10, child: cell(5)),
            gap,
            Expanded(flex: 17, child: cell(6)),
            gap,
            Expanded(flex: 10, child: cell(7)),
          ]),
        ),
      ],
    );
  }

  Widget _folderCell(SafDocumentFile f) {
    final cs = Theme.of(context).colorScheme;
    final color = kColors[_colorIdx(f.name)];
    final tag = _tagOf(f.name);
    final on = _curUri == f.uri;
    return DragTarget<SafDocumentFile>(
      onWillAcceptWithDetails: (d) => _curUri != f.uri,
      onAcceptWithDetails: (d) => _move(d.data, f),
      builder: (ctx, cand, rej) {
        final hot = cand.isNotEmpty;
        return AnimatedScale(
          scale: hot ? 1.06 : 1,
          duration: const Duration(milliseconds: 120),
          child: Material(
            color: cs.surfaceContainerHighest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: (on || hot)
                  ? BorderSide(color: color, width: 3)
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => _goFolder(f),
              onLongPress: () => _editFolder(f),
              child: Stack(
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Container(height: 6, color: color),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(f.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              if (tag.isNotEmpty)
                                Text(tag,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    top: 6,
                    right: 0,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      tooltip: '編輯資料夾',
                      onPressed: () => _editFolder(f),
                      icon: const Icon(Icons.edit),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _addCell() {
    final cs = Theme.of(context).colorScheme;
    return DragTarget<SafDocumentFile>(
      onWillAcceptWithDetails: (d) => true,
      onAcceptWithDetails: (d) => _dropOnAdd(d.data),
      builder: (ctx, cand, rej) => AnimatedScale(
        scale: cand.isNotEmpty ? 1.06 : 1,
        duration: const Duration(milliseconds: 120),
        child: Material(
          color: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: cs.outlineVariant, width: 2),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => _editFolder(null),
            child: const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.add, size: 28),
                  Text('新增資料夾', style: TextStyle(fontSize: 12)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _centerCard(List<MapEntry<String, List<SafDocumentFile>>> g) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: g.isEmpty ? _emptyCenter() : _photoPane(g),
      ),
    );
  }

  Widget _emptyCenter() {
    final atRoot = _curUri == _root!.uri;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(atRoot ? '這個資料夾裡沒有照片或影片了' : '這個資料夾還沒有檔案',
              textAlign: TextAlign.center),
          const SizedBox(height: 8),
          if (!atRoot)
            OutlinedButton(
                onPressed: () {
                  setState(() => _curUri = _root!.uri);
                  _refresh();
                },
                child: const Text('回到未分類')),
        ],
      ),
    );
  }

  Widget _photoPane(List<MapEntry<String, List<SafDocumentFile>>> g) {
    final list = g[_gi].value;
    final f = list[_pi];
    return Column(
      children: [
        Expanded(
          child: Draggable<SafDocumentFile>(
            data: f,
            dragAnchorStrategy: pointerDragAnchorStrategy,
            feedback: Transform.translate(
              offset: const Offset(-45, -60),
              child: Material(
                color: Colors.transparent,
                child: SizedBox(
                  width: 90,
                  height: 90,
                  child: _photo(f, small: true),
                ),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.3, child: _photo(f)),
            child: _photo(f),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    setState(() => _pi = (_pi - 1 + list.length) % list.length),
                icon: const Icon(Icons.chevron_left)),
            Expanded(
              child: Text(
                '${_pi + 1} / ${list.length}\n${_dateOf(f)}　${_sizeStr(f.length)}',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () =>
                    setState(() => _pi = (_pi + 1) % list.length),
                icon: const Icon(Icons.chevron_right)),
          ],
        ),
      ],
    );
  }

  Widget _photo(SafDocumentFile f, {bool small = false}) {
    final cs = Theme.of(context).colorScheme;
    if (!isImg(f)) {
      return Container(
        decoration: BoxDecoration(
            color: cs.surfaceContainer, borderRadius: BorderRadius.circular(12)),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(isVid(f) ? Icons.play_circle_outline : Icons.insert_drive_file,
                  size: small ? 32 : 56),
              if (!small)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(f.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: FutureBuilder<Uint8List>(
        key: ValueKey(f.uri),
        future: _bytes(f.uri),
        builder: (c, s) {
          if (s.hasData) {
            return Image.memory(
              s.data!,
              fit: small ? BoxFit.cover : BoxFit.contain,
              cacheWidth: small ? 200 : 1000,
              gaplessPlayback: true,
              errorBuilder: (_, __, ___) =>
                  const Center(child: Icon(Icons.broken_image)),
            );
          }
          if (s.hasError) return const Center(child: Icon(Icons.broken_image));
          return const Center(child: CircularProgressIndicator());
        },
      ),
    );
  }
}
