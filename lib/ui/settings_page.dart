import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../update/update_tile.dart';
import '../update/updater.dart';
import 'add_source.dart';
import 'common.dart';
import 'equalizer_sheet.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([store, store.equalizer, store.sourceErrors, store.scanning, store.lyrics.gathering]),
    builder: (context, _) {
      final theme = Theme.of(context);
      final counts = <int, int>{};
      for (final t in store.library.tracks.followedBy(store.library.copies.values.expand((c) => c))) {
        counts.update(t.sourceId, (n) => n + 1, ifAbsent: () => 1);
      }
      Widget heading(String s) => Padding(padding: const EdgeInsets.fromLTRB(16, 24, 16, 6), child: Text(s, style: theme.textTheme.titleLarge));
      Widget choice(String title, String key, Map<String, String> options, String current, void Function(String) pick) => ListTile(
        title: Text(title),
        trailing: DropdownButton<String>(
          value: current,
          underline: const SizedBox.shrink(),
          borderRadius: BorderRadius.circular(12),
          onChanged: (v) => pick(v!),
          items: [for (final MapEntry(key: k, value: v) in options.entries) DropdownMenuItem(value: k, child: Text(v))],
        ),
      );
      final scanning = store.scanning.value != null;
      return Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: ListView(
          padding: const EdgeInsets.only(bottom: 28),
          children: [
            Padding(padding: const EdgeInsets.fromLTRB(16, 4, 16, 6), child: Text('Music places', style: theme.textTheme.titleLarge)),
            for (final s in store.sources)
              ListTile(
                leading: Icon(s.kind == SourceKind.shared ? Icons.folder_shared_outlined : s.remote ? Icons.dns_outlined : (s.auto ? Icons.smartphone_rounded : Icons.folder_outlined)),
                title: Text(s.name),
                subtitle: Text(
                  store.sourceErrors.value.containsKey(s.id)
                      ? '${store.sourceErrors.value[s.id]}${s.hasPassword ? ' Tap to enter the password.' : ''}'
                      : '${count(counts[s.id] ?? 0, 'song')} · ${_where(s)}',
                  style: store.sourceErrors.value.containsKey(s.id) ? theme.textTheme.bodySmall!.copyWith(color: theme.colorScheme.error) : null,
                ),
                onTap: !s.hasPassword
                    ? null
                    : () async {
                        final password = await askText(context, title: 'Password for ${s.name}', confirm: 'Connect', hint: s.user.isEmpty ? 'Password' : 'Password of ${s.user}', secret: true);
                        if (password != null) await store.changePassword(s, password);
                      },
                trailing: IconButton(tooltip: 'Remove ${s.name}', icon: const Icon(Icons.close_rounded), onPressed: () => _remove(context, s)),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  FilledButton.icon(onPressed: () => showAddSource(context), icon: const Icon(Icons.add_rounded), label: const Text('Add music')),
                  if (store.sources.isNotEmpty) ...[
                    OutlinedButton(onPressed: scanning ? null : store.scan, child: Text(scanning ? 'Scanning…' : 'Scan for changes')),
                    OutlinedButton(onPressed: scanning ? null : () => store.scan(full: true), child: const Text('Re-read all tags')),
                  ],
                ],
              ),
            ),
            heading('Tags and covers'),
            SwitchListTile(
              title: const Text('Fill in gaps automatically'),
              subtitle: const Text('Looks up missing covers, years and titles online'),
              value: store.autoOnline,
              onChanged: (v) {
                store.set('auto_online', v);
                v ? store.lookUpMissing() : store.stopLookup();
              },
            ),
            SwitchListTile(
              title: const Text('Write fixes into the files'),
              subtitle: const Text('MP3, FLAC, M4A, Ogg and Opus. When off, fixes live only in this app.'),
              value: store.writeFiles,
              onChanged: (v) async {
                final ok = await store.setWriteFiles(v);
                if (!context.mounted) return;
                if (!ok) {
                  snack(context, 'Android did not allow changing files, so fixes stay in the app.');
                } else if (v && store.unwrittenTracks > 0) {
                  final n = store.unwrittenTracks;
                  final go = await showDialog<bool>(
                    context: context,
                    builder: (context) => AlertDialog(
                      title: Text('Write earlier fixes too?'),
                      content: Text('${count(n, 'song has', 'songs have')} fixes that are only in this app so far.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
                        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Write to files')),
                      ],
                    ),
                  );
                  if (go == true) store.writeAllToFiles();
                }
              },
            ),
            heading('Lyrics'),
            SwitchListTile(
              title: const Text('Fetch lyrics automatically'),
              subtitle: const Text('For the songs you play, when the files have none. Only artist, title, album and length are sent to lrclib.net.'),
              value: store.autoLyrics,
              onChanged: (v) => store.set('auto_lyrics', v),
            ),
            ListTile(
              title: const Text('Get lyrics for all songs'),
              subtitle: const Text('To have them without a connection too'),
              trailing: store.lyrics.gathering.value == null
                  ? OutlinedButton(onPressed: store.library.tracks.isEmpty ? null : store.gatherLyrics, child: const Text('Start'))
                  : OutlinedButton(onPressed: store.lyrics.stopGathering, child: const Text('Stop')),
            ),
            heading('Playback'),
            ListTile(
              title: const Text('Equalizer'),
              trailing: Text(store.equalizer.on ? store.equalizer.profile : 'Off', style: theme.textTheme.bodyMedium),
              onTap: () => showEqualizer(context),
            ),
            choice('Even out loudness', 'replaygain', const {'no': 'Off', 'track': 'Per song', 'album': 'Per album'}, store.replayGain, store.setReplayGain),
            heading('Appearance'),
            choice(
              'Theme',
              'theme',
              const {'system': 'Like the system', 'light': 'Light', 'dark': 'Dark', 'black': 'Black'},
              store.setting('theme', 'system'),
              (v) => store.set('theme', v),
            ),
            heading('About'),
            ListTile(
              title: const Text('Fonoteca $appVersion'),
              subtitle: Text(
                '${count(store.library.tracks.length, 'song')}, ${count(store.library.albums.length, 'album')}, ${longTime(store.library.tracks.fold(0, (a, t) => a + t.durationMs))}',
              ),
              onTap: () => showLicensePage(context: context, applicationName: 'Fonoteca', applicationVersion: appVersion),
              trailing: const Text('Licences'),
            ),
            const UpdateTile(),
          ],
        ),
      );
    },
  );

  static String _where(SourceInfo s) => switch (s.kind) {
    SourceKind.local => s.root,
    SourceKind.smb => '${s.host}/${s.share}${s.root.isEmpty ? '' : '/${s.root}'}',
    SourceKind.webdav => s.host,
    SourceKind.shared => 'shared by another app',
  };

  static Future<void> _remove(BuildContext context, SourceInfo s) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove ${s.name}?'),
        content: const Text('Its songs leave the library, with their play counts and any fixes that are not written into the files. The files themselves are not deleted.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (sure == true) await store.removeSource(s);
  }
}
