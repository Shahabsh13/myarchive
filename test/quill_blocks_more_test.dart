import 'package:flutter/widgets.dart' show TextSelection;
import 'package:flutter_quill/flutter_quill.dart' hide Block;
import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/data/models/block.dart';
import 'package:myarchive/data/models/task.dart';
import 'package:myarchive/ui/widgets/blocks/quill_blocks.dart';

Block _block(
  String id,
  BlockKind kind, {
  String text = '',
  Map<String, dynamic> data = const {},
}) {
  final now = DateTime(2025);
  return Block(
    id: id,
    itemId: 'item',
    kind: kind,
    position: 0,
    text: text,
    data: data,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  test('خط اولی که متن و ویس و جدول دارد بعد از ذخیره و باز شدن دو خط نمی‌شود', () {
    final blocks = [
      _block('t1', BlockKind.text, text: 'تصهتت'),
      _block(
        'v1',
        BlockKind.voice,
        data: {'path': '/a.m4a', 'durationMs': 2000},
      ),
      _block('t2', BlockKind.text, text: 'هستنس', data: {'cont': true}),
      _block(
        's1',
        BlockKind.sheet,
        data: {
          'rows': [
            ['', ''],
          ],
        },
      ),
      _block('t3', BlockKind.text, text: 'سند', data: {'cont': true}),
      _block('t4', BlockKind.text, text: 'خط دوم'),
    ];

    // ذخیره: مدیاهایی که در یک خط‌اند نشانهٔ join می‌گیرند.
    final saved = blocksFromDocument(
      documentFromBlocks(blocks),
      itemId: 'item',
      old: blocks,
    );
    expect(saved.where((b) => b.kind == BlockKind.voice).first.data['join'], true);
    expect(saved.where((b) => b.kind == BlockKind.sheet).first.data['join'], true);

    // باز شدن دوباره: همه در یک خط می‌مانند.
    final doc = documentFromBlocks(saved);
    final lines = doc.toPlainText().split('\n');
    expect(lines.length, 3); // خط اول + خط دوم + خط خالی آخر
    expect(lines[0], contains('تصهتت'));
    expect(lines[0], contains('هستنس'));
    expect(lines[0], contains('سند'));
    expect(lines[1], 'خط دوم');
  });

  test('بلوک‌های قدیمی بدون نشانهٔ join هم در یک خط می‌مانند', () {
    final old = [
      _block('t1', BlockKind.text, text: 'اول'),
      _block('v1', BlockKind.voice, data: {'path': '/a.m4a'}),
      _block('t2', BlockKind.text, text: 'آخر', data: {'cont': true}),
    ];
    final doc = documentFromBlocks(old);
    expect(doc.toPlainText().split('\n').first, contains('اول'));
    expect(doc.toPlainText().split('\n').first, contains('آخر'));
  });

  test('قالب‌بندی متن (پررنگ، سایز، فونت، تراز، رنگ) ذخیره و باز می‌شود', () {
    final doc = documentFromBlocks([
      _block('t1', BlockKind.text, text: 'سلام دنیا'),
    ]);
    final quill = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    quill.formatText(0, 4, Attribute.bold);
    quill.formatText(0, 4, Attribute.clone(Attribute.size, 22.0));
    quill.formatText(5, 4, Attribute.clone(Attribute.color, '#C0392B'));
    quill.formatText(0, 1, Attribute.clone(Attribute.font, 'serif'));
    quill.formatSelection(Attribute.clone(Attribute.align, 'center'));
    quill.formatSelection(Attribute.clone(Attribute.lineHeight, 2.3));

    final saved = blocksFromDocument(
      quill.document,
      itemId: 'item',
      old: [_block('t1', BlockKind.text, text: 'سلام دنیا')],
    );
    expect(saved.length, 1);
    expect(saved.first.text, 'سلام دنیا');
    expect(saved.first.data['align'], 'center');
    expect(saved.first.data['lineHeight'], 2.3);
    final runs = saved.first.data['runs'] as List;
    expect(runs.toString(), contains('bold'));
    expect(runs.toString(), contains('size'));
    expect(runs.toString(), contains('#C0392B'));
    expect(runs.toString(), contains('serif'));

    final reopened = documentFromBlocks(saved);
    final json = reopened.toDelta().toJson().toString();
    expect(json, contains('bold'));
    expect(json, contains('size'));
    expect(json, contains('#C0392B'));
    expect(json, contains('serif'));
    expect(json, contains('center'));
    expect(json, contains('2.3'));
  });

  test('یادآور تسک با آیکون ساعت ذخیره و باز می‌شود', () {
    final old = [
      _block('task1', BlockKind.task, text: 'خرید', data: {}),
    ];
    final saved = blocksFromDocument(
      documentFromBlocks(old),
      itemId: 'item',
      old: old,
    );
    expect(saved.first.data['remindAt'], isNull);

    final withReminder = [
      saved.first.copyWith(
        data: {
          ...saved.first.data,
          'remindAt': 1700000000000,
          'dueAt': 1700000000000,
          'repeat': 'weekly',
        },
      ),
    ];
    final doc = documentFromBlocks(withReminder);
    final json = doc.toDelta().toJson().toString();
    expect(json, contains(kTaskReminderEmbedType));

    final back = blocksFromDocument(doc, itemId: 'item', old: withReminder);
    expect(back.first.kind, BlockKind.task);
    expect(back.first.text, 'خرید');
    expect(back.first.data['remindAt'], 1700000000000);
    expect(back.first.data['repeat'], 'weekly');
  });

  test('یادآور روی متن انتخاب‌شده: خط زیر متن و ساعت وسط آن', () {
    final doc = documentFromBlocks([
      _block('t1', BlockKind.text, text: 'سلام دنیا'),
    ]);
    final quill = QuillController(
      document: doc,
      selection: const TextSelection.collapsed(offset: 0),
    );
    const id = 'alarm-1';
    final attr = Attribute(kAlarmAttrKey, AttributeScope.inline, id);
    quill.formatText(0, 9, attr);
    quill.replaceText(4, 0, encodeTextAlarm(id: id, at: 1700000000000), null);

    final saved = blocksFromDocument(
      quill.document,
      itemId: 'item',
      old: [_block('t1', BlockKind.text, text: 'سلام دنیا')],
    );
    final json = saved.first.data['runs'].toString();
    expect(json, contains('alarm-1'));

    final reopened = documentFromBlocks(saved);
    final delta = reopened.toDelta().toJson().toString();
    expect(delta, contains(kAlarmAttrKey));
    expect(delta, contains(kTextAlarmEmbedType));
    expect(
      reopened.toPlainText().replaceAll('\n', '').replaceAll('\uFFFC', ''),
      'سلام دنیا',
    );
  });

  test('تسک با اینتر روی خط خالی درست ذخیره می‌شود', () {
    final tasks = {
      'task1': Task(
        id: 'x',
        title: 'خرید',
        done: false,
        createdAt: DateTime(2025),
        updatedAt: DateTime(2025),
      ),
    };
    final doc = documentFromBlocks(
      [_block('task1', BlockKind.task, text: 'خرید')],
      tasks: tasks,
    );
    expect(taskLineStates(doc), [false]);
  });
}
