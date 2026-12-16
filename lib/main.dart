import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_ffi/sqflite_ffi.dart';

import 'app.dart';
import 'core/services.dart';
import 'services/notification_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // دکمه‌های پایین گوشی روی زمینهٔ روشن تیره دیده شوند.
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemStatusBarContrastEnforced: false,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
      systemNavigationBarContrastEnforced: false,
    ),
  );
  try {
    // SQLite همراهِ اپ با FTS5 کامل. مسیر پیش‌فرض FFI روی اندروید و iOS
    // قابل نوشتن نیست، پس پوشهٔ برنامه را می‌دهیم.
    final support = await getApplicationSupportDirectory();
    await databaseFactory.setDatabasesPath(p.join(support.path, 'databases'));

    await Services.init();
  } catch (error) {
    runApp(_BootFailureApp(message: '$error'));
    return;
  }

  // دکمه‌های «انجام شد» و «تعویق» داخل اعلان.
  await Services.notifications.init(onAction: _handleNotificationAction);
  unawaited(Services.notifications.handleLaunch());
  // بکاپ خودکار روزانه در پس‌زمینه؛ باز شدن اپ را معطل نمی‌کند و خطایش
  // نباید استارت را متوقف کند.
  unawaited(Services.backup.autoBackup().catchError((Object _) => null));

  runApp(const MizkarApp());
}

/// کنش اعلان: تیک زدن کار یا عقب انداختنش.
Future<void> _handleNotificationAction(String taskId, String actionId) async {
  switch (actionId) {
    case NotificationService.doneAction:
      final task = await Services.tasks.byId(taskId);
      if (task == null) return;
      if (!task.done) await Services.tasks.toggle(taskId);
      await Services.notifications.cancelForTask(taskId);
    case NotificationService.snoozeAction:
      final task = await Services.tasks.snooze(taskId);
      if (task != null) await Services.notifications.scheduleTask(task);
    default:
      // فقط باز شدن اپ؛ کاری لازم نیست.
      break;
  }
}

/// اگر دیتابیس در استارت باز نشود، به‌جای صفحهٔ سفید، خطا نشان داده می‌شود.
class _BootFailureApp extends StatelessWidget {
  const _BootFailureApp({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, size: 48),
                  const SizedBox(height: 16),
                  const Text(
                    'بازکردن پایگاه داده ناموفق بود',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  Text(message, textAlign: TextAlign.center),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
