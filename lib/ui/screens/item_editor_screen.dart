import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:record/record.dart';
import 'package:flutter/material.dart';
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

/// ویرایشگر سند پویا: متن، تسک، پیوست، شیت، ویس و طرح.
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

  final List<Block> _blocks = [];
  final Map<String, TextEditingController> _controllers = {};
  final Map<String, Task> _tasks = {};

  bool _loading = true;
  bool _saving = false;
  bool _pinned = false;

  final Map<String, GlobalKey> _blockKeys = {};
  final Map<String, FocusNode> _focusNodes = {};
  String? _activeId;
  String? _highlightedId;
  bool _focusHandled = false;

  /// تاریخچهٔ تغییرات همین سند؛ فقط تا بسته شدن ویرایشگر می‌ماند.
  static const int _historyLimit = 50;
  final List<_EditorSnapshot> _undoStack = [];
  final List<_EditorSnapshot> _redoStack = [];
  DateTime _lastCoalesce = DateTime.fromMillisecondsSinceEpoch(0);

  /// ذخیرهٔ خودکار بعد از توقف تایپ؛ تا هر حرف یک بار به دیتابیس نزند.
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
    _title.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    for (final node in _focusNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _focusFor(Block block) {
    return _focusNodes.putIfAbsent(block.id, () {
      final node = FocusNode();
      node.addListener(() {
        if (!mounted) return;
        if (node.hasFocus) {
          if (_activeId != block.id) setState(() => _activeId = block.id);
        } else {
          // از حالت تایپ خارج شد؛ چیپ‌ها دوباره کنار متن می‌آیند.
          setState(() {});
        }
      });
      return node;
    });
  }

  Future<void> _load() async {
    final blocks = await Services.items.blocksOf(_item.id);
    final tasks = await Services.tasks.byItem(_item.id);
    if (!mounted) return;
    setState(() {
      _blocks
        ..clear()
        ..addAll(blocks);
      _tasks.clear();
      for (final task in tasks) {
        if (task.blockId != null) _tasks[task.blockId!] = task;
      }
      _loading = false;
    });
    _focusIfNeeded();
  }

  TextEditingController _controllerFor(Block block) {
    return _controllers.putIfAbsent(
      block.id,
      () => TextEditingController(text: block.text),
    );
  }

  void _updateBlock(
    String id,
    Block Function(Block) update, {
    bool coalesce = false,
    bool record = true,
    bool silent = false,
  }) {
    final index = _blocks.indexWhere((b) => b.id == id);
    if (index == -1) return;
    final pushed = record ? _pushHistory(coalesce: coalesce) : false;
    // در تایپ پیوسته فقط مدل عوض می‌شود؛ صفحه نه. متن را خود TextField نشان
    // می‌دهد و بازسازی کل لیست در هر حرف باعث کندی می‌شد.
    if (silent && !pushed) {
      _blocks[index] = update(_blocks[index]);
      return;
    }
    setState(() => _blocks[index] = update(_blocks[index]));
  }

  /// ذخیرهٔ وضعیت فعلی برای «واپس».
  ///
  /// برای تایپ پیوسته، فقط اولین تغییر در هر بازهٔ کوتاه ثبت می‌شود تا
  /// تاریخچه با هر حرف پر نشود.
  bool _pushHistory({bool coalesce = false}) {
    final now = DateTime.now();
    if (coalesce &&
        now.difference(_lastCoalesce).inMilliseconds < 900) {
      _lastCoalesce = now;
      return false;
    }
    _lastCoalesce = now;
    _undoStack.add(
      _EditorSnapshot(List<Block>.of(_blocks), Map<String, Task>.of(_tasks)),
    );
    if (_undoStack.length > _historyLimit) _undoStack.removeAt(0);
    _redoStack.clear();
    return true;
  }

  Future<void> _undo() async {
    if (_undoStack.isEmpty || _saving) return;
    final current = _EditorSnapshot(
      List<Block>.of(_blocks),
      Map<String, Task>.of(_tasks),
    );
    final previous = _undoStack.removeLast();
    _redoStack.add(current);
    await _restoreSnapshot(previous);
  }

  Future<void> _redo() async {
    if (_redoStack.isEmpty || _saving) return;
    final current = _EditorSnapshot(
      List<Block>.of(_blocks),
      Map<String, Task>.of(_tasks),
    );
    final next = _redoStack.removeLast();
    _undoStack.add(current);
    await _restoreSnapshot(next);
  }

  Future<void> _restoreSnapshot(_EditorSnapshot snapshot) async {
    _lastCoalesce = DateTime.fromMillisecondsSinceEpoch(0);

    for (final id in _controllers.keys.toList()) {
      if (snapshot.blocks.any((b) => b.id == id)) continue;
      _controllers.remove(id)?.dispose();
      _blockKeys.remove(id);
    }
    for (final block in snapshot.blocks) {
      final controller = _controllers.putIfAbsent(
        block.id,
        () => TextEditingController(text: block.text),
      );
      if (controller.text != block.text) controller.text = block.text;
    }

    setState(() {
      _blocks
        ..clear()
        ..addAll(snapshot.blocks);
      _tasks
        ..clear()
        ..addAll(snapshot.tasks);
    });
    await _save();
  }

  GlobalKey _keyFor(String blockId) =>
      _blockKeys.putIfAbsent(blockId, () => GlobalKey());

  /// بلوکی که از آن به این سند آمده‌ایم را پیدا، نمایش و چند لحظه برجسته می‌کند.
  void _focusIfNeeded() {
    final id = widget.focusBlockId;
    if (_focusHandled || id == null) return;
    if (!_blocks.any((b) => b.id == id)) return;
    _focusHandled = true;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _blockKeys[id]?.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(
          target,
          alignment: 0.15,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
      if (!mounted) return;
      setState(() => _highlightedId = id);
      Timer(const Duration(seconds: 2), () {
        if (!mounted || _highlightedId != id) return;
        setState(() => _highlightedId = null);
      });
    });
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _save);
  }

  Future<void> _save() async {
    if (_loading) return;
    if (_saving) {
      _saveQueued = true;
      return;
    }
    _saveTimer?.cancel();
    setState(() => _saving = true);

    final saved = await Services.items.save(
      item: _item.copyWith(title: _title.text.trim()),
      blocks: _blocks,
    );

    // بعد از ذخیره، شناسهٔ تسک‌های تازه در بلوک‌ها نوشته شده است. فقط همان
    // شناسه را برمی‌داریم تا متنی که هم‌زمان تایپ شده از دست نرود.
    final savedBlocks = await Services.items.blocksOf(_item.id);
    final tasks = await Services.tasks.byItem(_item.id);
    final taskIdById = <String, Object?>{};
    for (final b in savedBlocks) {
      final taskId = b.data['taskId'];
      if (taskId != null) taskIdById[b.id] = taskId;
    }

    if (!mounted) return;
    setState(() {
      _item = saved;
      for (var i = 0; i < _blocks.length; i++) {
        final taskId = taskIdById[_blocks[i].id];
        if (taskId != null && _blocks[i].data['taskId'] != taskId) {
          _blocks[i] = _blocks[i].copyWith(
            data: {..._blocks[i].data, 'taskId': taskId},
          );
        }
      }
      _tasks.clear();
      for (final task in tasks) {
        if (task.blockId != null) _tasks[task.blockId!] = task;
      }
      _saving = false;
    });

    // هر تسکی که ساعت یادآور دارد و هنوز آلارم ندارد، آلارم محلی می‌گیرد.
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

  Block _newBlock(BlockKind kind, {Map<String, dynamic> data = const {}}) {
    final now = DateTime.now();
    return Block(
      id: newId(),
      itemId: _item.id,
      kind: kind,
      position: _blocks.length,
      data: data,
      createdAt: now,
      updatedAt: now,
    );
  }

  void _addBlock(BlockKind kind) {
    _pushHistory();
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
    if (_isMedia(kind)) {
      setState(() => _insertMedia(block));
    } else {
      setState(() {
        _insertNearActive(block);
        _activeId = block.id;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusFor(block).requestFocus();
      });
    }
    _scheduleSave();
  }

  /// مدیا را وسط متنِ در حال تایپ، در جای مکان‌نما می‌گذارد.
  ///
  /// متن از همان‌جا دو تکه می‌شود: تکهٔ قبل می‌ماند، چیپ می‌آید، و تکهٔ بعد
  /// به‌عنوان ادامهٔ همان پاراگراف ثبت می‌شود تا چیپ وسط جمله بنشیند.
  void _insertMedia(Block media) {
    final activeId = _activeId;
    final activeIndex = activeId == null
        ? -1
        : _blocks.indexWhere((b) => b.id == activeId);
    if (activeIndex == -1 || _blocks[activeIndex].kind != BlockKind.text) {
      _insertNearActive(media);
      _activeId = media.id;
      return;
    }
    final lead = _blocks[activeIndex];
    final controller = _controllers[lead.id];
    final text = controller?.text ?? lead.text;
    final selection = controller?.selection;
    final offset = selection != null && selection.isValid
        ? selection.start.clamp(0, text.length)
        : text.length;
    final before = text.substring(0, offset);
    final after = text.substring(offset);
    _blocks[activeIndex] = lead.copyWith(text: before);
    if (controller != null && controller.text != before) {
      controller.value = TextEditingValue(
        text: before,
        selection: TextSelection.collapsed(offset: before.length),
      );
    }
    _blocks.insert(activeIndex + 1, media);
    if (after.isNotEmpty) {
      final cont =
          _newBlock(BlockKind.text, data: const {'cont': true}).copyWith(
        text: after,
      );
      _controllers[cont.id] = TextEditingController(text: after);
      _blocks.insert(activeIndex + 2, cont);
    }
    _activeId = media.id;
    // کیبورد بسته شود تا چیپ همان لحظه وسط متن دیده شود.
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// بلوک تازه را درست بعد از بلوکی می‌گذارد که در آن هستی.
  ///
  /// این طور ویس یا فایل زیر همان متن می‌آید، نه در انتهای سند.
  void _insertNearActive(Block block) {
    final active = _activeId;
    var index = _blocks.length;
    if (active != null) {
      final position = _blocks.indexWhere((b) => b.id == active);
      if (position != -1) index = position + 1;
    }
    _blocks.insert(index, block);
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
    _pushHistory();
    setState(() {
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
    });

    await _save();
  }

  /// یک نشانی اینترنتی را به‌عنوان کارت لینک درج می‌کند.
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

    _pushHistory();
    setState(() {
      _insertMedia(
        _newBlock(
          BlockKind.link,
          data: {'url': uri.toString(), 'title': uri.host},
        ).copyWith(text: uri.toString()),
      );
    });
    await _save();
  }

  Future<void> _addVoiceBlock() async {
    final result = await showSoftSheet<
      ({String path, int durationMs, List<double> levels})
    >(context, (_) => const _VoiceRecordSheet(), rounded: false);
    if (result == null) return;

    _pushHistory();
    setState(() {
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
    });
    await _save();
  }

  Future<void> _pickDue(Block block) async {
    final current = DualDate.fromMs(block.data['dueAt'] as int?);
    final now = DateTime.now();
    final existing = _tasks[block.id];
    var repeatRule =
        existing?.repeatRule ?? (block.data['repeat'] as String? ?? '');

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

    final chosen = await _pickRepeat(repeatRule);
    if (chosen == null || !mounted) return;
    repeatRule = chosen;

    if (existing != null) {
      await Services.tasks.reschedule(existing.id, due, remindAt: due);
      await Services.tasks.setRepeat(existing.id, repeatRule);
      final updated = await Services.tasks.byId(existing.id);
      if (updated != null && mounted) {
        setState(() => _tasks[block.id] = updated);
      }
    }

    _updateBlock(
      block.id,
      (b) => b.copyWith(
        data: {
          ...b.data,
          'dueAt': DualDate.toMs(due),
          'remindAt': DualDate.toMs(due),
          'repeat': repeatRule,
        },
      ),
      record: false,
    );
  }

  /// انتخاب قاعدهٔ تکرار در یک شیت کوچک. `null` یعنی کاربر رد کرد.
  Future<String?> _pickRepeat(String current) async {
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

  Future<void> _toggleTask(Block block) async {
    var task = _tasks[block.id];
    if (task == null) {
      // تسک هنوز در دیتابیس نیست؛ اول ذخیره تا ساخته شود.
      await _save();
      task = _tasks[block.id];
      if (task == null) return;
    }
    final rolled = await Services.tasks.toggle(task.id);
    if (rolled != null) {
      // کار تکرارشونده به سررسید بعدی رفت؛ آلارم تازه لازم است.
      await Services.notifications.scheduleTask(rolled);
    }
    final updated = await Services.tasks.byId(task.id);
    if (updated != null && mounted) {
      setState(() => _tasks[block.id] = updated);
    }
  }

  void _deleteBlock(Block block) {
    _pushHistory();
    setState(() {
      _blocks.removeWhere((b) => b.id == block.id);
      if (_activeId == block.id) _activeId = null;
    });
    _controllers.remove(block.id)?.dispose();
    _focusNodes.remove(block.id)?.dispose();
    _blockKeys.remove(block.id);
  }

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

  /// عنوان و متن همهٔ بلوک‌ها به‌صورت یک متن ساده به Share Sheet می‌رود.
  Future<void> _shareItem() async {
    final buffer = StringBuffer(_title.text.trim());
    for (final block in _blocks) {
      final text = (_controllers[block.id]?.text ?? block.text).trim();
      if (text.isEmpty) continue;
      buffer
        ..write('\n\n')
        ..write(text);
    }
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

  @override
  Widget build(BuildContext context) {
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
            IconButton(
              tooltip: 'واپس',
              onPressed: _undoStack.isEmpty ? null : _undo,
              icon: const Icon(Icons.undo, size: 20),
            ),
            IconButton(
              tooltip: 'جلو',
              onPressed: _redoStack.isEmpty ? null : _redo,
              icon: const Icon(Icons.redo, size: 20),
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
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  // تمام سند روی یک صفحهٔ یکپارچه؛ عنوان، متن و مدیا
                  // بدون کادر جدا از هم.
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
                            child: _blocks.isEmpty
                                ? _emptyDocument()
                                : _blockList(),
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

  bool _isMedia(BlockKind kind) =>
      kind == BlockKind.file ||
      kind == BlockKind.voice ||
      kind == BlockKind.link ||
      kind == BlockKind.sheet ||
      kind == BlockKind.sketch;

  /// بلوک‌ها را گروه می‌کند: هر مدیا به متنِ قبل از خودش می‌چسبد و متنی
  /// که با پرچم `cont` آمده ادامهٔ همان پاراگراف است.
  List<List<Block>> _groups() {
    final groups = <List<Block>>[];
    for (final block in _blocks) {
      if (_isMedia(block.kind) && groups.isNotEmpty) {
        groups.last.add(block);
      } else if (block.kind == BlockKind.text &&
          block.data['cont'] == true &&
          groups.isNotEmpty) {
        groups.last.add(block);
      } else {
        groups.add([block]);
      }
    }
    return groups;
  }

  /// جابه‌جایی گروه‌ها؛ ترتیب نهایی هنگام ذخیره ثبت می‌شود.
  void _moveGroup(int oldIndex, int newIndex) {
    final groups = _groups();
    if (newIndex > oldIndex) newIndex -= 1;
    if (oldIndex < 0 || oldIndex >= groups.length) return;
    _pushHistory();
    setState(() {
      final moved = groups.removeAt(oldIndex);
      groups.insert(newIndex.clamp(0, groups.length), moved);
      _blocks
        ..clear()
        ..addAll(groups.expand((group) => group));
    });
    _scheduleSave();
  }

  Widget _blockList() {
    final groups = _groups();
    return ReorderableListView.builder(
      padding: const EdgeInsets.only(bottom: 24),
      buildDefaultDragHandles: false,
      itemCount: groups.length,
      onReorder: _moveGroup,
      itemBuilder: (context, index) => _buildGroup(groups, index),
    );
  }

  Widget _buildGroup(List<List<Block>> groups, int index) {
    final group = groups[index];
    final lead = group.first;
    final hasMedia = group.any((b) => _isMedia(b.kind));
    final isTextLike =
        lead.kind == BlockKind.text || lead.kind == BlockKind.task;

    final Widget child;
    if (!isTextLike) {
      // مدیای بدون متن (مثلاً اول سند).
      child = Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [for (final block in group) _inlineChip(block)],
        ),
      );
    } else if (hasMedia &&
        lead.kind == BlockKind.text &&
        !group.any(
          (b) => b.kind == BlockKind.text && _focusFor(b).hasFocus,
        )) {
      // هیچ متن این پاراگراف در حال تایپ نیست؛ متن و چیپ‌ها هم‌خط می‌شوند.
      child = _inlineTextView(group);
    } else {
      final children = <Widget>[];
      for (final block in group) {
        if (_isMedia(block.kind)) {
          children.add(
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [_inlineChip(block)],
              ),
            ),
          );
          continue;
        }
        children.add(
          BlockEditorTile(
            block: block,
            highlighted: _highlightedId == block.id,
            selected: _activeId == block.id,
            onSelect: () => setState(() => _activeId = block.id),
            handle: ReorderableDragStartListener(
              index: index,
              child: const Icon(
                Icons.drag_indicator,
                size: 16,
                color: Color(0xFFB4B0A6),
              ),
            ),
            controller: _controllerFor(block),
            focusNode: _focusFor(block),
            task: _tasks[block.id],
            onTextChanged: (value) {
              _updateBlock(
                block.id,
                (b) => b.copyWith(text: value),
                coalesce: true,
                silent: true,
              );
              _scheduleSave();
            },
            onToggleTask: () => _toggleTask(block),
            onPickDue: block.kind == BlockKind.task
                ? () => _pickDue(block)
                : null,
            onDataChanged: (data) {
              _updateBlock(
                block.id,
                (b) => b.copyWith(data: data),
                coalesce: true,
              );
              _scheduleSave();
            },
            onDelete: () => _deleteBlock(block),
          ),
        );
      }
      child = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }

    final Widget wrapped = group.length == 1
        ? Dismissible(
            key: ValueKey('dismiss-${lead.id}'),
            direction: DismissDirection.endToStart,
            onDismissed: (_) => _deleteBlock(lead),
            background: Container(
              margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.08),
                borderRadius: BorderRadius.circular(16),
              ),
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.only(left: 24),
              child: const Icon(Icons.delete_outline),
            ),
            child: child,
          )
        : child;

    return Container(
      key: ValueKey(lead.id),
      child: KeyedSubtree(key: _keyFor(lead.id), child: wrapped),
    );
  }

  /// کل پاراگراف در یک خط: تکه‌های متن و چیپ‌های مدیا پشت سر هم.
  /// لمس متن، حالت تایپ را باز می‌کند.
  Widget _inlineTextView(List<Block> group) {
    Block? firstText;
    for (final block in group) {
      if (block.kind == BlockKind.text) {
        firstText = block;
        break;
      }
    }
    final spans = <InlineSpan>[];
    for (final block in group) {
      if (_isMedia(block.kind)) {
        spans.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: _inlineChip(block),
            ),
          ),
        );
        continue;
      }
      final text = _controllers[block.id]?.text ?? block.text;
      if (text.isEmpty) continue;
      spans.add(TextSpan(text: text));
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: firstText == null ? null : () => _startEditing(firstText!),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Text.rich(
          TextSpan(
            style: const TextStyle(
              fontSize: 15.5,
              height: 1.9,
              color: AppTheme.ink,
            ),
            children: spans,
          ),
        ),
      ),
    );
  }

  void _startEditing(Block block) {
    final controller = _controllerFor(block);
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    setState(() => _activeId = block.id);
    _focusFor(block).requestFocus();
  }

  Widget _inlineChip(Block block) {
    return InlineMediaChip(
      block: block,
      onChanged: (data) {
        _updateBlock(block.id, (b) => b.copyWith(data: data));
        _scheduleSave();
      },
      onLongPress: () => _showBlockMenu(block),
    );
  }

  /// منوی کوتاه هر چیپ: حذف.
  Future<void> _showBlockMenu(Block block) async {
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
                _deleteBlock(block);
                _scheduleSave();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Widget _emptyDocument() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _addBlock(BlockKind.text),
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.edit_note, size: 36, color: Color(0xFFB4B0A6)),
            SizedBox(height: 8),
            Text(
              'اینجا بنویس…',
              style: TextStyle(fontSize: 16, color: AppTheme.subtle),
            ),
            SizedBox(height: 4),
            Text(
              'برای شروع لمس کن',
              style: TextStyle(fontSize: 12, color: Color(0xFFB4B0A6)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolbar() {
    final tools = <({IconData icon, String label, VoidCallback onTap})>[
      (
        icon: Icons.notes,
        label: 'متن',
        onTap: () => _addBlock(BlockKind.text),
      ),
      (
        icon: Icons.check_box_outlined,
        label: 'تسک',
        onTap: () => _addBlock(BlockKind.task),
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
        onTap: () => _addBlock(BlockKind.sheet),
      ),
      (
        icon: Icons.mic_none,
        label: 'ویس',
        onTap: _addVoiceBlock,
      ),
      (
        icon: Icons.gesture,
        label: 'طرح',
        onTap: () => _addBlock(BlockKind.sketch),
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
                        horizontal: 12,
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

/// وضعیت بلوک‌ها و تسک‌های یک سند برای واپس/جلو.
class _EditorSnapshot {
  _EditorSnapshot(this.blocks, this.tasks);

  final List<Block> blocks;
  final Map<String, Task> tasks;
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
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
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
