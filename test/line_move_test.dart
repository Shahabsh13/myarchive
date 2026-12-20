import 'package:dart_quill_delta/dart_quill_delta.dart';
import 'package:flutter_quill/flutter_quill.dart' hide Block;
import 'package:flutter_test/flutter_test.dart';
import 'package:myarchive/data/models/block.dart';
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

List<String> _lines(Document doc) {
  final text = doc.toPlainText();
  final trimmed = text.endsWith('\n')
      ? text.substring(0, text.length - 1)
      : text;
  return trimmed.split('\n');
}

void main() {
  test('جابه‌جایی خط ساده با خط بالایی و پایینی', () {
    final delta = Delta()
      ..insert('اول\n')
      ..insert('دوم\n')
      ..insert('سوم\n');

    final up = moveLineInDelta(delta, 1, -1)!;
    final upDoc = Document.fromJson(up.delta.toJson());
    expect(_lines(upDoc), ['دوم', 'اول', 'سوم']);
    expect(up.start, 0);
    expect(up.contentEnd, 3);

    final down = moveLineInDelta(delta, 1, 1)!;
    final downDoc = Document.fromJson(down.delta.toJson());
    expect(_lines(downDoc), ['اول', 'سوم', 'دوم']);
    expect(down.start, 8);

    // خط اول به بالا و خط آخر به پایین جابه‌جا نمی‌شود.
    expect(moveLineInDelta(delta, 0, -1), isNull);
    expect(moveLineInDelta(delta, 2, 1), isNull);
  });

  test('ویژگی تسک و چیپ مدیا همراه خط جابه‌جا می‌شود', () {
    final doc = documentFromBlocks([
      _block('t1', BlockKind.text, text: 'سلام'),
      _block('k1', BlockKind.task, text: 'کار اول'),
      _block(
        'f1',
        BlockKind.file,
        data: {'fileId': 'file-1', 'name': 'a.pdf'},
      ),
      _block('t2', BlockKind.text, text: 'پایان'),
    ]);

    // خط کار (خط ۱) را با خط مدیا (خط ۲) عوض می‌کنیم.
    final moved = moveLineInDelta(doc.toDelta(), 1, 1)!;
    final newDoc = Document.fromJson(moved.delta.toJson());
    final saved = blocksFromDocument(
      newDoc,
      itemId: 'item',
      old: const [],
    );

    expect(saved.firstWhere((b) => b.kind == BlockKind.file).id, 'f1');
    expect(saved.any((b) => b.kind == BlockKind.task), isTrue);

    // مدیا باید بالای تسک آمده باشد.
    final fileIndex = saved.indexWhere((b) => b.kind == BlockKind.file);
    final taskIndex = saved.indexWhere((b) => b.kind == BlockKind.task);
    expect(fileIndex, lessThan(taskIndex));
  });

  test('شماره خط بلوک‌ها با ساختار سند یکی است', () {
    final blocks = [
      _block('t1', BlockKind.text, text: 'خط اول'),
      _block('k1', BlockKind.task, text: 'کار'),
      _block('f1', BlockKind.file, data: {'fileId': 'file-1'}),
      _block('t2', BlockKind.text, text: 'ادامه', data: {'cont': true}),
      _block('t3', BlockKind.text, text: 'آخر'),
    ];
    final lines = blockLineIndexes(blocks);
    expect(lines['t1'], 0);
    expect(lines['k1'], 1);
    // مدیا و متن چسبیده به آن در یک خط‌اند.
    expect(lines['f1'], 2);
    expect(lines['t2'], 2);
    expect(lines['t3'], 3);

    final doc = documentFromBlocks(blocks);
    final plain = _lines(doc);
    expect(plain.length, 4);
    expect(lines['t3']! < plain.length, isTrue);
  });
}
