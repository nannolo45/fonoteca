import 'dart:io';

import 'package:dart_smb2/dart_smb2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../library/models.dart';
import '../sources/shared_folder.dart';
import '../sources/source.dart';
import 'common.dart';

void showAddSource(BuildContext context) {
  final phone = Platform.isAndroid;
  final hasPhone = store.sources.any((s) => s.auto);
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (sheet) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          if (phone && !hasPhone)
            ListTile(
              leading: const Icon(Icons.smartphone_rounded),
              title: const Text('All music on this device'),
              subtitle: const Text('Including the memory card, without ringtones and recordings'),
              onTap: () {
                Navigator.pop(sheet);
                _addDevice(context);
              },
            ),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: const Text('A folder'),
            subtitle: Text(phone ? 'On this device, or shared by an app such as a file manager' : 'Including everything inside it'),
            onTap: () {
              Navigator.pop(sheet);
              _addFolder(context);
            },
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('A NAS or shared computer'),
            subtitle: const Text('Windows sharing (SMB) or WebDAV'),
            onTap: () {
              Navigator.pop(sheet);
              Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(fullscreenDialog: true, builder: (_) => const NasPage()));
            },
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}

Future<bool> _allowed(BuildContext context) async {
  if (await store.askAudioPermission()) return true;
  if (context.mounted) snack(context, 'Without access to music files nothing can be played. You can allow it in the Android settings for this app.');
  return false;
}

Future<void> _addDevice(BuildContext context) async {
  if (!await _allowed(context)) return;
  await store.addSource(const SourceInfo(id: 0, kind: SourceKind.local, name: 'This device', root: '/storage/emulated/0', auto: true));
}

/// Turns the folder Android's picker returns into a plain path.
String? pathFromTree(Uri uri) {
  if (uri.scheme == 'file') return uri.toFilePath();
  // Other apps have their own meaning for the same words.
  if (!const {'com.android.externalstorage.documents', 'com.android.providers.downloads.documents', 'dev.litefiles.places'}.contains(uri.authority)) return null;
  final i = uri.pathSegments.indexOf('tree');
  if (i < 0 || i + 1 >= uri.pathSegments.length) return null;
  final id = uri.pathSegments[i + 1];
  // PFM (Plain Files Manager) shows folders of this device next to a NAS.
  if (uri.authority == 'dev.litefiles.places') return id.startsWith('f:/') ? id.substring(2) : null;
  final colon = id.indexOf(':');
  if (colon < 0) return null;
  final volume = id.substring(0, colon);
  if (volume == 'raw') return id.substring(colon + 1);
  final rest = id.substring(colon + 1);
  final root = switch (volume) {
    'primary' => '/storage/emulated/0',
    'home' => '/storage/emulated/0/Documents',
    _ => '/storage/$volume',
  };
  return rest.isEmpty ? root : '$root/$rest';
}

Future<void> _addFolder(BuildContext context) async {
  final uri = await FilePicker.pickDirectory(dialogTitle: 'Choose a music folder');
  if (uri == null || !context.mounted) return;
  final path = pathFromTree(uri);
  if (path == null) return _addShared(context, uri);
  if (!await _allowed(context)) return;
  if (store.sources.any((s) => !s.remote && s.root == path)) {
    if (context.mounted) snack(context, 'That folder is already in your library.');
    return;
  }
  final name = path.split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).lastOrNull ?? path;
  await store.addSource(SourceInfo(id: 0, kind: SourceKind.local, name: name, root: path));
}

/// A folder with no path on this device: it belongs to another app.
Future<void> _addShared(BuildContext context, Uri uri) async {
  try {
    final source = await SharedFolderStore.keep(uri);
    if (store.sources.any((s) => s.host == source.host)) {
      if (context.mounted) snack(context, 'That folder is already in your library.');
      return;
    }
    await store.addSource(source);
  } on SourceProblem catch (e) {
    if (context.mounted) snack(context, e.message);
  }
}

/// Signs in to a NAS, then lets you pick the share and folder.
class NasPage extends StatefulWidget {
  const NasPage({super.key});
  @override
  State<NasPage> createState() => _NasPageState();
}

class _NasPageState extends State<NasPage> {
  SourceKind _kind = SourceKind.smb;
  final _host = TextEditingController();
  final _user = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _show = false;
  String? _error;

  // Browsing, once connected.
  RemoteStore? _open;
  List<String>? _shares;
  String _share = '';
  String _path = '';
  List<RemoteEntry> _folders = const [];
  int _songs = 0;

  /// Host, share and folders, from any way people write them:
  /// nas/Music, \\\\nas\\Music, smb://nas/Music or a web address.
  List<String> get _address {
    final text = _host.text.trim();
    final web = RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ? Uri.tryParse(text) : null;
    if (web != null) return [web.host, ...web.pathSegments.where((e) => e.isNotEmpty)];
    return text.replaceFirst(RegExp(r'^\w+:(?=[/\\])'), '').split(RegExp(r'[/\\]')).where((e) => e.isNotEmpty).toList();
  }

  @override
  void dispose() {
    _host.dispose();
    _user.dispose();
    _password.dispose();
    _open?.close().ignore();
    super.dispose();
  }

  SourceInfo _info() {
    final path = _path.split('/').where((e) => e.isNotEmpty);
    final address = _address;
    final host = _kind == SourceKind.webdav ? _host.text.trim() : address.first;
    return SourceInfo(
      id: 0,
      kind: _kind,
      name: path.isNotEmpty ? path.last : (_share.isNotEmpty ? _share : address.last),
      root: _path,
      host: host,
      share: _share,
      user: _user.text.trim(),
    );
  }

  Future<void> _run(Future<void> Function() work) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } on Object catch (e) {
      _error = friendlyNetworkError(e);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _connect() => _run(() async {
    if (_address.isEmpty) {
      _error = 'Enter the address of the NAS, such as 192.168.1.20 or nas.local.';
      return;
    }
    if (_kind == SourceKind.webdav) {
      try {
        return await _browse('');
      } on Object catch (e) {
        // Most NAS boxes answer web addresses with their settings page, and
        // keep the files under the same name in Windows sharing.
        if (e is HttpException && e.message.contains('password')) rethrow;
        _kind = SourceKind.smb;
        try {
          return await _connectSmb();
        } on Object catch (smb) {
          // Here the address is right, and only the sign-in is not.
          if (smb is Smb2Exception && const {Smb2ErrorType.auth, Smb2ErrorType.accessDenied, Smb2ErrorType.notFound}.contains(smb.type)) rethrow;
          _kind = SourceKind.webdav;
          _error = '${friendlyNetworkError(e)} Windows sharing did not answer at this address either.';
          return;
        }
      }
    }
    return _connectSmb();
  });

  Future<void> _connectSmb() async {
    final parts = _address;
    if (parts.length > 1) {
      // "nas/Music/Jazz" goes straight there.
      _share = parts[1];
      return _browse(parts.sublist(2).join('/'));
    }
    _shares = await SmbStore.shares(parts.first, _user.text.trim(), _password.text);
    if (_shares!.isEmpty) {
      _shares = null;
      _error = 'This NAS shows no shared folders to this user. Add the share name to the address, such as ${parts.first}/Music.';
    }
  }

  Future<void> _browse(String path) async {
    final store = _open ?? await RemoteStore.open(RemoteLogin(_info(), _password.text));
    final List<RemoteEntry> entries;
    try {
      entries = await store.list(path);
    } on Object {
      // Stay on the screen before: this one would look like an empty folder.
      if (_open == null) {
        store.close().ignore();
        _share = '';
      }
      rethrow;
    }
    _open = store;
    _path = path;
    _folders = entries.where((e) => e.isDirectory && !e.name.startsWith(RegExp(r'[.@#]'))).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    _songs = entries.length - _folders.length;
  }

  Future<void> _back() async {
    if (_path.isNotEmpty) {
      final i = _path.lastIndexOf('/');
      return _run(() => _browse(i < 0 ? '' : _path.substring(0, i)));
    }
    _open?.close().ignore();
    setState(() {
      _open = null;
      _share = '';
      if (_kind == SourceKind.webdav || _shares == null) _folders = const [];
    });
  }

  Future<void> _add() async {
    final info = _info();
    Navigator.pop(context);
    await store.addSource(info, password: _password.text);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final Widget content;
    if (_open != null) {
      content = ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.arrow_upward_rounded),
            title: Text(_path.isEmpty ? (_share.isEmpty ? 'Top folder' : _share) : _path.split('/').last, style: theme.textTheme.titleMedium),
            subtitle: Text(_path.isEmpty ? 'Back' : 'Up one folder'),
            onTap: _busy ? null : _back,
          ),
          const Divider(),
          for (final f in _folders)
            ListTile(leading: const Icon(Icons.folder_outlined), title: Text(f.name), onTap: _busy ? null : () => _run(() => _browse(f.path))),
          if (_folders.isEmpty) Padding(padding: const EdgeInsets.all(20), child: Text(_songs > 0 ? '${count(_songs, 'file')} and no folders here.' : 'This folder is empty.')),
        ],
      );
    } else if (_shares != null) {
      content = ListView(
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(20, 8, 20, 8), child: Text('Which share holds your music?', style: theme.textTheme.titleLarge)),
          for (final s in _shares!)
            ListTile(
              leading: const Icon(Icons.dns_outlined),
              title: Text(s),
              onTap: _busy
                  ? null
                  : () => _run(() {
                      _share = s;
                      return _browse('');
                    }),
            ),
          ListTile(leading: const Icon(Icons.arrow_back_rounded), title: const Text('Change the address'), onTap: () => setState(() => _shares = null)),
        ],
      );
    } else {
      content = ListView(
        padding: const EdgeInsets.all(20),
        children: [
          SegmentedButton(
            segments: const [ButtonSegment(value: SourceKind.smb, label: Text('Windows sharing (SMB)')), ButtonSegment(value: SourceKind.webdav, label: Text('WebDAV'))],
            selected: {_kind},
            showSelectedIcon: false,
            onSelectionChanged: (s) => setState(() => _kind = s.first),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _host,
            keyboardType: TextInputType.url,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(labelText: 'Address', hintText: _kind == SourceKind.smb ? '192.168.1.20, nas.local or a VPN address' : 'https://nas.local:5006/music'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _user,
            autocorrect: false,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'User name', hintText: 'Leave empty for guest access'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: !_show,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _connect(),
            decoration: InputDecoration(
              labelText: 'Password',
              suffixIcon: IconButton(
                tooltip: _show ? 'Hide password' : 'Show password',
                onPressed: () => setState(() => _show = !_show),
                icon: Icon(_show ? Icons.visibility_off_outlined : Icons.visibility_outlined),
              ),
            ),
          ),
          if (_kind == SourceKind.webdav && _host.text.trim().startsWith('http://')) ...[
            const SizedBox(height: 10),
            Text('This address is not encrypted. Use it only on your own network.', style: theme.textTheme.bodySmall),
          ],
          const SizedBox(height: 20),
          FilledButton(onPressed: _busy ? null : _connect, child: Text(_busy ? 'Connecting…' : 'Connect')),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close_rounded), tooltip: 'Close'),
        title: const Text('Add a NAS'),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: Column(
            children: [
              if (_busy) const LinearProgressIndicator(minHeight: 2),
              if (_error != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(padding: const EdgeInsets.fromLTRB(20, 14, 20, 0), child: Text(_error!, style: theme.textTheme.bodyMedium!.copyWith(color: theme.colorScheme.error))),
                ),
              Expanded(child: content),
              if (_open != null)
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 14),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(onPressed: _busy ? null : _add, child: Text('Add ${_info().name} and everything in it', maxLines: 1, overflow: TextOverflow.ellipsis)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
