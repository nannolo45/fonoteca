import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../library/store.dart';
import '../player/player.dart';

late Store store;
PlayerController get player => store.player;

bool isWide(BuildContext context) => MediaQuery.sizeOf(context).width >= 840;

String clock(Duration d) {
  final s = d.inSeconds;
  final two = (s % 60).toString().padLeft(2, '0');
  return s >= 3600 ? '${s ~/ 3600}:${(s ~/ 60 % 60).toString().padLeft(2, '0')}:$two' : '${s ~/ 60}:$two';
}

String longTime(int ms) {
  final m = (ms / 60000).round();
  if (m < 60) return '$m min';
  final h = m ~/ 60;
  return h < 48 ? '$h h ${m % 60} min' : '${(h / 24).round()} days';
}

String count(int n, String one, [String? many]) => '${thousands(n)} ${n == 1 ? one : many ?? '${one}s'}';

String thousands(int n) => '$n'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (m) => '${m[1]},');

String fileSize(int bytes) => bytes >= 1 << 30 ? '${(bytes / (1 << 30)).toStringAsFixed(1)} GB' : '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';

String quality(Track t) {
  final rate = t.sampleRate > 0 ? '${(t.sampleRate / 1000).toStringAsFixed(t.sampleRate % 1000 == 0 ? 0 : 1)} kHz' : '';
  if (t.lossless) return [t.codec, if (t.bitDepth > 1) '${t.bitDepth}-bit', rate].where((e) => e.isNotEmpty).join(' ');
  return [t.codec, if (t.bitrate > 0) '${t.bitrate} kbps'].join(' ');
}

/// Cover art decoded at the size it is shown, so grids scroll smoothly and
/// memory stays flat with huge embedded pictures.
class Cover extends StatelessWidget {
  const Cover(this.art, {super.key, required this.size, this.radius = 6, this.icon = Icons.album_rounded});

  final String art;
  final double size;
  final double radius;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final blank = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Center(child: Icon(icon, size: size * 0.42, color: scheme.onSurfaceVariant.withValues(alpha: 0.55))),
    );
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    // A few fixed sizes share cache entries between layouts.
    final bucket = const [96, 160, 320, 480, 720, 1080].firstWhere((b) => b >= pixels, orElse: () => 1400);
    return SizedBox.square(
      dimension: size,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: art.isEmpty
            ? blank
            : Image.file(
                File(store.artPath(art)),
                width: size,
                height: size,
                fit: BoxFit.cover,
                cacheWidth: bucket,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => blank,
                frameBuilder: (_, child, frame, sync) => frame == null && !sync ? ColoredBox(color: scheme.surfaceContainerHighest) : child,
              ),
      ),
    );
  }
}

/// Rebuilds on the current track or play state only.
class PlayingBuilder extends StatelessWidget {
  const PlayingBuilder({super.key, required this.builder});
  final Widget Function(BuildContext, Track?, bool playing) builder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([player.current, player.playing]),
    builder: (context, _) => builder(context, player.track, player.playing.value),
  );
}

/// Drag anywhere along the right edge to fly through a long list, with the
/// current letter, year or number next to the finger.
class FastScroll extends StatefulWidget {
  const FastScroll({super.key, required this.controller, required this.count, required this.label, required this.child});
  final ScrollController controller;
  final int count;
  final String Function(int index) label;
  final Widget child;

  @override
  State<FastScroll> createState() => _FastScrollState();
}

class _FastScrollState extends State<FastScroll> {
  double _fraction = 0;
  bool _dragging = false;
  String _label = '';

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_follow);
  }

  @override
  void didUpdateWidget(FastScroll old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_follow);
      widget.controller.addListener(_follow);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_follow);
    super.dispose();
  }

  void _follow() {
    if (_dragging || !widget.controller.hasClients) return;
    final max = widget.controller.position.maxScrollExtent;
    final f = max <= 0 ? 0.0 : (widget.controller.offset / max).clamp(0.0, 1.0);
    if ((f - _fraction).abs() > 0.002) setState(() => _fraction = f);
  }

  void _drag(double y, double height) {
    final f = ((y - 28) / (height - 56)).clamp(0.0, 1.0);
    final c = widget.controller;
    if (c.hasClients) c.jumpTo(c.position.maxScrollExtent * f);
    final label = widget.count == 0 ? '' : widget.label(((widget.count - 1) * f).round());
    if (label != _label) HapticFeedback.selectionClick();
    setState(() {
      _dragging = true;
      _fraction = f;
      _label = label;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.count < 40) return widget.child;
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final top = (box.maxHeight - 56) * _fraction;
        return Stack(
          children: [
            ScrollConfiguration(behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false), child: widget.child),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: 28,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: (d) => _drag(d.localPosition.dy, box.maxHeight),
                onVerticalDragUpdate: (d) => _drag(d.localPosition.dy, box.maxHeight),
                onVerticalDragEnd: (_) => setState(() => _dragging = false),
                onVerticalDragCancel: () => setState(() => _dragging = false),
              ),
            ),
            Positioned(
              right: 4,
              top: top + 6,
              child: IgnorePointer(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 120),
                  width: _dragging ? 8 : 5,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _dragging ? scheme.primaryContainer : scheme.onSurfaceVariant.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
            if (_dragging && _label.isNotEmpty)
              Positioned(
                right: 44,
                top: top - 2,
                child: IgnorePointer(
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 60, maxWidth: 220),
                    height: 60,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(16)),
                    child: Text(
                      _label,
                      maxLines: 1,
                      style: Theme.of(context).textTheme.headlineMedium!.copyWith(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.title, required this.message, this.actions = const []});
  final String title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 8),
            Text(message, style: Theme.of(context).textTheme.bodyLarge),
            if (actions.isNotEmpty) const SizedBox(height: 24),
            Wrap(spacing: 12, runSpacing: 12, children: actions),
          ],
        ),
      ),
    ),
  );
}

void snack(BuildContext context, String text, {String? action, VoidCallback? onAction, Duration duration = const Duration(seconds: 4)}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        persist: false,
        duration: duration,
        action: action == null ? null : SnackBarAction(label: action, onPressed: onAction!),
      ),
    );
}

Future<String?> askText(BuildContext context, {required String title, required String confirm, String initial = '', String? hint, bool secret = false}) {
  final controller = TextEditingController(text: initial)..selection = TextSelection(baseOffset: 0, extentOffset: initial.length);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        autofocus: true,
        obscureText: secret,
        decoration: InputDecoration(hintText: hint),
        textCapitalization: secret ? TextCapitalization.none : TextCapitalization.sentences,
        onSubmitted: (v) => Navigator.pop(context, secret ? v : v.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, secret ? controller.text : controller.text.trim()), child: Text(confirm)),
      ],
    ),
  );
}
