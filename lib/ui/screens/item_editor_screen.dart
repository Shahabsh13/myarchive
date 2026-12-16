import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' hide Block;
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/dates.dart';
import '../../core/repeat.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/block.dart';
import '../../data/models/item.dart';
import '../../data/models/task.dart';
import '../widgets/blocks/block_views.dart';
import '../widgets/blocks/quill_blocks.dart';
import '../widgets/common.dart';

Future<void> openItemEditor(
  BuildContext context,
  Item item, {
  String? focusBlockId,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) =>
          ItemEditorScreen(item: item, focusBlockId: focusBlockId),
    ),
  );
}

/// ویرایشگر سند: یک متن پیوسته با چیپ مدیای درون‌خطی (ویس، فایل، لینک،
/// شیت و طرح) و خط‌های چک‌لیست.
class ItemEditorScreen extends StatefulWidget {
  const ItemEditorScreen({super.key, required this.item, this.focusBlockId});

  final Item item;

  /// اگر سند از یک تسک باز شده باشد، همان بلوک نشان داده و برجسته می‌شود.
  final String? focusBlockId;

  @override
  State<ItemEditorScreen> createState() => _ItemEditorScreenState();
}

class _ItemEditorScreenState extends State<ItemEditorScreen> {
  late final TextEditingController _title =
      TextEditingController(text: widget.item.title);
  late Item _item = widget.item;

  QuillController? _quill;
  final FocusNode _editorFocus = FocusNode();
  final ScrollController _scroll = ScrollController();
  StreamSubscription<DocChange>? _docSub;

  /// آخرین بلوک‌های ذخیره‌شده؛ برای نگه داشتن شناسه‌ها هنگام ذخیرهٔ بعدی.
  List<Block> _oldBlocks = <Block>[];
  Map<String, Task> _tasks = <String, Task>{};

  bool _loading = true;
  bool _saving = false;
  bool _pinned = false;

  /// ذخیرهٔ خودکار بعد از توقف تایپ.
  Timer? _saveTimer;
  bool _saveQueued = false;

  @override
  void initState() {
    super.initState();
    _pinned = widget.item.isPinned;
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _docSub?.cancel();
    _title.dispose();
    _quill?.dispose();
    _editorFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final blocks = await Services.items.blocksOf(_item.id);
    final tasks = await Services.tasks.byItem(_item.id);
    if (!mounted) return;
    final taskMap = <String, Task>{};
    for (final task in tasks) {
      if (task.blockId != null) taskMap[task.blockId!] = task;
    }
    final doc = documentFromBlocks(blocks, tasks: taskMap);
    final controller = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _docSub = controller.changes.listen((_) => _scheduleSave());
    setState(() {
      _oldBlocks = blocks;
      _tasks = taskMap;
      _quill = controller;
      _loading = false;
    });
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _save);
  }

  Future<void> _save() async {
    final quill = _quill;
    if (_loading || quill == null) return;
    if (_saving) {
      _saveQueued = true;
      return;
    }
    _saveTimer?.cancel();
    setState(() => _saving = true);

    final blocks = blocksFromDocument(
      quill.document,
      itemId: _item.id,
      old: _oldBlocks,
    );
    final saved = await Services.items.save(
      item: _item.copyWith(title: _title.text.trim()),
      blocks: blocks,
    );

    var savedBlocks = await Services.items.blocksOf(_item.id);
    var tasks = await Services.tasks.byItem(_item.id);

    // تیک خط‌های چک‌لیست با تسک‌های دیتابیس هم‌گام شود.
    final states = taskLineStates(quill.document);
    final taskBlocks = savedBlocks
        .where((b) => b.kind == BlockKind.task)
        .toList();
    var toggled = false;
    for (var i = 0; i < taskBlocks.length && i < states.length; i++) {
      final taskId = taskBlocks[i].data['taskId'] as String?;
      if (taskId == null) continue;
      Task? task;
      for (final t in tasks) {
        if (t.id == taskId) {
          task = t;
          break;
        }
      }
      if (task == null || task.done == states[i]) continue;
      await Services.tasks.toggle(task.id);
      toggled = true;
    }
    if (toggled) {
      savedBlocks = await Services.items.blocksOf(_item.id);
      tasks = await Services.tasks.byItem(_item.id);
    }

    final taskMap = <String, Task>{};
    for (final task in tasks) {
      if (task.blockId != null) taskMap[task.blockId!] = task;
    }

    if (!mounted) return;
    setState(() {
      _item = saved;
      _oldBlocks = savedBlocks;
      _tasks = taskMap;
      _saving = false;
    });

    for (final task in tasks) {
      if (task.remindAt != null && !task.done) {
        await Services.notifications.scheduleTask(task);
      }
    }

    if (_saveQueued) {
      _saveQueued = false;
      await _save();
    }
  }

  Future<void> _close() async {
    _saveTimer?.cancel();
    await _save();
    if (mounted) Navigator.of(context).pop();
  }

  // ---------------------------------------------------------------------------
  // درج در متن

  /// جای مکان‌نما؛ اگر انتخاب باز باشد انتهای انتخاب.
  int get _cursorIndex {
    final quill = _quill!;
    final docLen = quill.document.length;
    final selection = quill.selection;
    if (selection.isValid) {
      return selection.end.clamp(0, docLen - 1);
    }
    return docLen - 1;
  }

  void _insertNewLine() {
    final quill = _quill!;
    final index = _cursorIndex;
    quill.replaceText(
      index,
      0,
      '\n',
      TextSelection.collapsed(offset: index + 1),
    );
    _editorFocus.requestFocus();
    _scheduleSave();
  }

  void _insertTask() {
    final quill = _quill!;
    final index = _cursorIndex;
    quill.replaceText(
      index,
      0,
      '\n',
      TextSelection.collapsed(offset: index + 1),
    );
    quill.formatSelection(Attribute.unchecked);
    _editorFocus.requestFocus();
    _scheduleSave();
  }

  /// مدیا را در جای مکان‌نما، وسط متن می‌گذارد.
  void _insertMedia(Block media) {
    final quill = _quill!;
    final index = _cursorIndex;
    quill.replaceText(
      index,
      0,
      encodeMediaBlock(media),
      TextSelection.collapsed(offset: index + 1),
    );
    _scheduleSave();
  }

  Block _newBlock(BlockKind kind, {Map<String, dynamic> data = const {}}) {
    final now = DateTime.now();
    return Block(
      id: newId(),
      itemId: _item.id,
      kind: kind,
      position: 0,
      data: data,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> _addMedia(BlockKind kind) async {
    final Block block;
    if (kind == BlockKind.sheet) {
      block = _newBlock(
        kind,
        data: {
          'rows': [
            ['', '', ''],
            ['', '', ''],
            ['', '', ''],
          ],
          'selectedColumn': 0,
        },
      );
    } else if (kind == BlockKind.sketch) {
      block = _newBlock(kind, data: {'strokes': <List<double>>[]});
    } else {
      block = _newBlock(kind);
    }
    _insertMedia(block);
    await _save();
  }

  Future<void> _addFileBlock() async {
    final result = await FilePicker.pickFiles();
    if (result.isEmpty) return;
    final file = result.first;
    if (file.path == null) return;

    final added = await Services.files.addFile(
      sourcePath: file.path!,
      originalName: file.name,
      itemId: _item.id,
    );
    final record = added.file;
    if (!mounted) return;
    _insertMedia(
      _newBlock(
        BlockKind.file,
        data: {
          'fileId': record.id,
          'name': record.originalName,
          'ext': record.ext,
          'size': record.size,
        },
      ),
    );
    await _save();
  }

  /// یک نشانی اینترنتی را به‌عنوان چیپ لینک درج می‌کند.
  Future<void> _addLinkBlock() async {
    final controller = TextEditingController();
    final input = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('افزودن لینک'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(hintText: 'https://example.com'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('افزودن'),
          ),
        ],
      ),
    );
    final raw = (input ?? '').trim();
    if (raw.isEmpty) return;

    final withScheme = raw.startsWith('http://') || raw.startsWith('https://')
        ? raw
        : 'https://$raw';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('نشانی معتبر نیست')),
        );
      }
      return;
    }

    _insertMedia(
      _newBlock(
        BlockKind.link,
        data: {'url': uri.toString(), 'title': uri.host},
      ).copyWith(text: uri.toString()),
    );
    await _save();
  }

  Future<void> _addVoiceBlock() async {
    final result = await showSoftSheet<
      ({String path, int durationMs, List<double> levels})
    >(context, (_) => const _VoiceRecordSheet(), rounded: false);
    if (result == null) return;
    _insertMedia(
      _newBlock(
        BlockKind.voice,
        data: {
          'path': result.path,
          'durationMs': result.durationMs,
          'levels': result.levels,
        },
      ),
    );
    await _save();
  }

  // ---------------------------------------------------------------------------
  // ویرایش و حذف چیپ‌ها

  /// جایگاه embed با شناسهٔ بلوک در سند.
  int? _embedIndex(String blockId) {
    final quill = _quill;
    if (quill == null) return null;
    var index = 0;
    for (final op in quill.document.toDelta().toList()) {
      final data = op.data;
      if (data is String) {
        index += data.length;
        continue;
      }
      Embeddable? embed;
      if (data is Embeddable) {
        embed = data;
      } else if (data is Map) {
        embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
      }
      if (embed != null && embed.type == kMediaEmbedType) {
        final block = decodeMediaEmbed(embed.data, itemId: _item.id);
        if (block != null && block.id == blockId) return index;
      }
      index += 1;
    }
    return null;
  }

  Block? _mediaBlock(String blockId) {
    final quill = _quill;
    if (quill == null) return null;
    for (final op in quill.document.toDelta().toList()) {
      final data = op.data;
      Embeddable? embed;
      if (data is Embeddable) {
        embed = data;
      } else if (data is Map) {
        embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
      }
      if (embed == null || embed.type != kMediaEmbedType) continue;
      final block = decodeMediaEmbed(embed.data, itemId: _item.id);
      if (block != null && block.id == blockId) return block;
    }
    return null;
  }

  void _updateMediaData(String blockId, Map<String, dynamic> data) {
    final quill = _quill;
    final index = _embedIndex(blockId);
    final block = _mediaBlock(blockId);
    if (quill == null || index == null || block == null) return;
    final updated = block.copyWith(data: data);
    quill.replaceText(index, 1, encodeMediaBlock(updated), null);
    _scheduleSave();
  }

  void _deleteMedia(String blockId) {
    final quill = _quill;
    final index = _embedIndex(blockId);
    if (quill == null || index == null) return;
    quill.replaceText(index, 1, '', null);
    _scheduleSave();
  }

  /// منوی کوتاه هر چیپ: حذف.
  Future<void> _showMediaMenu(String blockId) async {
    await showSoftSheet<void>(
      context,
      (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('حذف'),
              onTap: () {
                Navigator.pop(sheetContext);
                _deleteMedia(blockId);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // یادآور تسک

  /// شمارهٔ خط تسک در زیر مکان‌نما؛ اگر روی خط تسک نباشد null.
  int? _taskOrdinalAtCursor() {
    final quill = _quill;
    if (quill == null) return null;
    final offset = _cursorIndex;
    var newlinesBefore = 0;
    var pos = 0;
    for (final op in quill.document.toDelta().toList()) {
      final data = op.data;
      if (data is String) {
        for (var i = 0; i < data.length; i++) {
          if (pos + i >= offset) break;
          if (data[i] == '\n') newlinesBefore++;
        }
        pos += data.length;
      } else {
        pos += 1;
      }
    }
    final cursorLine = newlinesBefore;
    var line = 0;
    var ordinal = 0;
    for (final op in quill.document.toDelta().toList()) {
      final data = op.data;
      if (data is! String) continue;
      final list = op.attributes?['list'];
      final isTask = list == 'unchecked' || list == 'checked';
      for (var i = 0; i < data.length; i++) {
        if (data[i] != '\n') continue;
        if (isTask) {
          if (line == cursorLine) return ordinal;
          ordinal++;
        }
        line++;
      }
    }
    return null;
  }

  Future<void> _pickReminderForCurrentTask() async {
    if (_taskOrdinalAtCursor() == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('مکان‌نما را روی یک خط تسک بگذار')),
      );
      return;
    }
    // اول ذخیره تا تسک در دیتابیس ساخته شود.
    await _save();
    if (!mounted) return;
    final ordinal = _taskOrdinalAtCursor();
    final taskBlocks = _oldBlocks
        .where((b) => b.kind == BlockKind.task)
        .toList();
    if (ordinal == null || ordinal >= taskBlocks.length) return;
    final block = taskBlocks[ordinal];

    final current = DualDate.fromMs(block.data['dueAt'] as int?);
    final now = DateTime.now();
    final existing = _tasks[block.id];

    final date = await showDatePicker(
      context: context,
      initialDate: current ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
      helpText: 'تاریخ یادآور',
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current ?? now),
      helpText: 'ساعت یادآور',
    );
    if (!mounted) return;

    final due = DateTime(
      date.year,
      date.month,
      date.day,
      time?.hour ?? 9,
      time?.minute ?? 0,
    );

    final repeatRule = await _pickRepeat(
      existing?.repeatRule ?? (block.data['repeat'] as String? ?? ''),
    );
    if (repeatRule == null || !mounted) return;

    if (existing != null) {
      await Services.tasks.reschedule(existing.id, due, remindAt: due);
      await Services.tasks.setRepeat(existing.id, repeatRule);
      final updated = await Services.tasks.byId(existing.id);
      if (updated != null && mounted) {
        setState(() => _tasks[block.id] = updated);
      }
    }

    final index = _oldBlocks.indexWhere((b) => b.id == block.id);
    if (index != -1) {
      _oldBlocks[index] = _oldBlocks[index].copyWith(
        data: {
          ..._oldBlocks[index].data,
          'dueAt': DualDate.toMs(due),
          'remindAt': DualDate.toMs(due),
          'repeat': repeatRule,
        },
      );
    }
    await _save();
  }

  /// انتخاب قاعدهٔ تکرار در یک شیت کوچک. `null` یعنی کاربر رد کرد.
  Future<String?> _pickRepeat(String current) {
    return showSoftSheet<String>(
      context,
      (sheetContext) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFFBFAF7),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'تکرار کار',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
              for (final rule in RepeatRule.all)
                ListTile(
                  leading: Icon(
                    rule == RepeatRule.none ? Icons.block : Icons.repeat,
                    size: 20,
                  ),
                  title: Text(RepeatRule.label(rule)),
                  trailing: current == rule
                      ? const Icon(Icons.check, size: 18)
                      : null,
                  onTap: () => Navigator.pop(sheetContext, rule),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
      rounded: false,
    );
  }

  // ---------------------------------------------------------------------------
  // منوها

  Future<void> _togglePin() async {
    setState(() => _pinned = !_pinned);
    await Services.items.setPinned(_item.id, _pinned);
  }

  Future<void> _showMenu() async {
    await showSoftSheet<void>(
      context,
      (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.ios_share),
              title: const Text('اشتراک‌گذاری سند'),
              onTap: () {
                Navigator.pop(sheetContext);
                _shareItem();
              },
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_move_outline),
              title: const Text('انتقال به پروژه'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _moveToProject();
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('انتقال به سطل بازیافت'),
              onTap: () async {
                Navigator.pop(sheetContext);
                await Services.items.softDelete(_item.id);
                if (mounted) Navigator.of(context).pop();
              },
            ),
          ],
        ),
      ),
    );
  }

  /// عنوان و متن سند به‌صورت یک متن ساده به Share Sheet می‌رود.
  Future<void> _shareItem() async {
    final body = _quill?.document.toPlainText().trim() ?? '';
    final buffer = StringBuffer(_title.text.trim());
    if (body.isNotEmpty) buffer..write('\n\n')..write(body);
    final box = context.findRenderObject() as RenderBox?;
    await Share.share(
      buffer.toString(),
      subject: _title.text.trim(),
      sharePositionOrigin: box == null
          ? null
          : box.localToGlobal(Offset.zero) & box.size,
    );
  }

  Future<void> _moveToProject() async {
    final projects = await Services.projects.all();
    if (!mounted) return;
    final selected = await showSoftSheet<String?>(
      context,
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: const Text('بدون پروژه'),
              onTap: () => Navigator.pop(sheetContext, ''),
            ),
            for (final project in projects)
              ListTile(
                title: Text(project.name),
                onTap: () => Navigator.pop(sheetContext, project.id),
              ),
          ],
        ),
      ),
    );
    if (selected == null) return;
    await Services.items.moveToProject(
      _item.id,
      selected.isEmpty ? null : selected,
    );
  }

  // ---------------------------------------------------------------------------
  // نمایش

  DefaultStyles _quillStyles() {
    const textStyle = TextStyle(
      fontSize: 15.5,
      height: 1.9,
      color: AppTheme.ink,
    );
    const paragraph = DefaultTextBlockStyle(
      textStyle,
      HorizontalSpacing(0, 0),
      VerticalSpacing(2, 2),
      VerticalSpacing(0, 0),
      null,
    );
    const list = DefaultListBlockStyle(
      textStyle,
      HorizontalSpacing(0, 0),
      VerticalSpacing(2, 2),
      VerticalSpacing(0, 0),
      null,
      null,
    );
    return const DefaultStyles(paragraph: paragraph, lists: list);
  }

  @override
  Widget build(BuildContext context) {
    final quill = _quill;
    return PopScope(
      canPop: false,
      onPopInvoked: (didPop) async {
        if (didPop) return;
        await _close();
      },
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Text(
            _saving ? 'در حال ذخیره…' : 'سند',
            style: const TextStyle(fontSize: 14),
          ),
          actions: [
            if (quill != null)
              ListenableBuilder(
                listenable: quill,
                builder: (context, _) => Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'واپس',
                      onPressed: quill.document.hasUndo
                          ? () => quill.undo()
                          : null,
                      icon: const Icon(Icons.undo, size: 20),
                    ),
                    IconButton(
                      tooltip: 'جلو',
                      onPressed: quill.document.hasRedo
                          ? () => quill.redo()
                          : null,
                      icon: const Icon(Icons.redo, size: 20),
                    ),
                  ],
                ),
              ),
            IconButton(
              tooltip: 'سنجاق',
              onPressed: _togglePin,
              icon: Icon(
                _pinned ? Icons.push_pin : Icons.push_pin_outlined,
                color: _pinned ? const Color(0xFFB08A3E) : null,
              ),
            ),
            IconButton(
              tooltip: 'بیشتر',
              onPressed: _showMenu,
              icon: const Icon(Icons.more_vert),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: _loading || quill == null
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  // عنوان و متن روی یک صفحهٔ یکپارچه.
                  Expanded(
                    child: Container(
                      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      decoration: AppTheme.card(radius: 26),
                      clipBehavior: Clip.antiAlias,
                      child: Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                            child: TextField(
                              controller: _title,
                              onChanged: (_) => _scheduleSave(),
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w700,
                                height: 1.5,
                              ),
                              decoration: const InputDecoration(
                                hintText: 'عنوان سند',
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                          Expanded(
                            child: QuillEditor.basic(
                              controller: quill,
                              focusNode: _editorFocus,
                              scrollController: _scroll,
                              config: QuillEditorConfig(
                                placeholder: 'اینجا بنویس…',
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  8,
                                  16,
                                  24,
                                ),
                                checkBoxReadOnly: false,
                                embedBuilders: [
                                  _MediaEmbedBuilder(
                                    itemId: _item.id,
                                    onChanged: _updateMediaData,
                                    onLongPress: _showMediaMenu,
                                  ),
                                ],
                                customStyles: _quillStyles(),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  _toolbar(),
                ],
              ),
      ),
    );
  }

  Widget _toolbar() {
    final tools = <({IconData icon, String label, VoidCallback onTap})>[
      (
        icon: Icons.notes,
        label: 'خط تازه',
        onTap: _insertNewLine,
      ),
      (
        icon: Icons.check_box_outlined,
        label: 'تسک',
        onTap: _insertTask,
      ),
      (
        icon: Icons.alarm_add,
        label: 'یادآور',
        onTap: _pickReminderForCurrentTask,
      ),
      (
        icon: Icons.attach_file,
        label: 'فایل',
        onTap: _addFileBlock,
      ),
      (
        icon: Icons.link,
        label: 'لینک',
        onTap: _addLinkBlock,
      ),
      (
        icon: Icons.grid_on,
        label: 'شیت',
        onTap: () => _addMedia(BlockKind.sheet),
      ),
      (
        icon: Icons.mic_none,
        label: 'ویس',
        onTap: _addVoiceBlock,
      ),
      (
        icon: Icons.gesture,
        label: 'طرح',
        onTap: () => _addMedia(BlockKind.sketch),
      ),
    ];

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 24),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Container(
          decoration: BoxDecoration(
            color: AppTheme.surface,
            borderRadius: BorderRadius.circular(28),
            border: Border.all(color: const Color(0xFFEDEBE5)),
            boxShadow: [
              BoxShadow(
                color: AppTheme.primary.withOpacity(0.12),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              for (final tool in tools)
                Tooltip(
                  message: tool.label,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: tool.onTap,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 10,
                      ),
                      child: Icon(tool.icon, size: 21),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// سازندهٔ چیپ درون‌خطی مدیا داخل سند quill.
class _MediaEmbedBuilder extends EmbedBuilder {
  const _MediaEmbedBuilder({
    required this.itemId,
    required this.onChanged,
    required this.onLongPress,
  });

  final String itemId;
  final void Function(String blockId, Map<String, dynamic> data) onChanged;
  final void Function(String blockId) onLongPress;

  @override
  String get key => kMediaEmbedType;

  /// چیپ داخل خط می‌نشیند، نه به‌اندازهٔ یک بلوک تمام‌عرض.
  @override
  bool get expanded => false;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final block = decodeMediaEmbed(
      embedContext.node.value.data,
      itemId: itemId,
    );
    if (block == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InlineMediaChip(
        block: block,
        onChanged: (data) => onChanged(block.id, data),
        onLongPress: () => onLongPress(block.id),
      ),
    );
  }
}

/// ضبط صوتی در قالب شیت: شروع خودکار، توقف با دکمه.
class _VoiceRecordSheet extends StatefulWidget {
  const _VoiceRecordSheet();

  @override
  State<_VoiceRecordSheet> createState() => _VoiceRecordSheetState();
}

class _VoiceRecordSheetState extends State<_VoiceRecordSheet> {
  Timer? _timer;
  StreamSubscription<Amplitude>? _amplitude;
  final List<double> _levels = [];
  int _seconds = 0;
  bool _started = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final path = await Services.voice.start();
    if (!mounted) return;
    if (path == null) {
      setState(() => _failed = true);
      return;
    }
    setState(() => _started = true);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _seconds++);
    });

    // بلندی صدا در dBFS می‌آید (منفی). به بازهٔ ۰ تا ۱ تبدیل می‌شود تا
    // موج صدای ذخیره‌شده با همان مقیاس کشیده شود.
    _amplitude = Services.voice.amplitudeStream.listen((amplitude) {
      final level = ((amplitude.current + 50) / 50).clamp(0.05, 1.0);
      _levels.add(level);
      if (_levels.length > 600) _levels.removeAt(0);
    });
  }

  Future<void> _stop() async {
    _timer?.cancel();
    await _amplitude?.cancel();
    final result = await Services.voice.stop();
    if (!mounted) return;
    if (result.path == null) {
      Navigator.of(context).pop();
      return;
    }
    Navigator.of(context).pop((
      path: result.path!,
      durationMs: result.durationMs,
      levels: List<double>.of(_levels),
    ));
  }

  Future<void> _cancel() async {
    _timer?.cancel();
    await _amplitude?.cancel();
    await Services.voice.cancel();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _amplitude?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        decoration: const BoxDecoration(
          color: Color(0xFFFBFAF7),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 44,
              height: 4,
              margin: const EdgeInsets.only(bottom: 18),
              decoration: BoxDecoration(
                color: const Color(0xFFDCD8CE),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            if (_failed)
              const Text(
                'دسترسی به میکروفون داده نشد. از تنظیمات برنامه اجازه بدهید.',
                textAlign: TextAlign.center,
              )
            else ...[
              const Icon(Icons.graphic_eq, size: 30),
              const SizedBox(height: 8),
              Text(
                DualDate.persianDigits(
                  '${(_seconds ~/ 60).toString().padLeft(2, '0')}:${(_seconds % 60).toString().padLeft(2, '0')}',
                ),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _started ? 'در حال ضبط…' : 'آماده‌سازی میکروفون…',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(onPressed: _cancel, child: const Text('انصراف')),
                  const SizedBox(width: 16),
                  FilledButton.icon(
                    onPressed: _started ? _stop : null,
                    icon: const Icon(Icons.stop, size: 18),
                    label: const Text('پایان و درج'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
