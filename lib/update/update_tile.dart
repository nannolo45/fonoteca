import 'package:material_ui/material_ui.dart';

import 'updater.dart';

/// "Check for updates" for the About part of the settings. Takes no space
/// where the app cannot update itself.
class UpdateTile extends StatelessWidget {
  const UpdateTile({super.key});

  @override
  Widget build(BuildContext context) => !updater.supported
      ? const SizedBox.shrink()
      : ListenableBuilder(
          listenable: updater,
          builder: (context, _) => ListTile(
            title: Text(updater.update == null ? 'Check for updates' : 'Update to ${updater.update!.version}'),
            subtitle: Text(switch (updater.stage) {
              UpdateStage.checking => 'Checking…',
              UpdateStage.upToDate => 'You have the newest version',
              UpdateStage.downloading => 'Downloading, ${(updater.progress * 100).round()}%',
              UpdateStage.installing => 'Installing…',
              UpdateStage.failed => updater.error,
              _ => updater.update == null ? 'From GitHub, once a day' : 'Tap to see what is new',
            }),
            onTap: () async {
              if (updater.update == null) await updater.check(loud: true);
              if (updater.update != null && context.mounted) await showUpdate(context);
            },
          ),
        );
}

/// Offers the update that was found, then follows it until Android takes over.
Future<void> showUpdate(BuildContext context) {
  // Whatever stopped it last time may be solved by now.
  if (!updater.busy) updater.cancel();
  return showDialog<void>(
  context: context,
  builder: (context) => ListenableBuilder(
    listenable: updater,
    builder: (context, _) {
      final u = updater.update;
      if (u == null) return const SizedBox.shrink();
      final theme = Theme.of(context);
      void later() {
        updater.cancel();
        Navigator.pop(context);
      }

      return AlertDialog(
        title: Text('Update to ${u.version}'),
        content: switch (updater.stage) {
          UpdateStage.downloading => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Downloading, ${(updater.progress * 100).round()}%'),
              const SizedBox(height: 12),
              LinearProgressIndicator(value: updater.progress),
            ],
          ),
          UpdateStage.installing => const Text('Installing. Music stops and the app closes. Open it again when Android says it is updated.'),
          UpdateStage.needsPermission => const Text('Android only lets Fonoteca install its updates if you allow it. Turn on "Allow from this source" on the next page, then come back.'),
          UpdateStage.failed => Text(updater.error),
          _ => SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final n in u.news) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('•  $n')),
                Text('${(u.size / 1000000).round()} MB from GitHub', style: theme.textTheme.bodySmall),
              ],
            ),
          ),
        },
        actions: switch (updater.stage) {
          UpdateStage.installing => const [],
          UpdateStage.downloading => [TextButton(onPressed: later, child: const Text('Cancel'))],
          UpdateStage.needsPermission => [
            TextButton(onPressed: later, child: const Text('Not now')),
            FilledButton(onPressed: updater.openPermission, child: const Text('Open settings')),
          ],
          final s => [
            TextButton(onPressed: later, child: const Text('Not now')),
            FilledButton(onPressed: updater.install, child: Text(s == UpdateStage.failed ? 'Try again' : 'Update')),
          ],
        },
      );
    },
  ),
);
}
