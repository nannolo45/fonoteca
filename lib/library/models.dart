import 'folders.dart';

enum SourceKind { local, smb, webdav, shared }

/// A place music comes from: a folder on this device or a share on a NAS.
class SourceInfo {
  const SourceInfo({
    required this.id,
    required this.kind,
    required this.name,
    required this.root,
    this.host = '',
    this.share = '',
    this.user = '',
    this.auto = false,
  });

  final int id;
  final SourceKind kind;
  final String name;

  /// Absolute folder for local sources, path inside the share or server
  /// otherwise.
  final String root;

  /// SMB host, the base URL of a WebDAV server, or the content:// address of a
  /// folder that another Android app shares.
  final String host;
  final String share;
  final String user;

  /// Whole-storage scan set up by the app, which skips ringtones and the like.
  final bool auto;

  bool get remote => kind != SourceKind.local;
  bool get hasPassword => kind == SourceKind.smb || kind == SourceKind.webdav;
}

class Track {
  Track({
    required this.id,
    required this.sourceId,
    required this.path,
    required this.title,
    required this.artist,
    required this.album,
    required this.albumArtist,
    required this.genre,
    required this.composer,
    required this.year,
    required this.track,
    required this.disc,
    required this.compilation,
    required this.durationMs,
    required this.bitrate,
    required this.sampleRate,
    required this.bitDepth,
    required this.codec,
    required this.lossless,
    required this.size,
    required this.added,
    required this.modified,
    required this.art,
    required this.offline,
    required this.titleMissing,
    required this.plays,
    required this.lastPlayed,
    required this.favourite,
  });

  final int id;
  final int sourceId;
  final String path;

  /// Never empty: falls back to the file name.
  final String title;
  final String artist;
  final String album;
  final String albumArtist;
  final String genre;
  final String composer;
  final int year;
  final int track;
  final int disc;
  final bool compilation;
  final int durationMs;
  final int bitrate;
  final int sampleRate;
  final int bitDepth;
  final String codec;
  final bool lossless;
  final int size;
  final int added;
  final int modified;
  final String art;

  /// Local copy of a NAS track, or ''.
  final String offline;
  final bool titleMissing;

  int plays;
  int lastPlayed;
  bool favourite;

  // Filled in by the snapshot builder. Ranks turn text sorting into integer
  // comparisons, so re-sorting a large library fits in a frame or two.
  int titleRank = 0;
  int artistRank = 0;
  int albumRank = 0;
  String search = '';
  Album? albumRef;

  String get displayArtist => artist.isEmpty ? 'Unknown artist' : artist;
  String get cover => art.isNotEmpty ? art : albumRef?.art ?? '';
  String get fileName => path.substring(path.lastIndexOf(RegExp(r'[/\\]')) + 1);
  String get folder {
    final i = path.lastIndexOf(RegExp(r'[/\\]'));
    return i <= 0 ? '' : path.substring(0, i);
  }
}

class Album {
  Album(this.title, this.artist);

  final String title;
  final String artist;
  final List<Track> tracks = [];
  int year = 0;
  String art = '';
  int added = 0;
  int durationMs = 0;
  int plays = 0;
  int titleRank = 0;
  int artistRank = 0;
  String search = '';

  bool get lossless => tracks.every((t) => t.lossless);
}

/// A named group of tracks: an artist, genre, composer or decade.
class Group {
  Group(this.name);

  final String name;
  final List<Track> tracks = [];
  final List<Album> albums = [];
  int rank = 0;
  String search = '';

  String get art {
    for (final a in albums) {
      if (a.art.isNotEmpty) return a.art;
    }
    for (final t in tracks) {
      if (t.cover.isNotEmpty) return t.cover;
    }
    return '';
  }
}

class Playlist {
  Playlist(this.id, this.name, this.trackIds);
  final int id;
  final String name;
  final List<int> trackIds;
}

class Snapshot {
  Snapshot({
    this.tracks = const [],
    this.albums = const [],
    this.artists = const [],
    this.genres = const [],
    this.composers = const [],
    this.years = const [],
    this.folders = const [],
    this.playlists = const [],
    this.byId = const {},
    this.copies = const {},
  });

  final List<Track> tracks;
  final List<Album> albums;
  final List<Group> artists;
  final List<Group> genres;
  final List<Group> composers;
  final List<Group> years;
  /// One tree of folders for each music place.
  final List<Folder> folders;
  final List<Playlist> playlists;

  /// Includes hidden copies, which lead to the track shown in their place.
  final Map<int, Track> byId;

  /// Track id to the same song in other music places, which is not listed.
  final Map<int, List<Track>> copies;
}

/// Fields the user, the cleaner or the online lookup may override.
const editableFields = [
  'title', 'artist', 'album', 'album_artist', 'genre', 'composer', 'year', 'track', 'disc', 'art', //
];
