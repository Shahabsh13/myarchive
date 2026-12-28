import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/formula_engine.dart';
import 'grid_painter.dart' show kExcelGreen;
import 'workbook_model.dart';

/// The spell checker used by REVIEW > Spelling: Android's spell checker
/// service through Flutter (replaceable in tests).
SpellCheckService excelSpellCheckService = DefaultSpellCheckService();

/// Whether the platform has a native spell checker.
bool get nativeSpellCheckAvailable => WidgetsBinding.instance.platformDispatcher.nativeSpellCheckServiceDefined;

/// A word the checker flagged in a cell.
class SpellIssue {
  SpellIssue(this.row, this.column, this.start, this.end, this.word, this.suggestions);

  final int row;
  final int column;
  final int start;
  final int end;
  final String word;
  final List<String> suggestions;
}

/// Text cells of a sheet in Excel's order (row by row from the active
/// cell, wrapping around): no formulas, numbers, booleans or errors.
List<(int, int)> spellCheckCells(SheetModel sheet, int fromRow, int fromColumn) {
  final cells = <(int, int)>[];
  for (var r = 0; r < sheet.rows.length; r++) {
    final row = sheet.rows[r];
    for (var c = 0; c < row.length; c++) {
      final v = row[c];
      if (v.trim().isEmpty || sheet.formulas.containsKey(cellName(r, c))) continue;
      final value = sheet.textCells.contains(cellName(r, c)) ? v : parseCellValue(v);
      if (value is! String) continue;
      if (!RegExp(r'[A-Za-z\u0600-\u06FF\u00C0-\u024F]').hasMatch(v)) continue;
      cells.add((r, c));
    }
  }
  final start = cells.indexWhere((p) => p.$1 > fromRow || (p.$1 == fromRow && p.$2 >= fromColumn));
  if (start <= 0) return cells;
  return [...cells.sublist(start), ...cells.sublist(0, start)];
}

/// What the user chose in the Spelling dialog.
enum SpellAction { ignoreOnce, ignoreAll, change, changeAll, cancel }

/// Excel's Spelling dialog for one flagged word. Returns the action and
/// the replacement text.
Future<(SpellAction, String)?> showSpellingDialog(BuildContext context, SpellIssue issue, String cellText, String cellRef) {
  final change = TextEditingController(text: issue.suggestions.isEmpty ? issue.word : issue.suggestions.first);
  var selected = issue.suggestions.isEmpty ? -1 : 0;
  return showDialog<(SpellAction, String)>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Widget button(String label, SpellAction action) => SizedBox(
            width: 120,
            child: OutlinedButton(
              onPressed: () => Navigator.pop(ctx, (action, change.text)),
              child: Text(label, style: const TextStyle(fontSize: 12.5)),
            ),
          );
      return AlertDialog(
        title: Text('Spelling', style: const TextStyle(fontSize: 17)),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Not in Dictionary ($cellRef):', style: const TextStyle(fontSize: 12, color: Colors.black54)),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(border: Border.all(color: const Color(0xFFD0D0D0)), borderRadius: BorderRadius.circular(6)),
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: cellText.substring(0, issue.start)),
                  TextSpan(text: issue.word, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w700)),
                  TextSpan(text: cellText.substring(issue.end)),
                ])),
              ),
              const SizedBox(height: 10),
              const Text('Change to:', style: TextStyle(fontSize: 12, color: Colors.black54)),
              TextField(key: const ValueKey('spell-change'), controller: change, decoration: const InputDecoration(isDense: true)),
              const SizedBox(height: 8),
              const Text('Suggestions:', style: TextStyle(fontSize: 12, color: Colors.black54)),
              Container(
                height: 110,
                decoration: BoxDecoration(border: Border.all(color: const Color(0xFFD0D0D0)), borderRadius: BorderRadius.circular(6)),
                child: issue.suggestions.isEmpty
                    ? const Center(child: Text('(No Suggestions)', style: TextStyle(color: Colors.black45)))
                    : ListView(children: [
                        for (var i = 0; i < issue.suggestions.length; i++)
                          ListTile(
                            dense: true,
                            visualDensity: VisualDensity.compact,
                            selected: i == selected,
                            selectedColor: kExcelGreen,
                            title: Text(issue.suggestions[i]),
                            onTap: () => setState(() {
                              selected = i;
                              change.text = issue.suggestions[i];
                            }),
                          ),
                      ]),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 8, runSpacing: 6, children: [
                button('Ignore Once', SpellAction.ignoreOnce),
                button('Ignore All', SpellAction.ignoreAll),
                button('Change', SpellAction.change),
                button('Change All', SpellAction.changeAll),
              ]),
            ]),
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, (SpellAction.cancel, '')), child: const Text('Cancel'))],
      );
    }),
  );
}

/// Replaces every whole-word occurrence of [word] in [text].
String replaceWholeWord(String text, String word, String replacement) {
  final pattern = RegExp('(?<![\\p{L}\\p{N}])${RegExp.escape(word)}(?![\\p{L}\\p{N}])', unicode: true);
  return text.replaceAll(pattern, replacement);
}
