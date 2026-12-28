import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../services/formula_engine.dart';
import 'excel_chart.dart';
import 'grid_painter.dart' show kExcelGreen, hexToColor;
import 'selection.dart';
import 'table_ops.dart' show kTableStyleNames, tableStylePalette, tableStyleLabel;
import 'sheet_ops.dart' show FindOptions, cfRuleDescription, cfRulesByPriority, renumberCfPriorities, setCfStopIfTrue;
import 'workbook_model.dart';
import 'xlsx_io.dart' show parseSqref, sqrefOf;

// ---------------------------------------------------------------------------
// Small building blocks
// ---------------------------------------------------------------------------

Widget _section(String text) => Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Text(text, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: kExcelGreen)),
    );

List<Widget> okCancel(BuildContext context, VoidCallback onOk, {String ok = 'OK'}) => [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(style: FilledButton.styleFrom(backgroundColor: kExcelGreen), onPressed: onOk, child: Text(ok)),
    ];

/// Excel's color palette: theme colors and standard colors.
const List<String> kThemePalette = [
  'FFFFFF', '000000', 'E7E6E6', '44546A', '4472C4', 'ED7D31', 'A5A5A5', 'FFC000', '5B9BD5', '70AD47', //
  'F2F2F2', '808080', 'D0CECE', 'D6DCE4', 'D9E1F2', 'FCE4D6', 'EDEDED', 'FFF2CC', 'DDEBF7', 'E2EFDA',
  'D9D9D9', '595959', 'AEAAAA', 'ACB9CA', 'B4C6E7', 'F8CBAD', 'DBDBDB', 'FFE699', 'BDD7EE', 'C6E0B4',
  'BFBFBF', '404040', '757171', '8497B0', '8EA9DB', 'F4B084', 'C9C9C9', 'FFD966', '9BC2E6', 'A9D08E',
  'A6A6A6', '262626', '3A3838', '333F4F', '305496', 'C65911', '7B7B7B', 'BF8F00', '2F75B5', '548235',
];
const List<String> kStandardColors = ['C00000', 'FF0000', 'FFC000', 'FFFF00', '92D050', '00B050', '00B0F0', '0070C0', '002060', '7030A0'];

/// A color picker like Excel's: returns a hex color, '' for none/automatic,
/// or null when cancelled.
Future<String?> pickColor(BuildContext context, String title, {String noneLabel = 'No Fill'}) {
  Widget swatch(BuildContext ctx, String hex) => InkWell(
        onTap: () => Navigator.pop(ctx, hex),
        child: Container(
          width: 24,
          height: 24,
          margin: const EdgeInsets.all(1.5),
          decoration: BoxDecoration(color: hexToColor(hex), border: Border.all(color: const Color(0xFFBFBFBF))),
        ),
      );
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 290,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.format_color_reset),
                title: Text(noneLabel),
                onTap: () => Navigator.pop(ctx, ''),
              ),
              const Text('Theme Colors', style: TextStyle(fontSize: 12)),
              Wrap(children: [for (final c in kThemePalette) swatch(ctx, c)]),
              const SizedBox(height: 8),
              const Text('Standard Colors', style: TextStyle(fontSize: 12)),
              Wrap(children: [for (final c in kStandardColors) swatch(ctx, c)]),
            ],
          ),
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
    ),
  );
}

Future<double?> askNumber(BuildContext context, String title, String label, double initial, {double min = 0, double max = 409}) async {
  final controller = TextEditingController(text: formatNumber(initial));
  final result = await showDialog<double>(
    context: context,
    builder: (ctx) {
      void submit() {
        final v = double.tryParse(controller.text.trim());
        if (v == null || v < min || v > max) return;
        Navigator.pop(ctx, v);
      }

      return AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(labelText: label, helperText: 'Between ${formatNumber(min)} and ${formatNumber(max)}'),
          onSubmitted: (_) => submit(),
        ),
        actions: okCancel(ctx, submit),
      );
    },
  );
  controller.dispose();
  return result;
}

Future<String?> askText(BuildContext context, String title, String label,
    {String initial = '', bool multiline = false, bool obscure = false, String? helper}) async {
  final controller = TextEditingController(text: initial);
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        obscureText: obscure,
        minLines: multiline ? 3 : 1,
        maxLines: multiline ? 8 : 1,
        decoration: InputDecoration(labelText: label, helperText: helper),
        onSubmitted: multiline ? null : (_) => Navigator.pop(ctx, controller.text),
      ),
      actions: okCancel(ctx, () => Navigator.pop(ctx, controller.text)),
    ),
  );
  controller.dispose();
  return result;
}

Future<bool> confirm(BuildContext context, String title, String message, {String ok = 'OK'}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: okCancel(ctx, () => Navigator.pop(ctx, true), ok: ok),
    ),
  );
  return r == true;
}

Future<void> inform(BuildContext context, String title, String message) => showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK'))],
      ),
    );

/// Pick one of [items]; returns its index.
Future<int?> pickOne(BuildContext context, String title, List<String> items, {int? selected}) => showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(title),
        children: [
          for (var i = 0; i < items.length; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, i),
              child: Row(children: [
                Icon(i == selected ? Icons.radio_button_checked : Icons.radio_button_off, size: 18, color: kExcelGreen),
                const SizedBox(width: 10),
                Expanded(child: Text(items[i])),
              ]),
            ),
        ],
      ),
    );

// ---------------------------------------------------------------------------
// Number formats
// ---------------------------------------------------------------------------

/// Currency symbols offered like Excel's Accounting/Currency menus.
const List<(String, String)> kCurrencies = [
  (r'$', r'"$"'),
  ('€', '[\$€-2]'),
  ('£', '[\$£-809]'),
  ('¥', '[\$¥-411]'),
  ('ریال', '[\$ریال-429]'),
  ('تومان', '"تومان"'),
];

String _decimals(int d) => d <= 0 ? '' : '.${'0' * d}';

/// Currency format: symbol before the number, negatives with a minus.
String currencyFormat(String symbol, {int decimals = 2}) {
  final token = kCurrencies.firstWhere((c) => c.$1 == symbol, orElse: () => (symbol, '"$symbol"')).$2;
  final after = symbol == 'ریال' || symbol == 'تومان';
  final number = '#,##0${_decimals(decimals)}';
  return after ? '$number\\ $token;-$number\\ $token' : '$token$number;-$token$number';
}

/// Accounting format like Excel's (symbol aligned left, dash for zero).
String accountingFormat(String symbol, {int decimals = 2}) {
  final token = kCurrencies.firstWhere((c) => c.$1 == symbol, orElse: () => (symbol, '"$symbol"')).$2;
  final number = '#,##0${_decimals(decimals)}';
  final q = '?' * decimals;
  final after = symbol == 'ریال' || symbol == 'تومان';
  if (after) {
    return '_-* $number\\ ${token}_-;-* $number\\ ${token}_-;_-* "-"$q\\ ${token}_-;_-@_-';
  }
  return '_($token* ${number}_);_($token* \\($number\\);_($token* "-"${q}_);_(@_)';
}

/// The number format categories of Format Cells and the Number group.
const List<String> kNumberCategories = [
  'General', 'Number', 'Currency', 'Accounting', 'Short Date', 'Long Date', 'Time', //
  'Percentage', 'Fraction', 'Scientific', 'Text', 'Custom',
];

String formatForCategory(String category, {int decimals = 2, String symbol = r'$', bool thousands = true}) {
  switch (category) {
    case 'Number':
      return '${thousands ? '#,##0' : '0'}${_decimals(decimals)}';
    case 'Currency':
      return currencyFormat(symbol, decimals: decimals);
    case 'Accounting':
      return accountingFormat(symbol, decimals: decimals);
    case 'Short Date':
      return 'm/d/yyyy';
    case 'Long Date':
      return '[\$-F800]dddd, mmmm dd, yyyy';
    case 'Time':
      return '[\$-F400]h:mm:ss AM/PM';
    case 'Percentage':
      return '0${_decimals(decimals)}%';
    case 'Fraction':
      return '# ?/?';
    case 'Scientific':
      return '0${_decimals(decimals)}E+00';
    case 'Text':
      return '@';
  }
  return 'General';
}

/// Adds or removes one decimal place from a format code.
String changeDecimals(String code, int delta, String sampleValue) {
  if (code == 'General' || code.isEmpty) {
    final dot = sampleValue.indexOf('.');
    final current = dot < 0 ? 0 : sampleValue.length - dot - 1;
    final next = (current + delta).clamp(0, 15);
    return '0${_decimals(next)}';
  }
  // Change every number section.
  return code.split(';').map((section) {
    final m = RegExp(r'([#0,]*0)(\.0*)?').firstMatch(section);
    if (m == null) return section;
    final current = (m.group(2)?.length ?? 1) - 1;
    final next = (current + delta).clamp(0, 15);
    final replaced = '${m.group(1)}${_decimals(next)}';
    var out = section.replaceRange(m.start, m.end, replaced);
    // Accounting zero section "-"?? follows the decimals.
    out = out.replaceAllMapped(RegExp(r'"-"\?*'), (_) => '"-"${'?' * next}');
    return out;
  }).join(';');
}

// ---------------------------------------------------------------------------
// Format Cells
// ---------------------------------------------------------------------------

const List<String> kFontNames = [
  'Calibri', 'Arial', 'Times New Roman', 'Cambria', 'Courier New', 'Georgia', 'Segoe UI', //
  'Tahoma', 'Verdana', 'B Nazanin', 'B Titr', 'Vazirmatn',
];
const List<double> kFontSizes = [8, 9, 10, 11, 12, 14, 16, 18, 20, 22, 24, 26, 28, 36, 48, 72];

/// Excel's Format Cells dialog. Returns a style patch for the selection.
Future<Map<String, dynamic>?> showFormatCellsDialog(BuildContext context, Map<String, dynamic> current, {String sample = '1234.5', int initialTab = 0}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (ctx) => _FormatCellsDialog(current: current, sample: sample, initialTab: initialTab),
  );
}

class _FormatCellsDialog extends StatefulWidget {
  const _FormatCellsDialog({required this.current, required this.sample, required this.initialTab});
  final Map<String, dynamic> current;
  final String sample;
  final int initialTab;

  @override
  State<_FormatCellsDialog> createState() => _FormatCellsDialogState();
}

class _FormatCellsDialogState extends State<_FormatCellsDialog> {
  final Map<String, dynamic> patch = {};
  late String code = (widget.current['formatCode'] as String?) ?? 'General';
  String category = 'General';
  int decimals = 2;
  String symbol = r'$';
  bool thousands = true;
  late final TextEditingController custom = TextEditingController(text: code);

  dynamic value(String key) => patch.containsKey(key) ? patch[key] : widget.current[key];

  @override
  void dispose() {
    custom.dispose();
    super.dispose();
  }

  void _setCategory(String c) {
    setState(() {
      category = c;
      if (c != 'Custom') {
        code = formatForCategory(c, decimals: decimals, symbol: symbol, thousands: thousands);
        custom.text = code;
      }
      patch['formatCode'] = code;
    });
  }

  @override
  Widget build(BuildContext context) {
    final preview = () {
      try {
        final n = parseNumber(widget.sample);
        return n == null ? widget.sample : formatWithPattern(n, code);
      } catch (_) {
        return widget.sample;
      }
    }();
    Widget numberTab() => ListView(children: [
          DropdownButtonFormField<String>(
            initialValue: category,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [for (final c in kNumberCategories) DropdownMenuItem(value: c, child: Text(c))],
            onChanged: (c) => _setCategory(c ?? 'General'),
          ),
          if (const ['Number', 'Currency', 'Accounting', 'Percentage', 'Scientific'].contains(category))
            Row(children: [
              const Text('Decimal places'),
              const Spacer(),
              IconButton(onPressed: decimals > 0 ? () { decimals--; _setCategory(category); } : null, icon: const Icon(Icons.remove)),
              Text('$decimals'),
              IconButton(onPressed: decimals < 15 ? () { decimals++; _setCategory(category); } : null, icon: const Icon(Icons.add)),
            ]),
          if (category == 'Number')
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: thousands,
              title: const Text('Use 1000 Separator (,)'),
              onChanged: (v) { thousands = v ?? true; _setCategory(category); },
            ),
          if (category == 'Currency' || category == 'Accounting')
            DropdownButtonFormField<String>(
              initialValue: symbol,
              decoration: const InputDecoration(labelText: 'Symbol'),
              items: [for (final c in kCurrencies) DropdownMenuItem(value: c.$1, child: Text(c.$1))],
              onChanged: (v) { symbol = v ?? r'$'; _setCategory(category); },
            ),
          if (category == 'Custom')
            TextField(
              controller: custom,
              decoration: const InputDecoration(labelText: 'Type'),
              onChanged: (v) => setState(() { code = v; patch['formatCode'] = v; }),
            ),
          _section('Sample'),
          Text(preview, style: const TextStyle(fontSize: 15)),
        ]);

    Widget alignTab() => ListView(children: [
          DropdownButtonFormField<String>(
            initialValue: (value('align') as String?) ?? 'general',
            decoration: const InputDecoration(labelText: 'Horizontal'),
            items: const [
              DropdownMenuItem(value: 'general', child: Text('General')),
              DropdownMenuItem(value: 'left', child: Text('Left (Indent)')),
              DropdownMenuItem(value: 'center', child: Text('Center')),
              DropdownMenuItem(value: 'right', child: Text('Right (Indent)')),
              DropdownMenuItem(value: 'fill', child: Text('Fill')),
              DropdownMenuItem(value: 'justify', child: Text('Justify')),
              DropdownMenuItem(value: 'centerContinuous', child: Text('Center Across Selection')),
            ],
            onChanged: (v) => setState(() => patch['align'] = v),
          ),
          DropdownButtonFormField<String>(
            initialValue: (value('valign') as String?) ?? 'bottom',
            decoration: const InputDecoration(labelText: 'Vertical'),
            items: const [
              DropdownMenuItem(value: 'top', child: Text('Top')),
              DropdownMenuItem(value: 'center', child: Text('Center')),
              DropdownMenuItem(value: 'bottom', child: Text('Bottom')),
            ],
            onChanged: (v) => setState(() => patch['valign'] = v),
          ),
          Row(children: [
            const Text('Indent'),
            const Spacer(),
            IconButton(onPressed: () => setState(() => patch['indent'] = ((value('indent') as num?)?.toInt() ?? 0) > 0 ? ((value('indent') as num?)!.toInt() - 1) : 0), icon: const Icon(Icons.remove)),
            Text('${(value('indent') as num?)?.toInt() ?? 0}'),
            IconButton(onPressed: () => setState(() => patch['indent'] = ((value('indent') as num?)?.toInt() ?? 0) + 1), icon: const Icon(Icons.add)),
          ]),
          Row(children: [
            const Text('Orientation (degrees)'),
            const Spacer(),
            DropdownButton<int>(
              value: () {
                final r = (value('rotation') as num?)?.toInt() ?? 0;
                return const [0, 45, 90, 135, 180, 255].contains(r) ? r : 0;
              }(),
              items: const [
                DropdownMenuItem(value: 0, child: Text('0°')),
                DropdownMenuItem(value: 45, child: Text('45°')),
                DropdownMenuItem(value: 90, child: Text('90°')),
                DropdownMenuItem(value: 135, child: Text('-45°')),
                DropdownMenuItem(value: 180, child: Text('-90°')),
                DropdownMenuItem(value: 255, child: Text('Vertical')),
              ],
              onChanged: (v) => setState(() => patch['rotation'] = v ?? 0),
            ),
          ]),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: value('wrap') == true,
            title: const Text('Wrap text'),
            onChanged: (v) => setState(() => patch['wrap'] = v == true),
          ),
        ]);

    Widget fontTab() => ListView(children: [
          DropdownButtonFormField<String>(
            initialValue: kFontNames.contains(value('fontName') ?? value('fontFamily')) ? (value('fontName') ?? value('fontFamily')) as String : 'Calibri',
            decoration: const InputDecoration(labelText: 'Font'),
            items: [for (final f in kFontNames) DropdownMenuItem(value: f, child: Text(f))],
            onChanged: (v) => setState(() => patch['fontName'] = v),
          ),
          DropdownButtonFormField<double>(
            initialValue: kFontSizes.contains((value('fontSize') as num?)?.toDouble() ?? 11) ? ((value('fontSize') as num?)?.toDouble() ?? 11) : 11,
            decoration: const InputDecoration(labelText: 'Size'),
            items: [for (final s in kFontSizes) DropdownMenuItem(value: s, child: Text(formatNumber(s)))],
            onChanged: (v) => setState(() => patch['fontSize'] = v),
          ),
          for (final (key, label) in const [('bold', 'Bold'), ('italic', 'Italic'), ('underline', 'Underline'), ('strike', 'Strikethrough')])
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: value(key) == true,
              title: Text(label),
              onChanged: (v) => setState(() => patch[key] = v == true),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Color'),
            trailing: Container(width: 28, height: 20, color: hexToColor(value('color')) ?? Colors.black),
            onTap: () async {
              final c = await pickColor(context, 'Font Color', noneLabel: 'Automatic');
              if (c != null) setState(() => patch['color'] = c);
            },
          ),
        ]);

    Widget fillTab() => ListView(children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Background Color'),
            trailing: Container(width: 28, height: 20, decoration: BoxDecoration(color: hexToColor(value('fill')), border: Border.all(color: Colors.black26))),
            onTap: () async {
              final c = await pickColor(context, 'Fill Color');
              if (c != null) setState(() => patch['fill'] = c);
            },
          ),
        ]);

    Widget protectionTab() => ListView(children: [
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: value('locked') != false,
            title: const Text('Locked'),
            onChanged: (v) => setState(() => patch['locked'] = v == true),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: value('hidden') == true,
            title: const Text('Hidden'),
            onChanged: (v) => setState(() => patch['hidden'] = v == true),
          ),
          const Text('Locking cells or hiding formulas has no effect until you protect the worksheet (REVIEW > Protect Sheet).',
              style: TextStyle(fontSize: 12, color: Colors.black54)),
        ]);

    return DefaultTabController(
      length: 5,
      initialIndex: widget.initialTab,
      child: AlertDialog(
        title: const Text('Format Cells'),
        contentPadding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        content: SizedBox(
          width: 360,
          height: 400,
          child: Column(children: [
            const TabBar(
              isScrollable: true,
              labelColor: kExcelGreen,
              indicatorColor: kExcelGreen,
              tabs: [Tab(text: 'Number'), Tab(text: 'Alignment'), Tab(text: 'Font'), Tab(text: 'Fill'), Tab(text: 'Protection')],
            ),
            Expanded(child: TabBarView(children: [numberTab(), alignTab(), fontTab(), fillTab(), protectionTab()])),
          ]),
        ),
        actions: okCancel(context, () => Navigator.pop(context, patch)),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Find & Replace
// ---------------------------------------------------------------------------

/// What the Find & Replace dialog asks the page to do.
abstract class FindReplaceHost {
  /// Selects the next match; returns a status text.
  String findNext(String query, FindOptions options);
  List<(int, int, int)> findAll(String query, FindOptions options);
  String cellLabel((int, int, int) cell);
  void goTo((int, int, int) cell);
  String replaceCurrent(String query, String replacement, FindOptions options);
  int replaceAll(String query, String replacement, FindOptions options);
}

Future<void> showFindReplaceDialog(BuildContext context, FindReplaceHost host, {bool replace = false}) =>
    showDialog<void>(context: context, builder: (_) => _FindReplaceDialog(host: host, replace: replace));

class _FindReplaceDialog extends StatefulWidget {
  const _FindReplaceDialog({required this.host, required this.replace});
  final FindReplaceHost host;
  final bool replace;

  @override
  State<_FindReplaceDialog> createState() => _FindReplaceDialogState();
}

class _FindReplaceDialogState extends State<_FindReplaceDialog> {
  final find = TextEditingController();
  final replaceWith = TextEditingController();
  late bool replaceMode = widget.replace;
  bool workbook = false, formulas = true, matchCase = false, entire = false, options = false;
  String status = '';
  List<(int, int, int)> results = [];

  FindOptions get opts => FindOptions(workbook: workbook, formulas: replaceMode ? true : formulas, matchCase: matchCase, entireCell: entire);

  @override
  void dispose() {
    find.dispose();
    replaceWith.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final h = widget.host;
    return AlertDialog(
      title: Row(children: [
        const Text('Find and Replace'),
        const Spacer(),
        SegmentedButton<bool>(
          segments: const [ButtonSegment(value: false, label: Text('Find')), ButtonSegment(value: true, label: Text('Replace'))],
          selected: {replaceMode},
          showSelectedIcon: false,
          onSelectionChanged: (s) => setState(() => replaceMode = s.first),
        ),
      ]),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            TextField(controller: find, autofocus: true, decoration: const InputDecoration(labelText: 'Find what')),
            if (replaceMode) TextField(controller: replaceWith, decoration: const InputDecoration(labelText: 'Replace with')),
            TextButton.icon(
              onPressed: () => setState(() => options = !options),
              icon: Icon(options ? Icons.expand_less : Icons.expand_more),
              label: const Text('Options'),
            ),
            if (options) ...[
              Row(children: [
                const Text('Within: '),
                DropdownButton<bool>(
                  value: workbook,
                  items: const [DropdownMenuItem(value: false, child: Text('Sheet')), DropdownMenuItem(value: true, child: Text('Workbook'))],
                  onChanged: (v) => setState(() => workbook = v ?? false),
                ),
                const SizedBox(width: 12),
                const Text('Look in: '),
                DropdownButton<bool>(
                  value: replaceMode ? true : formulas,
                  items: const [DropdownMenuItem(value: true, child: Text('Formulas')), DropdownMenuItem(value: false, child: Text('Values'))],
                  onChanged: replaceMode ? null : (v) => setState(() => formulas = v ?? true),
                ),
              ]),
              CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: matchCase, title: const Text('Match case'), onChanged: (v) => setState(() => matchCase = v == true)),
              CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: entire, title: const Text('Match entire cell contents'), onChanged: (v) => setState(() => entire = v == true)),
            ],
            if (status.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(status, style: const TextStyle(fontSize: 12))),
            if (results.isNotEmpty)
              SizedBox(
                height: 160,
                child: ListView(children: [
                  for (final r in results)
                    ListTile(dense: true, title: Text(h.cellLabel(r), style: const TextStyle(fontSize: 12)), onTap: () => h.goTo(r)),
                ]),
              ),
          ]),
        ),
      ),
      actions: [
        if (replaceMode) ...[
          TextButton(
            onPressed: () => setState(() => status = '${h.replaceAll(find.text, replaceWith.text, opts)} replacements made.'),
            child: const Text('Replace All'),
          ),
          TextButton(onPressed: () => setState(() => status = h.replaceCurrent(find.text, replaceWith.text, opts)), child: const Text('Replace')),
        ],
        TextButton(
          onPressed: () => setState(() {
            results = h.findAll(find.text, opts);
            status = '${results.length} cell(s) found';
          }),
          child: const Text('Find All'),
        ),
        TextButton(onPressed: () => setState(() => status = h.findNext(find.text, opts)), child: const Text('Find Next')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Sort
// ---------------------------------------------------------------------------

/// Custom Sort: levels of (column, ascending) and "My data has headers".
Future<(List<(int, bool)>, bool)?> showSortDialog(BuildContext context, List<(int, String)> columns, bool hasHeader) {
  return showDialog<(List<(int, bool)>, bool)>(
    context: context,
    builder: (ctx) {
      final levels = <(int, bool)>[(columns.first.$1, true)];
      var headers = hasHeader;
      return StatefulBuilder(builder: (ctx, setState) {
        return AlertDialog(
          title: const Text('Sort'),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: headers,
                title: const Text('My data has headers'),
                onChanged: (v) => setState(() => headers = v == true),
              ),
              for (var i = 0; i < levels.length; i++)
                Row(children: [
                  Text(i == 0 ? 'Sort by ' : 'Then by '),
                  Expanded(
                    child: DropdownButton<int>(
                      isExpanded: true,
                      value: levels[i].$1,
                      items: [for (final c in columns) DropdownMenuItem(value: c.$1, child: Text(c.$2, overflow: TextOverflow.ellipsis))],
                      onChanged: (v) => setState(() => levels[i] = (v ?? levels[i].$1, levels[i].$2)),
                    ),
                  ),
                  DropdownButton<bool>(
                    value: levels[i].$2,
                    items: const [DropdownMenuItem(value: true, child: Text('A to Z')), DropdownMenuItem(value: false, child: Text('Z to A'))],
                    onChanged: (v) => setState(() => levels[i] = (levels[i].$1, v ?? true)),
                  ),
                  if (levels.length > 1)
                    IconButton(onPressed: () => setState(() => levels.removeAt(i)), icon: const Icon(Icons.delete_outline, size: 18)),
                ]),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: levels.length < 6 ? () => setState(() => levels.add((columns.first.$1, true))) : null,
                  icon: const Icon(Icons.add),
                  label: const Text('Add Level'),
                ),
              ),
            ]),
          ),
          actions: okCancel(ctx, () => Navigator.pop(ctx, (levels, headers))),
        );
      });
    },
  );
}

// ---------------------------------------------------------------------------
// AutoFilter menu
// ---------------------------------------------------------------------------

/// What the user chose in a filter dropdown.
class FilterChoice {
  FilterChoice(this.action, [this.spec]);

  /// sortAsc, sortDesc, clear, apply, custom, top10.
  final String action;
  final FilterSpec? spec;
}

Future<FilterChoice?> showFilterMenu(BuildContext context, String columnLabel, List<String> values, bool hasBlanks, FilterSpec? current, {required bool numeric}) {
  return showModalBottomSheet<FilterChoice>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _FilterSheet(label: columnLabel, values: values, hasBlanks: hasBlanks, current: current, numeric: numeric),
  );
}

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({required this.label, required this.values, required this.hasBlanks, required this.current, required this.numeric});
  final String label;
  final List<String> values;
  final bool hasBlanks;
  final FilterSpec? current;
  final bool numeric;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late final Set<String> checked = widget.current?.values != null ? widget.current!.values!.toSet() : widget.values.toSet();
  late bool blanks = widget.current?.values != null ? widget.current!.blanks : true;
  String search = '';

  @override
  Widget build(BuildContext context) {
    final shown = widget.values.where((v) => search.isEmpty || v.toLowerCase().contains(search.toLowerCase())).toList();
    final all = checked.length == widget.values.length && (!widget.hasBlanks || blanks);
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.75,
          child: Column(children: [
            ListTile(leading: const Icon(Icons.arrow_upward), title: Text(widget.numeric ? 'Sort Smallest to Largest' : 'Sort A to Z'), onTap: () => Navigator.pop(context, FilterChoice('sortAsc'))),
            ListTile(leading: const Icon(Icons.arrow_downward), title: Text(widget.numeric ? 'Sort Largest to Smallest' : 'Sort Z to A'), onTap: () => Navigator.pop(context, FilterChoice('sortDesc'))),
            ListTile(
              leading: const Icon(Icons.filter_alt_off_outlined),
              title: Text('Clear Filter From "${widget.label}"'),
              enabled: widget.current?.isActive ?? false,
              onTap: () => Navigator.pop(context, FilterChoice('clear')),
            ),
            ListTile(
              leading: const Icon(Icons.rule),
              title: Text(widget.numeric ? 'Number Filters…' : 'Text Filters…'),
              onTap: () => Navigator.pop(context, FilterChoice('custom')),
            ),
            if (widget.numeric)
              ListTile(leading: const Icon(Icons.leaderboard_outlined), title: const Text('Top 10…'), onTap: () => Navigator.pop(context, FilterChoice('top10'))),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search'),
                onChanged: (v) => setState(() => search = v),
              ),
            ),
            Expanded(
              child: ListView(children: [
                CheckboxListTile(
                  dense: true,
                  value: all,
                  title: const Text('(Select All)'),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      checked.addAll(widget.values);
                      blanks = true;
                    } else {
                      checked.clear();
                      blanks = false;
                    }
                  }),
                ),
                for (final v in shown)
                  CheckboxListTile(
                    dense: true,
                    value: checked.contains(v),
                    title: Text(v),
                    onChanged: (on) => setState(() => on == true ? checked.add(v) : checked.remove(v)),
                  ),
                if (widget.hasBlanks)
                  CheckboxListTile(dense: true, value: blanks, title: const Text('(Blanks)'), onChanged: (on) => setState(() => blanks = on == true)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: okCancel(context, () {
                if (all) {
                  Navigator.pop(context, FilterChoice('clear'));
                } else {
                  Navigator.pop(context, FilterChoice('apply', FilterSpec(values: checked.toList(), blanks: blanks)));
                }
              })),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Custom AutoFilter: two conditions joined by And / Or.
Future<FilterSpec?> showCustomFilterDialog(BuildContext context, {required bool numeric}) {
  const ops = [
    ('equal', 'equals'),
    ('notEqual', 'does not equal'),
    ('greaterThan', 'is greater than'),
    ('greaterThanOrEqual', 'is greater than or equal to'),
    ('lessThan', 'is less than'),
    ('lessThanOrEqual', 'is less than or equal to'),
    ('beginsWith', 'begins with'),
    ('endsWith', 'ends with'),
    ('contains', 'contains'),
    ('notContains', 'does not contain'),
  ];
  final a = TextEditingController(), b = TextEditingController();
  var op1 = numeric ? 'greaterThan' : 'contains', op2 = 'lessThan';
  var and = true;
  (String, String) encode(String op, String v) => switch (op) {
        'beginsWith' => ('equal', '$v*'),
        'endsWith' => ('equal', '*$v'),
        'contains' => ('equal', '*$v*'),
        'notContains' => ('notEqual', '*$v*'),
        _ => (op, v),
      };
  return showDialog<FilterSpec>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      Widget row(String op, ValueChanged<String> onOp, TextEditingController c) => Row(children: [
            Expanded(
              child: DropdownButton<String>(
                isExpanded: true,
                value: op,
                items: [for (final o in ops) DropdownMenuItem(value: o.$1, child: Text(o.$2, style: const TextStyle(fontSize: 13)))],
                onChanged: (v) => setState(() => onOp(v ?? op)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(child: TextField(controller: c)),
          ]);
      return AlertDialog(
        title: const Text('Custom AutoFilter'),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Align(alignment: Alignment.centerLeft, child: Text('Show rows where:')),
            row(op1, (v) => op1 = v, a),
            Row(children: [
              Radio<bool>(value: true, groupValue: and, onChanged: (v) => setState(() => and = true)),
              const Text('And'),
              Radio<bool>(value: false, groupValue: and, onChanged: (v) => setState(() => and = false)),
              const Text('Or'),
            ]),
            row(op2, (v) => op2 = v, b),
            const Text('Use ? to represent any single character. Use * to represent any series of characters.', style: TextStyle(fontSize: 11, color: Colors.black54)),
          ]),
        ),
        actions: okCancel(ctx, () {
          final custom = <(String, String)>[];
          if (a.text.isNotEmpty) custom.add(encode(op1, a.text));
          if (b.text.isNotEmpty) custom.add(encode(op2, b.text));
          if (custom.isEmpty) return;
          Navigator.pop(ctx, FilterSpec(custom: custom, and: and));
        }),
      );
    }),
  );
}

Future<FilterSpec?> showTop10Dialog(BuildContext context) {
  var top = true, percent = false;
  final n = TextEditingController(text: '10');
  return showDialog<FilterSpec>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Top 10 AutoFilter'),
          content: Row(children: [
            DropdownButton<bool>(value: top, items: const [DropdownMenuItem(value: true, child: Text('Top')), DropdownMenuItem(value: false, child: Text('Bottom'))], onChanged: (v) => setState(() => top = v ?? true)),
            const SizedBox(width: 8),
            SizedBox(width: 60, child: TextField(controller: n, keyboardType: TextInputType.number)),
            const SizedBox(width: 8),
            DropdownButton<bool>(value: percent, items: const [DropdownMenuItem(value: false, child: Text('Items')), DropdownMenuItem(value: true, child: Text('Percent'))], onChanged: (v) => setState(() => percent = v ?? false)),
          ]),
          actions: okCancel(ctx, () {
            final v = double.tryParse(n.text);
            if (v == null || v <= 0) return;
            Navigator.pop(ctx, FilterSpec(top: (top, percent, v)));
          }),
        )),
  );
}

// ---------------------------------------------------------------------------
// Conditional formatting
// ---------------------------------------------------------------------------

/// Excel's preset highlight formats: (label, font color, fill, border).
const List<(String, String?, String?, String?)> kCfPresets = [
  ('Light Red Fill with Dark Red Text', '9C0006', 'FFC7CE', null),
  ('Yellow Fill with Dark Yellow Text', '9C5700', 'FFEB9C', null),
  ('Green Fill with Dark Green Text', '006100', 'C6EFCE', null),
  ('Light Red Fill', null, 'FFC7CE', null),
  ('Red Text', '9C0006', null, null),
  ('Red Border', null, null, 'FF0000'),
];

/// A highlight rule dialog: values (0–2) and a preset format index.
Future<(List<String>, int)?> showCfValueDialog(BuildContext context, String title, String prompt, int valueCount, {String hint = ''}) {
  final a = TextEditingController(text: hint), b = TextEditingController();
  var preset = 0;
  return showDialog<(List<String>, int)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 360,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(prompt),
              if (valueCount >= 1) TextField(controller: a, autofocus: true),
              if (valueCount >= 2) ...[const Text('and'), TextField(controller: b)],
              const SizedBox(height: 8),
              const Text('with'),
              DropdownButton<int>(
                isExpanded: true,
                value: preset,
                items: [
                  for (var i = 0; i < kCfPresets.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: hexToColor(kCfPresets[i].$3),
                          border: kCfPresets[i].$4 == null ? null : Border.all(color: hexToColor(kCfPresets[i].$4)!),
                        ),
                        child: Text(kCfPresets[i].$1, style: TextStyle(fontSize: 13, color: hexToColor(kCfPresets[i].$2))),
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => preset = v ?? 0),
              ),
            ]),
          ),
          actions: okCancel(ctx, () {
            final values = [if (valueCount >= 1) a.text.trim(), if (valueCount >= 2) b.text.trim()];
            if (values.any((v) => v.isEmpty)) return;
            Navigator.pop(ctx, (values, preset));
          }),
        )),
  );
}

// ---------------------------------------------------------------------------
// Conditional Formatting Rules Manager
// ---------------------------------------------------------------------------

/// The formula Excel stores for a text rule.
String cfTextFormula(String type, String text, String topLeft) {
  final t = text.replaceAll('"', '""');
  switch (type) {
    case 'notContainsText':
      return 'ISERROR(SEARCH("$t",$topLeft))';
    case 'beginsWith':
      return 'LEFT($topLeft,LEN("$t"))="$t"';
    case 'endsWith':
      return 'RIGHT($topLeft,LEN("$t"))="$t"';
    default:
      return 'NOT(ISERROR(SEARCH("$t",$topLeft)))';
  }
}

Widget _cfPreview(WorkbookModel book, CfRule rule) {
  if (rule.type == 'colorScale' || rule.type == 'dataBar') {
    final colors = rule.colors.isEmpty ? ['638EC6'] : rule.colors;
    return Container(
      width: 64,
      height: 22,
      decoration: BoxDecoration(
        gradient: colors.length > 1 ? LinearGradient(colors: [for (final c in colors) hexToColor(c) ?? Colors.white]) : null,
        color: colors.length == 1 ? hexToColor(colors.first) : null,
        border: Border.all(color: const Color(0xFFD0D0D0)),
      ),
    );
  }
  if (rule.raw != null && rule.dxfId == null) {
    return const SizedBox(width: 64, height: 22, child: Center(child: Text('—', style: TextStyle(fontSize: 12))));
  }
  final dxf = book.styles.renderDxf(rule.dxfId);
  return Container(
    width: 64,
    height: 22,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: hexToColor(dxf['fill']) ?? Colors.white,
      border: Border.all(color: hexToColor(dxf['borderColor']) ?? const Color(0xFFD0D0D0)),
    ),
    child: Text('AaBbCc',
        style: TextStyle(
          fontSize: 11,
          color: hexToColor(dxf['color']) ?? Colors.black,
          fontWeight: dxf['bold'] == true ? FontWeight.w700 : FontWeight.w400,
          fontStyle: dxf['italic'] == true ? FontStyle.italic : FontStyle.normal,
        )),
  );
}

/// Excel's Conditional Formatting Rules Manager: shows the rules of the
/// selection or the sheet in priority order; edit, delete, move up/down
/// and Stop If True. Returns the sheet's new rule list (priorities 1..n)
/// or null when cancelled.
Future<List<CfRule>?> showCfRulesManager(BuildContext context, WorkbookModel book, int sheetIndex, CellRange selection) {
  final sheet = book.sheets[sheetIndex];
  final rules = [for (final r in cfRulesByPriority(sheet)) r.clone()];
  var scope = rules.any((r) => r.ranges.any((x) => x.intersects(selection))) ? 0 : 1;
  CfRule? selected;
  return showDialog<List<CfRule>>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final shown = [for (final r in rules) if (scope == 1 || r.ranges.any((x) => x.intersects(selection))) r];
      if (selected != null && !shown.contains(selected)) selected = null;
      void move(int delta) {
        final rule = selected;
        if (rule == null) return;
        // Move past the neighbour shown in the list (hidden rules keep
        // their relative place).
        final shownIndex = shown.indexOf(rule);
        final target = shownIndex + delta;
        if (target < 0 || target >= shown.length) return;
        final other = shown[target];
        final a = rules.indexOf(rule), b = rules.indexOf(other);
        rules[a] = other;
        rules[b] = rule;
        setState(() {});
      }

      return AlertDialog(
        title: const Text('Conditional Formatting Rules Manager'),
        contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
        content: SizedBox(
          width: 520,
          height: 380,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Text('Show formatting rules for: ', style: TextStyle(fontSize: 13)),
              Expanded(
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: scope,
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Current Selection', style: TextStyle(fontSize: 13))),
                    DropdownMenuItem(value: 1, child: Text('This Worksheet', style: TextStyle(fontSize: 13))),
                  ],
                  onChanged: (v) => setState(() => scope = v ?? 0),
                ),
              ),
            ]),
            Wrap(spacing: 4, children: [
              TextButton.icon(
                onPressed: selected == null
                    ? null
                    : () async {
                        final edited = await showCfRuleEditor(ctx, book, selected!);
                        if (edited != null) setState(() => rules[rules.indexOf(selected!)] = selected = edited);
                      },
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit Rule…'),
              ),
              TextButton.icon(
                onPressed: selected == null ? null : () => setState(() => rules.remove(selected)),
                icon: const Icon(Icons.delete_outline, size: 18),
                label: const Text('Delete Rule'),
              ),
              IconButton(tooltip: 'Move Up', onPressed: selected == null ? null : () => move(-1), icon: const Icon(Icons.arrow_upward, size: 18)),
              IconButton(tooltip: 'Move Down', onPressed: selected == null ? null : () => move(1), icon: const Icon(Icons.arrow_downward, size: 18)),
            ]),
            const Divider(height: 1),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Row(children: [
                Expanded(flex: 5, child: Text('Rule (applied in order shown)', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                SizedBox(width: 70, child: Text('Format', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                Expanded(flex: 3, child: Text('Applies to', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))),
                SizedBox(width: 56, child: Text('Stop If True', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700))),
              ]),
            ),
            Expanded(
              child: shown.isEmpty
                  ? const Center(child: Text('No rules', style: TextStyle(color: Colors.black54)))
                  : ListView(children: [
                      for (final rule in shown)
                        Material(
                          color: identical(rule, selected) ? kExcelGreen.withValues(alpha: 0.12) : Colors.transparent,
                          child: InkWell(
                            onTap: () => setState(() => selected = rule),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(children: [
                                Expanded(flex: 5, child: Text(cfRuleDescription(rule), style: const TextStyle(fontSize: 12.5))),
                                SizedBox(width: 70, child: Align(alignment: Alignment.centerLeft, child: _cfPreview(book, rule))),
                                Expanded(flex: 3, child: Text('=${sqrefOf(rule.ranges)}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 12))),
                                SizedBox(
                                  width: 56,
                                  child: Checkbox(
                                    value: rule.stopIfTrue,
                                    onChanged: (v) => setState(() => setCfStopIfTrue(rule, v ?? false)),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        ),
                    ]),
            ),
          ]),
        ),
        actions: okCancel(ctx, () {
          renumberCfPriorities(rules);
          Navigator.pop(ctx, rules);
        }),
      );
    }),
  );
}

/// Edit Formatting Rule: the range it applies to, its values and format.
Future<CfRule?> showCfRuleEditor(BuildContext context, WorkbookModel book, CfRule source) {
  final rule = source.clone();
  final range = TextEditingController(text: sqrefOf(rule.ranges));
  final v1 = TextEditingController(text: rule.type == 'top10' ? '${rule.rank ?? 10}' : (rule.formulas.isNotEmpty ? rule.formulas[0] : ''));
  final v2 = TextEditingController(text: rule.formulas.length > 1 ? rule.formulas[1] : '');
  final text = TextEditingController(text: rule.text ?? '');
  var op = rule.operator ?? 'between';
  int? preset;
  final hasFormat = rule.raw == null && rule.type != 'colorScale' && rule.type != 'dataBar';
  const textTypes = {'containsText', 'notContainsText', 'beginsWith', 'endsWith'};
  const ops = ['between', 'notBetween', 'equal', 'notEqual', 'greaterThan', 'lessThan', 'greaterThanOrEqual', 'lessThanOrEqual'];
  const opNames = ['between', 'not between', 'equal to', 'not equal to', 'greater than', 'less than', 'greater than or equal to', 'less than or equal to'];
  String? error;
  return showDialog<CfRule>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Edit Formatting Rule'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(cfRuleDescription(rule), style: const TextStyle(fontWeight: FontWeight.w600)),
                _section('Applies to'),
                TextField(controller: range, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true, hintText: 'A1:B10')),
                if (rule.raw == null && rule.type == 'cellIs') ...[
                  _section('Format only cells with Cell Value'),
                  DropdownButton<String>(
                    isExpanded: true,
                    value: op,
                    items: [for (var i = 0; i < ops.length; i++) DropdownMenuItem(value: ops[i], child: Text(opNames[i]))],
                    onChanged: (v) => setState(() => op = v ?? op),
                  ),
                  TextField(controller: v1, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true)),
                  if (op == 'between' || op == 'notBetween') ...[
                    const Text('and'),
                    TextField(controller: v2, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true)),
                  ],
                ],
                if (rule.raw == null && textTypes.contains(rule.type)) ...[
                  _section('Text'),
                  TextField(controller: text, decoration: const InputDecoration(isDense: true)),
                ],
                if (rule.raw == null && rule.type == 'top10') ...[
                  _section(rule.percent ? 'Percent' : 'Items'),
                  TextField(controller: v1, keyboardType: TextInputType.number, decoration: const InputDecoration(isDense: true)),
                ],
                if (rule.raw == null && rule.type == 'expression') ...[
                  _section('Format values where this formula is true'),
                  TextField(controller: v1, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true, prefixText: '=')),
                ],
                if (hasFormat) ...[
                  _section('Format'),
                  DropdownButton<int?>(
                    isExpanded: true,
                    value: preset,
                    hint: Row(children: [_cfPreview(book, rule), const SizedBox(width: 8), const Text('Keep current format')]),
                    items: [
                      const DropdownMenuItem<int?>(value: null, child: Text('Keep current format')),
                      for (var i = 0; i < kCfPresets.length; i++) DropdownMenuItem<int?>(value: i, child: Text(kCfPresets[i].$1, style: TextStyle(color: hexToColor(kCfPresets[i].$2), backgroundColor: hexToColor(kCfPresets[i].$3)))),
                    ],
                    onChanged: (v) => setState(() => preset = v),
                  ),
                ],
                _section(''),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: rule.stopIfTrue,
                  title: const Text('Stop If True'),
                  onChanged: (v) => setState(() => setCfStopIfTrue(rule, v ?? false)),
                ),
                if (error != null) Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
              ]),
            ),
          ),
          actions: okCancel(ctx, () {
            final ranges = parseSqref(range.text.replaceAll(r'$', '').replaceAll(',', ' ').trim().toUpperCase());
            if (ranges.isEmpty) {
              setState(() => error = 'Enter a valid range, like A1:B10.');
              return;
            }
            final oldTopLeft = cellName(rule.ranges.first.top, rule.ranges.first.left);
            rule.ranges = ranges;
            final topLeft = cellName(ranges.first.top, ranges.first.left);
            String value(String v) {
              final t = v.trim();
              if (t.startsWith('=')) return t.substring(1);
              final n = parseNumber(t);
              if (n != null) return formatNumber(n);
              if (t.startsWith('"') || RegExp(r'^\$?[A-Za-z]{1,3}\$?\d+$').hasMatch(t)) return t;
              return '"${t.replaceAll('"', '""')}"';
            }

            if (rule.raw == null) switch (rule.type) {
              case 'cellIs':
                if (v1.text.trim().isEmpty) {
                  setState(() => error = 'Enter a value.');
                  return;
                }
                rule.operator = op;
                rule.formulas = [value(v1.text), if (op == 'between' || op == 'notBetween') value(v2.text.isEmpty ? v1.text : v2.text)];
              case 'top10':
                rule.rank = int.tryParse(v1.text.trim()) ?? rule.rank;
              case 'expression':
                final f = v1.text.trim();
                rule.formulas = [f.startsWith('=') ? f.substring(1) : f];
              default:
                if (textTypes.contains(rule.type)) {
                  rule.text = text.text;
                  rule.formulas = [cfTextFormula(rule.type, text.text, topLeft)];
                } else if (rule.formulas.isNotEmpty && oldTopLeft != topLeft && rule.raw == null) {
                  // Keep relative formulas pointing at the new top-left.
                  final first = parseCellName(oldTopLeft)!;
                  rule.formulas = [
                    for (final f in rule.formulas) shiftFormula('=$f', ranges.first.top - first.$1, ranges.first.left - first.$2).substring(1),
                  ];
                }
            }
            if (preset != null) {
              final p = kCfPresets[preset!];
              rule.dxfId = book.styles.addDxf(fontColor: p.$2, fill: p.$3, borderColor: p.$4);
            }
            Navigator.pop(ctx, rule);
          }),
        )),
  );
}

// ---------------------------------------------------------------------------
// Data validation
// ---------------------------------------------------------------------------

Future<DvRule?> showValidationDialog(BuildContext context, DvRule? current, List<CellRange> ranges) {
  final rule = current?.clone() ?? DvRule(ranges: ranges, type: 'any');
  rule.ranges = ranges;
  final f1 = TextEditingController(text: rule.formula1), f2 = TextEditingController(text: rule.formula2);
  final title = TextEditingController(text: rule.promptTitle), prompt = TextEditingController(text: rule.prompt);
  final errTitle = TextEditingController(text: rule.errorTitle), err = TextEditingController(text: rule.error);
  const allows = [('any', 'Any value'), ('whole', 'Whole number'), ('decimal', 'Decimal'), ('list', 'List'), ('date', 'Date'), ('time', 'Time'), ('textLength', 'Text length'), ('custom', 'Custom')];
  const operators = [
    ('between', 'between'), ('notBetween', 'not between'), ('equal', 'equal to'), ('notEqual', 'not equal to'),
    ('greaterThan', 'greater than'), ('lessThan', 'less than'), ('greaterThanOrEqual', 'greater than or equal to'), ('lessThanOrEqual', 'less than or equal to'),
  ];
  return showDialog<DvRule>(
    context: context,
    builder: (ctx) => DefaultTabController(
      length: 3,
      child: StatefulBuilder(builder: (ctx, setState) {
        final op = rule.operator ?? 'between';
        final two = op == 'between' || op == 'notBetween';
        Widget settings() => ListView(children: [
              DropdownButtonFormField<String>(
                initialValue: rule.type,
                decoration: const InputDecoration(labelText: 'Allow'),
                items: [for (final a in allows) DropdownMenuItem(value: a.$1, child: Text(a.$2))],
                onChanged: (v) => setState(() => rule.type = v ?? 'any'),
              ),
              if (const ['whole', 'decimal', 'date', 'time', 'textLength'].contains(rule.type)) ...[
                DropdownButtonFormField<String>(
                  initialValue: op,
                  decoration: const InputDecoration(labelText: 'Data'),
                  items: [for (final o in operators) DropdownMenuItem(value: o.$1, child: Text(o.$2))],
                  onChanged: (v) => setState(() => rule.operator = v),
                ),
                TextField(controller: f1, decoration: InputDecoration(labelText: two ? 'Minimum' : 'Value', helperText: rule.type == 'date' ? 'A date like 2026-01-31 or a formula' : null)),
                if (two) TextField(controller: f2, decoration: const InputDecoration(labelText: 'Maximum')),
              ],
              if (rule.type == 'list') ...[
                TextField(controller: f1, decoration: const InputDecoration(labelText: 'Source', helperText: 'Items separated by commas, or a range like =\$A\$1:\$A\$5')),
                CheckboxListTile(contentPadding: EdgeInsets.zero, value: rule.inCellDropdown, title: const Text('In-cell dropdown'), onChanged: (v) => setState(() => rule.inCellDropdown = v == true)),
              ],
              if (rule.type == 'custom') TextField(controller: f1, decoration: const InputDecoration(labelText: 'Formula', helperText: 'e.g. =A1>0')),
              CheckboxListTile(contentPadding: EdgeInsets.zero, value: rule.allowBlank, title: const Text('Ignore blank'), onChanged: (v) => setState(() => rule.allowBlank = v == true)),
            ]);
        Widget input() => ListView(children: [
              CheckboxListTile(contentPadding: EdgeInsets.zero, value: rule.showInput, title: const Text('Show input message when cell is selected'), onChanged: (v) => setState(() => rule.showInput = v == true)),
              TextField(controller: title, decoration: const InputDecoration(labelText: 'Title')),
              TextField(controller: prompt, minLines: 2, maxLines: 5, decoration: const InputDecoration(labelText: 'Input message')),
            ]);
        Widget error() => ListView(children: [
              CheckboxListTile(contentPadding: EdgeInsets.zero, value: rule.showError, title: const Text('Show error alert after invalid data is entered'), onChanged: (v) => setState(() => rule.showError = v == true)),
              DropdownButtonFormField<String>(
                initialValue: rule.errorStyle,
                decoration: const InputDecoration(labelText: 'Style'),
                items: const [DropdownMenuItem(value: 'stop', child: Text('Stop')), DropdownMenuItem(value: 'warning', child: Text('Warning')), DropdownMenuItem(value: 'information', child: Text('Information'))],
                onChanged: (v) => setState(() => rule.errorStyle = v ?? 'stop'),
              ),
              TextField(controller: errTitle, decoration: const InputDecoration(labelText: 'Title')),
              TextField(controller: err, minLines: 2, maxLines: 5, decoration: const InputDecoration(labelText: 'Error message')),
            ]);
        return AlertDialog(
          title: const Text('Data Validation'),
          content: SizedBox(
            width: 380,
            height: 420,
            child: Column(children: [
              const TabBar(labelColor: kExcelGreen, indicatorColor: kExcelGreen, tabs: [Tab(text: 'Settings'), Tab(text: 'Input Message'), Tab(text: 'Error Alert')]),
              Expanded(child: TabBarView(children: [settings(), input(), error()])),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, DvRule(ranges: [], type: 'clear')), child: const Text('Clear All')),
            ...okCancel(ctx, () {
              String norm(String v) {
                var t = v.trim();
                if (t.startsWith('=')) t = t.substring(1);
                if (rule.type == 'date') {
                  final d = DateTime.tryParse(t);
                  if (d != null) t = formatNumber(dateToSerial(DateTime.utc(d.year, d.month, d.day)));
                }
                return t;
              }

              if (rule.type == 'list') {
                final src = f1.text.trim();
                rule.formula1 = src.startsWith('=') ? src.substring(1) : '"${src.replaceAll('"', '')}"';
              } else {
                rule.formula1 = norm(f1.text);
                rule.formula2 = (rule.operator ?? 'between').contains('etween') ? norm(f2.text) : '';
              }
              if (rule.type != 'any' && rule.type != 'list' && rule.formula1.isEmpty) return;
              rule.promptTitle = title.text;
              rule.prompt = prompt.text;
              rule.errorTitle = errTitle.text;
              rule.error = err.text;
              Navigator.pop(ctx, rule);
            }),
          ],
        );
      }),
    ),
  );
}

// ---------------------------------------------------------------------------
// Protection
// ---------------------------------------------------------------------------

/// Asks for an optional password (twice). Returns '' for no password,
/// null when cancelled.
Future<String?> askNewPassword(BuildContext context, String title, {String note = ''}) {
  final a = TextEditingController(), b = TextEditingController();
  String error = '';
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: Text(title),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            if (note.isNotEmpty) Text(note, style: const TextStyle(fontSize: 12)),
            TextField(controller: a, obscureText: true, decoration: const InputDecoration(labelText: 'Password (optional)')),
            TextField(controller: b, obscureText: true, decoration: const InputDecoration(labelText: 'Reenter password')),
            if (error.isNotEmpty) Text(error, style: const TextStyle(color: Colors.red, fontSize: 12)),
          ]),
          actions: okCancel(ctx, () {
            if (a.text != b.text) {
              setState(() => error = 'Confirmation password is not identical.');
              return;
            }
            Navigator.pop(ctx, a.text);
          }),
        )),
  );
}

// ---------------------------------------------------------------------------
// Insert Function
// ---------------------------------------------------------------------------

const Map<String, List<String>> kFunctionCategories = {
  'Database': ['DAVERAGE', 'DCOUNT', 'DCOUNTA', 'DGET', 'DMAX', 'DMIN', 'DPRODUCT', 'DSTDEV', 'DSTDEVP', 'DSUM', 'DVAR', 'DVARP'],
  'Financial': ['PMT', 'IPMT', 'PPMT', 'FV', 'PV', 'NPV', 'XNPV', 'IRR', 'XIRR', 'RATE', 'NPER', 'SLN', 'SYD', 'DB', 'DDB', 'EFFECT', 'NOMINAL'],
  'Logical': ['IF', 'IFS', 'IFERROR', 'IFNA', 'AND', 'OR', 'NOT', 'XOR', 'SWITCH', 'TRUE', 'FALSE'],
  'Text': ['CONCAT', 'CONCATENATE', 'TEXTJOIN', 'LEFT', 'RIGHT', 'MID', 'LEN', 'FIND', 'SEARCH', 'REPLACE', 'SUBSTITUTE', 'UPPER', 'LOWER', 'PROPER', 'TRIM', 'CLEAN', 'REPT', 'TEXT', 'VALUE', 'EXACT', 'FIXED', 'DOLLAR', 'CHAR', 'CODE', 'T'],
  'Date & Time': ['TODAY', 'NOW', 'DATE', 'DATEVALUE', 'TIME', 'YEAR', 'MONTH', 'DAY', 'HOUR', 'MINUTE', 'SECOND', 'WEEKDAY', 'WEEKNUM', 'ISOWEEKNUM', 'EDATE', 'EOMONTH', 'DATEDIF', 'DAYS', 'DAYS360', 'NETWORKDAYS', 'WORKDAY', 'YEARFRAC'],
  'Lookup & Reference': ['VLOOKUP', 'HLOOKUP', 'XLOOKUP', 'INDEX', 'MATCH', 'CHOOSE', 'INDIRECT', 'OFFSET', 'ROW', 'COLUMN', 'ROWS', 'COLUMNS', 'UNIQUE'],
  'Math & Trig': ['SUM', 'SUMIF', 'SUMIFS', 'SUMPRODUCT', 'SUMSQ', 'PRODUCT', 'ROUND', 'ROUNDUP', 'ROUNDDOWN', 'MROUND', 'CEILING', 'CEILING.MATH', 'FLOOR', 'FLOOR.MATH', 'TRUNC', 'INT', 'ABS', 'MOD', 'QUOTIENT', 'POWER', 'SQRT', 'EXP', 'LN', 'LOG', 'LOG10', 'PI', 'SIGN', 'EVEN', 'ODD', 'FACT', 'RAND', 'RANDBETWEEN', 'SUBTOTAL'],
  'Statistical': ['AVERAGE', 'AVERAGEA', 'AVERAGEIF', 'AVERAGEIFS', 'COUNT', 'COUNTA', 'COUNTBLANK', 'COUNTIF', 'COUNTIFS', 'MAX', 'MAXIFS', 'MIN', 'MINIFS', 'MEDIAN', 'MODE', 'LARGE', 'SMALL', 'RANK', 'RANK.EQ', 'RANK.AVG', 'STDEV', 'STDEV.S', 'STDEV.P', 'VAR', 'VAR.S', 'VAR.P'],
  'Information': ['ISBLANK', 'ISNUMBER', 'ISTEXT', 'ISNONTEXT', 'ISERROR', 'ISERR', 'ISNA', 'ISLOGICAL', 'ISEVEN', 'ISODD', 'ISFORMULA', 'NA', 'N'],
};

Future<String?> showInsertFunctionDialog(BuildContext context, {String? category}) {
  var cat = category ?? 'All';
  var query = '';
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final names = (cat == 'All' ? formulaFunctions.keys.toList() : (kFunctionCategories[cat] ?? const <String>[]))
          .where((n) => query.isEmpty || n.contains(query.toUpperCase()) || (formulaFunctions[n] ?? '').toLowerCase().contains(query.toLowerCase()))
          .toList()
        ..sort();
      return AlertDialog(
        title: Text(category == null ? 'Insert Function' : category),
        content: SizedBox(
          width: 380,
          height: 440,
          child: Column(children: [
            TextField(decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search for a function'), onChanged: (v) => setState(() => query = v)),
            if (category == null)
              DropdownButton<String>(
                isExpanded: true,
                value: cat,
                items: [for (final c in ['All', ...kFunctionCategories.keys]) DropdownMenuItem(value: c, child: Text(c))],
                onChanged: (v) => setState(() => cat = v ?? 'All'),
              ),
            Expanded(
              child: ListView(children: [
                for (final n in names)
                  ListTile(
                    dense: true,
                    title: Text(n, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(formulaFunctions[n] ?? ''),
                    onTap: () => Navigator.pop(ctx, n),
                  ),
              ]),
            ),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      );
    }),
  );
}

// ---------------------------------------------------------------------------
// Charts
// ---------------------------------------------------------------------------

const List<(String, String, IconData)> kChartTypes = [
  ('column', 'Column', Icons.bar_chart),
  ('bar', 'Bar', Icons.align_horizontal_left),
  ('line', 'Line', Icons.show_chart),
  ('pie', 'Pie', Icons.pie_chart_outline),
  ('area', 'Area', Icons.area_chart_outlined),
  ('scatter', 'Scatter', Icons.scatter_plot_outlined),
];

/// Chart type, title, data range and series orientation with a preview.
Future<(String, String, CellRange, bool)?> showChartDialog(BuildContext context, WorkbookModel book, int sheet, CellRange range, String initialType) {
  var type = initialType;
  var byRows = false;
  final title = TextEditingController();
  final rangeText = TextEditingController(text: range.name);
  return showDialog<(String, String, CellRange, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final r = CellRange.tryParse(rangeText.text.trim().toUpperCase()) ?? range;
      final o = SheetObject(kind: 'chart', anchor: Anchor(0, 0, 1, 1), chartType: type, title: title.text, dataSheet: book.sheets[sheet].name,
          seriesRefs: seriesRefsForRange(book, sheet, r.top, r.left, r.bottom, r.right, byRows: byRows));
      return AlertDialog(
        title: const Text('Insert Chart'),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Wrap(spacing: 6, children: [
                for (final t in kChartTypes)
                  ChoiceChip(
                    avatar: Icon(t.$3, size: 16),
                    label: Text(t.$2),
                    selected: type == t.$1,
                    onSelected: (_) => setState(() => type = t.$1),
                  ),
              ]),
              TextField(controller: rangeText, decoration: const InputDecoration(labelText: 'Data range'), onChanged: (_) => setState(() {})),
              TextField(controller: title, decoration: const InputDecoration(labelText: 'Chart Title'), onChanged: (_) => setState(() {})),
              SwitchListTile(contentPadding: EdgeInsets.zero, value: byRows, title: const Text('Series in rows'), onChanged: (v) => setState(() => byRows = v)),
              SizedBox(height: 200, child: ExcelChartView(type: type, title: title.text, data: ChartData.of(book, o, sheet), options: o)),
            ]),
          ),
        ),
        actions: okCancel(ctx, () => Navigator.pop(ctx, (type, title.text, r, byRows)), ok: 'Insert'),
      );
    }),
  );
}

// ---------------------------------------------------------------------------
// Paste Special, Fill Series
// ---------------------------------------------------------------------------

Future<(String, bool, bool)?> showPasteSpecialDialog(BuildContext context) {
  var what = 'all';
  var transpose = false, skip = false;
  const options = [('all', 'All'), ('formulas', 'Formulas'), ('values', 'Values'), ('formats', 'Formats'), ('comments', 'Comments and Notes')];
  return showDialog<(String, bool, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Paste Special'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final o in options)
              RadioListTile<String>(dense: true, contentPadding: EdgeInsets.zero, value: o.$1, groupValue: what, title: Text(o.$2), onChanged: (v) => setState(() => what = v!)),
            CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: skip, title: const Text('Skip blanks'), onChanged: (v) => setState(() => skip = v == true)),
            CheckboxListTile(dense: true, contentPadding: EdgeInsets.zero, value: transpose, title: const Text('Transpose'), onChanged: (v) => setState(() => transpose = v == true)),
          ]),
          actions: okCancel(ctx, () => Navigator.pop(ctx, (what, transpose, skip))),
        )),
  );
}

Future<(bool, String, double, double?, String)?> showSeriesDialog(BuildContext context, {required bool columns}) {
  var inColumns = columns;
  var type = 'linear';
  var unit = 'day';
  final step = TextEditingController(text: '1'), stop = TextEditingController();
  return showDialog<(bool, String, double, double?, String)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Series'),
          content: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              _section('Series in'),
              Row(children: [
                Radio<bool>(value: false, groupValue: inColumns, onChanged: (_) => setState(() => inColumns = false)),
                const Text('Rows'),
                Radio<bool>(value: true, groupValue: inColumns, onChanged: (_) => setState(() => inColumns = true)),
                const Text('Columns'),
              ]),
              _section('Type'),
              Wrap(children: [
                for (final t in const [('linear', 'Linear'), ('growth', 'Growth'), ('date', 'Date')])
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Radio<String>(value: t.$1, groupValue: type, onChanged: (v) => setState(() => type = v!)),
                    Text(t.$2),
                  ]),
              ]),
              if (type == 'date')
                DropdownButton<String>(
                  value: unit,
                  items: const [
                    DropdownMenuItem(value: 'day', child: Text('Day')),
                    DropdownMenuItem(value: 'weekday', child: Text('Weekday')),
                    DropdownMenuItem(value: 'month', child: Text('Month')),
                    DropdownMenuItem(value: 'year', child: Text('Year')),
                  ],
                  onChanged: (v) => setState(() => unit = v ?? 'day'),
                ),
              TextField(controller: step, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: const InputDecoration(labelText: 'Step value')),
              TextField(controller: stop, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: const InputDecoration(labelText: 'Stop value')),
            ]),
          ),
          actions: okCancel(ctx, () {
            final s = double.tryParse(step.text);
            if (s == null) return;
            Navigator.pop(ctx, (inColumns, type, s, double.tryParse(stop.text), type == 'date' ? unit : ''));
          }),
        )),
  );
}

// ---------------------------------------------------------------------------
// Tables
// ---------------------------------------------------------------------------

/// A small picture of a table style (header, stripes) for the picker.
Widget tableStyleSwatch(String name, {double width = 56, double rowHeight = 7, bool selected = false}) {
  final p = tableStylePalette(name);
  Color? c(String? hex) => hexToColor(hex);
  Widget row(Color? fill, {Color? line}) => Container(
        height: rowHeight,
        decoration: BoxDecoration(color: fill ?? Colors.white, border: Border(bottom: BorderSide(color: line ?? const Color(0x22000000), width: 0.5))),
      );
  return Container(
    width: width,
    decoration: BoxDecoration(border: Border.all(color: selected ? kExcelGreen : const Color(0xFFBDBDBD), width: selected ? 2 : 1)),
    child: Column(mainAxisSize: MainAxisSize.min, children: [
      row(c(p.headerFill) ?? (p.headerColor != null ? Colors.white : null), line: c(p.headerColor)),
      for (var i = 0; i < 4; i++) row(i.isEven ? (c(p.stripeFill) ?? c(p.bodyFill)) : c(p.bodyFill)),
    ]),
  );
}

/// Picks a built-in table style; returns its name or null.
Future<String?> showTableStylePicker(BuildContext context, {String? current}) => showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Table Styles'),
        content: SizedBox(
          width: 380,
          height: 420,
          child: ListView(children: [
            for (final group in const ['Light', 'Medium', 'Dark']) ...[
              _section(group),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final name in kTableStyleNames.where((n) => n.startsWith('TableStyle$group')))
                  Tooltip(
                    message: tableStyleLabel(name),
                    child: InkWell(onTap: () => Navigator.pop(ctx, name), child: tableStyleSwatch(name, selected: name == current)),
                  ),
              ]),
            ],
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
      ),
    );

/// Create Table: the range and "My table has headers".
Future<(CellRange, bool)?> showCreateTableDialog(BuildContext context, CellRange range, bool hasHeaders) {
  final text = TextEditingController(text: '=${absoluteA1(range)}');
  var headers = hasHeaders;
  String? error;
  return showDialog<(CellRange, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Create Table'),
          content: SizedBox(
            width: 340,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Where is the data for your table?'),
              TextField(controller: text, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true)),
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: headers,
                title: const Text('My table has headers'),
                onChanged: (v) => setState(() => headers = v ?? true),
              ),
              if (error != null) Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
            ]),
          ),
          actions: okCancel(ctx, () {
            var t = text.text.trim();
            if (t.startsWith('=')) t = t.substring(1);
            if (t.contains('!')) t = t.substring(t.lastIndexOf('!') + 1);
            final r = CellRange.tryParse(t);
            if (r == null) {
              setState(() => error = 'The reference isn\'t valid.');
              return;
            }
            Navigator.pop(ctx, (r, headers));
          }),
        )),
  );
}

/// `$A$1:$C$5`.
String absoluteA1(CellRange r) {
  String cell(int row, int c) => '\$${columnName(c)}\$${row + 1}';
  return r.isSingle ? cell(r.top, r.left) : '${cell(r.top, r.left)}:${cell(r.bottom, r.right)}';
}

// ---------------------------------------------------------------------------
// Charts
// ---------------------------------------------------------------------------

/// Select Data Source: the chart data range, Switch Row/Column and the
/// series names. Returns the new series references and orientation.
Future<(List<List<String>>, bool)?> showSelectDataDialog(BuildContext context, WorkbookModel book, int sheet, SheetObject o) {
  final current = chartDataRange(o);
  final dataSheet = current == null ? sheet : math.max(0, book.sheetIndex(current.$1));
  final rangeText = TextEditingController(text: current == null ? '' : '=${quoteSheetName(book.sheets[dataSheet].name)}!${absoluteA1(current.$2)}');
  var byRows = o.seriesInRows;
  final data = ChartData.of(book, o, sheet);
  final names = [for (final s in data.series) TextEditingController(text: s.$1)];
  final originalNames = [for (final s in data.series) s.$1];
  String? error;
  return showDialog<(List<List<String>>, bool)>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
          title: const Text('Select Data Source'),
          content: SizedBox(
            width: 380,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Chart data range:'),
                TextField(controller: rangeText, textDirection: TextDirection.ltr, decoration: const InputDecoration(isDense: true)),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: byRows,
                  title: const Text('Switch Row/Column (series in rows)'),
                  onChanged: (v) => setState(() => byRows = v ?? false),
                ),
                _section('Legend Entries (Series)'),
                for (var i = 0; i < names.length; i++)
                  TextField(controller: names[i], decoration: InputDecoration(isDense: true, labelText: 'Series ${i + 1} name')),
                if (error != null) Text(error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
              ]),
            ),
          ),
          actions: okCancel(ctx, () {
            var t = rangeText.text.trim();
            if (t.startsWith('=')) t = t.substring(1);
            var target = dataSheet;
            if (t.contains('!')) {
              final sheetName = t.substring(0, t.lastIndexOf('!')).replaceAll(RegExp(r"^'|'$"), '').replaceAll("''", "'");
              target = book.sheetIndex(sheetName);
              t = t.substring(t.lastIndexOf('!') + 1);
            }
            final r = CellRange.tryParse(t);
            if (r == null || target < 0) {
              setState(() => error = 'The reference isn\'t valid.');
              return;
            }
            final sameRange = current != null && r == current.$2 && target == dataSheet && byRows == o.seriesInRows;
            final refs = sameRange
                ? [for (final s in o.seriesRefs) List.of(s)]
                : seriesRefsForRange(book, target, r.top, r.left, r.bottom, r.right, byRows: byRows);
            // Typed series names are kept as literal names.
            for (var i = 0; i < refs.length && i < names.length; i++) {
              final typed = names[i].text.trim();
              if (sameRange && typed != originalNames[i] && typed.isNotEmpty) refs[i][0] = '"${typed.replaceAll('"', '""')}"';
            }
            Navigator.pop(ctx, (refs, byRows));
          }),
        )),
  );
}

/// The chart types with subtypes offered by Change Chart Type:
/// (label, type, grouping, markers).
const List<(String, String, String, bool)> kChartSubtypes = [
  ('Clustered Column', 'column', 'standard', false),
  ('Stacked Column', 'column', 'stacked', false),
  ('100% Stacked Column', 'column', 'percentStacked', false),
  ('Clustered Bar', 'bar', 'standard', false),
  ('Stacked Bar', 'bar', 'stacked', false),
  ('100% Stacked Bar', 'bar', 'percentStacked', false),
  ('Line', 'line', 'standard', false),
  ('Line with Markers', 'line', 'standard', true),
  ('Stacked Line', 'line', 'stacked', false),
  ('100% Stacked Line', 'line', 'percentStacked', false),
  ('Pie', 'pie', 'standard', false),
  ('Doughnut', 'doughnut', 'standard', false),
  ('Area', 'area', 'standard', false),
  ('Stacked Area', 'area', 'stacked', false),
  ('100% Stacked Area', 'area', 'percentStacked', false),
  ('Scatter', 'scatter', 'standard', false),
];
