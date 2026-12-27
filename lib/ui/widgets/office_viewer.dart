import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/file_record.dart';
import '../../services/docx_reader.dart';
import '../../services/xlsx_reader.dart';
import 'file_actions.dart';
import 'office_ribbon.dart';

export '../excel/excel_grid.dart' show XlsxViewer;
export '../excel/excel_page.dart' show XlsxPreviewPage;


/// صفحهٔ تمام‌صفحهٔ Word، فقط‌خواندنی و مثل اکسل.
///
/// متن کامل سند را در یک صفحهٔ ساده نشان می‌دهد و دکمه‌های باز کردن در
/// برنامهٔ اصلی و جایگزینی نسخهٔ جدید را دارد.
class WordPreviewPage extends StatefulWidget {
  const WordPreviewPage({
    super.key,
    required this.record,
    this.highlight,
    this.startEditing = false,
  });

  final FileRecord record;
  final String? highlight;

  /// اگر درست باشد، سند مستقیم در حالت ویرایش باز می‌شود.
  final bool startEditing;

  @override
  State<WordPreviewPage> createState() => _WordPreviewPageState();
}

class _WordPreviewPageState extends State<WordPreviewPage> {
  late FileRecord _record = widget.record;
  List<Map<String, dynamic>>? _blocks;
  bool _editing = false;
  bool _saving = false;
  final Map<int, TextEditingController> _edits = {};
  final Map<int, Map<String, dynamic>> _styles = {};
  final Set<int> _deleted = {};
  final List<_NewParagraph> _newParagraphs = [];
  final List<_PendingInsert> _pendingInserts = [];
  int _nextNewId = 0;
  int? _activeIndex;
  int _tab = 0;
  double _zoom = 1.0;
  String _pageOrient = 'portrait';
  String _pageSize = 'A4';
  bool _pageDirty = false;

  bool get _canEdit => _record.ext == 'docx';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _disposeEdits();
    super.dispose();
  }

  void _disposeEdits() {
    for (final controller in _edits.values) {
      controller.dispose();
    }
    _edits.clear();
    for (final item in _newParagraphs) {
      item.controller.dispose();
    }
    _newParagraphs.clear();
    _pendingInserts.clear();
    _styles.clear();
    _deleted.clear();
    _activeIndex = null;
    _pageDirty = false;
  }

  /// خواندن بندها و جدول‌های سند از خود فایل.
  Future<void> _load() async {
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final blocks = await compute(
        parseDocxBlocks,
        <String, dynamic>{'bytes': bytes.toList()},
      );
      if (!mounted) return;
      setState(() => _blocks = blocks);
      if (widget.startEditing && !_editing) _startEditing();
    } catch (_) {
      if (!mounted) return;
      setState(() => _blocks = const []);
    }
  }

  Future<void> _openExternal() async {
    final file = await Services.store.absolute(_record.storedPath);
    if (await file.exists()) await OpenFilex.open(file.path);
  }

  Future<void> _replaceVersion() async {
    final picked = await FilePicker.pickFiles();
    if (picked.isEmpty) return;
    final pickedFile = picked.first;
    if (pickedFile.path == null) return;
    final updated = await Services.files.replaceContent(
      fileId: _record.id,
      sourcePath: pickedFile.path!,
      originalName: pickedFile.name,
    );
    if (!mounted) return;
    setState(() => _record = updated);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('نسخهٔ جدید جایگزین شد')),
    );
  }

  void _startEditing() {
    _disposeEdits();
    for (final block in _blocks ?? const <Map<String, dynamic>>[]) {
      if (block['type'] == 'p') {
        _edits[block['index'] as int] = TextEditingController(
          text: block['text'] as String,
        );
      } else if (block['type'] == 'table') {
        _startTableCellEdits(block);
      }
    }
    final paragraph = _firstParagraph(_blocks ?? const []);
    _activeIndex = paragraph == null ? null : paragraph['index'] as int;
    setState(() => _editing = true);
  }

  Map<String, dynamic>? _firstParagraph(List<Map<String, dynamic>> blocks) {
    for (final block in blocks) {
      if (block['type'] == 'p') return block;
    }
    return null;
  }

  Map<String, dynamic>? _activeParagraph(List<Map<String, dynamic>> blocks) {
    for (final block in blocks) {
      if (block['type'] == 'p' && block['index'] == _activeIndex) return block;
    }
    return _firstParagraph(blocks);
  }

  /// برای هر خانهٔ جدول یک ویرایشگر متن می‌سازد (روی بند اول خانه).
  void _startTableCellEdits(Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    final indexRows = ((block['indexes'] as List?) ?? const []);
    for (var r = 0; r < rows.length; r++) {
      if (r >= indexRows.length) continue;
      final indexRow = (indexRows[r] as List);
      for (var c = 0; c < rows[r].length; c++) {
        if (c >= indexRow.length) continue;
        final ids = (indexRow[c] as List).cast<int>();
        if (ids.isEmpty) continue;
        _edits[ids.first] = TextEditingController(
          text: c < rows[r].length ? rows[r][c] : '',
        );
      }
    }
  }

  Map<String, dynamic> _effectiveStyle(
    int index,
    Map<String, dynamic> block,
  ) {
    final saved = _styles[index];
    return <String, dynamic>{
      'level': saved?['level'] ?? (block['level'] as int? ?? 0),
      'bullet': saved?['bullet'] ?? (block['bullet'] as bool? ?? false),
      'align': saved?['align'] ?? (block['align'] as String? ?? 'start'),
      'bold': saved?['bold'] ?? (block['bold'] as bool? ?? false),
      'italic': saved?['italic'] ?? (block['italic'] as bool? ?? false),
      'underline':
          saved?['underline'] ?? (block['underline'] as bool? ?? false),
      'color': saved != null && saved.containsKey('color')
          ? saved['color']
          : block['color'],
      'size': saved != null && saved.containsKey('size')
          ? saved['size']
          : block['size'],
    };
  }

  void _updateStyle(
    int index,
    Map<String, dynamic> block, {
    int? level,
    bool? bullet,
    String? align,
    bool? bold,
    bool? italic,
    bool? underline,
    String? color,
    bool clearColor = false,
    num? size,
    bool clearSize = false,
  }) {
    final map = Map<String, dynamic>.from(_styles[index] ?? const {});
    if (level != null) map['level'] = level;
    if (bullet != null) map['bullet'] = bullet;
    if (align != null) map['align'] = align;
    if (bold != null) map['bold'] = bold;
    if (italic != null) map['italic'] = italic;
    if (underline != null) map['underline'] = underline;
    if (clearColor) {
      map['color'] = null;
    } else if (color != null) {
      map['color'] = color;
    }
    if (clearSize) {
      map['size'] = null;
    } else if (size != null) {
      map['size'] = size;
    }
    final original = <String, dynamic>{
      'level': block['level'] as int? ?? 0,
      'bullet': block['bullet'] as bool? ?? false,
      'align': block['align'] as String? ?? 'start',
      'bold': block['bold'] as bool? ?? false,
      'italic': block['italic'] as bool? ?? false,
      'underline': block['underline'] as bool? ?? false,
      'color': block['color'],
      'size': block['size'],
    };
    map.removeWhere((key, value) => original[key] == value);
    setState(() {
      if (map.isEmpty) {
        _styles.remove(index);
      } else {
        _styles[index] = map;
      }
    });
  }

  void _addNewParagraph(int after) {
    setState(() {
      _newParagraphs.add(_NewParagraph(after: after, id: _nextNewId++));
    });
  }

  void _removeNewParagraph(_NewParagraph item) {
    item.controller.dispose();
    setState(() => _newParagraphs.remove(item));
  }

  /// شمارهٔ آخرین بند سطح بالا؛ اگر سند با جدول تمام شود `-1`.
  int _lastParagraphIndex(List<Map<String, dynamic>> blocks) {
    if (blocks.isEmpty || blocks.last['type'] != 'p') return -1;
    return blocks.last['index'] as int;
  }

  TextAlign _textAlignOf(String align) {
    return switch (align) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'left' => TextAlign.left,
      'both' => TextAlign.justify,
      _ => TextAlign.start,
    };
  }

  void _cancelEditing() {
    _disposeEdits();
    setState(() => _editing = false);
  }

  Future<void> _saveEdits() async {
    final edits = <int, String>{};
    final styles = <int, Map<String, dynamic>>{};
    final deletes = <int>[];
    final inserts = <int, List<dynamic>>{};
    final append = <dynamic>[];
    final blocks = _blocks ?? const <Map<String, dynamic>>[];

    for (final block in blocks) {
      if (block['type'] == 'p') {
        final index = block['index'] as int;
        if (_deleted.contains(index)) {
          deletes.add(index);
          continue;
        }
        final controller = _edits[index];
        if (controller != null &&
            controller.text.trim() != (block['text'] as String).trim()) {
          edits[index] = controller.text.trim();
        }
        final style = _styles[index];
        if (style != null && style.isNotEmpty) styles[index] = style;
      } else if (block['type'] == 'table') {
        final rows =
            ((block['rows'] as List?) ?? const []).cast<List<String>>();
        final indexRows = ((block['indexes'] as List?) ?? const []);
        for (var r = 0; r < rows.length; r++) {
          if (r >= indexRows.length) continue;
          final indexRow = (indexRows[r] as List);
          for (var c = 0; c < rows[r].length; c++) {
            if (c >= indexRow.length) continue;
            final ids = (indexRow[c] as List).cast<int>();
            if (ids.isEmpty) continue;
            final controller = _edits[ids.first];
            if (controller == null) continue;
            if (controller.text.trim() != rows[r][c].trim()) {
              edits[ids.first] = controller.text.trim();
              for (final other in ids.skip(1)) {
                edits[other] = '';
              }
            }
          }
        }
      }
    }

    for (final item in _newParagraphs) {
      final text = item.controller.text.trim();
      if (text.isEmpty) continue;
      if (item.after < 0) {
        append.add(text);
      } else {
        inserts.putIfAbsent(item.after, () => <dynamic>[]).add(text);
      }
    }
    for (final item in _pendingInserts) {
      final Map<String, dynamic> value = item.type == 'table'
          ? <String, dynamic>{
              'type': 'table',
              'rows': item.rows,
              'columns': item.columns,
            }
          : <String, dynamic>{'type': 'break'};
      if (item.after < 0) {
        append.add(value);
      } else {
        inserts.putIfAbsent(item.after, () => <dynamic>[]).add(value);
      }
    }

    if (edits.isEmpty &&
        styles.isEmpty &&
        deletes.isEmpty &&
        inserts.isEmpty &&
        append.isEmpty &&
        !_pageDirty) {
      _cancelEditing();
      return;
    }
    setState(() => _saving = true);
    try {
      final file = await Services.store.absolute(_record.storedPath);
      final bytes = await file.readAsBytes();
      final patched = await compute(patchDocx, <String, dynamic>{
        'bytes': bytes.toList(),
        'edits': edits,
        'styles': styles,
        'deletes': deletes,
        'inserts': inserts,
        'append': append,
        'page': _pageDirty
            ? <String, dynamic>{'orient': _pageOrient, 'size': _pageSize}
            : null,
      });
      final temp = File(
        '${Directory.systemTemp.path}/myarchive_edit_'
        '${DateTime.now().microsecondsSinceEpoch}.${_record.ext}',
      );
      await temp.writeAsBytes(patched, flush: true);
      final updated = await Services.files.replaceContent(
        fileId: _record.id,
        sourcePath: temp.path,
        originalName: _record.originalName,
      );
      try {
        await temp.delete();
      } catch (_) {}
      if (!mounted) return;
      _disposeEdits();
      setState(() {
        _record = updated;
        _editing = false;
        _saving = false;
      });
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('تغییرات ذخیره شد')));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('ذخیره نشد')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _blocks;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: _editing ? OfficeStyle.word : null,
        foregroundColor: _editing ? Colors.white : null,
        title: Text(
          _record.originalName,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
        ),
        actions: [
          if (_canEdit && !_editing && !_saving)
            IconButton(
              tooltip: 'حالت ویرایش',
              onPressed: _startEditing,
              icon: const Icon(Icons.edit_outlined, size: 20),
            ),
          if (_editing && !_saving) ...[
            IconButton(
              tooltip: 'ذخیره',
              onPressed: _saveEdits,
              icon: const Icon(
                Icons.check_circle,
                size: 20,
                color: Colors.white,
              ),
            ),
            IconButton(
              tooltip: 'انصراف',
              onPressed: _cancelEditing,
              icon: const Icon(Icons.close, size: 20),
            ),
          ],
          if (_saving)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          if (!_editing) ...[
            IconButton(
              tooltip: 'جایگزینی با نسخهٔ جدید',
              onPressed: _replaceVersion,
              icon: const Icon(Icons.sync, size: 20),
            ),
            IconButton(
              tooltip: 'باز کردن در برنامهٔ اصلی',
              onPressed: _openExternal,
              icon: const Icon(Icons.open_in_new, size: 20),
            ),
          ],
          PopupMenuButton<String>(
            tooltip: 'گزینه‌های بیشتر',
            icon: const Icon(Icons.more_vert, size: 20),
            onSelected: (value) async {
              if (value == 'project') {
                await assignProjectToFile(context, _record);
              }
            },
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(
                value: 'project',
                child: Row(
                  children: [
                    Icon(Icons.drive_file_move_outline, size: 18),
                    SizedBox(width: 8),
                    Text('انتقال به پروژه…'),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(_zoom),
          ),
          child: _editing
              ? _buildEditor(context, blocks ?? const [])
              : _buildPaper(context, blocks),
        ),
      ),
    );
  }

  /// نمایش سند به شکل یک برگهٔ کاغذ: تیتر، بند، گلوله و جدول.
  Widget _buildPaper(
    BuildContext context,
    List<Map<String, dynamic>>? blocks,
  ) {
    if (blocks == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (blocks.isEmpty) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        child: WordTextView(
          record: _record,
          maxHeight: 100000,
          highlight: widget.highlight,
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 28),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(18, 20, 18, 24),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFEDEBE5)),
          boxShadow: AppTheme.cardShadow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final block in blocks)
              if (block['type'] == 'table')
                _tableView(context, block)
              else
                _paragraphView(context, block),
          ],
        ),
      ),
    );
  }

  Widget _buildEditor(
    BuildContext context,
    List<Map<String, dynamic>> blocks,
  ) {
    return Column(
      children: [
        _buildRibbon(blocks),
        Expanded(child: _buildEditorList(blocks)),
      ],
    );
  }

  /// نوار ابزار به سبک Microsoft Word با سربرگ‌های انگلیسی.
  Widget _buildRibbon(List<Map<String, dynamic>> blocks) {
    const tabs = ['HOME', 'INSERT', 'LAYOUT', 'REVIEW', 'VIEW'];
    return OfficeRibbon(
      accent: OfficeStyle.word,
      tabs: tabs,
      selected: _tab,
      onSelect: (i) => setState(() => _tab = i),
      groups: _ribbonTools(blocks),
    );
  }

  List<OfficeGroup> _ribbonTools(List<Map<String, dynamic>> blocks) {
    final block = _activeParagraph(blocks);
    switch (_tab) {
      case 0:
        return _homeTools(block);
      case 1:
        return _insertTools(block);
      case 2:
        return _layoutTools();
      case 3:
        return _reviewTools();
      default:
        return _viewTools();
    }
  }

  List<OfficeGroup> _homeTools(Map<String, dynamic>? block) {
    if (block == null) {
      return [
        OfficeGroup(
          caption: 'Paragraph',
          children: [
            OfficeBigButton(
              icon: Icons.add,
              label: 'New Paragraph',
              accent: OfficeStyle.word,
              onPressed: () => _addNewParagraph(-1),
            ),
          ],
        ),
      ];
    }
    final index = block['index'] as int;
    final style = _effectiveStyle(index, block);
    final level = style['level'] as int;
    final bullet = style['bullet'] as bool;
    final align = style['align'] as String;
    const colors = <String>[
      '1E2B24',
      'C0392B',
      'D4A017',
      '1F7A4D',
      '217346',
      '2F6FCC',
      '7030A0',
      '7F8C8D',
    ];
    const sizes = <int>[10, 11, 12, 13, 14, 16, 18, 22, 26];
    final currentSize =
        style['size'] is num ? (style['size'] as num).round() : null;
    final alignIcon = switch (align) {
      'center' => Icons.format_align_center,
      'left' => Icons.format_align_left,
      'both' => Icons.format_align_justify,
      _ => Icons.format_align_right,
    };
    return [
      OfficeGroup(
        caption: 'Font',
        children: [
          OfficeLetterButton(
            letter: 'B',
            tooltip: 'Bold',
            accent: OfficeStyle.word,
            active: style['bold'] == true,
            onPressed: () =>
                _updateStyle(index, block, bold: style['bold'] != true),
          ),
          OfficeLetterButton(
            letter: 'I',
            tooltip: 'Italic',
            accent: OfficeStyle.word,
            italic: true,
            active: style['italic'] == true,
            onPressed: () =>
                _updateStyle(index, block, italic: style['italic'] != true),
          ),
          OfficeLetterButton(
            letter: 'U',
            tooltip: 'Underline',
            accent: OfficeStyle.word,
            underline: true,
            active: style['underline'] == true,
            onPressed: () => _updateStyle(index, block,
                underline: style['underline'] != true),
          ),
          OfficeMenuButton<String>(
            tooltip: 'Text Color',
            face: OfficeButtonFace(
              label: 'Text Color',
              hasMenu: true,
              active: style['color'] != null,
              accent: OfficeStyle.word,
              leading: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'A',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1,
                      color: OfficeStyle.ink,
                    ),
                  ),
                  Container(
                    width: 16,
                    height: 3,
                    color: _hexColor(style['color']) ?? OfficeStyle.ink,
                  ),
                ],
              ),
            ),
            onSelected: (value) {
              if (value.isEmpty) {
                _updateStyle(index, block, clearColor: true);
              } else {
                _updateStyle(index, block, color: value);
              }
            },
            itemBuilder: (menuContext) => [
              const PopupMenuItem<String>(value: '', child: Text('Default')),
              for (final hex in colors)
                PopupMenuItem<String>(
                  value: hex,
                  child: Row(
                    children: [
                      Container(
                        width: 18,
                        height: 18,
                        decoration: BoxDecoration(
                          color: _hexColor(hex),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(_colorName(hex)),
                    ],
                  ),
                ),
            ],
          ),
          OfficeMenuButton<int>(
            tooltip: 'Font Size',
            face: OfficeButtonFace(
              label: 'Font Size',
              hasMenu: true,
              active: currentSize != null,
              accent: OfficeStyle.word,
              leading: Text(
                currentSize == null ? '11' : '$currentSize',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1,
                  color: OfficeStyle.ink,
                ),
              ),
            ),
            onSelected: (value) {
              if (value == 0) {
                _updateStyle(index, block, clearSize: true);
              } else {
                _updateStyle(index, block, size: value);
              }
            },
            itemBuilder: (menuContext) => [
              const PopupMenuItem<int>(value: 0, child: Text('Default')),
              for (final size in sizes)
                PopupMenuItem<int>(value: size, child: Text('$size')),
            ],
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Styles',
        children: [
          for (final item in const [
            (0, 'Normal'),
            (1, 'Heading 1'),
            (2, 'Heading 2'),
            (3, 'Heading 3'),
          ])
            OfficeBigButton(
              label: item.$2,
              accent: OfficeStyle.word,
              active: level == item.$1,
              leading: Text(
                'Aa',
                style: TextStyle(
                  fontSize: item.$1 == 0 ? 14 : 16,
                  fontWeight: item.$1 == 0 ? FontWeight.w400 : FontWeight.w800,
                  height: 1,
                  color: level == item.$1 ? OfficeStyle.word : OfficeStyle.ink,
                ),
              ),
              onPressed: () => _updateStyle(index, block, level: item.$1),
            ),
        ],
      ),
      OfficeGroup(
        caption: 'Paragraph',
        children: [
          OfficeBigButton(
            icon: Icons.format_list_bulleted,
            label: 'Bullets',
            accent: OfficeStyle.word,
            active: bullet,
            onPressed: () => _updateStyle(index, block, bullet: !bullet),
          ),
          OfficeMenuButton<String>(
            tooltip: 'Alignment',
            face: OfficeButtonFace(
              label: 'Alignment',
              icon: alignIcon,
              hasMenu: true,
              active: align != 'start',
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => _updateStyle(index, block, align: value),
            itemBuilder: (menuContext) => [
              for (final item in const [
                ('start', 'Default', Icons.format_align_right),
                ('right', 'Align Right', Icons.format_align_right),
                ('center', 'Center', Icons.format_align_center),
                ('left', 'Align Left', Icons.format_align_left),
                ('both', 'Justify', Icons.format_align_justify),
              ])
                PopupMenuItem<String>(
                  value: item.$1,
                  child: Row(
                    children: [
                      Icon(item.$3, size: 17),
                      const SizedBox(width: 8),
                      Text(item.$2),
                    ],
                  ),
                ),
            ],
          ),
          OfficeBigButton(
            icon: Icons.add,
            label: 'New Paragraph',
            accent: OfficeStyle.word,
            onPressed: () => _addNewParagraph(index),
          ),
          OfficeBigButton(
            icon: Icons.delete_outline,
            label: 'Delete',
            accent: OfficeStyle.word,
            onPressed: () => setState(() => _deleted.add(index)),
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Editing',
        children: [
          OfficeBigButton(
            icon: Icons.find_replace,
            label: 'Replace',
            accent: OfficeStyle.word,
            onPressed: _openReplaceDialog,
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _insertTools(Map<String, dynamic>? block) {
    final after = block == null ? -1 : block['index'] as int;
    return [
      OfficeGroup(
        caption: 'Table',
        children: [
          OfficeBigButton(
            icon: Icons.table_chart_outlined,
            label: 'Table',
            accent: OfficeStyle.word,
            onPressed: () => _addTableDialog(after),
          ),
        ],
      ),
      OfficeGroup(
        caption: 'Pages',
        children: [
          OfficeBigButton(
            icon: Icons.insert_page_break,
            label: 'Page Break',
            accent: OfficeStyle.word,
            onPressed: () => setState(() {
              _pendingInserts.add(
                _PendingInsert(after: after, id: _nextNewId++, type: 'break'),
              );
            }),
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _layoutTools() {
    return [
      OfficeGroup(
        caption: 'Page Setup',
        children: [
          OfficeMenuButton<String>(
            tooltip: 'Orientation',
            face: OfficeButtonFace(
              label: 'Orientation',
              icon: _pageOrient == 'portrait'
                  ? Icons.stay_current_portrait
                  : Icons.stay_current_landscape,
              hasMenu: true,
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => setState(() {
              _pageOrient = value;
              _pageDirty = true;
            }),
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(value: 'portrait', child: Text('Portrait')),
              PopupMenuItem<String>(
                value: 'landscape',
                child: Text('Landscape'),
              ),
            ],
          ),
          OfficeMenuButton<String>(
            tooltip: 'Size',
            face: const OfficeButtonFace(
              label: 'Size',
              icon: Icons.crop_portrait,
              hasMenu: true,
              accent: OfficeStyle.word,
            ),
            onSelected: (value) => setState(() {
              _pageSize = value;
              _pageDirty = true;
            }),
            itemBuilder: (menuContext) => const [
              PopupMenuItem<String>(value: 'A4', child: Text('A4')),
              PopupMenuItem<String>(value: 'A5', child: Text('A5')),
              PopupMenuItem<String>(value: 'Letter', child: Text('Letter')),
            ],
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _reviewTools() {
    return [
      OfficeGroup(
        caption: 'Proofing',
        children: [
          OfficeBigButton(
            icon: Icons.text_fields,
            label: 'Word Count',
            accent: OfficeStyle.word,
            onPressed: _showWordCount,
          ),
        ],
      ),
    ];
  }

  List<OfficeGroup> _viewTools() {
    return [
      OfficeGroup(
        caption: 'Zoom',
        children: [
          OfficeBigButton(
            icon: Icons.zoom_out,
            label: 'Zoom Out',
            accent: OfficeStyle.word,
            onPressed: _zoom <= 0.7
                ? null
                : () => setState(
                    () => _zoom = (_zoom - 0.1).clamp(0.7, 1.6).toDouble(),
                  ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2),
            child: Text(
              '${(_zoom * 100).round()}%',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: OfficeStyle.ink,
              ),
            ),
          ),
          OfficeBigButton(
            icon: Icons.zoom_in,
            label: 'Zoom In',
            accent: OfficeStyle.word,
            onPressed: _zoom >= 1.6
                ? null
                : () => setState(
                    () => _zoom = (_zoom + 0.1).clamp(0.7, 1.6).toDouble(),
                  ),
          ),
        ],
      ),
    ];
  }

  Widget _buildEditorList(List<Map<String, dynamic>> blocks) {
    final children = <Widget>[const SizedBox(height: 8)];
    for (final block in blocks) {
      if (block['type'] == 'table') {
        children.add(_editableTableView(block));
        continue;
      }
      final index = block['index'] as int;
      if (!_deleted.contains(index)) {
        children.add(_editableParagraph(block, index));
      }
      for (final item in _newParagraphs.where((item) => item.after == index)) {
        children.add(_newParagraphEditor(item));
      }
      for (final item in _pendingInserts.where((item) => item.after == index)) {
        children.add(_pendingInsertCard(item));
      }
    }
    for (final item in _newParagraphs.where((item) => item.after < 0)) {
      children.add(_newParagraphEditor(item));
    }
    for (final item in _pendingInserts.where((item) => item.after < 0)) {
      children.add(_pendingInsertCard(item));
    }
    final lastIndex = _lastParagraphIndex(blocks);
    children.add(
      Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 12),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            onPressed: () => _addNewParagraph(lastIndex),
            icon: const Icon(Icons.add, size: 17),
            label: const Text(
              'افزودن بند در پایان',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ),
      ),
    );
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 28),
      children: children,
    );
  }

  Widget _pendingInsertCard(_PendingInsert item) {
    final label = item.type == 'table'
        ? 'جدول تازه ${DualDate.persianDigits('${item.rows}×${item.columns}')}'
        : 'شکست صفحه';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFDFBF4),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE6D3A8)),
      ),
      child: Row(
        children: [
          Icon(
            item.type == 'table'
                ? Icons.table_chart_outlined
                : Icons.horizontal_rule,
            size: 16,
            color: AppTheme.gold,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Color(0xFF4A3714),
              ),
            ),
          ),
          _toolButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف',
            onPressed: () => setState(() => _pendingInserts.remove(item)),
          ),
        ],
      ),
    );
  }

  Future<void> _addTableDialog(int after) async {
    final rowsController = TextEditingController(text: '3');
    final columnsController = TextEditingController(text: '3');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('جدول تازه'),
        content: Row(
          children: [
            Expanded(
              child: TextField(
                controller: rowsController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'ردیف'),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: columnsController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'ستون'),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('افزودن'),
          ),
        ],
      ),
    );
    final rows =
        int.tryParse(DualDate.persianDigits(rowsController.text.trim())) ?? 0;
    final columns =
        int.tryParse(DualDate.persianDigits(columnsController.text.trim())) ??
            0;
    rowsController.dispose();
    columnsController.dispose();
    if (confirmed != true) return;
    if (rows < 1 || columns < 1) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعداد ردیف و ستون را درست وارد کنید')),
      );
      return;
    }
    setState(() {
      _pendingInserts.add(
        _PendingInsert(
          after: after,
          id: _nextNewId++,
          type: 'table',
          rows: rows.clamp(1, 50),
          columns: columns.clamp(1, 20),
        ),
      );
    });
  }

  Future<void> _openReplaceDialog() async {
    final findController = TextEditingController();
    final replaceController = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('جستجو و جایگزینی'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: findController,
              decoration: const InputDecoration(labelText: 'پیدا کردن'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: replaceController,
              decoration: const InputDecoration(labelText: 'جایگزین با'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('جایگزینی همه'),
          ),
        ],
      ),
    );
    final find = findController.text;
    final replace = replaceController.text;
    findController.dispose();
    replaceController.dispose();
    if (confirmed != true || find.isEmpty) return;
    var count = 0;
    for (final controller in _edits.values) {
      count += find.allMatches(controller.text).length;
      controller.text = controller.text.replaceAll(find, replace);
    }
    for (final item in _newParagraphs) {
      count += find.allMatches(item.controller.text).length;
      item.controller.text = item.controller.text.replaceAll(find, replace);
    }
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          count == 0
              ? 'متنی پیدا نشد'
              : '${DualDate.persianDigits('$count')} مورد جایگزین شد',
        ),
      ),
    );
  }

  void _showWordCount() {
    var count = 0;
    void add(String text) {
      count += text
          .trim()
          .split(RegExp(r'\s+'))
          .where((word) => word.isNotEmpty)
          .length;
    }

    for (final controller in _edits.values) {
      add(controller.text);
    }
    for (final item in _newParagraphs) {
      add(item.controller.text);
    }
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تعداد کلمات'),
        content: Text('${DualDate.persianDigits('$count')} کلمه'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('باشه'),
          ),
        ],
      ),
    );
  }

  Widget _editableParagraph(Map<String, dynamic> block, int index) {
    final controller = _edits[index];
    if (controller == null) return const SizedBox.shrink();
    final style = _effectiveStyle(index, block);
    final level = style['level'] as int;
    final align = style['align'] as String;
    final active = _activeIndex == index;
    final baseStyle = _paragraphStyle(<String, dynamic>{'level': level});
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
      decoration: BoxDecoration(
        color: active ? const Color(0xFFFDFBF4) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active ? const Color(0xFFD9B96A) : const Color(0xFFE3E8E5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller,
            minLines: 1,
            maxLines: null,
            textInputAction: TextInputAction.newline,
            textAlign: _textAlignOf(align),
            onTap: () {
              if (_activeIndex != index) setState(() => _activeIndex = index);
            },
            style: baseStyle.copyWith(
              fontWeight: style['bold'] == true
                  ? FontWeight.w800
                  : baseStyle.fontWeight,
              fontStyle:
                  style['italic'] == true ? FontStyle.italic : FontStyle.normal,
              decoration: style['underline'] == true
                  ? TextDecoration.underline
                  : TextDecoration.none,
              color: _hexColor(style['color']) ?? baseStyle.color,
              fontSize: style['size'] is num && (style['size'] as num) > 0
                  ? (style['size'] as num).toDouble()
                  : baseStyle.fontSize,
            ),
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: const Color(0xFFFAFBF9),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10,
              ),
              border: border,
              enabledBorder: border,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (active)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 6),
                  child: Text(
                    'بند انتخاب‌شده',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.gold,
                    ),
                  ),
                ),
              const Spacer(),
              _toolButton(
                icon: Icons.add,
                tooltip: 'افزودن بند زیرین',
                onPressed: () => _addNewParagraph(index),
              ),
              const SizedBox(width: 4),
              _toolButton(
                icon: Icons.delete_outline,
                tooltip: 'حذف بند',
                onPressed: () => setState(() => _deleted.add(index)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _toolButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool active = false,
  }) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(9),
          child: Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? AppTheme.goldSoft : const Color(0xFFF3F6F4),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(
              icon,
              size: 17,
              color: active ? AppTheme.gold : const Color(0xFF44544B),
            ),
          ),
        ),
      ),
    );
  }

  Widget _newParagraphEditor(_NewParagraph item) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(10),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: const Color(0xFFFDFBF4),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE6D3A8)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: TextField(
              controller: item.controller,
              autofocus: true,
              minLines: 1,
              maxLines: null,
              textInputAction: TextInputAction.newline,
              style: const TextStyle(fontSize: 13.5, height: 1.8),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'متن بند تازه',
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: border,
                enabledBorder: border,
              ),
            ),
          ),
          const SizedBox(width: 6),
          _toolButton(
            icon: Icons.delete_outline,
            tooltip: 'حذف بند تازه',
            onPressed: () => _removeNewParagraph(item),
          ),
        ],
      ),
    );
  }

  Widget _editableTableView(Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    final indexRows = ((block['indexes'] as List?) ?? const []);
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const FixedColumnWidth(170),
          border: TableBorder.all(color: const Color(0xFFD8DEE3)),
          children: [
            for (var r = 0; r < rows.length; r++)
              TableRow(
                decoration: BoxDecoration(
                  color: r == 0 ? const Color(0xFFE6F2EC) : Colors.white,
                ),
                children: [
                  for (var c = 0; c < columns; c++)
                    Padding(
                      padding: const EdgeInsets.all(4),
                      child: _editableCell(rows, indexRows, r, c),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _editableCell(
    List<List<String>> rows,
    List<dynamic> indexRows,
    int r,
    int c,
  ) {
    final text = c < rows[r].length ? rows[r][c] : '';
    final ids = r < indexRows.length && c < (indexRows[r] as List).length
        ? ((indexRows[r] as List)[c] as List).cast<int>()
        : const <int>[];
    final controller = ids.isEmpty ? null : _edits[ids.first];
    if (controller == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: Text(text, style: const TextStyle(fontSize: 12.5)),
      );
    }
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: const BorderSide(color: Color(0xFFE3E8E5)),
    );
    return TextField(
      controller: controller,
      minLines: 1,
      maxLines: null,
      textInputAction: TextInputAction.newline,
      style: TextStyle(
        fontSize: 12.5,
        height: 1.6,
        fontWeight: r == 0 ? FontWeight.w700 : FontWeight.w400,
        color: r == 0 ? AppTheme.primary : AppTheme.ink,
      ),
      decoration: InputDecoration(
        isDense: true,
        filled: true,
        fillColor: Colors.white,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 8,
          vertical: 8,
        ),
        border: border,
        enabledBorder: border,
      ),
    );
  }

  TextStyle _paragraphStyle(Map<String, dynamic> block) {
    final level = (block['level'] as int?) ?? 0;
    switch (level) {
      case 1:
        return const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w800,
          height: 1.5,
          color: AppTheme.primary,
        );
      case 2:
        return const TextStyle(
          fontSize: 16.5,
          fontWeight: FontWeight.w800,
          height: 1.5,
          color: AppTheme.ink,
        );
      case 3:
        return const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          height: 1.6,
          color: AppTheme.ink,
        );
      default:
        return const TextStyle(
            fontSize: 13.5, height: 1.95, color: AppTheme.ink);
    }
  }

  TextAlign _paragraphAlign(Map<String, dynamic> block) {
    return switch (block['align']) {
      'center' => TextAlign.center,
      'right' => TextAlign.right,
      'left' => TextAlign.left,
      'both' => TextAlign.justify,
      _ => TextAlign.start,
    };
  }

  Widget _paragraphView(BuildContext context, Map<String, dynamic> block) {
    final text = block['text'] as String? ?? '';
    final level = (block['level'] as int?) ?? 0;
    final bullet = (block['bullet'] as bool?) ?? false;
    final style = _paragraphStyle(block);
    final align = _paragraphAlign(block);

    final content = widget.highlight == null || widget.highlight!.trim().isEmpty
        ? Text(text, textAlign: align, style: style)
        : Text.rich(
            highlightedTextSpan(
              text: text,
              query: widget.highlight,
              style: style,
            ),
          );

    if (bullet) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 7, left: 8),
              child: Text(
                '•',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.gold,
                  height: 1,
                ),
              ),
            ),
            Expanded(child: content),
          ],
        ),
      );
    }

    final top = level == 1
        ? 10.0
        : level == 2
            ? 8.0
            : level == 3
                ? 6.0
                : 2.0;
    final bottom = level == 1
        ? 4.0
        : level == 2
            ? 3.0
            : level == 3
                ? 2.0
                : 4.0;
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: content,
    );
  }

  Widget _tableView(BuildContext context, Map<String, dynamic> block) {
    final rows = ((block['rows'] as List?) ?? const []).cast<List<String>>();
    if (rows.isEmpty) return const SizedBox.shrink();
    final columns = rows.fold<int>(
      0,
      (max, row) => row.length > max ? row.length : max,
    );
    if (columns == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: const Color(0xFFD8DEE3)),
          children: [
            for (var r = 0; r < rows.length; r++)
              TableRow(
                decoration: BoxDecoration(
                  color: r == 0 ? const Color(0xFFE6F2EC) : Colors.white,
                ),
                children: [
                  for (var c = 0; c < columns; c++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 220),
                        child: Text(
                          c < rows[r].length ? rows[r][c] : '',
                          style: TextStyle(
                            fontSize: 12.5,
                            height: 1.6,
                            fontWeight:
                                r == 0 ? FontWeight.w700 : FontWeight.w400,
                            color: r == 0 ? AppTheme.primary : AppTheme.ink,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// نمایش سادهٔ متن سند Word (پاراگراف‌به‌پاراگراف) از متن استخراج‌شده.
class WordTextView extends StatelessWidget {
  const WordTextView({
    super.key,
    required this.record,
    this.maxHeight = 280,
    this.highlight,
  });

  final FileRecord record;
  final double maxHeight;
  final String? highlight;

  @override
  Widget build(BuildContext context) {
    final text = record.extractedText.trim();
    if (text.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 22),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFEDEBE5)),
        ),
        child: Text(
          'متن این سند استخراج نشد. برای مشاهده، در Word باز کنید.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      );
    }

    final paragraphs = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .take(120)
        .toList();

    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDEBE5)),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final paragraph in paragraphs)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text.rich(
                  highlightedTextSpan(
                    text: paragraph,
                    query: highlight,
                    style: const TextStyle(fontSize: 12.5, height: 1.9),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// یک درج تازه (جدول یا شکست صفحه) در ویرایشگر Word.
class _PendingInsert {
  _PendingInsert({
    required this.after,
    required this.id,
    this.type = 'table',
    this.rows = 2,
    this.columns = 2,
  });

  final int after;
  final int id;
  final String type;
  final int rows;
  final int columns;
}

Color? _hexColor(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(value)) {
    return null;
  }
  return Color(int.parse('FF$value', radix: 16));
}

String _colorName(String hex) {
  return switch (hex) {
    '1E2B24' => 'مشکی',
    'C0392B' => 'قرمز',
    'D4A017' => 'طلایی',
    '1F7A4D' => 'سبز',
    '217346' => 'سبز اکسل',
    '2F6FCC' => 'آبی',
    '7030A0' => 'بنفش',
    _ => 'خاکستری',
  };
}

/// یک بند تازه در ویرایشگر Word (پیش از ذخیره).
class _NewParagraph {
  _NewParagraph({required this.after, required this.id});

  /// شمارهٔ بندی که بند تازه بعدش می‌آید؛ `-1` یعنی پایان سند.
  final int after;
  final int id;
  final TextEditingController controller = TextEditingController();
}

/// خواندن مستقیم یک فایل اکسل از مسیر (برای استفادهٔ آینده در ویرایشگر).
Future<List<List<String>>> readSheetRows(
  String absolutePath, {
  int maxRows = 100,
}) async {
  final bytes = await File(absolutePath).readAsBytes();
  final parsed = await compute(parseXlsxTables, <String, dynamic>{
    'bytes': bytes.toList(),
    'maxRows': maxRows,
    'maxColumns': 25,
  });
  if (parsed.isEmpty) return const [];
  return (parsed.first['rows'] as List).cast<List<String>>();
}
