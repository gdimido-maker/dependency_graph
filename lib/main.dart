import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vector_math/vector_math_64.dart' show Vector3;

void main() => runApp(const DependencyGraphApp());

// ── Data Models ──

class GraphNode {
  String id;
  String label;
  Color color;
  Offset position;
  double radius;

  GraphNode({
    required this.id,
    required this.label,
    required this.position,
    this.color = const Color(0xFF42A5F5),
    this.radius = 32,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'color': color.toARGB32(),
        'x': position.dx,
        'y': position.dy,
        'radius': radius,
      };

  factory GraphNode.fromJson(Map<String, dynamic> j) => GraphNode(
        id: j['id'],
        label: j['label'],
        position: Offset((j['x'] as num).toDouble(), (j['y'] as num).toDouble()),
        color: Color(j['color'] as int),
        radius: (j['radius'] as num?)?.toDouble() ?? 32,
      );
}

class EdgeTask {
  String title;
  bool done;

  EdgeTask({required this.title, this.done = false});

  Map<String, dynamic> toJson() => {'title': title, 'done': done};

  factory EdgeTask.fromJson(Map<String, dynamic> j) =>
      EdgeTask(title: j['title'], done: j['done'] ?? false);
}

class GraphEdge {
  String fromId;
  String toId;
  bool bidirectional;
  List<String> groups;
  List<EdgeTask> tasks;

  GraphEdge({
    required this.fromId,
    required this.toId,
    this.bidirectional = false,
    List<String>? groups,
    List<EdgeTask>? tasks,
  })  : groups = groups ?? [],
        tasks = tasks ?? [];

  bool get allTasksDone => tasks.isNotEmpty && tasks.every((t) => t.done);
  bool get hasOpenTasks => tasks.any((t) => !t.done);

  Map<String, dynamic> toJson() => {
        'from': fromId,
        'to': toId,
        if (bidirectional) 'bidirectional': true,
        if (groups.isNotEmpty) 'groups': groups,
        if (tasks.isNotEmpty) 'tasks': tasks.map((t) => t.toJson()).toList(),
      };

  factory GraphEdge.fromJson(Map<String, dynamic> j) {
    List<String> g = [];
    if (j['groups'] != null) {
      g = (j['groups'] as List).cast<String>();
    } else if (j['group'] != null && (j['group'] as String).isNotEmpty) {
      g = [j['group'] as String];
    }
    return GraphEdge(
      fromId: j['from'],
      toId: j['to'],
      bidirectional: j['bidirectional'] ?? false,
      groups: g,
      tasks: j['tasks'] != null
          ? (j['tasks'] as List).map((t) => EdgeTask.fromJson(t)).toList()
          : [],
    );
  }
}

// ── App ──

class DependencyGraphApp extends StatefulWidget {
  const DependencyGraphApp({super.key});

  @override
  State<DependencyGraphApp> createState() => _DependencyGraphAppState();
}

class _DependencyGraphAppState extends State<DependencyGraphApp> {
  ThemeMode _themeMode = ThemeMode.dark;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Abhängigkeiten',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      theme: ThemeData(
        colorSchemeSeed: Colors.blue,
        brightness: Brightness.light,
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.blue,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: GraphCanvas(
        isDark: _themeMode == ThemeMode.dark,
        onToggleTheme: () {
          setState(() {
            _themeMode = _themeMode == ThemeMode.dark
                ? ThemeMode.light
                : ThemeMode.dark;
          });
        },
      ),
    );
  }
}

// ── Main Canvas ──

class GraphCanvas extends StatefulWidget {
  final bool isDark;
  final VoidCallback onToggleTheme;

  const GraphCanvas({
    super.key,
    required this.isDark,
    required this.onToggleTheme,
  });

  @override
  State<GraphCanvas> createState() => _GraphCanvasState();
}

enum ToolMode { select, connect, delete }

class _GraphCanvasState extends State<GraphCanvas> {
  final List<GraphNode> _nodes = [];
  final List<GraphEdge> _edges = [];

  ToolMode _tool = ToolMode.select;
  bool _highlightMode = false;
  bool _showEdgeTasks = true;
  String? _hoveredNodeId;
  int _pinnedEdgeIndex = -1; // clicked/pinned edge for task popup
  int _draggedIndex = -1;
  Offset _dragOffset = Offset.zero;
  String? _connectFromId;

  final TransformationController _transformCtrl = TransformationController();

  int _nextId = 1;

  // Save/Load
  String? _currentFileName;
  List<String> _savedFiles = [];

  @override
  void initState() {
    super.initState();
    _loadFileList();
  }

  Future<Directory> _getSaveDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/DependencyGraphs');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<void> _loadFileList() async {
    final dir = await _getSaveDir();
    final files = dir.listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .map((f) => f.uri.pathSegments.last.replaceAll('.json', ''))
        .toList()
      ..sort();
    setState(() => _savedFiles = files);
  }

  Map<String, dynamic> _toJsonData() => {
        'nodes': _nodes.map((n) => n.toJson()).toList(),
        'edges': _edges.map((e) => e.toJson()).toList(),
      };

  void _fromJsonData(Map<String, dynamic> data) {
    _nodes
      ..clear()
      ..addAll(
          (data['nodes'] as List).map((n) => GraphNode.fromJson(n)));
    _edges
      ..clear()
      ..addAll(
          (data['edges'] as List).map((e) => GraphEdge.fromJson(e)));
    _nextId = _nodes.isEmpty
        ? 1
        : _nodes
                .map((n) => int.tryParse(n.id.replaceAll('n', '')) ?? 0)
                .reduce(max) +
            1;
    _connectFromId = null;
    _hoveredNodeId = null;
  }

  Future<void> _saveAs() async {
    final ctrl = TextEditingController(text: _currentFileName ?? '');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Speichern unter'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Name',
            hintText: 'z.B. Mein Netzwerk',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Speichern'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    await _saveToFile(name);
  }

  Future<void> _saveToFile(String name) async {
    final dir = await _getSaveDir();
    final file = File('${dir.path}/$name.json');
    final json = const JsonEncoder.withIndent('  ').convert(_toJsonData());
    await file.writeAsString(json);
    setState(() => _currentFileName = name);
    await _loadFileList();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gespeichert: $name')),
      );
    }
  }

  Future<void> _quickSave() async {
    if (_currentFileName != null) {
      await _saveToFile(_currentFileName!);
    } else {
      await _saveAs();
    }
  }

  Future<void> _loadFromFile(String name) async {
    final dir = await _getSaveDir();
    final file = File('${dir.path}/$name.json');
    if (!await file.exists()) return;
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    setState(() {
      _fromJsonData(data);
      _currentFileName = name;
      _transformCtrl.value = Matrix4.identity();
    });
  }

  Future<void> _deleteFile(String name) async {
    final dir = await _getSaveDir();
    final file = File('${dir.path}/$name.json');
    if (await file.exists()) await file.delete();
    if (_currentFileName == name) {
      setState(() => _currentFileName = null);
    }
    await _loadFileList();
  }

  void _newGraph() {
    if (_nodes.isNotEmpty) {
      showDialog(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Neuer Graph'),
          content: const Text(
              'Ungespeicherte Änderungen gehen verloren. Fortfahren?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Abbrechen')),
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                setState(() {
                  _nodes.clear();
                  _edges.clear();
                  _nextId = 1;
                  _colorIndex = 0;
                  _connectFromId = null;
                  _currentFileName = null;
                  _transformCtrl.value = Matrix4.identity();
                });
              },
              child: const Text('Neuer Graph'),
            ),
          ],
        ),
      );
    } else {
      setState(() => _currentFileName = null);
    }
  }

  void _showLoadDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Graph laden'),
        content: SizedBox(
          width: 350,
          height: 400,
          child: _savedFiles.isEmpty
              ? const Center(child: Text('Keine gespeicherten Graphen'))
              : ListView.builder(
                  itemCount: _savedFiles.length,
                  itemBuilder: (_, i) {
                    final name = _savedFiles[i];
                    final isCurrent = name == _currentFileName;
                    return ListTile(
                      leading: Icon(
                        isCurrent ? Icons.folder_open : Icons.folder_outlined,
                        color: isCurrent ? Colors.blue : null,
                      ),
                      title: Text(name,
                          style: TextStyle(
                              fontWeight: isCurrent
                                  ? FontWeight.bold
                                  : FontWeight.normal)),
                      trailing: IconButton(
                        icon: const Icon(Icons.delete_outline,
                            size: 20, color: Colors.red),
                        tooltip: 'Löschen',
                        onPressed: () {
                          showDialog(
                            context: ctx,
                            builder: (ctx2) => AlertDialog(
                              title: Text('"$name" löschen?'),
                              actions: [
                                TextButton(
                                    onPressed: () => Navigator.pop(ctx2),
                                    child: const Text('Abbrechen')),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                      backgroundColor: Colors.red),
                                  onPressed: () {
                                    Navigator.pop(ctx2);
                                    Navigator.pop(ctx);
                                    _deleteFile(name);
                                  },
                                  child: const Text('Löschen'),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        _loadFromFile(name);
                      },
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
        ],
      ),
    );
  }

  static const _palette = [
    Color(0xFF42A5F5),
    Color(0xFF66BB6A),
    Color(0xFFEF5350),
    Color(0xFFAB47BC),
    Color(0xFFFFA726),
    Color(0xFF26C6DA),
    Color(0xFFEC407A),
    Color(0xFF8D6E63),
    Color(0xFF78909C),
    Color(0xFFD4E157),
  ];
  int _colorIndex = 0;

  Offset _toScene(Offset local) {
    final inv = Matrix4.inverted(_transformCtrl.value);
    final v = inv.transform3(Vector3(local.dx, local.dy, 0));
    return Offset(v.x, v.y);
  }

  int _hitTest(Offset scenePos) {
    for (var i = _nodes.length - 1; i >= 0; i--) {
      if ((scenePos - _nodes[i].position).distance <= _nodes[i].radius) {
        return i;
      }
    }
    return -1;
  }

  void _addNode() {
    final rng = Random();
    final center = _toScene(Offset(
      MediaQuery.of(context).size.width / 2,
      MediaQuery.of(context).size.height / 2,
    ));
    final offset = Offset(
      center.dx + rng.nextDouble() * 100 - 50,
      center.dy + rng.nextDouble() * 100 - 50,
    );

    final color = _palette[_colorIndex % _palette.length];
    _colorIndex++;

    setState(() {
      _nodes.add(GraphNode(
        id: 'n$_nextId',
        label: '$_nextId',
        position: offset,
        color: color,
      ));
      _nextId++;
    });
  }

  void _deleteNode(String id) {
    setState(() {
      _nodes.removeWhere((n) => n.id == id);
      _edges.removeWhere((e) => e.fromId == id || e.toId == id);
      if (_connectFromId == id) _connectFromId = null;
    });
  }

  void _deleteEdge(int edgeIndex) {
    setState(() => _edges.removeAt(edgeIndex));
  }

  void _renameNode(GraphNode node) {
    final ctrl = TextEditingController(text: node.label);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Knoten umbenennen'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
          onSubmitted: (_) {
            setState(() => node.label =
                ctrl.text.trim().isEmpty ? node.label : ctrl.text.trim());
            Navigator.pop(ctx);
          },
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            onPressed: () {
              setState(() => node.label =
                  ctrl.text.trim().isEmpty ? node.label : ctrl.text.trim());
              Navigator.pop(ctx);
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _changeNodeColor(GraphNode node) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Farbe wählen'),
        content: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: _palette.map((c) {
            return GestureDetector(
              onTap: () {
                setState(() => node.color = c);
                Navigator.pop(ctx);
              },
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: node.color == c
                      ? Border.all(color: Colors.white, width: 3)
                      : null,
                ),
              ),
            );
          }).toList(),
        ),
      ),
    );
  }

  void _changeNodeSize(GraphNode node) {
    double size = node.radius;
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Größe'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Slider(
                value: size,
                min: 16,
                max: 80,
                onChanged: (v) {
                  setDialogState(() => size = v);
                  setState(() => node.radius = v);
                },
              ),
              Text('${size.round()} px'),
            ],
          ),
          actions: [
            FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('OK')),
          ],
        ),
      ),
    );
  }

  void _showNodeContextMenu(GraphNode node, Offset globalPos) {
    showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          globalPos.dx, globalPos.dy, globalPos.dx + 1, globalPos.dy + 1),
      items: const [
        PopupMenuItem(value: 'rename', child: Text('Umbenennen')),
        PopupMenuItem(value: 'color', child: Text('Farbe ändern')),
        PopupMenuItem(value: 'size', child: Text('Größe ändern')),
        PopupMenuItem(value: 'delete', child: Text('Löschen')),
      ],
    ).then((val) {
      if (val == 'rename') _renameNode(node);
      if (val == 'color') _changeNodeColor(node);
      if (val == 'size') _changeNodeSize(node);
      if (val == 'delete') _deleteNode(node.id);
    });
  }

  void _exportJson() {
    final data = {
      'nodes': _nodes.map((n) => n.toJson()).toList(),
      'edges': _edges.map((e) => e.toJson()).toList(),
    };
    final json = const JsonEncoder.withIndent('  ').convert(data);
    Clipboard.setData(ClipboardData(text: json));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('JSON in Zwischenablage kopiert')),
    );
  }

  void _importJson() {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('JSON importieren'),
        content: SizedBox(
          width: 400,
          height: 300,
          child: TextField(
            controller: ctrl,
            maxLines: null,
            expands: true,
            decoration: const InputDecoration(
              hintText: 'JSON hier einfügen...',
              border: OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            onPressed: () {
              try {
                final data = jsonDecode(ctrl.text) as Map<String, dynamic>;
                final nodes = (data['nodes'] as List)
                    .map((n) => GraphNode.fromJson(n))
                    .toList();
                final edges = (data['edges'] as List)
                    .map((e) => GraphEdge.fromJson(e))
                    .toList();
                setState(() {
                  _nodes
                    ..clear()
                    ..addAll(nodes);
                  _edges
                    ..clear()
                    ..addAll(edges);
                  _nextId = _nodes.isEmpty
                      ? 1
                      : _nodes
                              .map((n) =>
                                  int.tryParse(n.id.replaceAll('n', '')) ?? 0)
                              .reduce(max) +
                          1;
                });
                Navigator.pop(ctx);
              } catch (e) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Fehler: $e')),
                );
              }
            },
            child: const Text('Importieren'),
          ),
        ],
      ),
    );
  }

  void _clearAll() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Alles löschen?'),
        content: const Text('Alle Knoten und Verbindungen werden entfernt.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () {
              setState(() {
                _nodes.clear();
                _edges.clear();
                _nextId = 1;
                _colorIndex = 0;
                _connectFromId = null;
              });
              Navigator.pop(ctx);
            },
            child: const Text('Löschen'),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _transformCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      body: Row(
        children: [
          // ── Side Panel ──
          Container(
            width: 220,
            color: cs.surfaceContainerHigh,
            child: Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  width: double.infinity,
                  color: cs.primaryContainer,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Abhängigkeiten',
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: cs.onPrimaryContainer,
                            fontWeight: FontWeight.bold,
                          )),
                      Text(
                        '${_nodes.length} Knoten · ${_edges.length} Kanten',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color:
                              cs.onPrimaryContainer.withValues(alpha: 0.7),
                        ),
                      ),
                      if (_currentFileName != null)
                        Text(
                          _currentFileName!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onPrimaryContainer.withValues(alpha: 0.5),
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),

                // Tools
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Werkzeug', style: theme.textTheme.labelSmall),
                      const SizedBox(height: 4),
                      SegmentedButton<ToolMode>(
                        segments: const [
                          ButtonSegment(
                            value: ToolMode.select,
                            icon: Icon(Icons.open_with, size: 18),
                            tooltip: 'Auswählen & Verschieben',
                          ),
                          ButtonSegment(
                            value: ToolMode.connect,
                            icon: Icon(Icons.timeline, size: 18),
                            tooltip: 'Verbinden',
                          ),
                          ButtonSegment(
                            value: ToolMode.delete,
                            icon: Icon(Icons.delete_outline, size: 18),
                            tooltip: 'Löschen',
                          ),
                        ],
                        selected: {_tool},
                        onSelectionChanged: (s) => setState(() {
                          _tool = s.first;
                          _connectFromId = null;
                        }),
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // Highlight toggle
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Hover-Highlight',
                        style: TextStyle(fontSize: 13)),
                    subtitle: const Text('Unverbundene ausblenden',
                        style: TextStyle(fontSize: 11)),
                    value: _highlightMode,
                    onChanged: (v) => setState(() {
                      _highlightMode = v;
                      if (!v) _hoveredNodeId = null;
                    }),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: SwitchListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Anweisungen',
                        style: TextStyle(fontSize: 13)),
                    subtitle: const Text('Aufgaben auf Verbindungen',
                        style: TextStyle(fontSize: 11)),
                    value: _showEdgeTasks,
                    onChanged: (v) => setState(() {
                      _showEdgeTasks = v;
                      if (!v) _pinnedEdgeIndex = -1;
                    }),
                  ),
                ),

                const Divider(indent: 8, endIndent: 8),

                // File actions
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _newGraph,
                          icon: const Icon(Icons.note_add_outlined, size: 18),
                          label: const Text('Neu'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton.tonalIcon(
                              onPressed: _quickSave,
                              icon: const Icon(Icons.save, size: 18),
                              label: const Text('Speichern'),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filled(
                            onPressed: _saveAs,
                            icon: const Icon(Icons.save_as, size: 18),
                            tooltip: 'Speichern unter...',
                            style: IconButton.styleFrom(
                              backgroundColor: cs.secondaryContainer,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.tonalIcon(
                          onPressed: _showLoadDialog,
                          icon: const Icon(Icons.folder_open, size: 18),
                          label: const Text('Laden'),
                        ),
                      ),
                    ],
                  ),
                ),

                const Divider(indent: 8, endIndent: 8),

                // Graph actions
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Column(
                    children: [
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: _addNode,
                          icon: const Icon(Icons.add_circle_outline, size: 18),
                          label: const Text('Knoten hinzufügen'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _exportJson,
                          icon: const Icon(Icons.copy, size: 18),
                          label: const Text('JSON Export'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _importJson,
                          icon: const Icon(Icons.paste, size: 18),
                          label: const Text('JSON Import'),
                        ),
                      ),
                      const SizedBox(height: 6),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          onPressed: _nodes.isEmpty ? null : _clearAll,
                          icon: const Icon(Icons.delete_sweep, size: 18),
                          label: const Text('Alles löschen'),
                          style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.red),
                        ),
                      ),
                    ],
                  ),
                ),

                const Spacer(),

                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(widget.isDark
                            ? Icons.light_mode
                            : Icons.dark_mode),
                        onPressed: widget.onToggleTheme,
                        tooltip: widget.isDark ? 'Light Mode' : 'Dark Mode',
                      ),
                      const Spacer(),
                      Text('v1.0',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurface.withValues(alpha: 0.4),
                          )),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Canvas ──
          Expanded(
            child: ClipRect(
              child: Stack(
                children: [
                  // Hover detection over the full canvas
                  MouseRegion(
                    onHover: (event) {
                      if (!_highlightMode) return;
                      final scenePos = _toScene(event.localPosition);
                      final hit = _hitTest(scenePos);
                      final newId = hit >= 0 ? _nodes[hit].id : null;
                      if (newId != _hoveredNodeId) {
                        setState(() => _hoveredNodeId = newId);
                      }
                    },
                    onExit: (_) {
                      if (_hoveredNodeId != null) {
                        setState(() => _hoveredNodeId = null);
                      }
                    },
                    child: InteractiveViewer(
                      transformationController: _transformCtrl,
                      boundaryMargin: const EdgeInsets.all(4000),
                      minScale: 0.05,
                      maxScale: 5.0,
                      panEnabled: _draggedIndex < 0,
                      scaleEnabled: _draggedIndex < 0,
                      child: SizedBox(
                        width: 6000,
                        height: 6000,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (e) {
                            if (e.buttons == 1) {
                              _onPointerDown(e.localPosition);
                            }
                          },
                          onPointerMove: (e) {
                            if (_draggedIndex >= 0) {
                              _onPointerMove(e.localPosition);
                            }
                          },
                          onPointerUp: (_) => _onPointerUp(),
                          child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapUp: (d) =>
                              _onTap(d.localPosition, d.globalPosition),
                          onSecondaryTapUp: (d) => _onRightClick(
                              d.localPosition, d.globalPosition),
                          child: CustomPaint(
                            painter: _GraphPainter(
                              nodes: _nodes,
                              edges: _edges,
                              isDark: widget.isDark,
                              highlightMode: _highlightMode,
                              hoveredNodeId: _hoveredNodeId,
                              connectFromId: _connectFromId,
                            ),
                            size: const Size(6000, 6000),
                          ),
                        ),
                        ),
                      ),
                    ),
                  ),

                  // Connect mode indicator
                  if (_tool == ToolMode.connect && _connectFromId != null)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Chip(
                        avatar: const Icon(Icons.timeline, size: 16),
                        label: Text(
                          'Verbinde von "${_nodes.firstWhere((n) => n.id == _connectFromId).label}" → Klicke Ziel',
                        ),
                        deleteIcon: const Icon(Icons.close, size: 16),
                        onDeleted: () =>
                            setState(() => _connectFromId = null),
                      ),
                    ),

                  if (_tool == ToolMode.delete)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Chip(
                        avatar: const Icon(Icons.delete_outline,
                            size: 16, color: Colors.red),
                        label:
                            const Text('Klicke Knoten/Kante zum Löschen'),
                      ),
                    ),

                  // Chain info panel (right side)
                  if (_highlightMode && _hoveredNodeId != null)
                    Positioned(
                      top: 8,
                      right: 8,
                      bottom: 32,
                      child: _buildChainPanel(theme, cs),
                    ),

                  // Edge task popup (click-based)
                  if (_showEdgeTasks &&
                      _pinnedEdgeIndex >= 0 &&
                      _pinnedEdgeIndex < _edges.length)
                    _buildEdgeTaskPopup(theme, cs),

                  Positioned(
                    bottom: 8,
                    right: 8,
                    child: Opacity(
                      opacity: 0.5,
                      child: Text(
                        'Rechtsklick = Kontextmenü · Scroll = Zoom · Ziehen = Verschieben',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// All unique group names currently in use
  List<String> get _usedGroups =>
      _edges.expand((e) => e.groups).toSet().toList()..sort();

  void _showDirectionDialog(String fromId, String toId) {
    final fromLabel = _nodes.firstWhere((n) => n.id == fromId).label;
    final toLabel = _nodes.firstWhere((n) => n.id == toId).label;
    final newGroupCtrl = TextEditingController();
    bool bidir = false;
    final selectedGroups = <String>{};

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final existingGroups = _usedGroups;
          return AlertDialog(
            title: const Text('Neue Verbindung'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('$fromLabel → $toLabel',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 16),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Beidseitig'),
                  secondary: Icon(bidir ? Icons.swap_horiz : Icons.arrow_forward),
                  value: bidir,
                  onChanged: (v) => setDialogState(() => bidir = v),
                ),
                const SizedBox(height: 12),
                // Existing groups as toggleable chips
                if (existingGroups.isNotEmpty) ...[
                  const Text('Gruppen auswählen:',
                      style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: existingGroups.map((g) => FilterChip(
                      label: Text(g),
                      selected: selectedGroups.contains(g),
                      onSelected: (sel) => setDialogState(() {
                        if (sel) { selectedGroups.add(g); }
                        else { selectedGroups.remove(g); }
                      }),
                    )).toList(),
                  ),
                  const SizedBox(height: 8),
                ],
                // New group input
                TextField(
                  controller: newGroupCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Neue Gruppe (optional)',
                    hintText: 'z.B. Netzwerk, API, UI...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Abbrechen')),
              FilledButton(
                onPressed: () {
                  final groups = [...selectedGroups];
                  final newG = newGroupCtrl.text.trim();
                  if (newG.isNotEmpty && !groups.contains(newG)) {
                    groups.add(newG);
                  }
                  setState(() => _edges.add(GraphEdge(
                    fromId: fromId,
                    toId: toId,
                    bidirectional: bidir,
                    groups: groups,
                  )));
                  Navigator.pop(ctx);
                },
                child: const Text('Erstellen'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Build ordered chain list for the hovered node
  Widget _buildChainPanel(ThemeData theme, ColorScheme cs) {
    final hovId = _hoveredNodeId!;

    // Find edges connected to hovered node, collect groups
    final directEdgeIndices = <int>[];
    final groups = <String>{};
    for (var i = 0; i < _edges.length; i++) {
      final e = _edges[i];
      if (e.fromId == hovId || e.toId == hovId) {
        directEdgeIndices.add(i);
        groups.addAll(e.groups);
      }
    }

    // All visible edges (same group logic as painter)
    final visibleEdgeIndices = <int>{...directEdgeIndices};
    if (groups.isNotEmpty) {
      for (var i = 0; i < _edges.length; i++) {
        if (_edges[i].groups.any((g) => groups.contains(g))) {
          visibleEdgeIndices.add(i);
        }
      }
    }

    // Build ordered chains
    final visibleEdges = visibleEdgeIndices.map((i) => _edges[i]).toList();

    // BFS ordering starting from hovered node
    final visited = <String>{};
    final chainSteps = <({String fromLabel, String toLabel, bool bidir, List<String> groups})>[];
    final queue = <String>[hovId];
    visited.add(hovId);

    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      for (final edge in visibleEdges) {
        String? next;

        if (edge.fromId == current && !visited.contains(edge.toId)) {
          next = edge.toId;
        } else if (edge.toId == current && !visited.contains(edge.fromId)) {
          next = edge.fromId;
        }

        if (next != null) {
          chainSteps.add((
            fromLabel: _nodeLabel(edge.fromId),
            toLabel: _nodeLabel(edge.toId),
            bidir: edge.bidirectional,
            groups: edge.groups,
          ));
          visited.add(next);
          queue.add(next);
        }
      }
    }

    // Also add edges between already-visited nodes (cross-links)
    for (final edge in visibleEdges) {
      final already = chainSteps.any((s) =>
          (s.fromLabel == _nodeLabel(edge.fromId) &&
              s.toLabel == _nodeLabel(edge.toId)) ||
          (s.fromLabel == _nodeLabel(edge.toId) &&
              s.toLabel == _nodeLabel(edge.fromId)));
      if (!already) {
        chainSteps.add((
          fromLabel: _nodeLabel(edge.fromId),
          toLabel: _nodeLabel(edge.toId),
          bidir: edge.bidirectional,
          groups: edge.groups,
        ));
      }
    }

    return Card(
      elevation: 4,
      child: Container(
        width: 220,
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Icon(Icons.account_tree, size: 16, color: cs.primary),
                const SizedBox(width: 6),
                Text('Verkettung',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ],
            ),
            const Divider(),
            if (chainSteps.isEmpty)
              Text('Keine Verbindungen',
                  style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurface.withValues(alpha: 0.5))),
            ...chainSteps.map((step) => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          step.fromLabel,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Icon(
                          step.bidir ? Icons.swap_horiz : Icons.arrow_forward,
                          size: 16,
                          color: cs.primary,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          step.toLabel,
                          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (step.groups.isNotEmpty)
                        ...step.groups.map((g) => Container(
                          margin: const EdgeInsets.only(left: 2),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 1),
                          decoration: BoxDecoration(
                            color: cs.secondaryContainer,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(g,
                              style: TextStyle(
                                  fontSize: 9,
                                  color: cs.onSecondaryContainer)),
                        )),
                    ],
                  ),
                )),
          ],
        ),
      ),
    );
  }

  String _nodeLabel(String id) =>
      _nodes.firstWhere((n) => n.id == id).label;

  Widget _buildEdgeTaskPopup(ThemeData theme, ColorScheme cs) {
    final edge = _edges[_pinnedEdgeIndex];
    final fromLabel = _nodeLabel(edge.fromId);
    final toLabel = _nodeLabel(edge.toId);

    // Position: midpoint of the edge on screen
    final from = _nodes.firstWhere((n) => n.id == edge.fromId).position;
    final to = _nodes.firstWhere((n) => n.id == edge.toId).position;
    final mid = Offset((from.dx + to.dx) / 2, (from.dy + to.dy) / 2);
    final screenMid = MatrixUtils.transformPoint(_transformCtrl.value, mid);

    return Positioned(
      left: screenMid.dx + 20,
      top: screenMid.dy - 20,
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          width: 300,
          constraints: const BoxConstraints(maxHeight: 400),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.cardColor,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header
              Row(
                children: [
                  Icon(Icons.assignment, size: 16, color: cs.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '$fromLabel ${edge.bidirectional ? "↔" : "→"} $toLabel',
                      style: const TextStyle(
                          fontSize: 13, fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add, size: 18),
                    tooltip: 'Anweisung hinzufügen',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(4),
                    onPressed: () => _addEdgeTask(edge),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Schließen',
                    constraints: const BoxConstraints(),
                    padding: const EdgeInsets.all(4),
                    onPressed: () =>
                        setState(() => _pinnedEdgeIndex = -1),
                  ),
                ],
              ),
              const Divider(height: 12),
              if (edge.tasks.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text('Keine Anweisungen. Klicke + zum Hinzufügen.',
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurface.withValues(alpha: 0.5))),
                )
              else
                ...edge.tasks.asMap().entries.map((entry) {
                  final i = entry.key;
                  final task = entry.value;
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        IconButton(
                          icon: Icon(
                            task.done
                                ? Icons.check_circle
                                : Icons.radio_button_unchecked,
                            size: 20,
                            color: task.done ? Colors.green : Colors.red,
                          ),
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(4),
                          tooltip: task.done
                              ? 'Als offen markieren'
                              : 'Als erledigt markieren',
                          onPressed: () =>
                              setState(() => task.done = !task.done),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            task.title,
                            style: TextStyle(
                              fontSize: 12,
                              decoration: task.done
                                  ? TextDecoration.lineThrough
                                  : null,
                              color: task.done
                                  ? cs.onSurface.withValues(alpha: 0.5)
                                  : null,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.edit, size: 14),
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(4),
                          tooltip: 'Bearbeiten',
                          onPressed: () => _editEdgeTask(edge, i),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline,
                              size: 14, color: Colors.red),
                          constraints: const BoxConstraints(),
                          padding: const EdgeInsets.all(4),
                          tooltip: 'Löschen',
                          onPressed: () =>
                              setState(() => edge.tasks.removeAt(i)),
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        ),
      ),
    );
  }

  void _addEdgeTask(GraphEdge edge) {
    final ctrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Neue Anweisung'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Anweisung',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            if (v.trim().isNotEmpty) {
              setState(() => edge.tasks.add(EdgeTask(title: v.trim())));
            }
            Navigator.pop(ctx);
          },
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                setState(
                    () => edge.tasks.add(EdgeTask(title: ctrl.text.trim())));
              }
              Navigator.pop(ctx);
            },
            child: const Text('Hinzufügen'),
          ),
        ],
      ),
    );
  }

  void _editEdgeTask(GraphEdge edge, int index) {
    final ctrl = TextEditingController(text: edge.tasks[index].title);
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Anweisung bearbeiten'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Anweisung',
            border: OutlineInputBorder(),
          ),
          onSubmitted: (v) {
            if (v.trim().isNotEmpty) {
              setState(() => edge.tasks[index].title = v.trim());
            }
            Navigator.pop(ctx);
          },
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Abbrechen')),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().isNotEmpty) {
                setState(() => edge.tasks[index].title = ctrl.text.trim());
              }
              Navigator.pop(ctx);
            },
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _onTap(Offset localPos, Offset globalPos) {
    final scenePos = _toScene(localPos);
    final hitIdx = _hitTest(scenePos);

    // Edge task popup: click on edge to open, click elsewhere to close
    if (_showEdgeTasks && _tool == ToolMode.select) {
      if (hitIdx < 0) {
        final edgeHit = _hitTestEdge(scenePos);
        if (edgeHit >= 0) {
          setState(() => _pinnedEdgeIndex = edgeHit);
          return;
        }
      }
      // Clicking on empty space or a node closes the popup
      if (_pinnedEdgeIndex >= 0) {
        setState(() => _pinnedEdgeIndex = -1);
      }
    }

    switch (_tool) {
      case ToolMode.select:
        break;

      case ToolMode.connect:
        if (hitIdx < 0) {
          setState(() => _connectFromId = null);
          return;
        }
        final nodeId = _nodes[hitIdx].id;
        if (_connectFromId == null) {
          setState(() => _connectFromId = nodeId);
        } else {
          if (_connectFromId != nodeId) {
            final exists = _edges.any((e) =>
                (e.fromId == _connectFromId && e.toId == nodeId) ||
                (e.fromId == nodeId && e.toId == _connectFromId));
            if (!exists) {
              _showDirectionDialog(_connectFromId!, nodeId);
            }
          }
          setState(() => _connectFromId = null);
        }
        break;

      case ToolMode.delete:
        if (hitIdx >= 0) {
          _deleteNode(_nodes[hitIdx].id);
        } else {
          final edgeIdx = _hitTestEdge(scenePos);
          if (edgeIdx >= 0) _deleteEdge(edgeIdx);
        }
        break;
    }
  }

  int _hitTestEdge(Offset point) {
    const threshold = 8.0;
    for (var i = 0; i < _edges.length; i++) {
      final from =
          _nodes.firstWhere((n) => n.id == _edges[i].fromId).position;
      final to =
          _nodes.firstWhere((n) => n.id == _edges[i].toId).position;
      final dist = _distToSegment(point, from, to);
      if (dist < threshold) return i;
    }
    return -1;
  }

  double _distToSegment(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final ap = p - a;
    final dot = ap.dx * ab.dx + ap.dy * ab.dy;
    final lenSq = ab.dx * ab.dx + ab.dy * ab.dy;
    final t = (lenSq > 0 ? dot / lenSq : 0.0).clamp(0.0, 1.0);
    final closest = a + ab * t;
    return (p - closest).distance;
  }

  void _changeEdgeGroup(GraphEdge edge) {
    final newGroupCtrl = TextEditingController();
    final selected = <String>{...edge.groups};
    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final allGroups = _usedGroups;
          return AlertDialog(
            title: const Text('Gruppen bearbeiten'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (allGroups.isNotEmpty) ...[
                  const Text('Gruppen auswählen:', style: TextStyle(fontSize: 12)),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: allGroups.map((g) => FilterChip(
                      label: Text(g),
                      selected: selected.contains(g),
                      onSelected: (sel) => setDialogState(() {
                        if (sel) { selected.add(g); }
                        else { selected.remove(g); }
                      }),
                    )).toList(),
                  ),
                  const SizedBox(height: 8),
                ],
                TextField(
                  controller: newGroupCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Neue Gruppe hinzufügen',
                    hintText: 'z.B. Netzwerk, API...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Abbrechen')),
              FilledButton(
                onPressed: () {
                  final groups = [...selected];
                  final newG = newGroupCtrl.text.trim();
                  if (newG.isNotEmpty && !groups.contains(newG)) {
                    groups.add(newG);
                  }
                  setState(() => edge.groups = groups);
                  Navigator.pop(ctx);
                },
                child: const Text('OK'),
              ),
            ],
          );
        },
      ),
    );
  }

  void _onRightClick(Offset localPos, Offset globalPos) {
    final scenePos = _toScene(localPos);
    final hitIdx = _hitTest(scenePos);
    if (hitIdx >= 0) {
      _showNodeContextMenu(_nodes[hitIdx], globalPos);
      return;
    }
    // Check edge hit for direction toggle
    final edgeIdx = _hitTestEdge(scenePos);
    if (edgeIdx >= 0) {
      final edge = _edges[edgeIdx];
      final fromLabel = _nodes.firstWhere((n) => n.id == edge.fromId).label;
      final toLabel = _nodes.firstWhere((n) => n.id == edge.toId).label;
      showMenu<String>(
        context: context,
        position: RelativeRect.fromLTRB(
            globalPos.dx, globalPos.dy, globalPos.dx + 1, globalPos.dy + 1),
        items: [
          PopupMenuItem(
            value: 'addTask',
            child: Text('Anweisung hinzufügen (${edge.tasks.length})'),
          ),
          PopupMenuItem(
            value: 'group',
            child: Text(edge.groups.isEmpty
                ? 'Gruppen zuweisen'
                : 'Gruppen: ${edge.groups.join(", ")} ändern'),
          ),
          PopupMenuItem(
            value: 'toggle',
            child: Text(edge.bidirectional
                ? 'Einseitig machen ($fromLabel → $toLabel)'
                : 'Beidseitig machen ($fromLabel ↔ $toLabel)'),
          ),
          PopupMenuItem(
            value: 'reverse',
            child: Text('Umkehren ($toLabel → $fromLabel)'),
          ),
          const PopupMenuItem(
            value: 'delete',
            child: Text('Verbindung löschen'),
          ),
        ],
      ).then((val) {
        if (val == 'addTask') {
          _addEdgeTask(edge);
        } else if (val == 'group') {
          _changeEdgeGroup(edge);
        } else if (val == 'toggle') {
          setState(() => edge.bidirectional = !edge.bidirectional);
        } else if (val == 'reverse') {
          setState(() {
            final tmp = edge.fromId;
            edge.fromId = edge.toId;
            edge.toId = tmp;
          });
        } else if (val == 'delete') {
          _deleteEdge(edgeIdx);
        }
      });
    }
  }

  void _onPointerDown(Offset localPos) {
    if (_tool != ToolMode.select) return;
    final scenePos = _toScene(localPos);
    final hitIdx = _hitTest(scenePos);
    if (hitIdx >= 0) {
      setState(() {
        _draggedIndex = hitIdx;
        _dragOffset = _nodes[hitIdx].position - scenePos;
      });
    }
  }

  void _onPointerMove(Offset localPos) {
    if (_draggedIndex < 0) return;
    final scenePos = _toScene(localPos);
    setState(() {
      _nodes[_draggedIndex].position = scenePos + _dragOffset;
    });
  }

  void _onPointerUp() {
    if (_draggedIndex >= 0) {
      setState(() => _draggedIndex = -1);
    }
  }
}

// ── Graph Painter ──

class _GraphPainter extends CustomPainter {
  final List<GraphNode> nodes;
  final List<GraphEdge> edges;
  final bool isDark;
  final bool highlightMode;
  final String? hoveredNodeId;
  final String? connectFromId;

  _GraphPainter({
    required this.nodes,
    required this.edges,
    required this.isDark,
    required this.highlightMode,
    this.hoveredNodeId,
    this.connectFromId,
  });

  /// Find all visible node IDs and edge indices based on group logic:
  /// 1. Find all edges connected to the hovered node
  /// 2. Collect their group names
  /// 3. Show all edges that share any of those groups (+ ungrouped direct neighbors)
  ({Set<String> nodeIds, Set<int> edgeIndices})? _getVisibleByGroup(String nodeId) {
    // Edges directly connected to hovered node
    final directEdges = <int>[];
    final groups = <String>{};
    for (var i = 0; i < edges.length; i++) {
      final e = edges[i];
      if (e.fromId == nodeId || e.toId == nodeId) {
        directEdges.add(i);
        groups.addAll(e.groups);
      }
    }

    final visibleEdges = <int>{...directEdges};
    final visibleNodes = <String>{nodeId};

    // Add all edges that share a group
    if (groups.isNotEmpty) {
      for (var i = 0; i < edges.length; i++) {
        if (edges[i].groups.any((g) => groups.contains(g))) {
          visibleEdges.add(i);
        }
      }
    }

    // Collect all nodes from visible edges
    for (final i in visibleEdges) {
      visibleNodes.add(edges[i].fromId);
      visibleNodes.add(edges[i].toId);
    }

    return (nodeIds: visibleNodes, edgeIndices: visibleEdges);
  }

  @override
  void paint(Canvas canvas, Size size) {
    Set<String>? visibleNodeIds;
    Set<int>? visibleEdgeIndices;
    if (highlightMode && hoveredNodeId != null) {
      final result = _getVisibleByGroup(hoveredNodeId!);
      if (result != null) {
        visibleNodeIds = result.nodeIds;
        visibleEdgeIndices = result.edgeIndices;
      }
    }

    // Edges
    for (var i = 0; i < edges.length; i++) {
      final edge = edges[i];
      final from = nodes.firstWhere((n) => n.id == edge.fromId);
      final to = nodes.firstWhere((n) => n.id == edge.toId);

      final isVisible =
          visibleEdgeIndices == null || visibleEdgeIndices.contains(i);

      final edgePaint = Paint()
        ..color = isVisible
            ? (isDark ? Colors.white54 : Colors.black45)
            : (isDark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.black.withValues(alpha: 0.05))
        ..strokeWidth = isVisible ? 2.0 : 0.5
        ..style = PaintingStyle.stroke;

      canvas.drawLine(from.position, to.position, edgePaint);

      if (isVisible) {
        _drawArrowhead(canvas, from.position, to.position, to.radius, edgePaint);
        if (edge.bidirectional) {
          _drawArrowhead(canvas, to.position, from.position, from.radius, edgePaint);
        }
        // Group labels on edge
        final mid = Offset(
          (from.position.dx + to.position.dx) / 2,
          (from.position.dy + to.position.dy) / 2,
        );
        if (edge.groups.isNotEmpty) {
          final tp = TextPainter(
            text: TextSpan(
              text: edge.groups.join(', '),
              style: TextStyle(
                color: isDark ? Colors.white70 : Colors.black54,
                fontSize: 10,
                backgroundColor: isDark
                    ? Colors.black54
                    : Colors.white70,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          tp.paint(canvas, mid - Offset(tp.width / 2, tp.height / 2));
        }

        // Task status icon on edge (always visible if tasks exist)
        if (edge.tasks.isNotEmpty) {
          final allDone = edge.allTasksDone;
          final statusColor = allDone ? Colors.green : Colors.red;
          final iconOffset = edge.groups.isNotEmpty
              ? mid + const Offset(0, 12)
              : mid;

          // Background circle
          canvas.drawCircle(iconOffset, 8, Paint()
            ..color = isDark ? Colors.black87 : Colors.white
            ..style = PaintingStyle.fill);
          // Colored circle
          canvas.drawCircle(iconOffset, 7, Paint()
            ..color = statusColor
            ..style = PaintingStyle.fill);
          // Icon inside
          final iconData = allDone ? Icons.check : Icons.edit_note;
          final iconTp = TextPainter(
            text: TextSpan(
              text: String.fromCharCode(iconData.codePoint),
              style: TextStyle(
                fontSize: 10,
                fontFamily: iconData.fontFamily,
                package: iconData.fontPackage,
                color: Colors.white,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout();
          iconTp.paint(canvas,
              iconOffset - Offset(iconTp.width / 2, iconTp.height / 2));
        }
      }
    }

    // Nodes
    for (final node in nodes) {
      final isVisible =
          visibleNodeIds == null || visibleNodeIds.contains(node.id);
      _drawNode(canvas, node, isVisible,
          isHighlighted: node.id == connectFromId);
    }
  }

  void _drawArrowhead(
      Canvas canvas, Offset from, Offset to, double nodeRadius, Paint paint) {
    final dx = to.dx - from.dx;
    final dy = to.dy - from.dy;
    final dist = sqrt(dx * dx + dy * dy);
    if (dist < 1) return;

    final ux = dx / dist;
    final uy = dy / dist;
    final tipX = to.dx - ux * nodeRadius;
    final tipY = to.dy - uy * nodeRadius;

    const arrowLen = 12.0;
    const arrowAngle = 0.45;

    final p1 = Offset(
      tipX - arrowLen * (ux * cos(arrowAngle) - uy * sin(arrowAngle)),
      tipY - arrowLen * (uy * cos(arrowAngle) + ux * sin(arrowAngle)),
    );
    final p2 = Offset(
      tipX - arrowLen * (ux * cos(arrowAngle) + uy * sin(arrowAngle)),
      tipY - arrowLen * (uy * cos(arrowAngle) - ux * sin(arrowAngle)),
    );

    final arrowPaint = Paint()
      ..color = paint.color
      ..style = PaintingStyle.fill;
    canvas.drawPath(
      Path()
        ..moveTo(tipX, tipY)
        ..lineTo(p1.dx, p1.dy)
        ..lineTo(p2.dx, p2.dy)
        ..close(),
      arrowPaint,
    );
  }

  void _drawNode(Canvas canvas, GraphNode node, bool isVisible,
      {bool isHighlighted = false}) {
    final opacity = isVisible ? 1.0 : 0.08;

    // Shadow
    if (isVisible) {
      final shadowPaint = Paint()
        ..color = Colors.black.withValues(alpha: 0.3)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      canvas.drawCircle(
          node.position + const Offset(3, 3), node.radius, shadowPaint);
    }

    // Fill
    canvas.drawCircle(
      node.position,
      node.radius,
      Paint()..color = node.color.withValues(alpha: opacity),
    );

    // Border / highlight
    if (isHighlighted) {
      canvas.drawCircle(
        node.position,
        node.radius + 2,
        Paint()
          ..color = Colors.yellowAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3,
      );
    } else if (isVisible) {
      canvas.drawCircle(
        node.position,
        node.radius,
        Paint()
          ..color = isDark ? Colors.white24 : Colors.black26
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    if (!isVisible) return;

    // Label inside
    final textStyle = TextStyle(
      color: _contrastColor(node.color),
      fontSize: (node.radius * 0.55).clamp(10.0, 24.0),
      fontWeight: FontWeight.bold,
    );
    final tp = TextPainter(
      text: TextSpan(text: _truncate(node.label, 8), style: textStyle),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.center,
    )..layout(maxWidth: node.radius * 2 - 8);
    tp.paint(canvas, node.position - Offset(tp.width / 2, tp.height / 2));

    // Full label below
    if (node.label.length > 3) {
      final belowTp = TextPainter(
        text: TextSpan(
          text: node.label,
          style: TextStyle(
            color: isDark ? Colors.white70 : Colors.black87,
            fontSize: 11,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: 120);
      belowTp.paint(canvas,
          node.position + Offset(-belowTp.width / 2, node.radius + 4));
    }
  }

  Color _contrastColor(Color c) =>
      c.computeLuminance() > 0.5 ? Colors.black87 : Colors.white;

  String _truncate(String s, int maxLen) =>
      s.length <= maxLen ? s : '${s.substring(0, maxLen - 1)}…';

  @override
  bool shouldRepaint(covariant _GraphPainter old) => true;
}
