import 'dart:convert';

import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_quill/flutter_quill.dart' hide Block;

import '../../../core/utils.dart';
import '../../../data/models/block.dart';
import '../../../data/models/task.dart';

/// نوع چیپ مدیا داخل متن ویرایشگر (ویس، فایل، لینک، شیت، طرح).
const String kMediaEmbedType = 'myarchive';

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

/// سند quill را از بلوک‌های ذخیره‌شده می‌سازد.
///
/// هر بلوک متنی یک پاراگراف است. مدیاها embed درون‌خطی‌اند و همه در همان
/// پاراگراف می‌مانند. تسک‌ها خط چک‌لیست می‌شوند.
Document documentFromBlocks(
  List<Block> blocks, {
  Map<String, Task> tasks = const <String, Task>{},
}) {
  final delta = Delta();
  for (final block in blocks) {
    if (block.kind == BlockKind.task) {
      if (block.text.isNotEmpty) delta.insert(block.text);
      final done = tasks[block.id]?.done ?? false;
      delta.insert('\n', <String, dynamic>{
        'list': done ? 'checked' : 'unchecked',
      });
    } else if (isMediaKind(block.kind)) {
      delta.insert(encodeMediaBlock(block).toJson());
    } else {
      if (block.text.isNotEmpty) delta.insert(block.text);
      delta.insert('\n');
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

/// سند quill را دوباره به بلوک‌های ذخیره‌شده برمی‌گرداند.
///
/// شناسهٔ بلوک‌های متنی و تسک قبلی تا جای ممکن نگه داشته می‌شود تا تسک‌های
/// دیتابیس گم نشوند. مدیاها شناسهٔ خود را داخل embed دارند.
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

  Block makeText(String text, {required bool cont}) {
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
      data: cont ? const <String, dynamic>{'cont': true} : const {},
      createdAt: now,
      updatedAt: now,
    );
  }

  Block makeTask(String text) {
    final prev = taskCursor < oldTasks.length ? oldTasks[taskCursor] : null;
    taskCursor++;
    if (prev != null) {
      return prev.copyWith(text: text, position: 0, updatedAt: now);
    }
    return Block(
      id: newId(),
      itemId: itemId,
      kind: BlockKind.task,
      position: 0,
      text: text,
      createdAt: now,
      updatedAt: now,
    );
  }

  final result = <Block>[];
  final pieces = <Object>[];

  void appendText(String text) {
    if (text.isEmpty) return;
    if (pieces.isNotEmpty && pieces.last is String) {
      pieces[pieces.length - 1] = (pieces.last as String) + text;
    } else {
      pieces.add(text);
    }
  }

  void flush(Map<String, dynamic>? attrs) {
    final list = attrs?['list'];
    final isTask = list == 'unchecked' || list == 'checked';
    final current = List<Object>.of(pieces);
    pieces.clear();
    if (current.isEmpty) return;

    if (isTask) {
      final text = current.whereType<String>().join();
      if (text.trim().isNotEmpty) result.add(makeTask(text));
      for (final piece in current) {
        if (piece is Embeddable) {
          final block = decodeMediaEmbed(piece.data, itemId: itemId);
          if (block != null) result.add(block);
        }
      }
      return;
    }

    var afterMedia = false;
    for (final piece in current) {
      if (piece is String) {
        if (piece.isEmpty) continue;
        result.add(makeText(piece, cont: afterMedia));
        afterMedia = false;
      } else if (piece is Embeddable) {
        final block = decodeMediaEmbed(piece.data, itemId: itemId);
        if (block != null) {
          result.add(block);
          afterMedia = true;
        }
      }
    }
  }

  for (final op in doc.toDelta().toList()) {
    if (!op.isInsert) continue;
    final data = op.data;
    if (data is String) {
      final attrs = op.attributes == null
          ? null
          : Map<String, dynamic>.from(op.attributes!);
      final parts = data.split('\n');
      for (var i = 0; i < parts.length; i++) {
        appendText(parts[i]);
        if (i < parts.length - 1) flush(attrs);
      }
    } else if (data is Embeddable) {
      pieces.add(data);
    } else if (data is Map) {
      pieces.add(Embeddable.fromJson(Map<String, dynamic>.from(data)));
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
    final list = op.attributes?['list'];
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
