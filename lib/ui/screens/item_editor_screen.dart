import 'dart:async';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons, CupertinoTextSelectionToolbarButton;
import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart' hide Block;
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/dates.dart';
import '../../core/highlight.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/models/block.dart';
import '../../data/models/item.dart';
import '../../data/models/task.dart';
import '../widgets/blocks/block_views.dart';
import '../widgets/blocks/quill_blocks.dart';
import '../widgets/blocks/sheet_editor.dart';
import '../widgets/blocks/sketch_canvas.dart';
import '../widgets/common.dart';
import '../widgets/reminder_picker.dart';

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

  /// ردیف‌های اندازه/فونت و رنگ فقط وقتی باز باشند دیده می‌شوند.
  bool _textPanelExpanded = false;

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

  /// پاک‌سازی یادآورهای بی‌متن یک بار در هر فریم انجام شود.
  bool _alarmCleanupScheduled = false;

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
    _openedEmpty =
        _item.isUntitled && blocks.isEmpty && tasks.isEmpty;
    final taskMap = <String, Task>{};
    for (final task in tasks) {
      if (task.blockId != null) taskMap[task.blockId!] = task;
    }
    final doc = documentFromBlocks(blocks, tasks: taskMap);
    final controller = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    _docSub = controller.changes.listen(_onDocChange);
    setState(() {
      _oldBlocks = blocks;
      _quill = controller;
      _loading = false;
    });
    final highlight = widget.highlight?.trim() ?? '';
    if (highlight.isNotEmpty) _applySearchHighlight(highlight);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateScrollHints());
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
    _scheduleAlarmCleanup();
    if (_internalEdit || event.source != ChangeSource.local) return;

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

  static const _inheritedInlineKeys = {
    'size',
    'font',
    'color',
    'bold',
    'italic',
    'underline',
    'strike',
  };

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
      case 'size':
        if (value is num) {
          return Attribute.clone(Attribute.size, value.toDouble());
        }
        return null;
      case 'font':
        return Attribute.clone(Attribute.font, value);
      case 'color':
        return Attribute.clone(Attribute.color, value);
      case 'bold':
        return Attribute.clone(Attribute.bold, value);
      case 'italic':
        return Attribute.clone(Attribute.italic, value);
      case 'underline':
        return Attribute.clone(Attribute.underline, value);
      case 'strike':
        return Attribute.clone(Attribute.strikeThrough, value);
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

  void _scheduleAlarmCleanup() {
    if (_alarmCleanupScheduled) return;
    _alarmCleanupScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _alarmCleanupScheduled = false;
      _cleanupAlarmLinks();
    });
  }

  /// یادآور متن و متنِ زیرخط‌دارش جفت‌اند: اگر یکی رفت، آن یکی هم برداشته شود.
  void _cleanupAlarmLinks() {
    if (!mounted) return;
    final quill = _quill;
    if (quill == null) return;
    final textRuns = <({int start, int length, String id})>[];
    final embedOffsets = <String, int>{};
    final textIds = <String>{};
    var pos = 0;
    for (final op in quill.document.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        final attrs = rawAttributes(op.attributes);
        final id = attrs[kAlarmAttrKey];
        if (id is String &&
            id.isNotEmpty &&
            data.replaceAll('\n', '').isNotEmpty) {
          textIds.add(id);
          textRuns.add((start: pos, length: data.length, id: id));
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
          final map = decodeReminderEmbed(embed.data);
          final id = map?['id'];
          if (id is String && id.isNotEmpty) embedOffsets[id] = pos;
        }
        pos += 1;
      }
    }
    final orphanRuns = textRuns
        .where((run) => !embedOffsets.containsKey(run.id))
        .toList();
    final orphanEmbeds = embedOffsets.entries
        .where((entry) => !textIds.contains(entry.key))
        .map((entry) => entry.value)
        .toList()
      ..sort((a, b) => b.compareTo(a));
    if (orphanRuns.isEmpty && orphanEmbeds.isEmpty) return;

    _runInternal(() {
      final q = _quill;
      if (q == null) return;
      for (final run in orphanRuns) {
        if (run.start >= q.document.length) continue;
        final len = run.length.clamp(0, q.document.length - run.start);
        if (len <= 0) continue;
        q.formatText(
          run.start,
          len,
          Attribute(kAlarmAttrKey, AttributeScope.inline, null),
        );
      }
      for (final off in orphanEmbeds) {
        if (off < q.document.length) {
          q.replaceText(off, 1, '', null);
        }
      }
    });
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
    final title = switch (block.kind) {
      BlockKind.file => ((block.data['name'] as String?) ?? 'پیوست'),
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
        _oldBlocks.isEmpty &&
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

  /// دکمهٔ تسک: خط تسک → متن عادی؛ خط عادی → تسک.
  /// خط عادی فقط وقتی تسک می‌شود که نشانگر اول خط باشد؛ وگرنه یک خط
  /// تسکِ خالی تازه بعد از خط فعلی ساخته می‌شود.
  void _toggleTaskLine() {
    final quill = _quill;
    if (quill == null) return;
    final style = quill.getSelectionStyle();
    final isTask = isTaskListValue(rawAttributes(style.attributes)['list']);
    final selection = quill.selection;
    if (!isTask && selection.isValid && selection.isCollapsed) {
      final lines = _DocLine.parse(quill.document);
      final atLineStart = lines.any((l) => selection.baseOffset == l.start);
      if (!atLineStart) {
        _DocLine? current;
        for (final line in lines) {
          if (selection.baseOffset >= line.start &&
              selection.baseOffset < line.start + line.length) {
            current = line;
            break;
          }
        }
        if (current == null) return;
        final insertAt = current.start + current.length;
        _runInternal(() {
          quill.replaceText(
            insertAt,
            0,
            '\n',
            TextSelection.collapsed(offset: insertAt),
          );
          quill.formatText(insertAt, 1, Attribute.unchecked);
        });
        _editorFocus.requestFocus();
        return;
      }
    }
    _runInternal(() {
      quill.formatSelection(
        isTask ? Attribute.clone(Attribute.unchecked, null) : Attribute.unchecked,
      );
    });
    _editorFocus.requestFocus();
  }

  /// مدیا را در جای مکان‌نما، وسط متن می‌گذارد.
  void _insertMedia(Block media) {
    final quill = _quill!;
    final index = _cursorIndex;
    _runInternal(() {
      quill.replaceText(
        index,
        0,
        encodeMediaBlock(media),
        TextSelection.collapsed(offset: index + 1),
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
      _insertMedia(_newBlock(kind, data: result));
      await _save();
      return;
    }
    if (kind == BlockKind.sketch) {
      // اول حالت طراحی تمام‌صفحه باز می‌شود؛ با «تمام» چیپ در متن می‌آید.
      final result = await showSketchEditor(context, const <SketchStroke>[]);
      if (result == null || !mounted) return;
      _insertMedia(
        _newBlock(kind, data: {
          'strokes': result.map((stroke) => stroke.toJson()).toList(),
        }),
      );
      await _save();
      return;
    }
    _insertMedia(_newBlock(kind));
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

    _insertMedia(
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
    _runInternal(() => quill.replaceText(index, 1, encodeMediaBlock(updated), null));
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

  /// ویرایش یادآور متنی که روی آیکون ساعتش زده شده.
  Future<void> _editTextAlarm(Map<String, dynamic> data) async {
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
    final found = _findEmbed(type: kTextAlarmEmbedType, id: id);
    if (found == null) return;
    _runInternal(() {
      quill.replaceText(
        found.index,
        1,
        encodeTextAlarm(
          id: id,
          at: DualDate.toMs(value.at),
          repeat: value.repeat,
        ),
        null,
      );
    });
    await _save();
  }

  /// «ساعت» در منوی انتخاب متن: خط زیر کل متن انتخاب‌شده و آیکون ساعت
  /// بعد از متن (نه وسط کلمه).
  Future<void> _addReminderOnSelection(TextSelection selection) async {
    final quill = _quill;
    if (quill == null || selection.isCollapsed) return;
    final start = selection.start;
    final end = selection.end;
    final value = await pickReminder(context);
    if (value == null || !mounted) return;

    final id = newId();
    final at = DualDate.toMs(value.at);
    _runInternal(() {
      final attr = Attribute(kAlarmAttrKey, AttributeScope.inline, id);
      quill.formatText(start, end - start, attr);
      quill.replaceText(
        end,
        0,
        encodeTextAlarm(id: id, at: at, repeat: value.repeat),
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
        final bold = attrs['bold'] == true;
        final italic = attrs['italic'] == true;
        final underline = attrs['underline'] == true;
        final font = attrs['font'] as String?;
        final sizeValue = attrs['size'];
        final color = attrs['color'] as String?;
        final align = attrs['align'] as String?;
        final lineHeight = attrs['line-height'];
        final fontLabel = switch (font) {
          'sans-serif' => 'ساده',
          'serif' => 'کتابی',
          'monospace' => 'ماشین',
          _ => 'پیش‌فرض',
        };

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
                // ردیف یک: پررنگ/کج/زیرخط | تراز | فاصلهٔ خطوط.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _formatButton(
                        icon: Icons.format_bold,
                        tooltip: 'پررنگ',
                        selected: bold,
                        onTap: () => _toggleInline(Attribute.bold, bold),
                      ),
                      _formatButton(
                        icon: Icons.format_italic,
                        tooltip: 'کج',
                        selected: italic,
                        onTap: () => _toggleInline(Attribute.italic, italic),
                      ),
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
                      for (final entry in const [
                        (1.4, 'کم', Icons.density_small),
                        (1.9, 'معمولی', Icons.density_medium),
                        (2.8, 'باز', Icons.density_large),
                      ])
                        _formatButton(
                          icon: entry.$3,
                          tooltip: 'فاصلهٔ خطوط: ${entry.$2}',
                          selected: lineHeight is num &&
                              (lineHeight - entry.$1).abs() < 0.05,
                          onTap: () => _applyAttr(
                            Attribute.clone(Attribute.lineHeight, entry.$1),
                          ),
                        ),
                      _panelDivider(),
                      _formatButton(
                        icon: Icons.palette_outlined,
                        tooltip: 'رنگ متن',
                        selected: false,
                        onTap: _showColorPalette,
                      ),
                      _formatButton(
                        icon: _textPanelExpanded
                            ? Icons.expand_less
                            : Icons.expand_more,
                        tooltip: _textPanelExpanded
                            ? 'بستن تنظیمات بیشتر'
                            : 'اندازه و فونت',
                        selected: _textPanelExpanded,
                        onTap: () => setState(
                          () => _textPanelExpanded = !_textPanelExpanded,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_textPanelExpanded) ...[
                const SizedBox(height: 4),
                // ردیف دو: اندازه‌ها + دکمهٔ بازشوی فونت.
                Row(
                  children: [
                    const Text(
                      'اندازه',
                      style: TextStyle(fontSize: 11, color: AppTheme.subtle),
                    ),
                    const SizedBox(width: 4),
                    for (final size in const [14, 16, 18, 22])
                      _panelChip(
                        label: DualDate.persianDigits('$size'),
                        selected: sizeValue is num && sizeValue == size,
                        onTap: () => _applyAttr(
                          Attribute.clone(Attribute.size, size.toDouble()),
                        ),
                      ),
                    const Spacer(),
                    PopupMenuButton<String>(
                      tooltip: 'فونت',
                      initialValue: font ?? '',
                      onSelected: (value) => _applyAttr(
                        Attribute.clone(
                          Attribute.font,
                          value.isEmpty ? null : value,
                        ),
                      ),
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: '', child: Text('پیش‌فرض')),
                        PopupMenuItem(value: 'sans-serif', child: Text('ساده')),
                        PopupMenuItem(value: 'serif', child: Text('کتابی')),
                        PopupMenuItem(value: 'monospace', child: Text('ماشین')),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF6F2E9),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFEDE7DA)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'فونت',
                              style: TextStyle(
                                fontSize: 11,
                                color: AppTheme.subtle,
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              fontLabel,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: AppTheme.ink,
                              ),
                            ),
                            const Icon(
                              Icons.arrow_drop_down,
                              size: 16,
                              color: AppTheme.subtle,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                // ردیف سه: رنگ‌ها.
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final swatch in _textColors)
                        GestureDetector(
                          onTap: () => _applyAttr(
                            Attribute.clone(Attribute.color, swatch),
                          ),
                          child: Container(
                            width: 20,
                            height: 20,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              color: _hexColor(swatch),
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: (color ?? '') == swatch
                                    ? const Color(0xFF1B1D24)
                                    : Colors.white,
                                width: (color ?? '') == swatch ? 2.2 : 1.4,
                              ),
                            ),
                          ),
                        ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 28,
                          height: 28,
                        ),
                        tooltip: 'رنگ پیش‌فرض',
                        onPressed: () => _applyAttr(
                          Attribute.clone(Attribute.color, null),
                        ),
                        icon: const Icon(Icons.format_color_reset, size: 16),
                      ),
                    ],
                  ),
                ),
                ],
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

  Widget _panelChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: selected ? AppTheme.primarySoft : const Color(0xFFF6F2E9),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? AppTheme.primary : const Color(0xFFEDE7DA),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? AppTheme.primary : AppTheme.ink,
            ),
          ),
        ),
      ),
    );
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
      fontFamilyFallback: ['Vazirmatn', 'Tahoma'],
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
      bold: TextStyle(fontWeight: FontWeight.w800),
      italic: TextStyle(fontStyle: FontStyle.italic),
      underline: TextStyle(decoration: TextDecoration.underline),
      strikeThrough: TextStyle(decoration: TextDecoration.lineThrough),
    );
  }

  /// زیرخط نازک و فیروزه‌ای زیر متنِ یادآوردار.
  TextStyle _customStyle(Attribute attribute) {
    if (attribute.key == kAlarmAttrKey) {
      return const TextStyle(
        decoration: TextDecoration.underline,
        decorationColor: _alarmColor,
        decorationThickness: 1.1,
      );
    }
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

  /// پهنای متنِ زیرخط‌دارِ یادآور درست قبل از آیکونش.
  double _alarmTextWidth(int embedOffset, String id, double fs) {
    final text = _alarmRunBefore(embedOffset, id);
    if (text.isEmpty) return 0;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: fs,
          height: 1.9,
          color: AppTheme.ink,
          fontFamilyFallback: const ['Vazirmatn', 'Tahoma'],
        ),
      ),
      textDirection: TextDirection.rtl,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  /// متنِ متصلِ دارای ویژگی یادآور با این شناسه که به آیکونش می‌چسبد.
  String _alarmRunBefore(int embedOffset, String id) {
    final quill = _quill;
    if (quill == null) return '';
    final buf = StringBuffer();
    var pos = 0;
    for (final op in quill.document.toDelta().toList()) {
      if (!op.isInsert) continue;
      final data = op.data;
      if (data is String) {
        final attrs = rawAttributes(op.attributes);
        final matches = attrs[kAlarmAttrKey] == id;
        for (var i = 0; i < data.length; i++) {
          if (pos == embedOffset) return buf.toString();
          final ch = data[i];
          if (ch == '\n' || !matches) {
            buf.clear();
          } else {
            buf.write(ch);
          }
          pos++;
        }
      } else {
        if (pos == embedOffset) return buf.toString();
        buf.clear();
        pos++;
      }
    }
    return buf.toString();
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
    final items = List<ContextMenuButtonItem>.of(
      rawEditorState.contextMenuButtonItems,
    );
    final selection = _quill?.selection;
    final hasSelection = selection != null && !selection.isCollapsed;
    void addAlarm() {
      final captured = selection!;
      ContextMenuController.removeAny();
      _addReminderOnSelection(captured);
    }

    final platform = Theme.of(context).platform;
    final isCupertino = platform == TargetPlatform.iOS ||
        platform == TargetPlatform.macOS;
    final isMaterial = platform == TargetPlatform.android ||
        platform == TargetPlatform.fuchsia;
    if (isCupertino || isMaterial) {
      final total = items.length + (hasSelection ? 1 : 0);
      final children = <Widget>[
        for (var i = 0; i < items.length; i++)
          if (isCupertino)
            CupertinoTextSelectionToolbarButton.buttonItem(buttonItem: items[i])
          else
            TextSelectionToolbarTextButton(
              padding:
                  TextSelectionToolbarTextButton.getPadding(i, total),
              onPressed: items[i].onPressed,
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                AdaptiveTextSelectionToolbar.getButtonLabel(context, items[i]),
              ),
            ),
        if (hasSelection)
          if (isCupertino)
            CupertinoTextSelectionToolbarButton(
              onPressed: addAlarm,
              child: const Icon(CupertinoIcons.alarm, size: 20),
            )
          else
            TextSelectionToolbarTextButton(
              padding: TextSelectionToolbarTextButton.getPadding(
                items.length,
                total,
              ),
              onPressed: addAlarm,
              alignment: Alignment.center,
              child: const Icon(Icons.alarm_add, size: 20),
            ),
      ];
      return TextFieldTapRegion(
        child: AdaptiveTextSelectionToolbar(
          anchors: rawEditorState.contextMenuAnchors,
          children: children,
        ),
      );
    }
    if (hasSelection) {
      items.add(
        ContextMenuButtonItem(
          label: '⏰',
          onPressed: addAlarm,
        ),
      );
    }
    return TextFieldTapRegion(
      child: AdaptiveTextSelectionToolbar.buttonItems(
        buttonItems: items,
        anchors: rawEditorState.contextMenuAnchors,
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
                                            onDeleteRequest: _deleteMediaWithConfirm,
                                            fontSizeAt: _fontSizeForOffset,
                                          ),
                                          _TaskReminderEmbedBuilder(
                                            onTap: _editTaskReminder,
                                          ),
                                          _TextAlarmEmbedBuilder(
                                            onTap: _editTextAlarm,
                                            widthAt: _alarmTextWidth,
                                          ),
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
        final isTaskLine = isTaskListValue(
          rawAttributes(quill.getSelectionStyle().attributes)['list'],
        );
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
    required this.onDeleteRequest,
    required this.fontSizeAt,
  });

  final String itemId;
  final void Function(String blockId, Map<String, dynamic> data) onChanged;
  final Future<void> Function(String blockId) onDeleteRequest;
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
          onLongPress: () => onDeleteRequest(block.id),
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

/// آیکون ساعت وسط خط زیر متنِ یادآوردار.
class _TextAlarmEmbedBuilder extends EmbedBuilder {
  const _TextAlarmEmbedBuilder({required this.onTap, required this.widthAt});

  final void Function(Map<String, dynamic> data) onTap;

  /// پهنای متنِ زیرخط‌دار قبل از این آیکون، برای وسط‌چین کردن آیکون زیر متن.
  final double Function(int embedOffset, String id, double fontSize) widthAt;

  @override
  String get key => kTextAlarmEmbedType;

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
    // آیکون زیر متن انتخاب‌شده وسط می‌نشیند: از جای خودش (که چسبیده به پایان
    // متن است) به اندازهٔ نصف پهنای متن به سمت داخل متن جابه‌جا می‌شود.
    final id = (data['id'] as String?) ?? '';
    final runWidth = id.isEmpty
        ? 0.0
        : widthAt(embedContext.node.documentOffset, id, fs);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final shift = runWidth <= 0
        ? 0.0
        : (rtl ? 1 : -1) * (runWidth / 2 + fs * 0.4);
    // ساعت کوچک زیر متن انتخاب‌شده دیده می‌شود، نه در امتداد خط.
    // ارتفاع جعبه ۱ است تا خط بلندتر نشود و ساعت از OverflowBox به پایین
    // کشیده می‌شود.
    return SizedBox(
      width: fs * 0.8,
      height: 1,
      child: OverflowBox(
        minHeight: 0,
        maxHeight: fs * 1.2,
        alignment: Alignment.topCenter,
        child: Transform.translate(
          offset: Offset(shift, fs * 0.62),
          child: Tooltip(
            message: label,
            child: GestureDetector(
              onTap: () => onTap(data),
              behavior: HitTestBehavior.opaque,
              child: Icon(
                Icons.alarm,
                size: fs * 0.78,
                color: _alarmColor,
              ),
            ),
          ),
        ),
      ),
    );
  }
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
