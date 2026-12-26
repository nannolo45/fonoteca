import 'package:material_ui/material_ui.dart';

import '../player/equalizer.dart';
import 'common.dart';
import 'theme.dart';

void showEqualizer(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  useRootNavigator: true,
  isScrollControlled: true,
  builder: (_) => const _EqualizerSheet(),
);

/// Opens the equalizer. Lit while it is on.
class EqualizerButton extends StatelessWidget {
  const EqualizerButton({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store.equalizer,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final on = store.equalizer.on;
      return IconButton(
        tooltip: on ? 'Equalizer: ${store.equalizer.profile}' : 'Equalizer is off',
        color: on ? scheme.primary : scheme.onSurfaceVariant,
        onPressed: () => showEqualizer(context),
        icon: const Icon(Icons.equalizer_rounded),
      );
    },
  );
}

String _signed(double g) {
  final n = g.abs() % 1 == 0 ? g.abs().toStringAsFixed(0) : g.abs().toStringAsFixed(1);
  return g == 0 ? '0' : '${g > 0 ? '+' : '−'}$n';
}

class _EqualizerSheet extends StatelessWidget {
  const _EqualizerSheet();

  @override
  Widget build(BuildContext context) => SafeArea(
    child: ListenableBuilder(
      listenable: store.equalizer,
      builder: (context, _) {
        final theme = Theme.of(context);
        final eq = store.equalizer;
        final lowered = eq.on ? eq.headroom : 0.0;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              MergeSemantics(
                child: Row(
                  children: [
                    Expanded(child: Text('Equalizer', style: theme.textTheme.titleLarge)),
                    Switch(value: eq.on, onChanged: eq.setOn),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final name in [for (final p in Equalizer.profiles) p.name, Equalizer.customName])
                    ChoiceChip(
                      label: Text(name),
                      selected: eq.on && eq.profile == name,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onSelected: (_) => eq.pick(name),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  for (final (i, f) in Equalizer.bands.indexed) Expanded(child: _Band(i, f, eq.gains[i], eq.on)),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                // One line on a phone, so that nothing moves under the finger.
                lowered > 0 ? 'Plays ${lowered.toStringAsFixed(1)} dB quieter, so boosts don’t distort.' : 'Drag a band to make your own sound.',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        );
      },
    ),
  );
}

class _Band extends StatelessWidget {
  const _Band(this.index, this.frequency, this.gain, this.on);
  final int index;
  final int frequency;
  final double gain;
  final bool on;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quiet = theme.colorScheme.onSurfaceVariant;
    final small = theme.textTheme.labelSmall!.copyWith(color: quiet, fontFeatures: const [FontFeature.tabularFigures()]);
    final label = frequency >= 1000 ? '${frequency ~/ 1000}k' : '$frequency';
    return Column(
      children: [
        ExcludeSemantics(child: Text(_signed(gain), maxLines: 1, style: small.copyWith(color: on && gain != 0 ? theme.colorScheme.onSurface : quiet))),
        SizedBox(
          height: 190,
          child: RotatedBox(
            quarterTurns: 3,
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackShape: const _FromCentre(),
                activeTrackColor: on ? Palette.saffron : quiet,
                thumbColor: on ? Palette.saffron : quiet,
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
              ),
              child: Slider(
                value: gain,
                min: -Equalizer.limit,
                max: Equalizer.limit,
                semanticFormatterCallback: (v) => '$frequency hertz, ${_signed(v)} decibels',
                onChanged: (v) => store.equalizer.setBand(index, v, dragging: true),
                onChangeEnd: (v) => store.equalizer.setBand(index, v),
              ),
            ),
          ),
        ),
        ExcludeSemantics(child: Text(label, maxLines: 1, style: small)),
      ],
    );
  }
}

/// Fills the track from the middle to the thumb, since 0 dB is in the middle.
class _FromCentre extends SliderTrackShape with BaseSliderTrackShape {
  const _FromCentre();

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
    required TextDirection textDirection,
  }) {
    final track = getPreferredRect(parentBox: parentBox, offset: offset, sliderTheme: sliderTheme);
    final round = Radius.circular(track.height / 2);
    context.canvas
      ..drawRRect(RRect.fromRectAndRadius(track, round), Paint()..color = sliderTheme.inactiveTrackColor!)
      ..drawRect(Rect.fromLTRB(track.center.dx, track.top, thumbCenter.dx, track.bottom), Paint()..color = sliderTheme.activeTrackColor!)
      ..drawRect(Rect.fromCenter(center: track.center, width: 2, height: track.height + 6), Paint()..color = sliderTheme.inactiveTrackColor!);
  }
}
