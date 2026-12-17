// L'extraction du son, sur des vidéos fabriquées octet par octet : on sait
// exactement ce que chaque piste contient, et donc ce qui doit sortir.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/services/audio_extractor.dart';
import 'package:path/path.dart' as p;

late Directory _work;

List<int> _u32(int v) => [(v >> 24) & 0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF];

List<int> _ascii(String s) => ascii.encode(s);

/// Une boîte MP4 : taille, type, contenu.
List<int> _box(String type, List<List<int>> parts) {
  final body = [for (final part in parts) ...part];
  return [..._u32(8 + body.length), ..._ascii(type), ...body];
}

/// Une boîte « complète » : version et drapeaux en tête.
List<int> _full(String type, List<List<int>> parts, {int flags = 0}) =>
    _box(type, [[0, (flags >> 16) & 0xFF, (flags >> 8) & 0xFF, flags & 0xFF], ...parts]);

List<int> _trak({
  required String handler,
  required int id,
  required int duration,
  required List<int> sizes,
  required List<(int, int)> chunks,
  required List<int> offsets,
}) {
  final sound = handler == 'soun';
  return _box('trak', [
    _full('tkhd', [_u32(0), _u32(0), _u32(id), _u32(0), _u32(duration), List.filled(60, 0)], flags: 1),
    _box('mdia', [
      _full('mdhd', [_u32(0), _u32(0), _u32(1000), _u32(duration), [0x55, 0xC4, 0, 0]]),
      _full('hdlr', [_u32(0), _ascii(handler), _u32(0), _u32(0), _u32(0), [0]]),
      _box('minf', [
        _box(sound ? 'smhd' : 'vmhd', [List.filled(8, 0)]),
        _box('stbl', [
          _full('stsd', [_u32(1), _box(sound ? 'mp4a' : 'avc1', [List.filled(28, 0)])]),
          _full('stts', [_u32(1), _u32(sizes.length), _u32(1024)]),
          _full('stsc', [_u32(chunks.length), for (final (first, per) in chunks) ...[_u32(first), _u32(per), _u32(1)]]),
          _full('stsz', [_u32(0), _u32(sizes.length), for (final size in sizes) _u32(size)]),
          _full('stco', [_u32(offsets.length), for (final offset in offsets) _u32(offset)]),
        ]),
      ]),
    ]),
  ]);
}

/// Les morceaux du son, entrelacés avec ceux de l'image comme dans une vraie
/// vidéo : image, son (trois échantillons), image, son (deux).
final List<int> _video1 = List.filled(100, 0x11);
final List<int> _audio1 = [...List.filled(10, 0xA1), ...List.filled(10, 0xA2), ...List.filled(10, 0xA3)];
final List<int> _video2 = List.filled(50, 0x22);
final List<int> _audio2 = [...List.filled(7, 0xB1), ...List.filled(8, 0xB2)];

/// Une vidéo MP4 : ftyp, données, puis la table à la fin (comme la plupart
/// des enregistrements qui ne sont pas « optimisés pour le web »).
File _mp4({String name = 'film.mp4', bool withAudio = true}) {
  final ftyp = _box('ftyp', [_ascii('isom'), _u32(512), _ascii('isom'), _ascii('mp41')]);
  final dataStart = ftyp.length + 8;
  final v1 = dataStart;
  final a1 = v1 + _video1.length;
  final v2 = a1 + _audio1.length;
  final a2 = v2 + _video2.length;
  final mdat = _box('mdat', [_video1, _audio1, _video2, _audio2]);
  final moov = _box('moov', [
    _full('mvhd', [_u32(0), _u32(0), _u32(1000), _u32(5000), List.filled(80, 0)]),
    _trak(handler: 'vide', id: 1, duration: 5000, sizes: [100, 50], chunks: [(1, 1)], offsets: [v1, v2]),
    if (withAudio)
      _trak(
        handler: 'soun',
        id: 2,
        duration: 4000,
        sizes: [10, 10, 10, 7, 8],
        chunks: [(1, 3), (2, 2)],
        offsets: [a1, a2],
      ),
  ]);
  return File(p.join(_work.path, name))..writeAsBytesSync([...ftyp, ...mdat, ...moov]);
}

/// Les boîtes d'un MP4, lues pour vérifier le résultat.
Map<String, (int, int)> _topBoxes(Uint8List data, [int from = 0, int? to]) {
  final end = to ?? data.length;
  final view = ByteData.sublistView(data);
  final boxes = <String, (int, int)>{};
  var at = from;
  while (at + 8 <= end) {
    var size = view.getUint32(at);
    // Taille sur 64 bits : c'est ainsi que l'extracteur écrit les données.
    if (size == 1) size = view.getUint64(at + 8);
    boxes[ascii.decode(data.sublist(at + 4, at + 8))] = (at, size);
    at += size;
  }
  return boxes;
}

int _count(Uint8List data, String type) {
  final pattern = _ascii(type);
  var count = 0;
  for (var i = 0; i + 4 <= data.length; i++) {
    if (data[i] == pattern[0] && data[i + 1] == pattern[1] && data[i + 2] == pattern[2] && data[i + 3] == pattern[3]) {
      count++;
    }
  }
  return count;
}

int _find(Uint8List data, String type) {
  final pattern = _ascii(type);
  for (var i = 0; i + 4 <= data.length; i++) {
    if (data[i] == pattern[0] && data[i + 1] == pattern[1] && data[i + 2] == pattern[2] && data[i + 3] == pattern[3]) {
      return i - 4;
    }
  }
  return -1;
}

// --- Matroska -------------------------------------------------------------

List<int> _idBytes(int id) {
  final bytes = <int>[];
  var v = id;
  while (v > 0) {
    bytes.insert(0, v & 0xFF);
    v >>= 8;
  }
  return bytes;
}

List<int> _vsize(int n) {
  if (n < 0x7F) return [0x80 | n];
  if (n < 0x3FFF) return [0x40 | (n >> 8), n & 0xFF];
  return [0x20 | (n >> 16), (n >> 8) & 0xFF, n & 0xFF];
}

List<int> _el(int id, List<int> body) => [..._idBytes(id), ..._vsize(body.length), ...body];

/// Élément de taille inconnue : enregistrement en direct.
List<int> _open(int id) => [..._idBytes(id), 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];

List<int> _simple(int track, String payload) => _el(0xA3, [0x80 | track, 0, 0, 0x80, ..._ascii(payload)]);

List<int> _group(int track, String payload) =>
    _el(0xA0, _el(0xA1, [0x80 | track, 0, 0, 0, ..._ascii(payload)]));

List<int> _cluster(int timestamp, List<List<int>> blocks) =>
    _el(0x1F43B675, [..._el(0xE7, [timestamp >> 8, timestamp & 0xFF]), for (final b in blocks) ...b]);

List<int> _entry(int number, int type, String codec) =>
    _el(0xAE, [..._el(0xD7, [number]), ..._el(0x83, [type]), ..._el(0x86, _ascii(codec))]);

final List<int> _ebmlHeader = _el(0x1A45DFA3, _el(0x4282, _ascii('webm')));

File _mkv({String name = 'concert.webm', bool openSizes = false}) {
  final body = [
    ..._el(0x114D9B74, _el(0xEC, [0, 0])), // ancienne table des positions
    ..._el(0x1549A966, _el(0x2AD7B1, [0x0F, 0x42, 0x40])), // Info, échelle 1 ms
    ..._el(0x1654AE6B, [..._entry(1, 1, 'V_VP9'), ..._entry(2, 2, 'A_OPUS')]),
    if (openSizes) ...[
      ..._open(0x1F43B675),
      ..._el(0xE7, [0]),
      ..._simple(1, 'image-1'),
      ..._simple(2, 'son-1'),
    ] else
      ..._cluster(0, [_simple(1, 'image-1'), _simple(2, 'son-1'), _group(2, 'son-2')]),
    ..._cluster(1000, [_simple(1, 'image-2')]),
    ..._cluster(2000, [_simple(2, 'son-3')]),
    ..._el(0x1C53BB6B, _el(0xBB, _el(0xB3, [0]))), // ancien index
  ];
  final segment = openSizes ? [..._open(0x18538067), ...body] : _el(0x18538067, body);
  return File(p.join(_work.path, name))..writeAsBytesSync([..._ebmlHeader, ...segment]);
}

/// Un élément EBML lu : identifiant, début du contenu, taille.
typedef _Read = ({int id, int body, int size});

_Read _readElement(Uint8List data, int at) {
  var idLength = 1;
  while ((data[at] & (0x80 >> (idLength - 1))) == 0) {
    idLength++;
  }
  var id = 0;
  for (var i = 0; i < idLength; i++) {
    id = (id << 8) | data[at + i];
  }
  final s = at + idLength;
  var sizeLength = 1;
  while ((data[s] & (0x80 >> (sizeLength - 1))) == 0) {
    sizeLength++;
  }
  var size = data[s] & (0xFF >> sizeLength);
  for (var i = 1; i < sizeLength; i++) {
    size = (size << 8) | data[s + i];
  }
  return (id: id, body: s + sizeLength, size: size);
}

List<_Read> _children(Uint8List data, int from, int to) {
  final out = <_Read>[];
  var at = from;
  while (at < to) {
    final element = _readElement(data, at);
    out.add(element);
    at = element.body + element.size;
  }
  return out;
}

int _uintAt(Uint8List data, _Read element) {
  var v = 0;
  for (var i = 0; i < element.size; i++) {
    v = (v << 8) | data[element.body + i];
  }
  return v;
}

void main() {
  setUp(() => _work = Directory.systemTemp.createTempSync('omnia_son_'));
  tearDown(() => _work.deleteSync(recursive: true));

  group('MP4', () {
    test('le son seul sort, entier, dans un nouveau fichier ; la vidéo ne bouge pas', () async {
      final video = _mp4();
      final before = video.readAsBytesSync();

      final progress = <double>[];
      final audio = await extractAudio(video.path, onProgress: progress.add);

      expect(p.basename(audio.path), 'film (son).m4a');
      expect(video.readAsBytesSync(), before, reason: 'la vidéo d’origine est intacte');
      expect(progress.last, 1.0);

      final data = audio.readAsBytesSync();
      final top = _topBoxes(data);
      expect(top.keys, ['ftyp', 'moov', 'mdat']);
      expect(ascii.decode(data.sublist(8, 12)), 'M4A ');

      // Une seule piste, celle du son.
      final (moovAt, moovSize) = top['moov']!;
      final moov = Uint8List.sublistView(data, moovAt, moovAt + moovSize);
      expect(_count(moov, 'trak'), 1);
      expect(_count(moov, 'soun'), 1);
      expect(_count(moov, 'vide'), 0);

      // Les positions mènent exactement aux morceaux du son.
      final co64 = _find(moov, 'co64');
      expect(co64, greaterThan(0));
      final view = ByteData.sublistView(moov);
      expect(view.getUint32(co64 + 12), 2);
      final first = view.getUint64(co64 + 16);
      final second = view.getUint64(co64 + 24);
      expect(data.sublist(first, first + _audio1.length), _audio1);
      expect(data.sublist(second, second + _audio2.length), _audio2);
      // Rien que le son dans les données.
      final (mdatAt, _) = top['mdat']!;
      expect(data.length - mdatAt - 16, _audio1.length + _audio2.length);

      // La durée du film devient celle du son.
      final mvhd = _find(moov, 'mvhd');
      expect(view.getUint32(mvhd + 8 + 4 + 12), 4000);
    });

    test('un fichier déjà là n’est jamais écrasé', () async {
      final video = _mp4();
      final first = await extractAudio(video.path);
      final firstBytes = first.readAsBytesSync();
      final second = await extractAudio(video.path);
      expect(p.basename(second.path), 'film (son 2).m4a');
      expect(first.readAsBytesSync(), firstBytes);
      expect(
        _work.listSync().map((e) => p.basename(e.path)).toSet(),
        {'film.mp4', 'film (son).m4a', 'film (son 2).m4a'},
        reason: 'aucun « .part » ne reste',
      );
    });

    test('une vidéo sans son le dit, et ne laisse rien', () async {
      final video = _mp4(withAudio: false);
      await expectLater(
        extractAudio(video.path),
        throwsA(isA<AudioExtractionException>().having((e) => e.message, 'message', contains('pas de piste son'))),
      );
      expect(_work.listSync().map((e) => p.basename(e.path)), ['film.mp4']);
    });

    test('une vidéo dont la table manque (téléchargement inachevé) le dit', () async {
      final ftyp = _box('ftyp', [_ascii('isom'), _u32(0)]);
      final file = File(p.join(_work.path, 'coupé.mp4'))
        ..writeAsBytesSync([...ftyp, ..._u32(1000), ..._ascii('mdat'), ...List.filled(40, 0)]);
      await expectLater(
        extractAudio(file.path),
        throwsA(isA<AudioExtractionException>().having((e) => e.message, 'message', contains('pas complète'))),
      );
    });

    test('l’annulation arrête tout, sans fichier partiel', () async {
      final video = _mp4();
      await expectLater(
        extractAudio(video.path, cancelled: () => true),
        throwsA(isA<AudioExtractionException>().having((e) => e.message, 'message', 'Extraction annulée.')),
      );
      expect(_work.listSync().map((e) => p.basename(e.path)), ['film.mp4']);
    });

    test('un dossier qui refuse l’écriture : le repli suivant est pris', () async {
      final video = _mp4();
      final fallback = Directory(p.join(_work.path, 'Musique'));
      final audio = await extractAudio(
        video.path,
        folders: [p.join(video.path, 'pas-un-dossier'), fallback.path],
      );
      expect(p.dirname(audio.path), fallback.path);
      expect(p.basename(audio.path), 'film (son).m4a');
    });
  });

  group('Matroska, WebM', () {
    test('seuls les blocs du son restent, avec la piste son et un index neuf', () async {
      final video = _mkv();
      final before = video.readAsBytesSync();
      final audio = await extractAudio(video.path);

      expect(p.basename(audio.path), 'concert (son).mka');
      expect(video.readAsBytesSync(), before, reason: 'la vidéo d’origine est intacte');

      final data = audio.readAsBytesSync();
      expect(data.sublist(0, _ebmlHeader.length), _ebmlHeader);
      final segment = _readElement(data, _ebmlHeader.length);
      expect(segment.id, 0x18538067);
      expect(segment.body + segment.size, data.length, reason: 'la taille du segment est juste');

      final children = _children(data, segment.body, data.length);
      expect(children.map((e) => e.id).toList(), [
        0x114D9B74, // table des positions, neuve
        0x1549A966, // Info
        0x1654AE6B, // pistes
        0x1F43B675, // grappe 0 : son-1, son-2
        0x1F43B675, // grappe 2000 : son-3 (la 1000 n'avait que de l'image)
        0x1C53BB6B, // index neuf
      ]);

      // Une seule piste : le son.
      final tracks = _children(data, children[2].body, children[2].body + children[2].size);
      expect(tracks, hasLength(1));
      final fields = _children(data, tracks.single.body, tracks.single.body + tracks.single.size);
      expect(_uintAt(data, fields.firstWhere((f) => f.id == 0x83)), 2);

      // Les blocs gardés sont ceux du son, dans l'ordre.
      final text = latin1.decode(data);
      expect(text.contains('image-'), isFalse);
      expect(text.indexOf('son-1'), lessThan(text.indexOf('son-2')));
      expect(text.indexOf('son-2'), lessThan(text.indexOf('son-3')));

      // L'index mène à chaque grappe, et la table des positions à l'index.
      final cues = _children(data, children[5].body, children[5].body + children[5].size);
      expect(cues, hasLength(2));
      final positions = [
        for (final cue in cues)
          _uintAt(
            data,
            _children(
              data,
              _children(data, cue.body, cue.body + cue.size).firstWhere((e) => e.id == 0xB7).body,
              _children(data, cue.body, cue.body + cue.size).firstWhere((e) => e.id == 0xB7).body +
                  _children(data, cue.body, cue.body + cue.size).firstWhere((e) => e.id == 0xB7).size,
            ).firstWhere((e) => e.id == 0xF1),
          ),
      ];
      int start(_Read e) => e.body - _idBytes(e.id).length - 8;
      expect(positions, [start(children[3]) - segment.body, start(children[4]) - segment.body]);
    });

    test('des tailles inconnues (enregistrement en direct) se lisent aussi', () async {
      final video = _mkv(name: 'direct.mkv', openSizes: true);
      final audio = await extractAudio(video.path);
      final text = latin1.decode(audio.readAsBytesSync());
      expect(text.contains('son-1'), isTrue);
      expect(text.contains('son-3'), isTrue);
      expect(text.contains('image-'), isFalse);
    });
  });

  group('Formats', () {
    test('un format qu’on ne traite pas encore est nommé, sans fichier créé', () async {
      final avi = File(p.join(_work.path, 'vieux.avi'))
        ..writeAsBytesSync([..._ascii('RIFF'), ..._u32(100), ..._ascii('AVI '), ...List.filled(20, 0)]);
      await expectLater(
        extractAudio(avi.path),
        throwsA(isA<AudioExtractionException>().having((e) => e.message, 'message', contains('AVI'))),
      );
      expect(_work.listSync().map((e) => p.basename(e.path)), ['vieux.avi']);
    });

    test('le nom du son : à côté, « (son) », jamais par-dessus', () {
      final source = p.join(_work.path, 'Vacances 2025.mkv');
      expect(p.basename(audioDestinationFor(source, 'mka')), 'Vacances 2025 (son).mka');
      File(p.join(_work.path, 'Vacances 2025 (son).mka')).writeAsStringSync('déjà là');
      expect(p.basename(audioDestinationFor(source, 'mka')), 'Vacances 2025 (son 2).mka');
    });
  });
}
