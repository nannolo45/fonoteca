import 'models.dart';
import 'text.dart';

/// Something a list can be sorted by.
abstract interface class SortField implements Enum {
  String get label;

  /// Direction that is useful on the first tap.
  bool get startsDescending;

  /// What a direction means here, such as "Newest first".
  String order(bool descending);
}

/// One step of an order, with its direction. Later steps decide between
/// entries that are equal in all earlier ones.
typedef SortLevel<T> = (T, bool);

enum _Reads { text, date, number }

extension on _Reads {
  String order(bool down) => switch (this) {
    _Reads.text => down ? 'Z to A' : 'A to Z',
    _Reads.date => down ? 'Newest first' : 'Oldest first',
    _Reads.number => down ? 'Highest first' : 'Lowest first',
  };
}

enum TrackSort implements SortField {
  title('Title'),
  artist('Artist'),
  album('Album'),
  genre('Genre'),
  number('Track number'),
  year('Year'),
  added('Date added'),
  plays('Most played'),
  lastPlayed('Last played'),
  duration('Length'),
  bitrate('Bitrate'),
  size('File size'),
  format('Format'),
  folder('Folder and file');

  const TrackSort(this.label);
  @override
  final String label;

  @override
  bool get startsDescending => const {added, plays, lastPlayed, year, duration, bitrate, size}.contains(this);

  @override
  String order(bool descending) => switch (this) {
    title || artist || album || genre || format || folder => _Reads.text,
    year || added || lastPlayed => _Reads.date,
    number || plays || duration || bitrate || size => _Reads.number,
  }.order(descending);
}

enum AlbumSort implements SortField {
  title('Title'),
  artist('Artist'),
  year('Year'),
  added('Date added'),
  plays('Most played'),
  duration('Length'),
  count('Number of songs');

  const AlbumSort(this.label);
  @override
  final String label;
  @override
  bool get startsDescending => const {added, plays, year, duration, count}.contains(this);

  @override
  String order(bool descending) => switch (this) {
    title || artist => _Reads.text,
    year || added => _Reads.date,
    plays || duration || count => _Reads.number,
  }.order(descending);
}

/// Turns moments into days, so that everything from one day counts as equal
/// and the next step can order it.
int Function(int) _days() {
  final known = <int, int>{};
  // Quarter hours never span two days in any time zone.
  return (seconds) => known[seconds ~/ 900] ??= () {
    final d = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    return d.year * 10000 + d.month * 100 + d.day;
  }();
}

/// Sorts by every level in turn.
int Function(E, E) _byLevels<E, T>(List<SortLevel<T>> levels, int Function(E, E) Function(T, {required bool last}) compare, int Function(E, E) tie) {
  final steps = [for (final (i, (value, down)) in levels.indexed) (compare(value, last: i == levels.length - 1), down)];
  return (a, b) {
    for (final (step, down) in steps) {
      final c = step(a, b);
      if (c != 0) return down ? -c : c;
    }
    return tie(a, b);
  };
}

List<Track> sortTracks(Iterable<Track> tracks, List<SortLevel<TrackSort>> levels) {
  final day = _days();
  int Function(Track, Track) compare(TrackSort sort, {required bool last}) => switch (sort) {
    TrackSort.title => (a, b) => a.titleRank - b.titleRank,
    TrackSort.artist => (a, b) => a.artistRank - b.artistRank,
    TrackSort.album => (a, b) => a.albumRank - b.albumRank,
    // Songs without a genre go to the end.
    TrackSort.genre => (a, b) => a.genre.isEmpty || b.genre.isEmpty ? (a.genre.isEmpty ? 1 : 0) - (b.genre.isEmpty ? 1 : 0) : compareNames(a.genre, b.genre),
    TrackSort.number => (a, b) => a.disc != b.disc ? a.disc - b.disc : a.track - b.track,
    TrackSort.year => (a, b) => a.year - b.year,
    TrackSort.added => last ? (a, b) => a.added - b.added : (a, b) => day(a.added) - day(b.added),
    TrackSort.plays => (a, b) => a.plays - b.plays,
    TrackSort.lastPlayed => last ? (a, b) => a.lastPlayed - b.lastPlayed : (a, b) => day(a.lastPlayed) - day(b.lastPlayed),
    TrackSort.duration => (a, b) => a.durationMs - b.durationMs,
    TrackSort.bitrate => (a, b) => a.bitrate - b.bitrate,
    TrackSort.size => (a, b) => a.size - b.size,
    TrackSort.format => (a, b) => a.codec.compareTo(b.codec),
    TrackSort.folder => (a, b) => compareNames(a.path, b.path),
  };
  // Inside equal values, keep albums together and in playing order.
  int album(Track a, Track b) {
    if (a.albumRank != b.albumRank) return a.albumRank - b.albumRank;
    if (a.disc != b.disc) return a.disc - b.disc;
    if (a.track != b.track) return a.track - b.track;
    return a.titleRank - b.titleRank;
  }

  return List.of(tracks)..sort(_byLevels(levels, compare, album));
}

List<Album> sortAlbums(Iterable<Album> albums, List<SortLevel<AlbumSort>> levels) {
  final day = _days();
  int Function(Album, Album) compare(AlbumSort sort, {required bool last}) => switch (sort) {
    AlbumSort.title => (a, b) => a.titleRank - b.titleRank,
    AlbumSort.artist => (a, b) => a.artistRank - b.artistRank,
    AlbumSort.year => (a, b) => a.year - b.year,
    AlbumSort.added => last ? (a, b) => a.added - b.added : (a, b) => day(a.added) - day(b.added),
    AlbumSort.plays => (a, b) => a.plays - b.plays,
    AlbumSort.duration => (a, b) => a.durationMs - b.durationMs,
    AlbumSort.count => (a, b) => a.tracks.length - b.tracks.length,
  };
  return List.of(albums)..sort(_byLevels(levels, compare, (a, b) => a.year != b.year ? a.year - b.year : a.titleRank - b.titleRank));
}

/// Narrowing that applies to songs and albums alike.
class LibraryFilter {
  const LibraryFilter({
    this.favourite = false,
    this.lossless = false,
    this.hiRes = false,
    this.neverPlayed = false,
    this.offline = false,
    this.codecs = const {},
    this.decades = const {},
    this.sources = const {},
    this.genres = const {},
  });

  final bool favourite;
  final bool lossless;
  final bool hiRes;
  final bool neverPlayed;

  /// Playable without a network.
  final bool offline;
  final Set<String> codecs;
  final Set<int> decades;
  final Set<int> sources;

  /// Genre names in the form [looseKey] gives them.
  final Set<String> genres;

  int get active =>
      [favourite, lossless, hiRes, neverPlayed, offline].where((e) => e).length +
      (codecs.isEmpty ? 0 : 1) + (decades.isEmpty ? 0 : 1) + (sources.isEmpty ? 0 : 1) + (genres.isEmpty ? 0 : 1);

  LibraryFilter copyWith({
    bool? favourite,
    bool? lossless,
    bool? hiRes,
    bool? neverPlayed,
    bool? offline,
    Set<String>? codecs,
    Set<int>? decades,
    Set<int>? sources,
    Set<String>? genres,
  }) => LibraryFilter(
    favourite: favourite ?? this.favourite,
    lossless: lossless ?? this.lossless,
    hiRes: hiRes ?? this.hiRes,
    neverPlayed: neverPlayed ?? this.neverPlayed,
    offline: offline ?? this.offline,
    codecs: codecs ?? this.codecs,
    decades: decades ?? this.decades,
    sources: sources ?? this.sources,
    genres: genres ?? this.genres,
  );

  bool matches(Track t, bool Function(Track) isRemote) {
    if (favourite && !t.favourite) return false;
    if (lossless && !t.lossless) return false;
    if (hiRes && !(t.lossless && (t.sampleRate > 48000 || t.bitDepth > 16))) return false;
    if (neverPlayed && t.plays > 0) return false;
    if (offline && t.offline.isEmpty && isRemote(t)) return false;
    if (codecs.isNotEmpty && !codecs.contains(t.codec)) return false;
    if (decades.isNotEmpty && !decades.contains(t.year ~/ 10 * 10)) return false;
    if (sources.isNotEmpty && !sources.contains(t.sourceId)) return false;
    if (genres.isNotEmpty && !splitGenres(t.genre).any((g) => genres.contains(looseKey(g)))) return false;
    return true;
  }
}

/// Playlists that keep themselves up to date.
enum SmartList {
  favourites('Favourites'),
  recentlyAdded('Recently added'),
  recentlyPlayed('Recently played'),
  mostPlayed('Most played'),
  neverPlayed('Never played'),
  offline('Saved from the NAS');

  const SmartList(this.label);
  final String label;

  List<Track> tracks(Snapshot s) => switch (this) {
    favourites => sortTracks(s.tracks.where((t) => t.favourite), const [(TrackSort.artist, false)]),
    recentlyAdded => sortTracks(s.tracks, const [(TrackSort.added, true)]).take(500).toList(),
    recentlyPlayed => sortTracks(s.tracks.where((t) => t.lastPlayed > 0), const [(TrackSort.lastPlayed, true)]).take(500).toList(),
    mostPlayed => sortTracks(s.tracks.where((t) => t.plays > 0), const [(TrackSort.plays, true)]).take(200).toList(),
    neverPlayed => sortTracks(s.tracks.where((t) => t.plays == 0), const [(TrackSort.added, true)]),
    offline => sortTracks(s.tracks.where((t) => t.offline.isNotEmpty), const [(TrackSort.album, false)]),
  };
}

/// Words may appear in any order and in different fields.
({List<Track> tracks, List<Album> albums, List<Group> artists}) searchLibrary(Snapshot s, String foldedQuery) {
  final words = foldedQuery.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return (tracks: const [], albums: const [], artists: const []);
  bool all(String text) {
    for (final w in words) {
      if (!text.contains(w)) return false;
    }
    return true;
  }

  // Matches at the start of a name come first.
  int weight(String text) => text.startsWith(words.first) ? 0 : (text.contains(' ${words.first}') ? 1 : 2);
  final tracks = s.tracks.where((t) => all(t.search)).toList();
  final titleHits = {for (final t in tracks) t: weight(t.search)};
  tracks.sort((a, b) {
    final c = titleHits[a]! - titleHits[b]!;
    if (c != 0) return c;
    return a.plays != b.plays ? b.plays - a.plays : a.titleRank - b.titleRank;
  });
  final albums = s.albums.where((a) => all(a.search)).toList()
    ..sort((a, b) {
      final c = weight(a.search) - weight(b.search);
      return c != 0 ? c : a.titleRank - b.titleRank;
    });
  final artists = s.artists.where((a) => all(a.search)).toList()
    ..sort((a, b) {
      final c = weight(a.search) - weight(b.search);
      return c != 0 ? c : b.tracks.length - a.tracks.length;
    });
  return (tracks: tracks, albums: albums, artists: artists);
}
