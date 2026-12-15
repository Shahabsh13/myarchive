import 'package:flutter/material.dart';

import '../../core/services.dart';
import '../../core/theme.dart';
import '../../services/assistant/assistant_engine.dart';
import '../screens/file_preview_sheet.dart';
import '../screens/item_editor_screen.dart';
import 'common.dart';

/// پنل دستیار: ورودی متنی یا صوتی، پاسخ کوتاه و کارت‌های قابل لمس.
///
/// موتور فرامین آفلاین و rule-based است. دکمهٔ میکروفون فقط متن را از
/// سرویس گفتار گوشی می‌گیرد و همان مسیر متنی را ادامه می‌دهد.
class AssistantSheet extends StatefulWidget {
  const AssistantSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showSoftSheet<void>(
      context,
      (_) => const AssistantSheet(),
      rounded: false,
    );
  }

  @override
  State<AssistantSheet> createState() => _AssistantSheetState();
}

class _Message {
  _Message(this.text, {this.isUser = false, this.cards = const []});

  final String text;
  final bool isUser;
  final List<AssistantCard> cards;
}

class _AssistantSheetState extends State<AssistantSheet> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final List<_Message> _messages = [
    _Message(
      'سلام. می‌توانم فایل پیدا کنم، کار ثبت کنم یا کار انجام‌شده را تیک بزنم.',
    ),
  ];

  static const _suggestions = [
    'فاکتور را پیدا کن',
    'تسک فردا ساعت ۱۰ تماس با دفتر',
    'کارهای امروز',
    'سنجاق‌شده‌ها',
  ];

  bool _busy = false;
  bool _listening = false;

  @override
  void dispose() {
    // اگر شیت بسته شد، میکروفون باز نماند.
    Services.speech.cancel();
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _toggleMic() async {
    if (_listening) {
      await Services.speech.stop();
      if (mounted) setState(() => _listening = false);
      return;
    }

    final started = await Services.speech.start(
      onText: (text, isFinal) {
        if (!mounted) return;
        setState(() {
          _controller.text = text;
          _controller.selection = TextSelection.collapsed(
            offset: text.length,
          );
          if (isFinal) _listening = false;
        });
        if (isFinal && text.trim().isNotEmpty) _send(text);
      },
    );
    if (!mounted) return;
    setState(() => _listening = started);
    if (!started) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تشخیص گفتار روی این گوشی آماده نیست. متن را بنویسید.',
          ),
        ),
      );
    }
  }

  Future<void> _send(String raw) async {
    final text = raw.trim();
    if (text.isEmpty || _busy) return;

    setState(() {
      _messages.add(_Message(text, isUser: true));
      _busy = true;
      _controller.clear();
    });
    _scrollToEnd();

    final response = await Services.assistant.handle(text);
    if (!mounted) return;

    setState(() {
      _messages.add(_Message(response.message, cards: response.cards));
      _busy = false;
    });
    _scrollToEnd();

    if (response.openItemId != null) {
      final id = response.openItemId!;
      Navigator.of(context).pop();
      final item = await Services.items.byId(id);
      if (item != null && context.mounted) {
        await openItemEditor(context, item);
      }
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _openCard(AssistantCard card) async {
    if (card.kind == AssistantCardKind.file) {
      final record = await Services.files.byId(card.id);
      if (record != null && mounted) {
        await FilePreviewSheet.show(context, record);
      }
      return;
    }
    if (card.kind == AssistantCardKind.task) return;

    final item = await Services.items.byId(card.id);
    if (item != null && mounted) {
      Navigator.of(context).pop();
      await openItemEditor(context, item);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: DraggableScrollableSheet(
        initialChildSize: 0.62,
        minChildSize: 0.4,
        maxChildSize: 0.92,
        expand: false,
        builder: (context, sheetController) {
          return Container(
            decoration: const BoxDecoration(
              color: AppTheme.surface,
              borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFDCD8CE),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const SizedBox(width: 20),
                    Icon(
                      Icons.auto_awesome,
                      size: 18,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'دستیار',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const Spacer(),
                    if (Services.assistant.isAwaitingChoice)
                      Text(
                        'منتظر انتخاب شما',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    const SizedBox(width: 20),
                  ],
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: ListView(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      for (final message in _messages) _bubble(message),
                      if (_busy)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (_messages.length <= 1)
                  SizedBox(
                    height: 44,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      children: [
                        for (final suggestion in _suggestions)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: ActionChip(
                              label: Text(suggestion),
                              onPressed: () => _send(suggestion),
                            ),
                          ),
                      ],
                    ),
                  ),
                Padding(
                  // نوار ناوبری گوشی نباید روی کادر نوشتن بیفتد.
                  padding: EdgeInsets.fromLTRB(
                    12,
                    8,
                    12,
                    16 + MediaQuery.viewPaddingOf(context).bottom,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _controller,
                          textInputAction: TextInputAction.send,
                          onSubmitted: _send,
                          decoration: const InputDecoration(
                            hintText: 'مثلاً: تسک فردا ساعت ۱۰ تماس با دفتر',
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: _listening ? 'توقف شنیدن' : 'دستور صوتی',
                        onPressed: _busy ? null : _toggleMic,
                        icon: Icon(
                          _listening ? Icons.mic : Icons.mic_none,
                          size: 20,
                          color: _listening ? const Color(0xFFC0392B) : null,
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filled(
                        onPressed: _busy ? null : () => _send(_controller.text),
                        icon: const Icon(Icons.arrow_upward, size: 20),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _bubble(_Message message) {
    final alignment = message.isUser
        ? Alignment.centerLeft
        : Alignment.centerRight;

    return Align(
      alignment: alignment,
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 5),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        decoration: BoxDecoration(
          color: message.isUser ? AppTheme.primary : AppTheme.surface,
          borderRadius: BorderRadius.circular(14),
          border: message.isUser
              ? null
              : Border.all(color: AppTheme.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              message.text,
              style: TextStyle(
                fontSize: 13,
                height: 1.7,
                color: message.isUser ? Colors.white : AppTheme.ink,
              ),
            ),
            for (var i = 0; i < message.cards.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: InkWell(
                  onTap: () => _openCard(message.cards[i]),
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppTheme.cream,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppTheme.border),
                    ),
                    child: Row(
                      children: [
                        Text(
                          '${i + 1}.',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                message.cards[i].title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              if (message.cards[i].subtitle.isNotEmpty)
                                Text(
                                  message.cards[i].subtitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: AppTheme.subtle,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
