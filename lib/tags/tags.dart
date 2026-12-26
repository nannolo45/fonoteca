import 'dart:typed_data';

/// Where the cover sits inside a file. Covers are often far larger than the
/// rest of the tag, so they are only read when an album still needs one.
class ArtRef {
  const ArtRef(this.offset, this.length, {this.unsync = false, this.inline});

  final int offset;
  final int length;

  /// The bytes went through ID3 unsynchronisation and need undoing.
  final bool unsync;

  /// Formats that wrap the picture (base64 in Ogg) hand over the bytes.
  final Uint8List? inline;
}

class Tags {
  Tags({this.wantLyrics = false});

  /// Lyrics are long and only needed for the song on screen, so scans skip them.
  final bool wantLyrics;

  /// Plain text or LRC, exactly as stored.
  String? lyrics;

  String? title;
  String? artist;
  String? album;
  String? albumArtist;
  String? genre;
  String? composer;
  int? year;
  int? track;
  int? trackTotal;
  int? disc;
  int? discTotal;
  bool compilation = false;

  int durationMs = 0;
  int bitrate = 0;
  int sampleRate = 0;
  int bitDepth = 0;
  int channels = 0;
  String codec = '';
  ArtRef? art;

  bool get lossless => losslessCodecs.contains(codec);

  static const losslessCodecs = {'FLAC', 'ALAC', 'WAV', 'AIFF', 'APE', 'WavPack', 'DSD', 'TTA'};

  /// Fills only what is still unknown, so the best tag in a file wins.
  void fillFrom(Tags other) {
    title ??= other.title;
    artist ??= other.artist;
    album ??= other.album;
    albumArtist ??= other.albumArtist;
    genre ??= other.genre;
    composer ??= other.composer;
    year ??= other.year;
    track ??= other.track;
    trackTotal ??= other.trackTotal;
    disc ??= other.disc;
    discTotal ??= other.discTotal;
    art ??= other.art;
    lyrics ??= other.lyrics;
  }
}

/// A change to a file's tags. Null leaves a field alone, '' or 0 removes it.
class TagEdit {
  const TagEdit({
    this.title,
    this.artist,
    this.album,
    this.albumArtist,
    this.genre,
    this.composer,
    this.year,
    this.track,
    this.disc,
    this.cover,
  });

  final String? title;
  final String? artist;
  final String? album;
  final String? albumArtist;
  final String? genre;
  final String? composer;
  final int? year;
  final int? track;
  final int? disc;
  final Uint8List? cover;
}

String imageMime(Uint8List b) {
  if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50) return 'image/png';
  if (b.length > 11 && b[0] == 0x52 && b[8] == 0x57) return 'image/webp';
  return 'image/jpeg';
}

const id3Genres = [
  'Blues', 'Classic Rock', 'Country', 'Dance', 'Disco', 'Funk', 'Grunge', 'Hip-Hop', 'Jazz', //
  'Metal', 'New Age', 'Oldies', 'Other', 'Pop', 'R&B', 'Rap', 'Reggae', 'Rock', 'Techno',
  'Industrial', 'Alternative', 'Ska', 'Death Metal', 'Pranks', 'Soundtrack', 'Euro-Techno',
  'Ambient', 'Trip-Hop', 'Vocal', 'Jazz+Funk', 'Fusion', 'Trance', 'Classical', 'Instrumental',
  'Acid', 'House', 'Game', 'Sound Clip', 'Gospel', 'Noise', 'Alternative Rock', 'Bass', 'Soul',
  'Punk', 'Space', 'Meditative', 'Instrumental Pop', 'Instrumental Rock', 'Ethnic', 'Gothic',
  'Darkwave', 'Techno-Industrial', 'Electronic', 'Pop-Folk', 'Eurodance', 'Dream',
  'Southern Rock', 'Comedy', 'Cult', 'Gangsta', 'Top 40', 'Christian Rap', 'Pop/Funk', 'Jungle',
  'Native American', 'Cabaret', 'New Wave', 'Psychedelic', 'Rave', 'Showtunes', 'Trailer',
  'Lo-Fi', 'Tribal', 'Acid Punk', 'Acid Jazz', 'Polka', 'Retro', 'Musical', 'Rock & Roll',
  'Hard Rock', 'Folk', 'Folk-Rock', 'National Folk', 'Swing', 'Fast Fusion', 'Bebop', 'Latin',
  'Revival', 'Celtic', 'Bluegrass', 'Avantgarde', 'Gothic Rock', 'Progressive Rock',
  'Psychedelic Rock', 'Symphonic Rock', 'Slow Rock', 'Big Band', 'Chorus', 'Easy Listening',
  'Acoustic', 'Humour', 'Speech', 'Chanson', 'Opera', 'Chamber Music', 'Sonata', 'Symphony',
  'Booty Bass', 'Primus', 'Porn Groove', 'Satire', 'Slow Jam', 'Club', 'Tango', 'Samba',
  'Folklore', 'Ballad', 'Power Ballad', 'Rhythmic Soul', 'Freestyle', 'Duet', 'Punk Rock',
  'Drum Solo', 'A Cappella', 'Euro-House', 'Dance Hall', 'Goa', 'Drum & Bass', 'Club-House',
  'Hardcore', 'Terror', 'Indie', 'BritPop', 'Afro-Punk', 'Polsk Punk', 'Beat',
  'Christian Gangsta Rap', 'Heavy Metal', 'Black Metal', 'Crossover', 'Contemporary Christian',
  'Christian Rock', 'Merengue', 'Salsa', 'Thrash Metal', 'Anime', 'JPop', 'Synthpop',
];
