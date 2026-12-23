import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/theme.dart';
import '../../data/models/task.dart';
import 'common.dart';
import 'reminder_picker.dart';
import 'task_tile.dart';

/// پنجرهٔ ساخت یا ویرایش یک کار مستقل (خارج از سند).
///
/// فیلدها: عنوان (اجباری)، تاریخ/ساعت (اختیاری) و یادآور (اختیاری).
Future<void> showTaskEditor(BuildContext context, {Task? task}) {
  return showSoftSheet<void>(
    context,
    (_) => _TaskEditorSheet(task: task),
    rounded: false,
  );
}

class _TaskEditorSheet extends StatefulWidget {
  const _TaskEditorSheet({this.task});

  final Task? task;

  @override
  State<_TaskEditorSheet> createState() => _TaskEditorSheetState();
}

class _TaskEditorSheetState extends State<_TaskEditorSheet> {
  late final TextEditingController _title =
      TextEditingController(text: widget.task?.title ?? '');

  DateTime? _due;
  DateTime? _remind;
  String _repeat = '';
  bool _saving = false;

  /// کارهای هم‌نامی که از قبل ثبت شده‌اند.
  List<Task> _matches = const <Task>[];
  int _matchSeq = 0;

  bool get _isNew => widget.task == null;

  @override
  void initState() {
    super.initState();
    final task = widget.task;
    if (task != null) {
      _due = task.dueAt;
      _remind = task.remindAt;
      _repeat = task.repeatRule;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  Future<void> _checkDuplicate() async {
    final text = _title.text.trim();
    final seq = ++_matchSeq;
    if (text.isEmpty) {
      if (_matches.isNotEmpty) setState(() => _matches = const <Task>[]);
      return;
    }
    final found = await Services.tasks.byExactTitle(
      text,
      excludeId: widget.task?.id,
    );
    if (!mounted || seq != _matchSeq) return;
    final same = found.length == _matches.length &&
        List.generate(
          found.length,
          (i) => found[i].id == _matches[i].id,
        ).every((same) => same);
    if (!same) setState(() => _matches = found);
  }

  String _format(DateTime at) {
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return '${DualDate.jalaliShort(at)}، ${DualDate.persianDigits('$hh:$mm')}';
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final base = _due ?? now.add(const Duration(hours: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: base,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
      helpText: 'تاریخ کار',
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(base),
      helpText: 'ساعت کار',
    );
    if (time == null || !mounted) return;
    setState(() {
      _due = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  Future<void> _pickRemind() async {
    final value = await pickReminder(
      context,
      current: _remind,
      repeat: _repeat,
    );
    if (value == null || !mounted) return;
    setState(() {
      _remind = value.at;
      _repeat = value.repeat;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('عنوان کار را بنویسید.')),
      );
      return;
    }
    setState(() => _saving = true);
    final navigator = Navigator.of(context);

    if (_isNew) {
      final created = await Services.tasks.create(
        title: title,
        dueAt: _due,
        remindAt: _remind,
        repeatRule: _repeat,
      );
      if (created.remindAt != null && !created.done) {
        await Services.notifications.scheduleTask(created);
      }
    } else {
      final task = widget.task!;
      await Services.tasks.rename(task.id, title);
      await Services.tasks.reschedule(task.id, _due, remindAt: _remind);
      await Services.tasks.setRepeat(task.id, _repeat);
      await Services.notifications.cancelForTask(task.id);
      final updated = await Services.tasks.byId(task.id);
      if (updated != null && updated.remindAt != null && !updated.done) {
        await Services.notifications.scheduleTask(updated);
      }
    }

    if (mounted) navigator.pop();
  }

  /// ردیف گزینه‌ها در کارت سفید: آیکون گرد، عنوان و مقدار اختیاری.
  Widget _optionRow({
    required IconData icon,
    required String label,
    String? value,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: const BoxDecoration(
                color: AppTheme.primarySoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 18, color: AppTheme.primary),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.ink,
                    ),
                  ),
                  if (value != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        value,
                        style: const TextStyle(
                          fontSize: 12,
                          color: AppTheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (onClear != null)
              IconButton(
                tooltip: 'برداشتن',
                iconSize: 18,
                visualDensity: VisualDensity.compact,
                onPressed: onClear,
                icon: const Icon(Icons.close, color: AppTheme.subtle),
              )
            else
              const Icon(Icons.chevron_left, size: 20, color: AppTheme.subtle),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        boxShadow: [
          BoxShadow(
            color: Color(0x290E2418),
            blurRadius: 32,
            offset: Offset(0, -10),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 10, 20, 16 + bottomInset),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SheetGrabber(bottom: 12),
                Text(
                  _isNew ? 'کار تازه' : 'ویرایش کار',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontSize: 18),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _title,
                  autofocus: _isNew,
                  textInputAction: TextInputAction.done,
                  style: const TextStyle(fontSize: 15, color: AppTheme.ink),
                  decoration: const InputDecoration(
                    hintText: 'مثلاً خرید نان',
                    fillColor: Colors.white,
                    prefixIcon: Icon(
                      Icons.edit_outlined,
                      size: 19,
                      color: AppTheme.subtle,
                    ),
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                  ),
                  onChanged: (_) => _checkDuplicate(),
                  onSubmitted: (_) => _save(),
                ),
                if (_matches.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  DuplicateTaskNotice(tasks: _matches),
                ],
                const SizedBox(height: 14),
                Container(
                  decoration: AppTheme.card(radius: 20),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _optionRow(
                        icon: Icons.event_outlined,
                        label: 'تاریخ و ساعت',
                        value: _due == null ? null : _format(_due!),
                        onTap: _pickDue,
                        onClear: _due == null
                            ? null
                            : () => setState(() => _due = null),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: Divider(height: 1),
                      ),
                      _optionRow(
                        icon: Icons.alarm_add_outlined,
                        label: 'یادآور',
                        value: _remind == null ? null : _format(_remind!),
                        onTap: _pickRemind,
                        onClear: _remind == null
                            ? null
                            : () => setState(() {
                                  _remind = null;
                                  _repeat = '';
                                }),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                SizedBox(
                  height: 52,
                  child: FilledButton(
                    onPressed: _saving ? null : _save,
                    child: Text(_isNew ? 'افزودن کار' : 'ذخیره'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
