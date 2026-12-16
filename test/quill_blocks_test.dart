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
  test('متن و چیپ مدیا در یک خط می‌مانند و برمی‌گردند', () {
    final blocks = [
      _block('t1', BlockKind.text, text: 'سلام '),
      _block(
        'v1',
        BlockKind.voice,
        data: {'path': '/a.m4a', 'durationMs': 2000},
      ),
      _block('t2', BlockKind.text, text: ' پایان', data: {'cont': true}),
      _block('t3', BlockKind.text, text: 'پاراگراف بعد'),
    ];

    final doc = documentFromBlocks(blocks);
    final json = doc.toDelta().toJson();
    // چیپ باید داخل همان متن باشد، نه در خط جدا.
    expect(json.toString(), contains('سلام '));
    expect(json.toString(), contains('myarchive'));
    expect(doc.toPlainText(), contains('سلام '));

    final back = blocksFromDocument(doc, itemId: 'item', old: blocks);
    expect(back.map((b) => b.kind).toList(), [
      BlockKind.text,
      BlockKind.voice,
      BlockKind.text,
      BlockKind.text,
    ]);
    expect(back[0].text, 'سلام ');
    expect(back[1].id, 'v1');
    expect(back[1].data['path'], '/a.m4a');
    expect(back[2].text, ' پایان');
    expect(back[2].data['cont'], true);
    expect(back[3].text, 'پاراگراف بعد');
  });

  test('تسک‌ها چک‌لیست می‌شوند و شناسه و وضعیت را نگه می‌دارند', () {
    final old = [
      _block('t1', BlockKind.text, text: 'کارها'),
      _block('task1', BlockKind.task, text: 'خرید', data: {'taskId': 'x'}),
    ];
    final tasks = {
      'task1': Task(
        id: 'x',
        title: 'خرید',
        done: true,
        createdAt: DateTime(2025),
        updatedAt: DateTime(2025),
      ),
    };

    final doc = documentFromBlocks(old, tasks: tasks);
    expect(taskLineStates(doc), [true]);

    final back = blocksFromDocument(doc, itemId: 'item', old: old);
    expect(back.length, 2);
    expect(back[1].kind, BlockKind.task);
    expect(back[1].id, 'task1');
    expect(back[1].text, 'خرید');
    expect(back[1].data['taskId'], 'x');
  });

  test('سند خالی بلوک خالی نمی‌سازد', () {
    final doc = documentFromBlocks(const []);
    expect(blocksFromDocument(doc, itemId: 'item', old: const []), isEmpty);
  });
}
