import 'dart:async';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_quill/flutter_quill.dart' hide Block;
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../core/text_normalizer.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/block.dart';
import '../../data/models/item.dart';
import '../../data/models/task.dart';
import '../widgets/blocks/block_views.dart';
import '../widgets/blocks/quill_blocks.dart';
import '../widgets/action_sheet.dart';
import '../widgets/blocks/sheet_editor.dart';
import '../widgets/blocks/sketch_canvas.dart';
import '../widgets/common.dart';
import '../widgets/reminder_picker.dart';
import '../widgets/task_tile.dart';

Future<void> openItemEditor(
  BuildContext context,
  Item item, {
  String? focusBlockId,
  String? highlight,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => ItemEditorScreen(
        item: item,
        focusBlockId: focusBlockId,
        highlight: highlight,
      ),
    ),
  );
}

const Color _alarmColor = Color(0xFF3F8A7E);

/// یک خط از سند: بازه، نوع تسک و مقدار متن.
class _DocLine {
  const _DocLine({
    required this.start,
    required this.length,
    required this.isTask,
    required this.isDone,
    required this.contentLength,
  });

  final int start;
  final int length;
  final bool isTask;
  final bool isDone;

  /// تعداد حرف‌های متنی خط (بدون چیپ‌ها).
  final int contentLength;

  static List<_DocLine> parse(Document doc) {
    final lines = <_DocLine>[];
    var lineStart = 0;
    var pos = 0;
    var lineTask = false;
    var lineDone = false;
    var content = 0;

    void closeLine() {
      lines.add(
        _DocLine(
          start: lineStart,
          length: pos - lineStart + 1,
          isTask: lineTask,
          isDone: lineDone,
          contentLength: content,
        ),
      );
      lineStart = pos + 1;
      lineTask = false;
      lineDone = false;
      content = 0;
    }

    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        final attrs = rawAttributes(op.attributes);
        final list = attrs['list'];
        final task = isTaskListValue(list);
        final done = list == 'checked';
        for (var i = 0; i < data.length; i++) {
          if (data[i] == '\n') {
            if (task) {
              lineTask = true;
              lineDone = done;
            }
            closeLine();
          } else {
            if (task) {
              lineTask = true;
              lineDone = done;
            }
            content++;
          }
          pos++;
        }
      } else {
        // چیپ مدیا یا آیکون یادآور: یک واحد جای می‌گیرد ولی متن نیست.
        pos++;
      }
    }
    return lines;
  }
}

/// ویرایشگر سند: یک متن پیوسته با چیپ مدیای درون‌خطی (ویس، فایل، لینک،
/// شیت و طرح)، خط‌های چک‌لیست، یادآور روی تسک و روی متن و تنظیمات متن.
class ItemEditorScreen extends StatefulWidget {
  const ItemEditorScreen({
    super.key,
    required this.item,
    this.focusBlockId,
    this.highlight,
  });

  final Item item;

  /// اگر سند از یک تسک باز شده باشد، همان بلوک نشان داده و برجسته می‌شود.
  final String? focusBlockId;

  /// عبارت جستجوشده که باید در متن هایلایت شود.
  final String? highlight;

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

  bool _loading = true;
  bool _saving = false;
  bool _pinned = false;

  /// پنل تنظیمات متن بالای نوار ابزار.
  bool _showTextPanel = false;

  /// کارهای هم‌نام با خط تسکی که کاربر دارد می‌نویسد.
  List<Task> _duplicateTasks = const <Task>[];
  Timer? _dupTimer;
  int _dupSeq = 0;
  String _dupKey = '';

  /// چیپ‌هایی که خودمان الان حذفشان کرده‌ایم تا رویداد حذف دوباره پرسیده نشود.
  final Set<String> _deletingMedia = {};
  double _lastScrollPixels = 0;

  /// جلوی واکنش به ویرایش‌های داخلی خودمان را می‌گیرد.
  bool _internalEdit = false;

  bool _showTopFade = false;
  bool _showBottomFade = false;

  /// دکمهٔ رفتن به پایین فقط وقتی واقعاً اسکرول مانده باشد.
  bool _showGoBottom = false;

  /// ذخیرهٔ خودکار بعد از توقف تایپ.
  Timer? _saveTimer;
  bool _saveQueued = false;

  /// سند تازه و خالی باز شده؛ اگر چیزی نوشته نشود، با بستن پاک می‌شود.
  bool _openedEmpty = false;

  /// بلوک فقط یک خط متنی خالی است (بدون متن، تسک یا مدیا).
  static bool _isContentlessBlock(Block b) {
    if (b.kind != BlockKind.text) return false;
    if (b.text.trim().isNotEmpty) return false;
    final runs = b.data['runs'];
    if (runs is List) {
      for (final r in runs) {
        if (r is Map && ((r['t'] as String?) ?? '').trim().isNotEmpty) {
          return false;
        }
      }
    }
    return true;
  }

  @override
  void initState() {
    super.initState();
    _pinned = widget.item.isPinned;
    _scroll.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _dupTimer?.cancel();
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
    // آیتم تازه با یک بلوک متنی خالی ساخته می‌شود؛ پس خالی بودن سند را از
    // روی محتوای بلوک‌ها حساب می‌کنیم، نه فقط از روی خالی بودن فهرست.
    _openedEmpty = _item.isUntitled &&
        tasks.isEmpty &&
        blocks.every(_isContentlessBlock);
    final taskMap = <String, Task>{};
    for (final task in tasks) {
      if (task.blockId != null) taskMap[task.blockId!] = task;
    }
    final doc = documentFromBlocks(blocks, tasks: taskMap);
    final controller = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _stripLegacyTextAlarms(controller);
    controller.onReplaceText =
        (index, len, data) => _handleReplaceText(controller, index, len, data);
    // دکمهٔ تسک باید حالت واقعی خط را نشان دهد؛ اگر در toggledStyle جایی
    // «تسک» مانده باشد ولی خط واقعاً تسک نباشد، پاک می‌شود.
    controller.addListener(() => _onQuillTick(controller));
    _docSub = controller.changes.listen(_onDocChange);
    setState(() {
      _oldBlocks = blocks;
      _quill = controller;
      _loading = false;
    });
    final highlight = widget.highlight?.trim() ?? '';
    if (highlight.isNotEmpty) _applySearchHighlight(highlight);
    final focusId = widget.focusBlockId;
    if (focusId != null && focusId.isNotEmpty) {
      _focusOnBlock(controller, blocks, focusId);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollHints());
  }

  /// اگر سند از یک تسک باز شده باشد، خط بلوک اصلی را انتخاب و در دید قرار
  /// می‌دهد تا کاربر بداند این تسک از کدام خط آمده است.
  void _focusOnBlock(
    QuillController controller,
    List<Block> blocks,
    String blockId,
  ) {
    final doc = controller.document;
    final lines = _DocLine.parse(doc);
    final index = blockLineIndexes(blocks)[blockId];
    if (index == null || index < 0 || index >= lines.length) return;
    final line = lines[index];
    final end = (line.start + line.length - 1).clamp(line.start, doc.length);
    controller.updateSelection(
      TextSelection(baseOffset: line.start, extentOffset: end),
      ChangeSource.local,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _editorFocus.requestFocus();
    });
  }

  /// جابه‌جایی خطی که نشانگر در آن است با خط بالایی (-1) یا پایینی (+1).
  /// همهٔ ویژگی‌های خط (تسک، چیپ مدیا، رنگ، تراز) با آن جابه‌جا می‌شوند.
  void _moveCurrentLine(int direction) {
    final quill = _quill;
    if (quill == null) return;
    final selection = quill.selection;
    if (!selection.isValid) return;
    final doc = quill.document;
    final offset = selection.baseOffset.clamp(0, doc.length - 1);
    final lines = _DocLine.parse(doc);
    final index = lines.indexWhere(
      (line) => offset >= line.start && offset < line.start + line.length,
    );
    if (index < 0) return;
    final moved = moveLineInDelta(doc.toDelta(), index, direction);
    if (moved == null) return;
    _runInternal(() {
      quill.document = Document.fromJson(moved.delta.toJson());
      quill.updateSelection(
        TextSelection(
          baseOffset: moved.start,
          extentOffset: moved.contentEnd,
        ),
        ChangeSource.local,
      );
    });
    _editorFocus.requestFocus();
  }

  /// ویژگی‌هایی که دیگر در ویرایشگر نیستند: یادآور درون‌متنی، اندازه، فونت،
  /// پررنگ، کج و فاصلهٔ خطوط. هنگام باز شدن سند از متن پاک می‌شوند تا فقط
  /// زیرخط، رنگ و تراز بماند.
  static const _removedFormatAttrs = <String, Attribute>{
    'size': Attribute.size,
    'font': Attribute.font,
    'bold': Attribute.bold,
    'italic': Attribute.italic,
  };

  void _stripLegacyTextAlarms(QuillController controller) {
    final doc = controller.document;
    final edits = <({int start, int length, Attribute? attr, bool embed})>[];
    var pos = 0;
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        final attrs = rawAttributes(op.attributes);
        for (final entry in _removedFormatAttrs.entries) {
          if (attrs[entry.key] != null) {
            edits.add((
              start: pos,
              length: data.length,
              attr: Attribute.clone(entry.value, null),
              embed: false,
            ));
          }
        }
        if (attrs['line-height'] != null) {
          for (var i = 0; i < data.length; i++) {
            if (data[i] == '\n') {
              edits.add((
                start: pos + i,
                length: 0,
                attr: Attribute.clone(Attribute.lineHeight, null),
                embed: false,
              ));
            }
          }
        }
        if (attrs[kAlarmAttrKey] != null) {
          edits.add((
            start: pos,
            length: data.length,
            attr: Attribute(kAlarmAttrKey, AttributeScope.inline, null),
            embed: false,
          ));
        }
        pos += data.length;
      } else {
        Embeddable? embed;
        if (data is Embeddable) {
          embed = data;
        } else if (data is Map) {
          embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
        }
        if (embed != null && embed.type == kTextAlarmEmbedType) {
          edits.add((start: pos, length: 1, attr: null, embed: true));
        }
        pos += 1;
      }
    }
    edits.sort((a, b) => b.start.compareTo(a.start));
    for (final edit in edits) {
      if (edit.embed) {
        if (edit.start < doc.length) {
          controller.replaceText(edit.start, 1, '', null);
        }
      } else if (edit.attr != null) {
        controller.formatText(edit.start, edit.length, edit.attr!);
      }
    }
  }

  /// رنگ کردن عبارت جستجوشده در متن، فقط برای نمایش (ذخیره نمی‌شود).
  void _applySearchHighlight(String query) {
    final quill = _quill;
    if (quill == null) return;
    final ranges = <({int start, int end})>[];
    var offset = 0;
    for (final op in quill.document.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        for (final r in findQueryRanges(data, query)) {
          ranges.add((start: offset + r.start, end: offset + r.end));
        }
        offset += data.length;
      } else {
        offset += 1;
      }
    }
    if (ranges.isEmpty) return;
    _runInternal(() {
      final attr = Attribute('searchhl', AttributeScope.inline, '1');
      for (final r in ranges) {
        if (r.end > r.start) quill.formatText(r.start, r.end - r.start, attr);
      }
    });
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 700), _save);
  }

  /// اجرای ویرایش داخلی؛ بدون این‌که با تشخیص حذف چیپ یا اینتر تسک قاطی شود.
  void _runInternal(VoidCallback action) {
    _internalEdit = true;
    try {
      action();
    } finally {
      _internalEdit = false;
    }
    _scheduleSave();
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollHints());
  }

  void _onDocChange(DocChange event) {
    _scheduleSave();
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollHints());
    if (_internalEdit || event.source != ChangeSource.local) return;
    // تغییر داخلی خود ما روی چیپ‌ها (مثل تعویض نام دلخواه) نباید مثل ویرایش
    // کاربر دوباره پردازش شود.
    if (_eventHasMediaInsert(event)) return;

    final removed = _removedMediaEmbed(event);
    if (removed != null) {
      // حذفی که خودمان شروع کرده‌ایم دوباره پنجرهٔ تأیید باز نکند.
      if (_deletingMedia.contains(removed.block.id)) return;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _handleRemovedMedia(removed),
      );
      return;
    }
    final enter = _enterChange(event);
    _handleEmptyTaskEnter();
    if (enter != null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _inheritStyleAfterEnter(enter.newlinePos, enter.inline),
      );
    }
  }

  void _onQuillTick(QuillController quill) {
    _clearStaleTaskToggle(quill);
    _dupTimer?.cancel();
    _dupTimer = Timer(const Duration(milliseconds: 250), _checkDuplicateTask);
  }

  /// اگر نشانگر روی خط تسکی باشد و متنش دقیقاً با کار ثبت‌شده‌ای یکی باشد،
  /// همان کار را زیر ویرایشگر نشان می‌دهد.
  Future<void> _checkDuplicateTask() async {
    final quill = _quill;
    if (!mounted || quill == null) return;
    final selection = quill.selection;
    final doc = quill.document;
    var text = '';
    String? excludeId;
    if (selection.isValid) {
      final offset = selection.baseOffset.clamp(0, doc.length - 1);
      final line = _lineAt(doc, offset);
      if (line != null && line.isTask) {
        text = _lineText(doc, line);
        if (text.trim().isNotEmpty) excludeId = _taskIdAtLine(doc, line);
      }
    }
    final key = '${normalizeFa(text)}|${excludeId ?? ''}';
    if (normalizeFa(text).isEmpty) {
      _dupKey = '';
      _dupSeq++;
      if (_duplicateTasks.isNotEmpty) {
        setState(() => _duplicateTasks = const <Task>[]);
      }
      return;
    }
    if (key == _dupKey) return;
    _dupKey = key;
    final seq = ++_dupSeq;
    final found = await Services.tasks.byExactTitle(text, excludeId: excludeId);
    if (!mounted || seq != _dupSeq) return;
    setState(() => _duplicateTasks = found);
  }

  /// متن یک خط از سند، بدون خط‌شکن و چیپ‌ها.
  String _lineText(Document doc, _DocLine line) {
    final buffer = StringBuffer();
    final end = line.start + line.length - 1;
    var pos = 0;
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final len = (op.length ?? 0).toInt();
      final opEnd = pos + len;
      if (opEnd > line.start && pos < end) {
        final data = op.data;
        if (data is String) {
          final from = (line.start - pos).clamp(0, data.length);
          final to = (end - pos).clamp(0, data.length);
          if (to > from) buffer.write(data.substring(from, to));
        }
      }
      pos = opEnd;
    }
    return buffer.toString().trim();
  }

  /// شناسهٔ تسکِ همین خط (اگر دارد) تا خودش تکراری حساب نشود.
  String? _taskIdAtLine(Document doc, _DocLine line) {
    final lines = _DocLine.parse(doc);
    final lineIndex = lines.indexWhere((l) => l.start == line.start);
    if (lineIndex < 0) return null;
    final indexes = blockLineIndexes(_oldBlocks);
    for (final block in _oldBlocks) {
      if (block.kind != BlockKind.task) continue;
      if (indexes[block.id] != lineIndex) continue;
      return block.data['taskId'] as String?;
    }
    return null;
  }

  /// آیا در این تغییر چیپ مدیا درج شده است؟
  bool _eventHasMediaInsert(DocChange event) {
    for (final op in event.change.toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      Embeddable? embed;
      if (data is Embeddable) {
        embed = data;
      } else if (data is Map) {
        embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
      }
      if (embed != null && embed.type == kMediaEmbedType) return true;
    }
    return false;
  }

  /// اگر این تغییر یک اینتر (خط‌شکن تازه) باشد، جای خط‌شکن و ویژگی‌های
  /// درون‌خطیِ قبل از آن را برمی‌گرداند؛ وگرنه null.
  ({int newlinePos, Map<String, dynamic> inline})? _enterChange(
    DocChange event,
  ) {
    final quill = _quill;
    if (quill == null) return null;
    var offset = 0;
    int? pos;
    for (final op in event.change.toList()) {
      final len = (op.length ?? 0).toInt();
      if (op.isInsert) {
        if (op.data is String && op.data == '\n') pos = offset;
        offset += len;
      } else if (op.isDelete) {
        offset += len;
      } else {
        offset += len;
      }
    }
    if (pos == null) return null;
    final before = quill.toggledStyle.attributes;
    final inline = <String, dynamic>{};
    for (final attr in before.values) {
      if (attr.isInline && _inheritedInlineKeys.contains(attr.key)) {
        inline[attr.key] = attr.value;
      }
    }
    return (newlinePos: pos, inline: inline);
  }

  static const _inheritedInlineKeys = {'color', 'underline'};

  /// بعد از اینتر، قلم و رنگ خط تازه از خط قبل به ارث می‌رسد.
  void _inheritStyleAfterEnter(int newlinePos, Map<String, dynamic> fromToggle) {
    if (!mounted) return;
    final quill = _quill;
    if (quill == null) return;
    final doc = quill.document;
    final lines = _DocLine.parse(doc);
    final newStart = newlinePos + 1;
    _DocLine? newLine;
    for (final line in lines) {
      if (line.start == newStart) {
        newLine = line;
        break;
      }
    }
    if (newLine == null || newLine.contentLength != 0) return;
    final sel = quill.selection;
    if (!sel.isValid || !sel.isCollapsed) return;
    if (sel.baseOffset < newLine.start ||
        sel.baseOffset > newLine.start + newLine.length - 1) {
      return;
    }

    // ویژگی‌های خط قبل: اول از انتخاب فعلی (toggledStyle)، بعد آخرین حرف خط قبل.
    final fromPrev = _attrsAt(doc, newlinePos - 1);
    final fromBlock = _attrsAt(doc, newlinePos);
    final inline = <String, Attribute>{};
    for (final key in _inheritedInlineKeys) {
      final value = fromToggle[key] ?? fromPrev[key];
      if (value == null) continue;
      final attr = _cloneInline(key, value);
      if (attr != null) inline[key] = attr;
    }
    final block = <Attribute>[];
    final align = fromBlock['align'];
    if (align != null) block.add(Attribute.clone(Attribute.align, align));
    final lineHeight = fromBlock['line-height'];
    if (lineHeight != null) {
      block.add(Attribute.clone(Attribute.lineHeight, lineHeight));
    }
    if (inline.isEmpty && block.isEmpty) return;

    _runInternal(() {
      final q = _quill;
      if (q == null) return;
      final endIdx = newLine!.start + newLine.length - 1;
      for (final attr in block) {
        q.formatText(endIdx, 1, attr);
      }
      if (inline.isNotEmpty) {
        q.forceToggledStyle(Style.attr(Map.of(inline)));
      }
    });
  }

  Attribute? _cloneInline(String key, Object? value) {
    switch (key) {
      case 'color':
        return Attribute.clone(Attribute.color, value);
      case 'underline':
        return Attribute.clone(Attribute.underline, value);
      default:
        return null;
    }
  }

  /// ویژگی‌های کاراکترِ جایگاه مشخص در سند.
  Map<String, dynamic> _attrsAt(Document doc, int offset) {
    if (offset < 0) return const <String, dynamic>{};
    var pos = 0;
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final len = (op.length ?? 0).toInt();
      if (offset >= pos && offset < pos + len) {
        return rawAttributes(op.attributes);
      }
      pos += len;
    }
    return const <String, dynamic>{};
  }

  // ---------------------------------------------------------------------------
  // تشخیص حذف چیپ با بک‌اسپیس

  ({int offset, Embeddable embed, Block block})? _removedMediaEmbed(
    DocChange event,
  ) {
    var offset = 0;
    for (final op in event.change.toList()) {
      final len = (op.length ?? 0).toInt();
      if (op.isInsert) {
        offset += len;
        continue;
      }
      if (!op.isDelete) {
        offset += len;
        continue;
      }
      if (len != 1) {
        offset += len;
        continue;
      }
      final found = _embedAtOffset(event.before, offset);
      if (found != null) return (offset: offset, embed: found.$1, block: found.$2);
      offset += len;
    }
    return null;
  }

  (Embeddable, Block)? _embedAtOffset(Delta delta, int offset) {
    var pos = 0;
    for (final op in delta.toList()) {
      final len = (op.length ?? 0).toInt();
      if (offset >= pos && offset < pos + len) {
        final data = op.data;
        Embeddable? embed;
        if (data is Embeddable) {
          embed = data;
        } else if (data is Map) {
          embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
        }
        if (embed != null && embed.type == kMediaEmbedType) {
          final block = decodeMediaEmbed(embed.data, itemId: _item.id);
          if (block != null) return (embed, block);
        }
        return null;
      }
      pos += len;
    }
    return null;
  }

  Future<void> _handleRemovedMedia(
    ({int offset, Embeddable embed, Block block}) removed,
  ) async {
    final quill = _quill;
    if (!mounted || quill == null) return;
    final ok = await _confirmDeleteMedia(removed.block);
    if (!mounted) return;
    if (ok) {
      _collapseLineAfterDelete(removed.offset);
      _showDeleted(removed.block);
      await _save();
      return;
    }
    // «خیر»: چیپ به جای خودش برمی‌گردد.
    final q = _quill;
    if (q == null) return;
    final index = removed.offset.clamp(0, q.document.length - 1);
    _runInternal(() {
      q.replaceText(
        index,
        0,
        removed.embed,
        TextSelection.collapsed(offset: index + 1),
      );
    });
    await _save();
  }

  /// اگر بعد از حذف چیپ، خط خالی مانده باشد، خط برداشته می‌شود تا جای خالی نماند.
  void _collapseLineAfterDelete(int index) {
    final quill = _quill;
    if (quill == null) return;
    final docLen = quill.document.length;
    final lines = _DocLine.parse(quill.document);
    _DocLine? target;
    for (final line in lines) {
      // فقط خطی که واقعاً خالی است (فقط خط‌شکن دارد)؛ خطِ چیپ‌دار خالی نیست.
      if (line.length == 1 &&
          index >= line.start &&
          index < line.start + line.length) {
        target = line;
        break;
      }
    }
    if (target == null) return;
    // آخرین خط سند را نمی‌شود حذف کرد؛ خط خالی وسط یا اول برداشته می‌شود.
    if (target.start + 1 >= docLen) {
      if (target.start == 0) return;
      _runInternal(
        () => quill.replaceText(target!.start - 1, 1, '', null),
      );
      return;
    }
    _runInternal(() => quill.replaceText(target!.start, 1, '', null));
  }

  void _showDeleted(Block block) {
    if (!mounted) return;
    final label = switch (block.kind) {
      BlockKind.file => 'فایل',
      BlockKind.voice => 'ویس',
      BlockKind.link => 'لینک',
      BlockKind.sheet => 'جدول',
      BlockKind.sketch => 'طرح',
      _ => 'مورد',
    };
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('$label حذف شد'),
          duration: const Duration(milliseconds: 1200),
        ),
      );
  }

  /// پنجرهٔ قشنگ تأیید حذف مدیا با نام مورد.
  Future<bool> _confirmDeleteMedia(Block block) async {
    final label = switch (block.kind) {
      BlockKind.file => 'فایل',
      BlockKind.voice => 'ویس',
      BlockKind.link => 'لینک',
      BlockKind.sheet => 'جدول',
      BlockKind.sketch => 'طرح',
      _ => 'مورد',
    };
    final customLabel = ((block.data['label'] as String?) ?? '').trim();
    final title = switch (block.kind) {
      BlockKind.file => customLabel.isNotEmpty
          ? customLabel
          : ((block.data['name'] as String?) ?? 'پیوست'),
      BlockKind.sheet => 'جدول',
      BlockKind.sketch => 'طرح',
      BlockKind.voice => 'ویس',
      BlockKind.link => 'لینک',
      _ => 'مورد',
    };
    final color = switch (block.kind) {
      BlockKind.file => const Color(0xFFC0392B),
      BlockKind.voice => const Color(0xFF128C7E),
      BlockKind.link => const Color(0xFF2F8FD0),
      BlockKind.sheet => const Color(0xFF1F7A4D),
      BlockKind.sketch => const Color(0xFF7C4DBE),
      _ => AppTheme.primary,
    };
    final icon = switch (block.kind) {
      BlockKind.file => Icons.attach_file,
      BlockKind.voice => Icons.mic_none,
      BlockKind.link => Icons.link,
      BlockKind.sheet => Icons.grid_on,
      BlockKind.sketch => Icons.gesture,
      _ => Icons.delete_outline,
    };
    final result = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.35),
      builder: (dialogContext) => Dialog(
        backgroundColor: AppTheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(26)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 54,
                height: 54,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: color, size: 26),
              ),
              const SizedBox(height: 14),
              Text(
                'حذف $label؟',
                style: const TextStyle(
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                  color: AppTheme.ink,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '«$title» از سند حذف شود؟',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  height: 1.7,
                  color: AppTheme.subtle,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => Navigator.pop(dialogContext, false),
                      child: const Text('خیر'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFB0605A),
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () => Navigator.pop(dialogContext, true),
                      child: const Text('بله'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return result ?? false;
  }

  // ---------------------------------------------------------------------------
  // اینتر روی تسک خالی: همان خط عادی می‌شود

  void _handleEmptyTaskEnter() {
    final quill = _quill;
    if (quill == null) return;
    final selection = quill.selection;
    if (!selection.isValid || !selection.isCollapsed) return;
    final cursor = selection.baseOffset;
    final lines = _DocLine.parse(quill.document);
    var index = -1;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (cursor >= line.start && cursor < line.start + line.length) {
        index = i;
        break;
      }
    }
    if (index <= 0) return;
    final line = lines[index];
    final prev = lines[index - 1];
    if (!line.isTask || line.contentLength != 0 || cursor != line.start) {
      return;
    }
    if (!prev.isTask || prev.contentLength != 0) return;

    _runInternal(() {
      // خط تسک خالی قبلی و این خط یکی می‌شوند و خط عادی می‌شود.
      quill.replaceText(
        line.start - 1,
        1,
        '',
        TextSelection.collapsed(offset: line.start - 1),
      );
      quill.formatText(
        prev.start,
        1,
        Attribute.clone(Attribute.unchecked, null),
      );
    });
  }

  // ---------------------------------------------------------------------------
  // ذخیره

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

    if (!mounted) return;
    setState(() {
      _item = saved;
      _oldBlocks = savedBlocks;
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
    final quill = _quill;
    final discard = _openedEmpty &&
        quill != null &&
        _title.text.trim().isEmpty &&
        _docIsEmpty(quill.document);
    if (discard) {
      await Services.items.deleteForever(_item.id);
    } else {
      await _save();
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// سند هیچ متن و چیپی ندارد (فقط خط‌شکن).
  bool _docIsEmpty(Document doc) {
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        if (data.replaceAll('\n', '').isNotEmpty) return false;
      } else {
        return false;
      }
    }
    return true;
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

  /// بک‌اسپیس روی خط تسکِ خالی: فقط حالت تسک از خط برداشته می‌شود و خط سر
  /// جای خودش می‌ماند؛ نه این‌که خط با خط قبل یکی شود و نشانگر به خط قبل بپرد.
  bool _handleReplaceText(
    QuillController controller,
    int index,
    int len,
    Object? data,
  ) {
    if (len != 1 || data is! String || data.isNotEmpty) return true;
    if (index < 0 || index >= controller.document.length) return true;
    _DocLine? taskLine;
    for (final line in _DocLine.parse(controller.document)) {
      final startsHere =
          line.start == index + 1 || (index == 0 && line.start == 0);
      if (startsHere &&
          line.isTask &&
          line.length == 1 &&
          line.contentLength == 0) {
        taskLine = line;
        break;
      }
    }
    if (taskLine == null) return true;
    final start = taskLine.start;
    _runInternal(() {
      controller.formatText(
        start,
        1,
        Attribute.clone(Attribute.unchecked, null),
      );
      controller.updateSelection(
        TextSelection.collapsed(offset: start),
        ChangeSource.local,
      );
      // حالت تسک نباید در toggledStyle بماند تا دکمهٔ تسک خاموش شود.
      final rest = Map<String, Attribute>.from(
        controller.toggledStyle.attributes,
      )..remove('list');
      controller.toggledStyle = Style.attr(rest);
    });
    _editorFocus.requestFocus();
    return false;
  }

  /// خط فعلی (خطی که نشانگر در آن است) واقعاً تسک است یا نه؛ از خود سند
  /// خوانده می‌شود، نه از حالت موقت toggledStyle.
  bool _selectionLineIsTask(QuillController quill) {
    final selection = quill.selection;
    if (!selection.isValid) return false;
    final offset = selection.baseOffset.clamp(0, quill.document.length - 1);
    for (final line in _DocLine.parse(quill.document)) {
      if (offset >= line.start && offset < line.start + line.length) {
        return line.isTask;
      }
    }
    return false;
  }

  /// اگر دکمهٔ تسک در toggledStyle روشن مانده ولی خط واقعاً تسک نیست،
  /// خاموشش می‌کند تا دکمه و تایپ بعدی با خط هم‌خوان باشند.
  void _clearStaleTaskToggle(QuillController quill) {
    if (!quill.toggledStyle.containsKey('list')) return;
    if (_selectionLineIsTask(quill)) return;
    final rest = Map<String, Attribute>.from(quill.toggledStyle.attributes)
      ..remove('list');
    quill.toggledStyle = Style.attr(rest);
  }

  /// دکمهٔ تسک:
  /// - خط تسک → متن عادی.
  /// - خط عادیِ بی‌چیپ: نشانگر اول خط (یا انتخاب چندخطی) → همان خط(ها)
  ///   تسک؛ وگرنه یک خط تسکِ خالی بعد از خط فعلی.
  /// - خطی که چیپ مدیا دارد هیچ‌وقت تسک نمی‌شود و پیامی هم نمی‌دهد؛ از هر جای
  ///   خط که نشانگر باشد، یک خط تسکِ خالی بعد از آن ساخته می‌شود.
  void _toggleTaskLine() {
    final quill = _quill;
    if (quill == null) return;
    _clearStaleTaskToggle(quill);
    final selection = quill.selection;
    if (!selection.isValid) return;
    final doc = quill.document;
    final offset = selection.baseOffset.clamp(0, doc.length - 1);
    final current = _lineAt(doc, offset);
    if (current == null) return;

    final isTask = current.isTask;
    final currentHasMedia = _rangeHasMediaEmbed(
      doc,
      current.start,
      current.start + current.length,
    );

    if (!isTask) {
      // خط دارای چیپ مدیا هرگز تسک نمی‌شود (حتی با نشانگر اول خط یا انتخاب
      // چندخطی)؛ فقط خط تسک خالی بعد از آن ساخته می‌شود.
      if (currentHasMedia) {
        _insertTaskLineAfter(current);
        _editorFocus.requestFocus();
        return;
      }
      if (!selection.isCollapsed) {
        final lines = _DocLine.parse(doc);
        final rangeHasMedia = lines.any(
          (l) =>
              l.start < selection.end &&
              l.start + l.length > selection.start &&
              _rangeHasMediaEmbed(doc, l.start, l.start + l.length),
        );
        if (!rangeHasMedia) {
          _runInternal(() {
            quill.formatSelection(Attribute.unchecked);
          });
          _editorFocus.requestFocus();
          return;
        }
        _insertTaskLineAfter(current);
        _editorFocus.requestFocus();
        return;
      }
      if (selection.baseOffset == current.start) {
        _runInternal(() {
          quill.formatSelection(Attribute.unchecked);
        });
        _editorFocus.requestFocus();
        return;
      }
      _insertTaskLineAfter(current);
      _editorFocus.requestFocus();
      return;
    }

    _runInternal(() {
      quill.formatSelection(Attribute.clone(Attribute.unchecked, null));
    });
    _editorFocus.requestFocus();
  }

  /// یک خط تسکِ خالی بعد از خط [current] می‌سازد و نشانگر را داخل آن می‌گذارد.
  void _insertTaskLineAfter(_DocLine current) {
    final quill = _quill;
    if (quill == null) return;
    // جای خط‌شکنِ خط فعلی؛ درج قبل از آن خط خالیِ تازه را بعد از خط فعلی
    // می‌سازد (حتی وقتی خط فعلی، خط آخر سند باشد).
    final last = current.start + current.length - 1;
    if (last < 0 || last >= quill.document.length) return;
    final attrs = _attrsAt(quill.document, last);
    final hasAlign = attrs['align'] != null;
    final hasLineHeight = attrs['line-height'] != null;
    _runInternal(() {
      quill.replaceText(
        last,
        0,
        '\n',
        TextSelection.collapsed(offset: last + 1),
      );
      // تراز و فاصلهٔ خط فعلی روی خط‌شکن خودش بماند.
      if (hasAlign) {
        quill.formatText(
          last,
          0,
          Attribute.clone(Attribute.align, attrs['align']),
        );
      }
      if (hasLineHeight) {
        quill.formatText(
          last,
          0,
          Attribute.clone(Attribute.lineHeight, attrs['line-height']),
        );
      }
      // خط خالی تازه فقط تسک باشد؛ اینجا طول ۰ لازم است تا ویژگی فقط
      // روی خط‌شکنِ همین خط بنشیند و به خط بعدی سرایت نکند.
      if (hasAlign) {
        quill.formatText(
          last + 1,
          0,
          Attribute.clone(Attribute.align, null),
        );
      }
      if (hasLineHeight) {
        quill.formatText(
          last + 1,
          0,
          Attribute.clone(Attribute.lineHeight, null),
        );
      }
      quill.formatText(last + 1, 0, Attribute.unchecked);
    });
  }

  /// آیا در این جایگاه سند یک چیپ مدیا نشسته است؟
  bool _isMediaEmbedAt(Document doc, int offset) {
    if (offset < 0) return false;
    var pos = 0;
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final len = (op.length ?? 0).toInt();
      if (offset >= pos && offset < pos + len) {
        final data = op.data;
        Embeddable? embed;
        if (data is Embeddable) {
          embed = data;
        } else if (data is Map) {
          embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
        }
        return embed != null && embed.type == kMediaEmbedType;
      }
      pos += len;
    }
    return false;
  }

  /// خطی که جایگاه [offset] در آن است.
  _DocLine? _lineAt(Document doc, int offset) {
    for (final line in _DocLine.parse(doc)) {
      if (offset >= line.start && offset < line.start + line.length) {
        return line;
      }
    }
    return null;
  }

  /// آیا در بازهٔ [start, end) چیپ مدیا هست؟
  bool _rangeHasMediaEmbed(Document doc, int start, int end) {
    if (end <= start) return false;
    var pos = 0;
    for (final op in doc.toDelta().toList()) {
      if (!op.isInsert) continue;
      final len = (op.length ?? 0).toInt();
      if (pos + len > start && pos < end) {
        final data = op.data;
        Embeddable? embed;
        if (data is Embeddable) {
          embed = data;
        } else if (data is Map) {
          embed = Embeddable.fromJson(Map<String, dynamic>.from(data));
        }
        if (embed != null && embed.type == kMediaEmbedType) return true;
      }
      pos += len;
    }
    return false;
  }

  /// درج چیپ مدیا (فایل، ویس، لینک، شیت، طرح).
  ///
  /// چیپ هیچ‌وقت داخل خط تسک نمی‌رود: اگر نشانگر روی خط تسک باشد، چیپ در یک
  /// خط تازه درست بعد از همان تسک می‌نشیند. روی خط عادی، اگر [breakAfterMedia]
  /// روشن باشد و نشانگر دقیقاً بعد از یک چیپ باشد، اول یک خط تازه باز می‌شود تا
  /// چیپ خط خودش را داشته باشد و بعد از باز شدن دوبارهٔ سند هم جابه‌جا نشود.
  void _insertMediaChip(Block media, {bool breakAfterMedia = false}) {
    final quill = _quill!;
    final index = _cursorIndex;
    final doc = quill.document;
    final line = _lineAt(doc, index);
    if (line != null && line.isTask) {
      final embedJson = encodeMediaBlock(media).toJson();
      if (line.length == 1) {
        // خط تسکِ خالی (مثل خط خالیِ بعد از اینتر): خط عادی می‌شود و چیپ
        // همان‌جا می‌نشیند تا خط خالی اضافه نماند و بعد از باز شدن جابه‌جا نشود.
        _runInternal(() {
          quill.replaceText(
            line.start,
            0,
            encodeMediaBlock(media),
            TextSelection.collapsed(offset: line.start + 1),
          );
          quill.formatText(
            line.start + 1,
            1,
            Attribute.clone(Attribute.unchecked, null),
          );
        });
        return;
      }
      final newlineAt = line.start + line.length - 1;
      final lineAttrs = _attrsAt(doc, newlineAt);
      if (newlineAt == doc.length - 1) {
        // تسک آخرین خط سند است: نمی‌شود بعد از خط‌شکن آخر چیزی درج کرد، پس
        // خط‌شکن تسک با همان ویژگی‌ها دوباره گذاشته می‌شود و بعد چیپ روی خط
        // تازهٔ بعد از آن می‌نشیند.
        final change = Delta()
          ..retain(newlineAt)
          ..delete(1)
          ..insert('\n', lineAttrs.isEmpty ? null : lineAttrs)
          ..insert(embedJson)
          ..insert('\n');
        _runInternal(
          () => quill.compose(
            change,
            TextSelection.collapsed(offset: newlineAt + 2),
            ChangeSource.local,
          ),
        );
        return;
      }
      // بعد از خط‌شکن تسک: چیپ روی خط خودش، بدون ویژگی تسک.
      final at = line.start + line.length;
      final change = Delta()
        ..retain(at)
        ..insert(embedJson)
        ..insert('\n');
      _runInternal(
        () => quill.compose(
          change,
          TextSelection.collapsed(offset: at + 1),
          ChangeSource.local,
        ),
      );
      return;
    }
    _runInternal(() {
      var at = index;
      if (breakAfterMedia &&
          at > 0 &&
          _isMediaEmbedAt(quill.document, at - 1)) {
        quill.replaceText(
          at,
          0,
          '\n',
          TextSelection.collapsed(offset: at + 1),
        );
        at += 1;
      }
      quill.replaceText(
        at,
        0,
        encodeMediaBlock(media),
        TextSelection.collapsed(offset: at + 1),
      );
    });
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
    if (kind == BlockKind.sheet) {
      // اول ویرایشگر تمام‌صفحهٔ جدول باز می‌شود؛ با «تمام» چیپ در متن می‌آید.
      final result = await showSheetEditor(context, {
        'rows': [
          ['', '', ''],
          ['', '', ''],
          ['', '', ''],
        ],
        'selectedColumn': 0,
      });
      if (result == null || !mounted) return;
      _insertMediaChip(_newBlock(kind, data: result));
      await _save();
      return;
    }
    if (kind == BlockKind.sketch) {
      // اول حالت طراحی تمام‌صفحه باز می‌شود؛ با «تمام» چیپ در متن می‌آید.
      final result = await showSketchEditor(context, const <SketchStroke>[]);
      if (result == null || !mounted) return;
      _insertMediaChip(
        _newBlock(kind, data: {
          'strokes': result.map((stroke) => stroke.toJson()).toList(),
        }),
      );
      await _save();
      return;
    }
    _insertMediaChip(_newBlock(kind));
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
    final block = _newBlock(
      BlockKind.file,
      data: {
        'fileId': record.id,
        'name': record.originalName,
        'ext': record.ext,
        'size': record.size,
      },
    );
    _insertMediaChip(block, breakAfterMedia: true);
    await _save();
    if (!mounted) return;
    // همان لحظهٔ پیوست، نام دلخواه پرسیده می‌شود؛ خالی یا انصراف یعنی
    // همان نام اصلی فایل بماند.
    final label = await showFileLabelDialog(
      context,
      current: '',
      originalName: record.originalName,
    );
    if (label == null || label.isEmpty || !mounted) return;
    await _setMediaLabel(block.id, record.id, label);
  }

  /// نام دلخواه یک چیپ فایل/عکس را ذخیره می‌کند؛ هم در بلوک سند و هم در
  /// رکورد فایل، تا کتابخانه و جستجو هم همان نام را نشان بدهند.
  Future<void> _setMediaLabel(
    String blockId,
    String? fileId,
    String label,
  ) async {
    final block = _mediaBlock(blockId);
    if (block == null) return;
    final data = Map<String, dynamic>.from(block.data);
    final clean = label.trim();
    if (clean.isEmpty) {
      data.remove('label');
    } else {
      data['label'] = clean;
    }
    _updateMediaData(blockId, data);
    if (fileId != null) {
      await Services.files.rename(fileId, clean);
    }
    await _save();
  }

  /// دیالوگ دو خانه‌ای لینک: «متن لینک» و «آدرس».
  Future<void> _addLinkBlock() async {
    final titleController = TextEditingController();
    final urlController = TextEditingController();
    final input = await showDialog<({String title, String url})>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('افزودن لینک'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'متن لینک',
                hintText: 'مثلاً سایت من',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlController,
              keyboardType: TextInputType.url,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'آدرس',
                hintText: 'https://example.com',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, (
              title: titleController.text.trim(),
              url: urlController.text.trim(),
            )),
            child: const Text('افزودن'),
          ),
        ],
      ),
    );
    if (input == null) return;
    final raw = input.url;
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
    final title = input.title.isEmpty ? uri.host : input.title;

    _insertMediaChip(
      _newBlock(
        BlockKind.link,
        data: {'url': uri.toString(), 'title': title},
      ).copyWith(text: title),
    );
    await _save();
  }

  Future<void> _addVoiceBlock() async {
    final result = await showSoftSheet<
      ({String path, int durationMs, List<double> levels})
    >(context, (_) => const _VoiceRecordSheet(), rounded: false);
    if (result == null) return;
    _insertMediaChip(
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

  /// همهٔ جایگاه‌های embed با شناسهٔ بلوک در سند.
  List<int> _embedIndexes(String blockId) {
    final quill = _quill;
    if (quill == null) return const [];
    final result = <int>[];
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
        if (block != null && block.id == blockId) result.add(index);
      }
      index += 1;
    }
    return result;
  }

  /// جایگاه اول embed با شناسهٔ بلوک در سند.
  int? _embedIndex(String blockId) {
    final indexes = _embedIndexes(blockId);
    return indexes.isEmpty ? null : indexes.first;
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
    final indexes = _embedIndexes(blockId);
    final block = _mediaBlock(blockId);
    if (quill == null || indexes.isEmpty || block == null) return;
    final updated = block.copyWith(data: data);
    final embed = encodeMediaBlock(updated);
    // جایگزینی اتمیک: همهٔ نسخه‌های تکراری حذف و فقط یکی در جای اولی
    // گذاشته می‌شود؛ دیگر چیپ تکراری نمی‌ماند و خط جابه‌جا نمی‌شود.
    _runInternal(() {
      final delta = Delta();
      var cursor = 0;
      for (var i = 0; i < indexes.length; i++) {
        final idx = indexes[i];
        delta.retain(idx - cursor);
        delta.delete(1);
        if (i == 0) delta.insert(embed.toJson());
        cursor = idx + 1;
      }
      quill.compose(delta, quill.selection, ChangeSource.local);
    });
  }

  /// لمس طولانی روی چیپ مدیا: برای فایل کادر گزینه‌ها (تغییر نام برچسب،
  /// حذف) و برای بقیه همان تأیید حذف.
  Future<void> _handleMediaLongPress(Block block) async {
    if (block.kind != BlockKind.file) {
      await _deleteMediaWithConfirm(block.id);
      return;
    }
    HapticFeedback.mediumImpact();
    final blockLabel = ((block.data['label'] as String?) ?? '').trim();
    final blockName = ((block.data['name'] as String?) ?? '').trim();
    await showActionSheet(
      context,
      title: blockLabel.isNotEmpty
          ? blockLabel
          : (blockName.isNotEmpty ? blockName : 'پیوست'),
      actions: [
        SheetAction(
          icon: Icons.edit_outlined,
          label: 'تغییر نام برچسب',
          onTap: () => _renameMediaBlock(block),
        ),
        SheetAction(
          icon: Icons.delete_outline,
          label: 'حذف',
          destructive: true,
          onTap: () => _deleteMediaWithConfirm(block.id),
        ),
      ],
    );
  }

  /// نام دلخواه چیپ فایل را می‌پرسد و در بلوک و رکورد فایل ذخیره می‌کند.
  Future<void> _renameMediaBlock(Block block) async {
    final fileId = block.fileId;
    final record = fileId == null ? null : await Services.files.byId(fileId);
    if (!mounted) return;
    final custom = ((block.data['label'] as String?) ?? '').trim();
    final fromBlock = ((block.data['name'] as String?) ?? '').trim();
    final original = fromBlock.isNotEmpty
        ? fromBlock
        : (record?.originalName ?? '');
    final label = await showFileLabelDialog(
      context,
      current: custom.isNotEmpty ? custom : (record?.label ?? ''),
      originalName: original,
    );
    if (label == null || !mounted) return;
    await _setMediaLabel(block.id, fileId, label);
  }

  /// حذف چیپ با تأیید: اول حذف می‌شود تا «بله» فوری اثر کند؛ با «خیر»
  /// همان چیپ سر جایش برمی‌گردد.
  Future<void> _deleteMediaWithConfirm(String blockId) async {
    final quill = _quill;
    final block = _mediaBlock(blockId);
    final index = _embedIndex(blockId);
    if (quill == null || block == null || index == null) return;
    if (_deletingMedia.contains(blockId)) return;
    _deletingMedia.add(blockId);
    final embed = encodeMediaBlock(block);
    _runInternal(() => quill.replaceText(index, 1, '', null));
    final ok = await _confirmDeleteMedia(block);
    _deletingMedia.remove(blockId);
    if (!mounted) return;
    if (ok) {
      _collapseLineAfterDelete(index);
      _showDeleted(block);
      await _save();
      return;
    }
    final q = _quill;
    if (q == null) return;
    final back = index.clamp(0, q.document.length - 1);
    _runInternal(
      () => q.replaceText(
        back,
        0,
        embed,
        TextSelection.collapsed(offset: back + 1),
      ),
    );
    await _save();
  }

  // ---------------------------------------------------------------------------
  // یادآورها (تسک و متن)

  /// پیدا کردن embed یادآور با نوع و شناسه؛ جایگاه و داده را برمی‌گرداند.
  ({int index, Map<String, dynamic> data})? _findEmbed({
    required String type,
    required String id,
  }) {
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
      if (embed != null && embed.type == type) {
        final map = decodeReminderEmbed(embed.data);
        if (map != null && map['id'] == id) {
          return (index: index, data: map);
        }
      }
      index += 1;
    }
    return null;
  }

  ({int index, Map<String, dynamic> data})? _reminderInRange(
    int start,
    int end,
  ) {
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
      if (embed != null &&
          embed.type == kTaskReminderEmbedType &&
          index >= start &&
          index < end) {
        final map = decodeReminderEmbed(embed.data);
        if (map != null) return (index: index, data: map);
      }
      index += 1;
    }
    return null;
  }

  /// دکمهٔ ساعت نوار ابزار: یادآور خط تسک زیر مکان‌نما.
  Future<void> _pickReminderForCurrentTask() async {
    final quill = _quill;
    if (quill == null) return;
    final cursor = _cursorIndex;
    final lines = _DocLine.parse(quill.document);
    _DocLine? line;
    for (final candidate in lines) {
      if (cursor >= candidate.start &&
          cursor < candidate.start + candidate.length) {
        line = candidate;
        break;
      }
    }
    if (line == null || !line.isTask) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('مکان‌نما را روی یک خط تسک بگذار')),
      );
      return;
    }

    final existing = _reminderInRange(line.start, line.start + line.length);
    final id = (existing?.data['id'] as String?) ?? newId();
    final currentAt = (existing?.data['at'] as num?)?.toInt() ?? 0;
    final currentRepeat = (existing?.data['repeat'] as String?) ?? '';

    if (existing == null) {
      // آخر خط تسک، بعد از متن (سمت چپ متن).
      final insertAt = line.start + line.length - 1;
      _runInternal(() {
        quill.replaceText(
          insertAt,
          0,
          encodeTaskReminder(id: id, at: 0, repeat: ''),
          null,
        );
      });
    }

    final value = await pickReminder(
      context,
      current: currentAt > 0 ? DualDate.fromMs(currentAt) : null,
      repeat: currentRepeat,
    );
    if (!mounted) return;
    if (value == null) {
      if (existing == null) {
        final added = _findEmbed(type: kTaskReminderEmbedType, id: id);
        if (added != null) {
          _runInternal(() => quill.replaceText(added.index, 1, '', null));
        }
      }
      return;
    }
    final found = _findEmbed(type: kTaskReminderEmbedType, id: id);
    if (found == null) return;
    _runInternal(() {
      quill.replaceText(
        found.index,
        1,
        encodeTaskReminder(
          id: id,
          at: DualDate.toMs(value.at),
          repeat: value.repeat,
        ),
        null,
      );
    });
    _editorFocus.requestFocus();
    await _save();
  }

  /// ویرایش یادآور تسکی که روی آیکون ساعتش زده شده.
  Future<void> _editTaskReminder(Map<String, dynamic> data) async {
    final quill = _quill;
    final id = data['id'] as String?;
    if (quill == null || id == null) return;
    final at = (data['at'] as num?)?.toInt() ?? 0;
    final value = await pickReminder(
      context,
      current: at > 0 ? DualDate.fromMs(at) : null,
      repeat: (data['repeat'] as String?) ?? '',
    );
    if (value == null || !mounted) return;
    final found = _findEmbed(type: kTaskReminderEmbedType, id: id);
    if (found == null) return;
    _runInternal(() {
      quill.replaceText(
        found.index,
        1,
        encodeTaskReminder(
          id: id,
          at: DualDate.toMs(value.at),
          repeat: value.repeat,
        ),
        null,
      );
    });
    await _save();
  }

  // ---------------------------------------------------------------------------
  // تنظیمات متن

  void _toggleInline(Attribute attribute, bool active) {
    final quill = _quill;
    if (quill == null) return;
    _runInternal(() {
      quill.formatSelection(
        active ? Attribute.clone(attribute, null) : attribute,
      );
    });
    _editorFocus.requestFocus();
  }

  void _applyAttr(Attribute attribute) {
    final quill = _quill;
    if (quill == null) return;
    _runInternal(() => quill.formatSelection(attribute));
    _editorFocus.requestFocus();
  }

  Widget _buildTextPanel(QuillController quill) {
    return ListenableBuilder(
      listenable: quill,
      builder: (context, _) {
        final attrs = rawAttributes(quill.getSelectionStyle().attributes);
        final underline = attrs['underline'] == true;
        final align = attrs['align'] as String?;

        return TextFieldTapRegion(
          child: Container(
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            decoration: BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: const Color(0xFFEDEBE5)),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x140E2418),
                  blurRadius: 14,
                  offset: Offset(0, 5),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ردیف یک: زیرخط | تراز | رنگ.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _formatButton(
                        icon: Icons.format_underlined,
                        tooltip: 'زیرخط‌دار',
                        selected: underline,
                        onTap: () =>
                            _toggleInline(Attribute.underline, underline),
                      ),
                      _panelDivider(),
                      // در RTL مقدار left همان start (راست) را می‌دهد؛ پس
                      // دکمه‌های راست/چپ باید برعکس مقدار بدهند.
                      _formatButton(
                        icon: Icons.format_align_right,
                        tooltip: 'راست‌چین',
                        selected: align == 'left' || align == null,
                        onTap: () => _applyAttr(
                          Attribute.clone(Attribute.align, 'left'),
                        ),
                      ),
                      _formatButton(
                        icon: Icons.format_align_center,
                        tooltip: 'وسط‌چین',
                        selected: align == 'center',
                        onTap: () => _applyAttr(
                          Attribute.clone(Attribute.align, 'center'),
                        ),
                      ),
                      _formatButton(
                        icon: Icons.format_align_left,
                        tooltip: 'چپ‌چین',
                        selected: align == 'right',
                        onTap: () => _applyAttr(
                          Attribute.clone(Attribute.align, 'right'),
                        ),
                      ),
                      _panelDivider(),
                      _formatButton(
                        icon: Icons.palette_outlined,
                        tooltip: 'رنگ متن',
                        selected: false,
                        onTap: _showColorPalette,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// پالت رنگ کوچک؛ با انتخاب رنگ روی متن اعمال می‌شود.
  void _showColorPalette() {
    final quill = _quill;
    if (quill == null) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final current = rawAttributes(
          quill.getSelectionStyle().attributes,
        )['color'] as String?;
        return Dialog(
          backgroundColor: AppTheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'رنگ متن',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    for (final swatch in _textColors)
                      GestureDetector(
                        onTap: () {
                          Navigator.pop(dialogContext);
                          _applyAttr(Attribute.clone(Attribute.color, swatch));
                        },
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: _hexColor(swatch),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: current == swatch
                                  ? const Color(0xFF1B1D24)
                                  : Colors.white,
                              width: current == swatch ? 2.4 : 1.6,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextButton.icon(
                  onPressed: () {
                    Navigator.pop(dialogContext);
                    _applyAttr(Attribute.clone(Attribute.color, null));
                  },
                  icon: const Icon(Icons.format_color_reset, size: 16),
                  label: const Text('رنگ پیش‌فرض'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _panelDivider() => Container(
    width: 1,
    height: 20,
    margin: const EdgeInsets.symmetric(horizontal: 4),
    color: const Color(0xFFE6E1D6),
  );

  static const List<String> _textColors = [
    '#2B332E',
    '#9E5B52',
    '#A8754F',
    '#9C8558',
    '#5C8970',
    '#4F9189',
    '#5C7196',
    '#6A8EAE',
    '#8B75B0',
    '#A07094',
  ];

  Color _hexColor(String hex) {
    final cleaned = hex.replaceAll('#', '');
    final value = int.tryParse(cleaned, radix: 16);
    if (value == null) return AppTheme.ink;
    return Color(cleaned.length <= 6 ? 0xFF000000 | value : value);
  }

  Widget _formatButton({
    required IconData icon,
    required String tooltip,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          margin: const EdgeInsets.symmetric(horizontal: 0.5),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? AppTheme.primarySoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected ? AppTheme.primary : Colors.transparent,
            ),
          ),
          child: Icon(
            icon,
            size: 17,
            color: selected ? AppTheme.primary : AppTheme.ink,
          ),
        ),
      ),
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
            const SheetGrabber(),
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
              leading: const Icon(Icons.arrow_upward),
              title: const Text('بردن خط فعلی به بالا'),
              subtitle: Text(
                'خطی که نشانگر در آن است با خط بالایی جابه‌جا می‌شود',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _moveCurrentLine(-1);
              },
            ),
            ListTile(
              leading: const Icon(Icons.arrow_downward),
              title: const Text('بردن خط فعلی به پایین'),
              subtitle: Text(
                'خطی که نشانگر در آن است با خط پایینی جابه‌جا می‌شود',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onTap: () {
                Navigator.pop(sheetContext);
                _moveCurrentLine(1);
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
            const SheetGrabber(),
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
      fontFamily: 'Vazirmatn',
      fontFamilyFallback: ['Tahoma'],
    );
    const paragraph = DefaultTextBlockStyle(
      textStyle,
      HorizontalSpacing(0, 0),
      VerticalSpacing(2, 2),
      VerticalSpacing(0, 0),
      null,
    );
    // فاصلهٔ سمت راست برای شمردن شماره و چک‌باکس تسک‌ها.
    const list = DefaultListBlockStyle(
      textStyle,
      HorizontalSpacing(58, 0),
      VerticalSpacing(2, 2),
      VerticalSpacing(0, 0),
      null,
      null,
    );
    return const DefaultStyles(
      paragraph: paragraph,
      lists: list,
      underline: TextStyle(decoration: TextDecoration.underline),
    );
  }

  TextStyle _customStyle(Attribute attribute) {
    if (attribute.key == 'searchhl') {
      return const TextStyle(
        backgroundColor: Color(0xFFFFE58A),
        fontWeight: FontWeight.w700,
      );
    }
    return const TextStyle();
  }

  /// شماره و چک‌باکس کنار هر تسک؛ از لبهٔ راست: اول شماره، بعد چک‌باکس.
  Widget? _taskLeading(Node node, LeadingConfig config) {
    if (config.attribute != Attribute.unchecked &&
        config.attribute != Attribute.checked) {
      return null;
    }
    final quill = _quill;
    if (quill == null) return null;
    final ordinal = _taskOrdinalFor(node.documentOffset);
    final fs = _fontSizeForOffset(node.documentOffset);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 2, end: 4),
      child: SizedBox(
        height: fs * 1.9,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
          Container(
            width: 19,
            height: 19,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppTheme.gold.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: Text(
              DualDate.persianDigits('$ordinal'),
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF8A7248),
                height: 1.2,
              ),
            ),
          ),
          const SizedBox(width: 5),
          GestureDetector(
            onTap: (config.enabled ?? true)
                ? () => config.onCheckboxTap(!config.value)
                : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 19,
              height: 19,
              decoration: BoxDecoration(
                color: config.value ? AppTheme.primary : Colors.white,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: config.value
                      ? AppTheme.primary
                      : AppTheme.primary.withValues(alpha: 0.4),
                  width: 1.5,
                ),
              ),
              child: config.value
                  ? const Icon(Icons.check, size: 13, color: Colors.white)
                  : null,
            ),
          ),
          ],
        ),
      ),
    );
  }

  /// اندازهٔ قلم متنِ خطی که چیپ در آن نشسته؛ چیپ هم‌اندازهٔ همان خط می‌شود.
  double _fontSizeForOffset(int offset) {
    final quill = _quill;
    if (quill == null) return 15.5;
    final ops = quill.document.toDelta().toList();
    // اول شمارهٔ خطِ جایگاه را پیدا کن.
    var pos = 0;
    var line = 0;
    for (final op in ops) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        final end = pos + data.length;
        if (offset >= pos && offset < end) {
          for (var i = 0; i < offset - pos; i++) {
            if (data[i] == '\n') line++;
          }
          pos = end;
          break;
        }
        for (var i = 0; i < data.length; i++) {
          if (data[i] == '\n') line++;
        }
        pos = end;
      } else {
        if (offset == pos) {
          pos += 1;
          break;
        }
        pos += 1;
      }
    }
    // حالا اندازهٔ اولین متن دارای size در همان خط را بردار.
    var currentLine = 0;
    for (final op in ops) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        for (var i = 0; i <= data.length; i++) {
          final atBreak = i == data.length || data[i] == '\n';
          if (atBreak) {
            if (currentLine == line && i > 0) {
              final attrs = rawAttributes(op.attributes);
              final rawSize = attrs['size'];
              if (rawSize is num) return rawSize.toDouble();
            }
            currentLine++;
          }
        }
      }
    }
    return 15.5;
  }

  /// شمارهٔ ترتیبی تسک (از ۱) بر اساس ترتیب خط‌ها.
  int _taskOrdinalFor(int lineOffset) {
    final quill = _quill;
    if (quill == null) return 1;
    var count = 0;
    for (final line in _DocLine.parse(quill.document)) {
      if (line.start > lineOffset) break;
      if (line.isTask) count++;
    }
    return count < 1 ? 1 : count;
  }

  void _onScroll() {
    if (_scroll.hasClients) {
      final pixels = _scroll.position.pixels;
      // وقتی به پایین اسکرول شد، پنل متن جمع شود تا فضا باز باشد.
      if (_showTextPanel && pixels > _lastScrollPixels + 8) {
        _showTextPanel = false;
      }
      _lastScrollPixels = pixels;
    }
    _updateScrollHints();
  }

  void _updateScrollHints() {
    if (!mounted || !_scroll.hasClients) return;
    final position = _scroll.position;
    final max = position.maxScrollExtent;
    final top = position.pixels > 4;
    final remaining = max - position.pixels;
    final bottom = max > 0 && remaining > 4;
    final goBottom = max > 0 && remaining > 40;
    if (top != _showTopFade ||
        bottom != _showBottomFade ||
        goBottom != _showGoBottom) {
      setState(() {
        _showTopFade = top;
        _showBottomFade = bottom;
        _showGoBottom = goBottom;
      });
    }
  }

  Future<void> _goToBottom() async {
    if (!_scroll.hasClients) return;
    await _scroll.animateTo(
      _scroll.position.maxScrollExtent,
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _contextMenuBuilder(
    BuildContext context,
    QuillRawEditorState rawEditorState,
  ) {
    return TextFieldTapRegion(
      child: AdaptiveTextSelectionToolbar.buttonItems(
        anchors: rawEditorState.contextMenuAnchors,
        buttonItems: rawEditorState.contextMenuButtonItems,
      ),
    );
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
                            padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                            child: TextField(
                              controller: _title,
                              onChanged: (_) => _scheduleSave(),
                              style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                                height: 1.5,
                                color: AppTheme.ink,
                              ),
                              decoration: const InputDecoration(
                                hintText: 'عنوان سند',
                                hintStyle: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: AppTheme.subtle,
                                ),
                                filled: false,
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                contentPadding: EdgeInsets.zero,
                              ),
                            ),
                          ),
                          // خط نرم جداکنندهٔ عنوان از متن سند.
                          Container(
                            height: 1,
                            margin: const EdgeInsets.symmetric(horizontal: 18),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  AppTheme.border.withValues(alpha: 0),
                                  AppTheme.border,
                                  AppTheme.border.withValues(alpha: 0),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: Scrollbar(
                                    controller: _scroll,
                                    thumbVisibility: true,
                                    thickness: 3,
                                    radius: const Radius.circular(4),
                                    interactive: false,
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
                                          28,
                                        ),
                                        checkBoxReadOnly: false,
                                        embedBuilders: [
                                          _MediaEmbedBuilder(
                                            itemId: _item.id,
                                            onChanged: _updateMediaData,
                                            onLongPress: _handleMediaLongPress,
                                            fontSizeAt: _fontSizeForOffset,
                                          ),
                                          _TaskReminderEmbedBuilder(
                                            onTap: _editTaskReminder,
                                          ),
                                          const _LegacyTextAlarmEmbedBuilder(),
                                        ],
                                        customStyles: _quillStyles(),
                                        customStyleBuilder: _customStyle,
                                        // ignore: experimental_member_use
                                        customLeadingBlockBuilder:
                                            _taskLeading,
                                        contextMenuBuilder:
                                            _contextMenuBuilder,
                                      ),
                                    ),
                                  ),
                                ),
                                // سایهٔ محو لبهٔ بالا.
                                if (_showTopFade)
                                  Positioned(
                                    top: 0,
                                    left: 0,
                                    right: 0,
                                    height: 22,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.topCenter,
                                            end: Alignment.bottomCenter,
                                            colors: [
                                              AppTheme.surface,
                                              AppTheme.surface.withValues(
                                                alpha: 0,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                // سایهٔ محو لبهٔ پایین.
                                if (_showBottomFade)
                                  Positioned(
                                    bottom: 0,
                                    left: 0,
                                    right: 0,
                                    height: 26,
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            begin: Alignment.bottomCenter,
                                            end: Alignment.topCenter,
                                            colors: [
                                              AppTheme.surface,
                                              AppTheme.surface.withValues(
                                                alpha: 0,
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                // دکمهٔ شناور رفتن به پایین: فقط وقتی اسکرول مانده.
                                if (_showGoBottom)
                                  PositionedDirectional(
                                    bottom: 10,
                                    end: 12,
                                    child: Material(
                                      color: AppTheme.primary,
                                      shape: const CircleBorder(),
                                      elevation: 3,
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: _goToBottom,
                                        child: const Padding(
                                          padding: EdgeInsets.all(8),
                                          child: Icon(
                                            Icons.keyboard_arrow_down,
                                            size: 22,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (_duplicateTasks.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                      child: DuplicateTaskNotice(tasks: _duplicateTasks),
                    ),
                  if (_showTextPanel) _buildTextPanel(quill),
                  _toolbar(quill),
                ],
              ),
      ),
    );
  }

  Widget _toolbar(QuillController quill) {
    return ListenableBuilder(
      listenable: quill,
      builder: (context, _) {
        final isTaskLine = _selectionLineIsTask(quill);
        final tools = <({
          IconData icon,
          String label,
          VoidCallback onTap,
          bool active,
        })>[
          (
            icon: Icons.text_fields,
            label: 'تنظیمات متن',
            onTap: () => setState(() => _showTextPanel = !_showTextPanel),
            active: _showTextPanel,
          ),
          (
            icon: Icons.mic_none,
            label: 'ویس',
            onTap: _addVoiceBlock,
            active: false,
          ),
          (
            icon: Icons.check_box_outlined,
            label: 'تسک',
            onTap: _toggleTaskLine,
            active: isTaskLine,
          ),
          (
            icon: Icons.alarm_add,
            label: 'یادآور',
            onTap: _pickReminderForCurrentTask,
            active: false,
          ),
          (
            icon: Icons.attach_file,
            label: 'فایل',
            onTap: _addFileBlock,
            active: false,
          ),
          (
            icon: Icons.link,
            label: 'لینک',
            onTap: _addLinkBlock,
            active: false,
          ),
          (
            icon: Icons.grid_on,
            label: 'شیت',
            onTap: () => _addMedia(BlockKind.sheet),
            active: false,
          ),
          (
            icon: Icons.gesture,
            label: 'طرح',
            onTap: () => _addMedia(BlockKind.sketch),
            active: false,
          ),
        ];

        return SafeArea(
          top: false,
          minimum: const EdgeInsets.only(bottom: 24),
          child: TextFieldTapRegion(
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
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: tool.active
                                  ? AppTheme.primarySoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Icon(
                              tool.icon,
                              size: 21,
                              color: tool.active
                                  ? AppTheme.primary
                                  : AppTheme.ink,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// سازندهٔ چیپ درون‌خطی مدیا داخل سند quill.
class _MediaEmbedBuilder extends EmbedBuilder {
  const _MediaEmbedBuilder({
    required this.itemId,
    required this.onChanged,
    required this.onLongPress,
    required this.fontSizeAt,
  });

  final String itemId;
  final void Function(String blockId, Map<String, dynamic> data) onChanged;
  final Future<void> Function(Block block) onLongPress;
  final double Function(int offset) fontSizeAt;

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
    final fs = fontSizeAt(embedContext.node.documentOffset);
    return Transform.translate(
      offset: Offset(0, fs * 0.06),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 1.5),
        child: InlineMediaChip(
          block: block,
          fontSize: fs,
          onChanged: (data) => onChanged(block.id, data),
          onLongPress: () => onLongPress(block),
        ),
      ),
    );
  }
}

/// آیکون ساعت کنار خط تسک یادآوردار.
class _TaskReminderEmbedBuilder extends EmbedBuilder {
  const _TaskReminderEmbedBuilder({required this.onTap});

  final void Function(Map<String, dynamic> data) onTap;

  @override
  String get key => kTaskReminderEmbedType;

  @override
  bool get expanded => false;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) {
    final data = decodeReminderEmbed(embedContext.node.value.data);
    if (data == null) return const SizedBox.shrink();
    final at = (data['at'] as num?)?.toInt() ?? 0;
    final repeat = (data['repeat'] as String?) ?? '';
    final label = at > 0
        ? '${DualDate.dueLabel(DualDate.fromMs(at))}'
              '${repeat.isEmpty ? '' : ' · ${_repeatLabel(repeat)}'}'
        : 'یادآور';
    final fs = embedContext.textStyle.fontSize ?? 15.5;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: Tooltip(
        message: label,
        child: GestureDetector(
          onTap: () => onTap(data),
          child: Icon(Icons.alarm, size: fs * 0.85, color: _alarmColor),
        ),
      ),
    );
  }
}

/// سازگاری با سندهای قدیمی: یادآور درون‌متنی دیگر نمایش داده نمی‌شود.
class _LegacyTextAlarmEmbedBuilder extends EmbedBuilder {
  const _LegacyTextAlarmEmbedBuilder();

  @override
  String get key => kTextAlarmEmbedType;

  @override
  bool get expanded => false;

  @override
  Widget build(BuildContext context, EmbedContext embedContext) =>
      const SizedBox.shrink();
}

String _repeatLabel(String rule) {
  switch (rule) {
    case 'daily':
      return 'هر روز';
    case 'weekly':
      return 'هر هفته';
    case 'monthly':
      return 'هر ماه';
    case 'yearly':
      return 'هر سال';
    default:
      return rule;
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
