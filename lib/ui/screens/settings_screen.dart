import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/app_events.dart';
import '../../core/dates.dart';
import '../../core/services.dart';
import '../../core/utils.dart';
import '../../data/models/item.dart';
import '../../services/backup_service.dart';
import '../widgets/common.dart';

/// تب «بیشتر»: پشتیبان‌گیری، بازیابی، سطل بازیافت و امنیت.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _busy = false;
  int? _storageBytes;
  bool _autoBackup = true;

  /// صفحهٔ شروع برنامه: `home` یا `quick_note` (سند خام تازه).
  String _startScreen = 'home';

  @override
  void initState() {
    super.initState();
    _loadStorage();
    _loadAutoBackup();
  }

  Future<void> _loadAutoBackup() async {
    final settings = await Services.db.settings();
    if (mounted) {
      setState(() {
        _autoBackup = (settings['auto_backup'] ?? '1') == '1';
        _startScreen = settings['start_screen'] == 'quick_note'
            ? 'quick_note'
            : 'home';
      });
    }
  }

  /// انتخاب صفحهٔ شروع: خانه یا یادداشت سریع (سند خام تازه).
  Future<void> _pickStartScreen() async {
    final selected = await showSoftSheet<String>(
      context,
      (sheetContext) => Container(
        decoration: const BoxDecoration(
          color: Color(0xFFFBFAF7),
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SheetGrabber(),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    'صفحهٔ شروع برنامه',
                    style: Theme.of(sheetContext).textTheme.titleMedium,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.home_outlined, size: 21),
                title: const Text('خانه'),
                subtitle: Text(
                  'کارت‌ها، کارهای امروز و دسترسی اخیر',
                  style: Theme.of(sheetContext).textTheme.bodySmall,
                ),
                trailing: _startScreen == 'home'
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, 'home'),
              ),
              ListTile(
                leading: const Icon(Icons.note_add_outlined, size: 21),
                title: const Text('یادداشت سریع'),
                subtitle: Text(
                  'هر بار یک سند خام تازه مستقیم برای نوشتن باز می‌شود',
                  style: Theme.of(sheetContext).textTheme.bodySmall,
                ),
                trailing: _startScreen == 'quick_note'
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () => Navigator.pop(sheetContext, 'quick_note'),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
      rounded: false,
    );
    if (selected == null) return;
    await Services.db.setSetting('start_screen', selected);
    if (mounted) setState(() => _startScreen = selected);
  }

  Future<void> _toggleAutoBackup(bool value) async {
    await Services.db.setSetting('auto_backup', value ? '1' : '0');
    if (mounted) setState(() => _autoBackup = value);
  }

  /// راهنمای کوتاه: چرا و کجا باید استثنا گذاشت.
  void _showBatteryHint() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('آلارم‌ها دیر می‌رسند؟'),
        content: const Text(
          'برخی گوشی‌ها برای صرفه‌جویی باتری، برنامه را می‌خوابانند.\n\n'
          '• اندروید: تنظیمات ← برنامه‌ها ← آرشیو من ← باتری ← «بدون محدودیت»\n'
          '• شیائومی/ردمی: امنیت ← مجوزها ← Autostart را روشن کنید\n'
          '• هواوی: تنظیمات ← باتری ← راه‌اندازی برنامه ← مدیریت دستی\n'
          '• سامسونگ: تنظیمات ← باتری ← محدودیت پس‌زمینه ← برنامه‌های خوابیده\n\n'
          'بدون این استثنا، آلارم ممکن است چند دقیقه دیر یا بعد از ری‌استارت گوشی گم شود.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('باشه'),
          ),
        ],
      ),
    );
  }

  Future<void> _loadStorage() async {
    final bytes = await Services.files.totalBytes();
    if (mounted) setState(() => _storageBytes = bytes);
  }

  /// رمز اختیاری برای پشتیبان رمزگذاری‌شده.
  ///
  /// خروجی `null` یعنی انصراف؛ رشتهٔ خالی یعنی بدون رمز.
  Future<String?> _askPassword({
    required String title,
    required String hint,
    required String confirmLabel,
  }) {
    final controller = TextEditingController();
    var obscure = true;

    return showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            autofocus: true,
            obscureText: obscure,
            decoration: InputDecoration(
              hintText: hint,
              suffixIcon: IconButton(
                icon: Icon(
                  obscure ? Icons.visibility : Icons.visibility_off,
                  size: 18,
                ),
                onPressed: () => setDialogState(() => obscure = !obscure),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, controller.text),
              child: Text(confirmLabel),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createBackup() async {
    final password = await _askPassword(
      title: 'رمز پشتیبان',
      hint: 'خالی بگذارید تا بدون رمز باشد',
      confirmLabel: 'ساخت پشتیبان',
    );
    if (password == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final file = await Services.backup.createBackup(
        password: password.isEmpty ? null : password,
      );
      if (!mounted) return;
      await Share.shareXFiles(
        [XFile(file.path)],
        subject: 'پشتیبان آرشیو من',
        text: 'نسخهٔ پشتیبان آرشیو من',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('پشتیبان ساخته شد: ${file.path.split('/').last}')),
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('ساخت پشتیبان ناموفق بود: $error')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openRestore() async {
    final backups = await Services.backup.backups();
    if (!mounted) return;
    if (backups.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('پشتیبانی پیدا نشد. اول یک نسخه بسازید.'),
        ),
      );
      return;
    }

    await showSoftSheet<void>(
      context,
      (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const SheetGrabber(),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 6, 20, 8),
              child: Text('بازیابی از پشتیبان'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('انتخاب فایل پشتیبان از گوشی'),
              subtitle: Text(
                'فایل zip یا mzk را از هر پوشه‌ای انتخاب کنید',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _restoreFromFile();
              },
            ),
            const Divider(height: 1),
            for (final file in backups)
              ListTile(
                leading: Icon(
                  Services.backup.isEncrypted(file)
                      ? Icons.lock_outline
                      : Icons.archive_outlined,
                ),
                title: Text(file.path.split('/').last),
                subtitle: Text(
                  Services.backup.isEncrypted(file)
                      ? '${formatBytes(file.lengthSync())} · قفل‌شده با رمز'
                      : formatBytes(file.lengthSync()),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await _restore(file);
                },
              ),
          ],
        ),
      ),
    );
  }

  /// بازیابی از فایلی که کاربر از حافظهٔ گوشی انتخاب کرده (مثلاً بعد از نصب
  /// دوبارهٔ برنامه که پشتیبان‌های داخلی دیگر نیستند).
  Future<void> _restoreFromFile() async {
    final picked = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip', 'mzk'],
    );
    if (picked.isEmpty) return;
    final path = picked.first.path;
    if (path == null) return;
    await _restore(File(path));
  }

  Future<void> _restore(File file) async {
    String? password;
    if (Services.backup.isEncrypted(file)) {
      password = await _askPassword(
        title: 'رمز پشتیبان',
        hint: 'رمز این نسخه را وارد کنید',
        confirmLabel: 'ادامه',
      );
      if (password == null || password.isEmpty) return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('بازیابی داده‌ها؟'),
        content: const Text(
          'داده‌های فعلی با محتوای این پشتیبان جایگزین می‌شوند. این کار '
          'قابل بازگشت نیست.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('انصراف'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('بازیابی'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      final report = await Services.backup.restoreFrom(file, password: password);
      AppEvents.bump();
      if (!mounted) return;
      await _showRestoreReport(report);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('بازیابی ناموفق بود: $error')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// گزارش کامل نتیجهٔ بازیابی: چه چیزی برگشت، اثر انگشت تأیید شد یا نه و
  /// کدام فایل‌ها خراب یا ناقص بودند.
  Future<void> _showRestoreReport(RestoreReport report) async {
    final lines = <String>[
      if (report.createdAt != null)
        'تاریخ پشتیبان: ${DualDate.jalaliShort(report.createdAt!)}',
      'سندها: ${DualDate.persianDigits('${report.items}')}',
      'بلوک‌ها: ${DualDate.persianDigits('${report.blocks}')}',
      'کارها: ${DualDate.persianDigits('${report.tasks}')}',
      'فایل‌ها: ${DualDate.persianDigits('${report.files}')} '
          '(بازیابی‌شده: ${DualDate.persianDigits('${report.filesRestored}')})',
      report.hashVerified
          ? 'اثر انگشت دیتابیس: تأیید شد'
          : 'اثر انگشت دیتابیس: این نسخه Manifest ندارد',
      if (report.skippedFiles.isNotEmpty)
        '${DualDate.persianDigits('${report.skippedFiles.length}')} فایل خراب یا '
            'ناقص بود و بازگردانی نشد: ${report.skippedFiles.take(5).join('، ')}'
            '${report.skippedFiles.length > 5 ? ' و…' : ''}',
    ];
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('گزارش بازیابی'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(line, style: const TextStyle(height: 1.7)),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('باشه'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleBiometric(bool value) async {
    if (value) {
      final supported = await Services.biometrics.canAuthenticate();
      if (!supported) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('این دستگاه از قفل بیومتریک پشتیبانی نمی‌کند.'),
          ),
        );
        return;
      }
      final ok = await Services.biometrics.authenticate();
      if (!ok) return;
    }
    await Services.db.setSetting('biometric_lock', value ? '1' : '0');
    Services.biometrics.enabled = value;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: ValueListenableBuilder<int>(
        valueListenable: AppEvents.revision,
        builder: (context, _, __) {
          return ListView(
            padding: const EdgeInsets.only(bottom: 100),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
                child: Text(
                  'بیشتر',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              _sectionTitle(context, 'داده‌ها'),
              ListTile(
                leading: const Icon(Icons.backup_outlined),
                title: const Text('ساخت نسخهٔ پشتیبان'),
                subtitle: Text(
                  'دیتابیس و همهٔ فایل‌ها در یک فایل زیپ؛ سه نسخهٔ آخر نگه داشته می‌شود و روزی یک بار خودکار ساخته می‌شود',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: _busy ? null : _createBackup,
              ),
              SwitchListTile(
                secondary: const Icon(Icons.schedule),
                title: const Text('پشتیبان خودکار روزانه'),
                subtitle: Text(
                  'روزی یک بار، بدون رمز، در حافظهٔ برنامه ساخته می‌شود',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                value: _autoBackup,
                onChanged: _busy ? null : _toggleAutoBackup,
              ),
              ListTile(
                leading: const Icon(Icons.restore),
                title: const Text('بازیابی از پشتیبان'),
                onTap: _busy ? null : _openRestore,
              ),
              ListTile(
                leading: const Icon(Icons.delete_sweep_outlined),
                title: const Text('سطل بازیافت'),
                subtitle: Text(
                  'موارد حذف‌شده بعد از ۳۰ روز خودکار پاک می‌شوند',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: _busy ? null : _openTrash,
              ),
              const Divider(height: 28),
              _sectionTitle(context, 'امنیت و یادآور'),
              SwitchListTile(
                secondary: const Icon(Icons.fingerprint),
                title: const Text('قفل بیومتریک'),
                subtitle: Text(
                  'هر بار بازگشت به برنامه تأیید هویت می‌خواهد',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                value: Services.biometrics.enabled,
                onChanged: _busy ? null : _toggleBiometric,
              ),
              ListTile(
                leading: const Icon(Icons.alarm_on_outlined),
                title: const Text('مجوز آلارم‌ها'),
                subtitle: Text(
                  'برای یادآور دقیق تسک‌ها لازم است',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: () => Services.notifications.requestPermissions(),
              ),
              ListTile(
                leading: const Icon(Icons.battery_saver_outlined),
                title: const Text('بهینه‌سازی باتری'),
                subtitle: Text(
                  'اگر آلارم‌ها دیر می‌رسند، این راهنما را بخوانید',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: _showBatteryHint,
              ),
              const Divider(height: 28),
              _sectionTitle(context, 'شروع برنامه'),
              ListTile(
                leading: const Icon(Icons.home_outlined),
                title: const Text('صفحهٔ شروع'),
                subtitle: Text(
                  _startScreen == 'quick_note'
                      ? 'یادداشت سریع — سند خام تازه'
                      : 'خانه',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: _busy ? null : _pickStartScreen,
              ),
              const Divider(height: 28),
              _sectionTitle(context, 'فضای ذخیره‌سازی'),
              ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: const Text('حجم فایل‌های ذخیره‌شده'),
                subtitle: Text(
                  _storageBytes == null
                      ? 'در حال محاسبه…'
                      : formatBytes(_storageBytes!),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                onTap: _showStorage,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                child: Text(
                  'آرشیو من ۰.۱ — داده‌ها فقط روی همین دستگاه ذخیره می‌شوند. '
                  'برای جابه‌جایی گوشی، از نسخهٔ پشتیبان استفاده کنید.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// گزارش مصرف فضا به تفکیک نوع فایل.
  Future<void> _showStorage() async {
    await showSoftSheet<void>(
      context,
      (_) => const _StorageSheet(),
      rounded: false,
    );
    await _loadStorage();
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
      child: Text(title, style: Theme.of(context).textTheme.bodySmall),
    );
  }

  Future<void> _openTrash() async {
    await showSoftSheet<void>(
      context,
      (_) => const _TrashSheet(),
      rounded: false,
    );
  }
}

class _TrashSheet extends StatelessWidget {
  const _TrashSheet();

  @override
  Widget build(BuildContext context) {
    return DraggableScrollableSheet(
      initialChildSize: 0.7,
      expand: false,
      builder: (context, controller) {
        return Container(
          decoration: const BoxDecoration(
            color: Color(0xFFFBFAF7),
            borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: FutureBuilder<List<Item>>(
            future: Services.items.trash(),
            builder: (context, snapshot) {
              final items = snapshot.data ?? const <Item>[];
              return ListView(
                controller: controller,
                padding: const EdgeInsets.all(16),
                children: [
                  const SheetGrabber(bottom: 12),
                  Text(
                    'سطل بازیافت',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 8),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Text(
                        'سطل بازیافت خالی است.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    )
                  else
                    for (final item in items)
                      ListTile(
                        leading: const Icon(Icons.description_outlined),
                        title: Text(item.displayTitle),
                        subtitle: Text(
                          item.deletedAt == null
                              ? ''
                              : 'حذف‌شده در ${DualDate.jalaliShort(item.deletedAt!)}',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: 'بازگردانی',
                              icon: const Icon(Icons.restore),
                              onPressed: () async {
                                await Services.items.restore(item.id);
                                if (context.mounted) Navigator.pop(context);
                              },
                            ),
                            IconButton(
                              tooltip: 'حذف دائمی',
                              icon: const Icon(Icons.delete_forever),
                              onPressed: () async {
                                await Services.items.deleteForever(item.id);
                                if (context.mounted) Navigator.pop(context);
                              },
                            ),
                          ],
                        ),
                      ),
                ],
              );
            },
          ),
        );
      },
    );
  }
}

/// گزارش مصرف فضا با جزئیات نوع فایل.
class _StorageSheet extends StatefulWidget {
  const _StorageSheet();

  @override
  State<_StorageSheet> createState() => _StorageSheetState();
}

class _StorageSheetState extends State<_StorageSheet> {
  Future<({int files, int thumbs, Map<String, ({int count, int bytes})> groups})>?
  _future;

  @override
  void initState() {
    super.initState();
    _future = _load();
  }

  Future<({int files, int thumbs, Map<String, ({int count, int bytes})> groups})>
  _load() async {
    final files = await Services.files.totalBytes();
    final thumbs = await Services.files.thumbnailBytes();
    final groups = await Services.files.usageByGroup();
    return (files: files, thumbs: thumbs, groups: groups);
  }

  void _reload() => setState(() => _future = _load());

  String _labelOf(String group) {
    switch (group) {
      case 'pdf':
        return 'PDF';
      case 'excel':
        return 'اکسل';
      case 'word':
        return 'ورد';
      case 'image':
        return 'عکس';
      case 'audio':
        return 'صوت';
      case 'video':
        return 'ویدیو';
      default:
        return 'سایر';
    }
  }

  Future<void> _clearThumbs() async {
    final freed = await Services.files.clearThumbnails();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('${formatBytes(freed)} آزاد شد.')),
    );
    _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFFFBFAF7),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          builder: (context, controller) => FutureBuilder<
            ({int files, int thumbs, Map<String, ({int count, int bytes})> groups})
          >(
            future: _future,
            builder: (context, snapshot) {
              final data = snapshot.data;
              return ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                children: [
                  Center(
                    child: Container(
                      width: 44,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFDCD8CE),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Text(
                    'مدیریت فضا',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 10),
                  if (data == null)
                    const Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator(),
                      ),
                    )
                  else ...[
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.folder_outlined),
                      title: const Text('فایل‌ها'),
                      trailing: Text(formatBytes(data.files)),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.image_outlined),
                      title: const Text('کش تصاویر بندانگشتی'),
                      trailing: Text(formatBytes(data.thumbs)),
                    ),
                    const Divider(height: 20),
                    for (final entry in data.groups.entries)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(_labelOf(entry.key)),
                        subtitle: Text(
                          '${DualDate.persianDigits('${entry.value.count}')} فایل',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                        trailing: Text(formatBytes(entry.value.bytes)),
                      ),
                    const SizedBox(height: 12),
                    if (data.thumbs > 0)
                      FilledButton.tonal(
                        onPressed: _clearThumbs,
                        child: const Text('پاک کردن کش تصاویر'),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
