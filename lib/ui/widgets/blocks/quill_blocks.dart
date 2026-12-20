import 'dart:convert';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_quill/flutter_quill.dart' hide Block;

import '../../../core/utils.dart';
import '../../../data/models/block.dart';
import '../../../data/models/task.dart';

/// نوع چیپ مدیا داخل متن ویرایشگر (ویس، فایل، لینک، شیت، طرح).
const String kMediaEmbedType = 'myarchive';

/// آیکون ساعت کنار خط تسک با یادآور.
const String kTaskReminderEmbedType = 'myreminder';

/// آیکون ساعت روی متن انتخاب‌شده (یادآور متن).
const String kTextAlarmEmbedType = 'myalarm';

/// کلید ویژگی روی متن انتخاب‌شده که خط یادآور زیر آن را می‌کشد.
const String kAlarmAttrKey = 'alarm';

/// بلوک‌هایی که به‌صورت چیپ درون‌خطی نشان داده می‌شوند.
bool isMediaKind(BlockKind kind) =>
    kind == BlockKind.file ||
    kind == BlockKind.voice ||
    kind == BlockKind.link ||
    kind == BlockKind.sheet ||
    kind == BlockKind.sketch;

/// مدیا را به یک embed درون‌خطی برای سند quill تبدیل می‌کند.
Embeddable encodeMediaBlock(Block block) {
  return Embeddable(
    kMediaEmbedType,
    jsonEncode(<String, dynamic>{
      'id': block.id,
      'kind': block.kind.name,
      'text': block.text,
      'data': block.data,
    }),
  );
}

/// دادهٔ یک embed را به بلوک برمی‌گرداند؛ اگر خراب بود null.
Block? decodeMediaEmbed(Object? embedData, {required String itemId}) {
  if (embedData is! String) return null;
  try {
    final map = jsonDecode(embedData);
    if (map is! Map<String, dynamic>) return null;
    final raw = map['data'];
    return Block(
      id: (map['id'] as String?) ?? newId(),
      itemId: itemId,
      kind: blockKindFromString((map['kind'] as String?) ?? 'text'),
      position: 0,
      text: (map['text'] as String?) ?? '',
      data: raw is Map<String, dynamic>
          ? Map<String, dynamic>.from(raw)
          : <String, dynamic>{},
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
  } catch (_) {
    return null;
  }
}

/// آیکون ساعت یادآور تسک را به‌صورت embed درون‌خطی می‌سازد.
Embeddable encodeTaskReminder({
  required String id,
  required int at,
  String repeat = '',
}) {
  return Embeddable(
    kTaskReminderEmbedType,
    jsonEncode(<String, dynamic>{'id': id, 'at': at, 'repeat': repeat}),
  );
}

/// آیکون ساعت یادآور متن را به‌صورت embed درون‌خطی می‌سازد.
Embeddable encodeTextAlarm({
  required String id,
  required int at,
  String repeat = '',
}) {
  return Embeddable(
    kTextAlarmEmbedType,
    jsonEncode(<String, dynamic>{'id': id, 'at': at, 'repeat': repeat}),
  );
}

/// خواندن دادهٔ JSON یک embed یادآور.
Map<String, dynamic>? decodeReminderEmbed(Object? data) {
  if (data is! String) return null;
  try {
    final map = jsonDecode(data);
    return map is Map<String, dynamic> ? map : null;
  } catch (_) {
    return null;
  }
}

/// مقدار خام ویژگی‌ها؛ چه Attribute باشد چه مقدار ساده.
Map<String, dynamic> rawAttributes(Map? attributes) {
  final result = <String, dynamic>{};
  if (attributes == null) return result;
  attributes.forEach((key, value) {
    final raw = value is Attribute ? value.value : value;
    if (raw != null) result['$key'] = raw;
  });
  return result;
}

bool isTaskListValue(Object? value) => value == 'unchecked' || value == 'checked';

/// سند quill را از بلوک‌های ذخیره‌شده می‌سازد.
///
/// هر بلوک متنی یک پاراگراف است. مدیاها embed درون‌خطی‌اند و اگر در یک
/// خط بوده‌اند، بعد از باز شدن هم در همان خط می‌مانند. تسک‌ها خط چک‌لیست
/// می‌شوند و اگر یادآور داشته باشند، آیکون ساعت کنارشان می‌نشیند.
Document documentFromBlocks(
  List<Block> blocks, {
  Map<String, Task> tasks = const <String, Task>{},
}) {
  final delta = Delta();

  void insertText(Block block) {
    final runs = block.data['runs'];
    if (runs is List && runs.isNotEmpty) {
      for (final raw in runs) {
        if (raw is! Map) continue;
        final alarm = raw['alarm'];
        if (alarm is Map) {
          final alarmMap = Map<String, dynamic>.from(alarm);
          delta.insert(
            encodeTextAlarm(
              id: (alarmMap['id'] as String?) ?? newId(),
              at: (alarmMap['at'] as num?)?.toInt() ?? 0,
              repeat: (alarmMap['repeat'] as String?) ?? '',
            ).toJson(),
          );
          continue;
        }
        final text = (raw['t'] as String?) ?? '';
        if (text.isEmpty) continue;
        final attrs = raw['a'];
        if (attrs is Map && attrs.isNotEmpty) {
          delta.insert(text, Map<String, dynamic>.from(attrs));
        } else {
          delta.insert(text);
        }
      }
    } else if (block.text.isNotEmpty) {
      delta.insert(block.text);
    }
  }

  Map<String, dynamic> lineAttrs(Block block) {
    final attrs = <String, dynamic>{};
    final align = block.data['align'];
    if (align is String && align.isNotEmpty) attrs['align'] = align;
    final lineHeight = block.data['lineHeight'];
    if (lineHeight is num) attrs['line-height'] = lineHeight.toDouble();
    return attrs;
  }

  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    final next = i + 1 < blocks.length ? blocks[i + 1] : null;

    if (block.kind == BlockKind.task) {
      insertText(block);
      // آیکون ساعت بعد از متن تسک می‌نشیند (سمت چپ متن).
      final remindAt = block.data['remindAt'];
      if (remindAt is num && remindAt.toInt() > 0) {
        final reminderId = (block.data['reminderId'] as String?) ?? newId();
        delta.insert(
          encodeTaskReminder(
            id: reminderId,
            at: remindAt.toInt(),
            repeat: (block.data['repeat'] as String?) ?? '',
          ).toJson(),
        );
      }
      final done = tasks[block.id]?.done ?? (block.data['done'] == true);
      delta.insert('\n', <String, dynamic>{
        'list': done ? 'checked' : 'unchecked',
      });
      continue;
    }

    if (isMediaKind(block.kind)) {
      delta.insert(encodeMediaBlock(block).toJson());
      final joinNext = next != null &&
          ((next.kind == BlockKind.text && next.data['cont'] == true) ||
              (isMediaKind(next.kind) && next.data['join'] != false));
      if (!joinNext) delta.insert('\n');
      continue;
    }

    // بلوک متنی.
    insertText(block);
    // اگر چیپ مدیا در ادامهٔ همین خط می‌آید، خط تازه نمی‌زنیم.
    final mediaOnSameLine = next != null &&
        isMediaKind(next.kind) &&
        next.data['join'] != false;
    if (!mediaOnSameLine) {
      final attrs = lineAttrs(block);
      if (attrs.isNotEmpty) {
        delta.insert('\n', attrs);
      } else {
        delta.insert('\n');
      }
    }
  }

  final ops = delta.toList();
  if (ops.isEmpty ||
      ops.last.data is! String ||
      !(ops.last.data as String).endsWith('\n')) {
    delta.insert('\n');
  }
  return Document.fromJson(delta.toJson());
}

class _Piece {
  _Piece.text(this.text, this.attrs) : embed = null;
  _Piece.embed(this.embed) : text = null, attrs = null;

  final String? text;
  final Map<String, dynamic>? attrs;
  final Embeddable? embed;
}

Map<String, dynamic>? _runAttrs(Map<String, dynamic>? raw) {
  if (raw == null || raw.isEmpty) return null;
  final result = <String, dynamic>{};
  raw.forEach((key, value) {
    if (value == null) return;
    if (key == 'list' || key == 'indent' || key == 'blockquote') {
      return;
    }
    // رنگ موقت جستجو ذخیره نمی‌شود.
    if (key == 'searchhl') return;
    result[key] = value;
  });
  return result.isEmpty ? null : result;
}

bool _sameAttrs(Map<String, dynamic>? a, Map<String, dynamic>? b) {
  if (a == null || b == null) return a == b;
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

/// سند quill را دوباره به بلوک‌های ذخیره‌شده برمی‌گرداند.
///
/// شناسهٔ بلوک‌های متنی و تسک قبلی تا جای ممکن نگه داشته می‌شود تا تسک‌های
/// دیتابیس گم نشوند. مدیاها شناسهٔ خود را داخل embed دارند. قالب‌بندی متن
/// (پررنگ، فونت، سایز، رنگ، تراز و…) در `runs` بلوک ذخیره می‌شود.
List<Block> blocksFromDocument(
  Document doc, {
  required String itemId,
  required List<Block> old,
}) {
  final now = DateTime.now();
  final oldTexts = old.where((b) => b.kind == BlockKind.text).toList();
  final oldTasks = old.where((b) => b.kind == BlockKind.task).toList();
  var textCursor = 0;
  var taskCursor = 0;

  Block makeText(String text, Map<String, dynamic> data) {
    final id = textCursor < oldTexts.length
        ? oldTexts[textCursor].id
        : newId();
    textCursor++;
    return Block(
      id: id,
      itemId: itemId,
      kind: BlockKind.text,
      position: 0,
      text: text,
      data: data,
      createdAt: now,
      updatedAt: now,
    );
  }

  Block makeTask(
    String text, {
    required List<Map<String, dynamic>> runs,
    Map<String, dynamic>? reminder,
  }) {
    final prev = taskCursor < oldTasks.length ? oldTasks[taskCursor] : null;
    taskCursor++;
    final data = prev != null
        ? Map<String, dynamic>.from(prev.data)
        : <String, dynamic>{};
    if (runs.any((run) => run['a'] != null)) {
      data['runs'] = runs;
    } else {
      data.remove('runs');
    }
    final remindAt = (reminder?['at'] as num?)?.toInt();
    if (remindAt != null && remindAt > 0) {
      data['remindAt'] = remindAt;
      data['dueAt'] = remindAt;
      data['repeat'] = (reminder?['repeat'] as String?) ?? '';
      data['reminderId'] = (reminder?['id'] as String?) ?? newId();
    } else {
      data.remove('remindAt');
      data.remove('dueAt');
      data.remove('repeat');
      data.remove('reminderId');
    }
    if (prev != null) {
      return prev.copyWith(text: text, position: 0, data: data, updatedAt: now);
    }
    return Block(
      id: newId(),
      itemId: itemId,
      kind: BlockKind.task,
      position: 0,
      text: text,
      data: data,
      createdAt: now,
      updatedAt: now,
    );
  }

  final result = <Block>[];
  final pieces = <_Piece>[];

  void appendText(String text, Map<String, dynamic>? attrs) {
    if (text.isEmpty) return;
    final clean = _runAttrs(attrs);
    if (pieces.isNotEmpty && pieces.last.embed == null) {
      final last = pieces.last;
      if (_sameAttrs(last.attrs, clean)) {
        pieces[pieces.length - 1] = _Piece.text((last.text ?? '') + text, clean);
        return;
      }
    }
    pieces.add(_Piece.text(text, clean));
  }

  void flush(Map<String, dynamic>? rawLineAttrs) {
    final lineAttrs = rawLineAttrs == null
        ? <String, dynamic>{}
        : rawAttributes(rawLineAttrs);
    final isTask = isTaskListValue(lineAttrs['list']);
    final current = List<_Piece>.of(pieces);
    pieces.clear();
    if (current.isEmpty) return;

    if (isTask) {
      final text = current
          .where((p) => p.text != null)
          .map((p) => p.text!)
          .join();
      Map<String, dynamic>? reminder;
      final extraMedia = <Block>[];
      for (final piece in current) {
        final embed = piece.embed;
        if (embed == null) continue;
        if (embed.type == kTaskReminderEmbedType) {
          reminder = decodeReminderEmbed(embed.data);
        } else if (embed.type == kMediaEmbedType) {
          final block = decodeMediaEmbed(embed.data, itemId: itemId);
          if (block != null) extraMedia.add(block);
        }
      }
      if (text.trim().isNotEmpty) {
        final runs = <Map<String, dynamic>>[];
        for (final piece in current) {
          if (piece.text == null || piece.text!.isEmpty) continue;
          runs.add(<String, dynamic>{
            't': piece.text,
            if (piece.attrs != null) 'a': piece.attrs,
          });
        }
        result.add(makeTask(text, runs: runs, reminder: reminder));
      }
      result.addAll(extraMedia);
      return;
    }

    var afterMedia = false;
    var started = false;
    var group = <_Piece>[];

    void flushGroup() {
      final runs = <Map<String, dynamic>>[];
      final plain = StringBuffer();
      var hasFormat = false;
      var hasAlarm = false;
      for (final piece in group) {
        final embed = piece.embed;
        if (embed != null) {
          if (embed.type == kTextAlarmEmbedType) {
            final data = decodeReminderEmbed(embed.data);
            if (data != null) {
              runs.add(<String, dynamic>{'alarm': data});
              hasAlarm = true;
            }
          }
          continue;
        }
        final text = piece.text ?? '';
        if (text.isEmpty) continue;
        plain.write(text);
        if (piece.attrs != null && piece.attrs!.isNotEmpty) {
          hasFormat = true;
          runs.add(<String, dynamic>{'t': text, 'a': piece.attrs});
        } else {
          runs.add(<String, dynamic>{'t': text});
        }
      }
      group = <_Piece>[];
      final text = plain.toString();
      if (text.isEmpty && !hasAlarm) return;
      final data = <String, dynamic>{};
      if (hasFormat || hasAlarm) data['runs'] = runs;
      if (afterMedia) data['cont'] = true;
      if (lineAttrs['align'] is String &&
          (lineAttrs['align'] as String).isNotEmpty) {
        data['align'] = lineAttrs['align'];
      }
      final lineHeight = lineAttrs['line-height'];
      if (lineHeight is num) data['lineHeight'] = lineHeight.toDouble();
      result.add(makeText(text, data));
      afterMedia = false;
      started = true;
    }

    for (final piece in current) {
      final embed = piece.embed;
      if (embed == null) {
        group.add(piece);
        continue;
      }
      if (embed.type == kTextAlarmEmbedType) {
        // یادآور متن، وسط همان متن می‌ماند.
        group.add(piece);
        continue;
      }
      flushGroup();
      if (embed.type == kMediaEmbedType) {
        final block = decodeMediaEmbed(embed.data, itemId: itemId);
        if (block != null) {
          final data = Map<String, dynamic>.from(block.data);
          data['join'] = started;
          result.add(block.copyWith(data: data));
          started = true;
          afterMedia = true;
        }
      }
    }
    flushGroup();
  }

  for (final op in doc.toDelta().toList()) {
    if (!op.isInsert) continue;
    final data = op.data;
    if (data is String) {
      final attrs = rawAttributes(op.attributes);
      final parts = data.split('\n');
      for (var i = 0; i < parts.length; i++) {
        appendText(parts[i], attrs.isEmpty ? null : attrs);
        if (i < parts.length - 1) flush(attrs.isEmpty ? null : attrs);
      }
    } else if (data is Embeddable) {
      pieces.add(_Piece.embed(data));
    } else if (data is Map) {
      pieces.add(_Piece.embed(Embeddable.fromJson(Map<String, dynamic>.from(data))));
    }
  }
  if (pieces.isNotEmpty) flush(null);
  return result;
}

/// وضعیت تیک خط‌های تسک به ترتیب ظهور در سند.
List<bool> taskLineStates(Document doc) {
  final result = <bool>[];
  for (final op in doc.toDelta().toList()) {
    if (!op.isInsert) continue;
    final data = op.data;
    if (data is! String || !data.contains('\n')) continue;
    final list = rawAttributes(op.attributes)['list'];
    final count = '\n'.allMatches(data).length;
    if (list == 'checked') {
      for (var i = 0; i < count; i++) {
        result.add(true);
      }
    } else if (list == 'unchecked') {
      for (var i = 0; i < count; i++) {
        result.add(false);
      }
    }
  }
  return result;
}

/// شمارهٔ خط سند برای هر بلوک؛ دقیقاً با همان قاعدهٔ [documentFromBlocks]
/// (تسک یک خط، مدیای چسبیده به خط بعد یک خط، متنِ ادامه با مدیا یک خط).
/// برای پریدن از تسک به بلوک اصلی در ویرایشگر لازم است.
Map<String, int> blockLineIndexes(List<Block> blocks) {
  final map = <String, int>{};
  var line = 0;
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i];
    final next = i + 1 < blocks.length ? blocks[i + 1] : null;
    map[block.id] = line;
    if (block.kind == BlockKind.task) {
      line++;
      continue;
    }
    if (isMediaKind(block.kind)) {
      final joinNext = next != null &&
          ((next.kind == BlockKind.text && next.data['cont'] == true) ||
              (isMediaKind(next.kind) && next.data['join'] != false));
      if (!joinNext) line++;
      continue;
    }
    final mediaOnSameLine = next != null &&
        isMediaKind(next.kind) &&
        next.data['join'] != false;
    if (!mediaOnSameLine) line++;
  }
  return map;
}

/// جابه‌جایی خط [lineIndex] با خط بالایی ([direction] = -1) یا پایینی (+1).
///
/// خروجی دلتای تازه و بازهٔ خط جابه‌جاشده (بدون خط‌شکن) است؛ اگر ممکن نباشد
/// null برمی‌گردد. همهٔ ویژگی‌های خط و متن (تسک، تراز، رنگ، چیپ مدیا و…)
/// همراه خط جابه‌جا می‌شوند.
({Delta delta, int start, int contentEnd})? moveLineInDelta(
  Delta source,
  int lineIndex,
  int direction,
) {
  if (direction != -1 && direction != 1) return null;
  final lines = <List<Operation>>[];
  var current = <Operation>[];
  for (final op in source.toList()) {
    if (!op.isInsert) return null;
    final data = op.data;
    if (data is String) {
      final parts = data.split('\n');
      for (var i = 0; i < parts.length; i++) {
        final hasNewline = i < parts.length - 1;
        final piece = hasNewline ? '${parts[i]}\n' : parts[i];
        if (piece.isNotEmpty) {
          current.add(Operation.insert(piece, op.attributes));
        }
        if (hasNewline) {
          lines.add(current);
          current = <Operation>[];
        }
      }
    } else {
      current.add(Operation.insert(data, op.attributes));
    }
  }
  // سند باید همیشه با خط‌شکن تمام شود.
  if (current.isNotEmpty) return null;
  final target = lineIndex + direction;
  if (lineIndex < 0 || lineIndex >= lines.length) return null;
  if (target < 0 || target >= lines.length) return null;

  final order = List<int>.generate(lines.length, (i) => i);
  order[lineIndex] = target;
  order[target] = lineIndex;

  final delta = Delta();
  var offset = 0;
  int? start;
  int? contentEnd;
  for (final index in order) {
    final length = lines[index].fold<int>(
      0,
      (sum, op) => sum + (op.length ?? 0),
    );
    if (index == lineIndex) {
      start = offset;
      contentEnd = offset + (length > 0 ? length - 1 : 0);
    }
    for (final op in lines[index]) {
      delta.insert(op.data, op.attributes);
    }
    offset += length;
  }
  if (start == null || contentEnd == null) return null;
  return (delta: delta, start: start, contentEnd: contentEnd);
}
