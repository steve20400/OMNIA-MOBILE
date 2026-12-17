import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// Pourquoi le son n'a pas pu être extrait, dit pour l'utilisateur.
class AudioExtractionException implements Exception {
  const AudioExtractionException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Une structure qui contredit son format : fichier abîmé ou tronqué.
class _Malformed implements Exception {
  const _Malformed();
}

const AudioExtractionException _damaged = AudioExtractionException(
  'Cette vidéo semble abîmée : sa structure ne se lit pas jusqu’au bout.',
);
const AudioExtractionException _noAudio = AudioExtractionException(
  'Cette vidéo n’a pas de piste son.',
);
const AudioExtractionException _cancelledError = AudioExtractionException('Extraction annulée.');

/// Où écrire le son extrait de [source] : dans [folder] — par défaut celui
/// de la vidéo —, sous « nom (son).ext ».
///
/// Un fichier déjà là n'est jamais écrasé : « nom (son 2).ext », et ainsi de
/// suite. Un « .part » en cours d'écriture compte comme occupé.
String audioDestinationFor(String source, String extension, {String? folder}) {
  final dir = folder ?? p.dirname(source);
  final stem = p.basenameWithoutExtension(source);
  var candidate = p.join(dir, '$stem (son).$extension');
  for (var n = 2; _taken(candidate); n++) {
    candidate = p.join(dir, '$stem (son $n).$extension');
  }
  return candidate;
}

bool _taken(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound ||
    FileSystemEntity.typeSync('$path.part') != FileSystemEntityType.notFound;

/// Extrait la piste son de [source] dans un nouveau fichier, et le rend.
///
/// Le son est recopié tel quel, sans réencodage : il garde exactement sa
/// qualité, et l'extraction va à la vitesse du disque. Aucune bibliothèque
/// extérieure n'y prend part — ni FFmpeg ni libmpv —, ce qui la rend
/// possible partout, Windows compris.
///
/// La vidéo n'est ouverte qu'en lecture : elle reste intacte. Le nouveau
/// fichier s'écrit d'abord sous « .part » et ne prend son nom qu'une fois
/// complet ; un échec ou une annulation n'en laisse rien.
///
/// [folders] : où l'écrire, par ordre de préférence. Par défaut le dossier
/// de la vidéo seul ; une application peut ajouter des replis pour un
/// dossier qui refuse l'écriture (clé en lecture seule, copie interne).
///
/// Conteneurs pris en charge : MP4, M4V, MOV (son en .m4a, ou .mov pour un
/// son brut de QuickTime) et Matroska, WebM (son en .mka).
Future<File> extractAudio(
  String source, {
  List<String>? folders,
  void Function(double fraction)? onProgress,
  bool Function()? cancelled,
}) async {
  final file = File(source);
  if (!file.existsSync()) {
    throw const AudioExtractionException('La vidéo est introuvable.');
  }
  final RandomAccessFile input;
  try {
    input = await file.open();
  } on FileSystemException {
    throw const AudioExtractionException('La vidéo ne s’ouvre pas en lecture.');
  }
  final targets = folders ?? [p.dirname(source)];
  try {
    final length = await input.length();
    final head = await _readAt(input, 0, math.min(16, length));
    final reader = _Source(input, length, onProgress, cancelled);
    if (_isMatroska(head)) {
      return await _extractMatroska(reader, source, targets);
    }
    if (_isMp4(head)) {
      return await _extractMp4(reader, source, targets);
    }
    throw AudioExtractionException(
      'Le son ne s’extrait pas encore des vidéos ${_formatName(head, source)} : '
      'les vidéos MP4, MOV, MKV et WebM le permettent.',
    );
  } on _Malformed {
    throw _damaged;
  } on RangeError {
    // Une table qui promet plus qu'elle ne contient.
    throw _damaged;
  } on StateError {
    throw _damaged;
  } on FileSystemException catch (e) {
    throw AudioExtractionException('Lecture impossible : ${e.osError?.message ?? e.message}.');
  } finally {
    await input.close();
  }
}

bool _isMatroska(Uint8List head) =>
    head.length >= 4 && head[0] == 0x1A && head[1] == 0x45 && head[2] == 0xDF && head[3] == 0xA3;

bool _isMp4(Uint8List head) {
  if (head.length < 8) return false;
  final type = latin1.decode(head.sublist(4, 8));
  return const {'ftyp', 'moov', 'mdat', 'free', 'wide', 'skip', 'pnot'}.contains(type);
}

/// Nom lisible d'un format qu'on ne sait pas encore traiter.
String _formatName(Uint8List head, String source) {
  String text(int from, int to) =>
      head.length >= to ? latin1.decode(head.sublist(from, to), allowInvalid: true) : '';
  if (text(0, 4) == 'RIFF' && text(8, 12) == 'AVI ') return 'AVI';
  if (text(0, 3) == 'FLV') return 'FLV';
  if (head.length >= 4 && head[0] == 0x30 && head[1] == 0x26 && head[2] == 0xB2 && head[3] == 0x75) {
    return 'WMV';
  }
  if (head.isNotEmpty && head[0] == 0x47) return 'MPEG-TS';
  final extension = p.extension(source).replaceFirst('.', '').toUpperCase();
  return extension.isEmpty ? 'de ce format' : extension;
}

Future<Uint8List> _readAt(RandomAccessFile input, int at, int count) async {
  await input.setPosition(at);
  final bytes = await input.read(count);
  if (bytes.length != count) throw const _Malformed();
  return bytes;
}

/// La vidéo lue, avec l'avancement et l'annulation.
class _Source {
  _Source(this.input, this.length, this.onProgress, this.cancelled);

  final RandomAccessFile input;
  final int length;
  final void Function(double fraction)? onProgress;
  final bool Function()? cancelled;

  Future<Uint8List> read(int at, int count) {
    if (at < 0 || count < 0 || at + count > length) throw const _Malformed();
    return _readAt(input, at, count);
  }

  /// Signale où en est l'extraction, et s'arrête si on l'a demandé.
  void step(double fraction) {
    if (cancelled?.call() ?? false) throw _cancelledError;
    onProgress?.call(fraction.clamp(0, 1).toDouble());
  }
}

/// Le fichier en cours d'écriture, sous « .part » jusqu'au bout.
class _Output {
  _Output._(this.source, this.target, this.part, this.file);

  final String source;
  final String target;
  final File part;
  final RandomAccessFile file;
  int position = 0;

  /// Ouvre la sortie dans le premier dossier de [folders] qui l'accepte.
  static Future<_Output> open(String source, String extension, List<String> folders) async {
    for (final folder in folders) {
      final target = audioDestinationFor(source, extension, folder: folder);
      final part = File('$target.part');
      try {
        await Directory(folder).create(recursive: true);
        final file = await part.open(mode: FileMode.write);
        return _Output._(source, target, part, file);
      } on FileSystemException {
        continue;
      }
    }
    throw const AudioExtractionException(
      'Impossible d’écrire le son à côté de la vidéo : le dossier refuse l’écriture.',
    );
  }

  Future<void> write(List<int> bytes) async {
    await file.writeFrom(bytes);
    position += bytes.length;
  }

  Future<void> writeAt(int at, List<int> bytes) async {
    await file.setPosition(at);
    await file.writeFrom(bytes);
    await file.setPosition(position);
  }

  /// Ferme, puis donne au fichier son vrai nom.
  Future<File> finish() async {
    await file.flush();
    await file.close();
    // Un fichier du même nom a pu apparaître pendant l'extraction.
    final destination = FileSystemEntity.typeSync(target) == FileSystemEntityType.notFound
        ? target
        : audioDestinationFor(
            source,
            p.extension(target).replaceFirst('.', ''),
            folder: p.dirname(target),
          );
    return part.rename(destination);
  }

  Future<void> discard() async {
    try {
      await file.close();
    } on Object {
      // Déjà fermé.
    }
    try {
      if (part.existsSync()) await part.delete();
    } on Object {
      // Le « .part » dit de lui-même qu'il est partiel.
    }
  }
}

/// Exécute [body] sur une sortie ouverte, et n'en laisse rien s'il échoue.
Future<File> _writing(_Output output, Future<void> Function(_Output output) body) async {
  try {
    await body(output);
    return await output.finish();
  } on Object {
    await output.discard();
    rethrow;
  }
}

// --- MP4, M4V, MOV --------------------------------------------------------

/// Une boîte ISO BMFF : type, début, longueur de l'en-tête, taille totale.
class _Box {
  const _Box(this.type, this.start, this.header, this.size);

  final String type;
  final int start;
  final int header;
  final int size;

  int get body => start + header;
  int get end => start + size;
}

/// Les boîtes rangées dans [data] entre [from] et [to].
List<_Box> _boxes(Uint8List data, int from, int to) {
  final view = ByteData.sublistView(data);
  final boxes = <_Box>[];
  var at = from;
  while (at + 8 <= to) {
    var size = view.getUint32(at);
    final type = latin1.decode(data.sublist(at + 4, at + 8));
    var header = 8;
    if (size == 1) {
      if (at + 16 > to) throw const _Malformed();
      size = view.getUint64(at + 8);
      header = 16;
    } else if (size == 0) {
      size = to - at;
    }
    if (size < header || at + size > to) throw const _Malformed();
    boxes.add(_Box(type, at, header, size));
    at += size;
  }
  return boxes;
}

_Box? _child(Uint8List data, _Box parent, String type) {
  for (final box in _boxes(data, parent.body, parent.end)) {
    if (box.type == type) return box;
  }
  return null;
}

_Box _required(Uint8List data, _Box parent, String type) =>
    _child(data, parent, type) ?? (throw const _Malformed());

/// Une boîte neuve : en-tête, puis ses morceaux bout à bout.
Uint8List _box(String type, List<Uint8List> parts) {
  final size = 8 + parts.fold<int>(0, (sum, part) => sum + part.length);
  final out = BytesBuilder(copy: false);
  final header = ByteData(8)..setUint32(0, size);
  final bytes = header.buffer.asUint8List();
  bytes.setRange(4, 8, latin1.encode(type));
  out.add(bytes);
  for (final part in parts) {
    out.add(part);
  }
  return out.takeBytes();
}

Uint8List _slice(Uint8List data, _Box box) => Uint8List.sublistView(data, box.start, box.end);

/// Formats de son brut propres à QuickTime : ils restent dans un .mov.
const Set<String> _quickTimeRaw = {
  'lpcm', 'twos', 'sowt', 'in24', 'in32', 'fl32', 'fl64', 'raw ', 'NONE', 'ima4', 'ulaw', 'alaw',
};

Future<File> _extractMp4(_Source source, String path, List<String> folders) async {
  // 1. Les boîtes du premier niveau : la table du contenu (moov) se lit en
  // entier, les données (mdat) restent sur le disque.
  Uint8List? moov;
  Uint8List? ftyp;
  var fragmented = false;
  var at = 0;
  while (at + 8 <= source.length) {
    final head = await source.read(at, math.min(16, source.length - at));
    final view = ByteData.sublistView(head);
    var size = view.getUint32(0);
    final type = latin1.decode(head.sublist(4, 8));
    var header = 8;
    if (size == 1) {
      if (head.length < 16) throw const _Malformed();
      size = view.getUint64(8);
      header = 16;
    } else if (size == 0) {
      size = source.length - at;
    }
    if (size < header) throw const _Malformed();
    if (at + size > source.length) {
      // Fin coupée — téléchargement en cours : ce qui précède reste utile.
      if (type == 'mdat') break;
      throw const _Malformed();
    }
    switch (type) {
      case 'moov':
        if (size > 512 * 1024 * 1024) throw const _Malformed();
        moov = await source.read(at, size);
      case 'ftyp':
        if (size <= 4096) ftyp = await source.read(at, size);
      case 'moof':
        fragmented = true;
    }
    at += size;
  }
  if (moov == null) {
    throw const AudioExtractionException(
      'Cette vidéo n’est pas complète : la table qui décrit son contenu manque '
      '(téléchargement inachevé ?).',
    );
  }
  final table = moov;

  final moovBox = _boxes(table, 0, table.length).single;
  final children = _boxes(table, moovBox.body, moovBox.end);
  if (fragmented || children.any((b) => b.type == 'mvex')) {
    throw const AudioExtractionException(
      'Le son ne s’extrait pas encore des MP4 fragmentés (diffusion en continu).',
    );
  }

  // 2. La piste son : la première active, sinon la première tout court.
  _Box? audio;
  for (final trak in children.where((b) => b.type == 'trak')) {
    final media = _child(table, trak, 'mdia');
    final hdlr = media == null ? null : _child(table, media, 'hdlr');
    if (hdlr == null || hdlr.body + 12 > hdlr.end) continue;
    final handler = latin1.decode(table.sublist(hdlr.body + 8, hdlr.body + 12));
    if (handler != 'soun') continue;
    final tkhd = _child(table, trak, 'tkhd');
    final enabled = tkhd != null && (table[tkhd.body + 3] & 1) == 1;
    if (audio == null || enabled) {
      audio = trak;
      if (enabled) break;
    }
  }
  if (audio == null) throw _noAudio;
  final track = audio;

  final mdia = _required(table, track, 'mdia');
  final minf = _required(table, mdia, 'minf');
  final stbl = _required(table, minf, 'stbl');
  final stsd = _required(table, stbl, 'stsd');
  final sizes = _sampleSizes(table, _child(table, stbl, 'stsz') ?? _required(table, stbl, 'stz2'));
  final offsetsBox = _child(table, stbl, 'stco') ?? _required(table, stbl, 'co64');
  final offsets = _chunkOffsets(table, offsetsBox);
  final chunkSizes = _chunkSizes(table, _required(table, stbl, 'stsc'), sizes, offsets.length);

  for (var i = 0; i < offsets.length; i++) {
    if (offsets[i] + chunkSizes[i] > source.length) {
      throw const AudioExtractionException(
        'Cette vidéo n’est pas complète : une partie de son son manque '
        '(téléchargement inachevé ?).',
      );
    }
  }

  // 3. Le nom et l'en-tête du nouveau fichier.
  final format = stsd.body + 16 <= stsd.end ? latin1.decode(table.sublist(stsd.body + 12, stsd.body + 16)) : '';
  final brand = ftyp != null && ftyp.length >= 12 ? latin1.decode(ftyp.sublist(8, 12)) : '';
  final quickTime = brand == 'qt  ' && _quickTimeRaw.contains(format);
  final newFtyp = quickTime
      ? ftyp!
      : _box('ftyp', [
          latin1.encode('M4A '),
          Uint8List(4),
          latin1.encode('M4A '),
          latin1.encode('mp42'),
          latin1.encode('isom'),
        ]);

  // 4. La table du nouveau fichier : la seule piste son, dont les morceaux
  // sont rangés bout à bout dans les données. Les positions dépendent de la
  // taille de la table : construite une fois à blanc pour la mesurer.
  final total = chunkSizes.fold<int>(0, (sum, size) => sum + size);
  final blank = _rebuildMoov(table, moovBox, track, List<int>.filled(offsets.length, 0));
  final base = newFtyp.length + blank.length + 16;
  final newOffsets = <int>[];
  var cursor = base;
  for (final size in chunkSizes) {
    newOffsets.add(cursor);
    cursor += size;
  }
  final newMoov = _rebuildMoov(table, moovBox, track, newOffsets);
  if (newMoov.length != blank.length) throw const _Malformed();

  final output = await _Output.open(path, quickTime ? 'mov' : 'm4a', folders);
  return _writing(output, (out) async {
    await out.write(newFtyp);
    await out.write(newMoov);
    final mdatHeader = ByteData(16)
      ..setUint32(0, 1)
      ..setUint64(8, 16 + total);
    final mdatBytes = mdatHeader.buffer.asUint8List()..setRange(4, 8, latin1.encode('mdat'));
    await out.write(mdatBytes);

    // 5. Les données du son, morceau par morceau. Les morceaux qui se
    // suivent dans la vidéo sont lus d'un seul tenant.
    var copied = 0;
    var i = 0;
    while (i < offsets.length) {
      final start = offsets[i];
      var length = chunkSizes[i];
      var j = i + 1;
      while (j < offsets.length && offsets[j] == start + length && length < 4 * 1024 * 1024) {
        length += chunkSizes[j];
        j++;
      }
      if (length > 0) await out.write(await source.read(start, length));
      copied += length;
      i = j;
      source.step(total == 0 ? 1 : copied / total);
    }
  });
}

/// Taille de chaque échantillon du son.
List<int> _sampleSizes(Uint8List data, _Box box) {
  final view = ByteData.sublistView(data);
  final b = box.body;
  if (b + 12 > box.end) throw const _Malformed();
  if (box.type == 'stsz') {
    final constant = view.getUint32(b + 4);
    final count = view.getUint32(b + 8);
    if (constant != 0) return List<int>.filled(count, constant);
    if (b + 12 + 4 * count > box.end) throw const _Malformed();
    return Uint32List.fromList([for (var i = 0; i < count; i++) view.getUint32(b + 12 + 4 * i)]);
  }
  // stz2 : tailles tassées sur 4, 8 ou 16 bits.
  final field = data[b + 7];
  final count = view.getUint32(b + 8);
  final sizes = Uint32List(count);
  final first = b + 12;
  switch (field) {
    case 4:
      if (first + (count + 1) ~/ 2 > box.end) throw const _Malformed();
      for (var i = 0; i < count; i++) {
        final byte = data[first + i ~/ 2];
        sizes[i] = i.isEven ? byte >> 4 : byte & 0x0F;
      }
    case 8:
      if (first + count > box.end) throw const _Malformed();
      for (var i = 0; i < count; i++) {
        sizes[i] = data[first + i];
      }
    case 16:
      if (first + 2 * count > box.end) throw const _Malformed();
      for (var i = 0; i < count; i++) {
        sizes[i] = view.getUint16(first + 2 * i);
      }
    default:
      throw const _Malformed();
  }
  return sizes;
}

/// Position de chaque morceau du son dans la vidéo.
List<int> _chunkOffsets(Uint8List data, _Box box) {
  final view = ByteData.sublistView(data);
  final b = box.body;
  if (b + 8 > box.end) throw const _Malformed();
  final count = view.getUint32(b + 4);
  final wide = box.type == 'co64';
  if (b + 8 + count * (wide ? 8 : 4) > box.end) throw const _Malformed();
  return [
    for (var i = 0; i < count; i++)
      wide ? view.getUint64(b + 8 + 8 * i) : view.getUint32(b + 8 + 4 * i),
  ];
}

/// Taille de chaque morceau : la somme de ses échantillons (table stsc).
List<int> _chunkSizes(Uint8List data, _Box stsc, List<int> sizes, int chunkCount) {
  final view = ByteData.sublistView(data);
  final b = stsc.body;
  if (b + 8 > stsc.end) throw const _Malformed();
  final entries = view.getUint32(b + 4);
  if (b + 8 + 12 * entries > stsc.end) throw const _Malformed();
  final chunkSizes = List<int>.filled(chunkCount, 0);
  var sample = 0;
  for (var e = 0; e < entries; e++) {
    final first = view.getUint32(b + 8 + 12 * e);
    final perChunk = view.getUint32(b + 8 + 12 * e + 4);
    final next = e + 1 < entries ? view.getUint32(b + 8 + 12 * (e + 1)) : chunkCount + 1;
    if (first < 1 || next < first) throw const _Malformed();
    for (var chunk = first; chunk < next && chunk <= chunkCount; chunk++) {
      var size = 0;
      for (var k = 0; k < perChunk; k++) {
        if (sample >= sizes.length) throw const _Malformed();
        size += sizes[sample++];
      }
      chunkSizes[chunk - 1] = size;
    }
  }
  return chunkSizes;
}

/// La table neuve : l'en-tête du film, la piste son, et ce qui ne dépend
/// d'aucune autre piste (métadonnées). Les autres pistes, et la description
/// qui les cite (iods), sont retirées.
Uint8List _rebuildMoov(Uint8List data, _Box moov, _Box audio, List<int> offsets) {
  final tkhd = _child(data, audio, 'tkhd');
  final audioDuration = tkhd == null ? 0 : _tkhdDuration(data, tkhd);
  final parts = <Uint8List>[];
  for (final box in _boxes(data, moov.body, moov.end)) {
    switch (box.type) {
      case 'mvhd':
        parts.add(_mvhdWithDuration(data, box, audioDuration));
      case 'trak':
        if (box.start == audio.start) parts.add(_rebuildTrak(data, box, offsets));
      case 'iods':
        break;
      default:
        parts.add(_slice(data, box));
    }
  }
  return _box('moov', parts);
}

Uint8List _rebuildTrak(Uint8List data, _Box trak, List<int> offsets) {
  final parts = <Uint8List>[];
  for (final box in _boxes(data, trak.body, trak.end)) {
    switch (box.type) {
      // Les renvois vers d'autres pistes (chapitres…) ne mèneraient nulle part.
      case 'tref':
        break;
      case 'mdia':
        parts.add(_rebuild(data, box, 'minf', (minf) => _rebuild(data, minf, 'stbl', (stbl) => _rebuildStbl(data, stbl, offsets))));
      default:
        parts.add(_slice(data, box));
    }
  }
  return _box('trak', parts);
}

/// [parent] recopié, son enfant [type] remplacé par [replace].
Uint8List _rebuild(Uint8List data, _Box parent, String type, Uint8List Function(_Box child) replace) {
  return _box(parent.type, [
    for (final box in _boxes(data, parent.body, parent.end))
      box.type == type ? replace(box) : _slice(data, box),
  ]);
}

Uint8List _rebuildStbl(Uint8List data, _Box stbl, List<int> offsets) {
  return _box('stbl', [
    for (final box in _boxes(data, stbl.body, stbl.end))
      if (box.type == 'stco' || box.type == 'co64') _co64(offsets) else _slice(data, box),
  ]);
}

/// Positions sur 64 bits : la taille de la table ne dépend pas d'elles.
Uint8List _co64(List<int> offsets) {
  final size = 16 + 8 * offsets.length;
  final view = ByteData(size)
    ..setUint32(0, size)
    ..setUint32(8, 0)
    ..setUint32(12, offsets.length);
  for (var i = 0; i < offsets.length; i++) {
    view.setUint64(16 + 8 * i, offsets[i]);
  }
  final bytes = view.buffer.asUint8List();
  bytes.setRange(4, 8, latin1.encode('co64'));
  return bytes;
}

int _tkhdDuration(Uint8List data, _Box tkhd) {
  final view = ByteData.sublistView(data);
  final version = data[tkhd.body];
  final at = tkhd.body + (version == 1 ? 28 : 20);
  if (at + (version == 1 ? 8 : 4) > tkhd.end) return 0;
  return version == 1 ? view.getUint64(at) : view.getUint32(at);
}

/// L'en-tête du film, à la durée du son : la vidéo pouvait durer plus.
Uint8List _mvhdWithDuration(Uint8List data, _Box mvhd, int duration) {
  final copy = Uint8List.fromList(_slice(data, mvhd));
  if (duration <= 0) return copy;
  final view = ByteData.sublistView(copy);
  final version = copy[mvhd.header];
  final at = mvhd.header + (version == 1 ? 24 : 16);
  if (version == 1) {
    if (at + 8 <= copy.length) view.setUint64(at, duration);
  } else {
    if (at + 4 <= copy.length && duration <= 0xFFFFFFFF) view.setUint32(at, duration);
  }
  return copy;
}

// --- Matroska, WebM -------------------------------------------------------

const int _idEbml = 0x1A45DFA3;
const int _idSegment = 0x18538067;
const int _idSeekHead = 0x114D9B74;
const int _idInfo = 0x1549A966;
const int _idTracks = 0x1654AE6B;
const int _idCluster = 0x1F43B675;
const int _idCues = 0x1C53BB6B;
const int _idChapters = 0x1043A770;
const int _idTags = 0x1254C367;
const int _idAttachments = 0x1941A469;
const int _idTrackEntry = 0xAE;
const int _idTrackNumber = 0xD7;
const int _idTrackType = 0x83;
const int _idFlagDefault = 0x88;
const int _idTimestamp = 0xE7;
const int _idSimpleBlock = 0xA3;
const int _idBlockGroup = 0xA0;
const int _idBlock = 0xA1;
const int _idSeek = 0x4DBB;
const int _idSeekId = 0x53AB;
const int _idSeekPosition = 0x53AC;
const int _idCuePoint = 0xBB;
const int _idCueTime = 0xB3;
const int _idCueTrackPositions = 0xB7;
const int _idCueTrack = 0xF7;
const int _idCueClusterPosition = 0xF1;

/// Éléments du premier niveau d'un segment : ils terminent une grappe
/// (« Cluster ») de taille inconnue.
const Set<int> _segmentLevel = {
  _idSeekHead, _idInfo, _idTracks, _idCluster, _idCues, _idChapters, _idTags, _idAttachments,
  _idEbml, _idSegment,
};

/// L'en-tête d'un élément EBML : son identifiant, la taille de son contenu
/// (`null` si inconnue), et la longueur de l'en-tête lui-même.
class _Element {
  const _Element(this.id, this.size, this.header);

  final int id;
  final int? size;
  final int header;
}

int _vintLength(int first) {
  var mask = 0x80;
  var length = 1;
  while (length <= 8 && (first & mask) == 0) {
    mask >>= 1;
    length++;
  }
  return length;
}

/// L'en-tête lu dans [data] à [at], ou `null` s'il n'y tient pas en entier.
_Element? _element(Uint8List data, int at) {
  if (at >= data.length) return null;
  final idLength = _vintLength(data[at]);
  if (idLength > 4) throw const _Malformed();
  if (at + idLength >= data.length) return null;
  var id = 0;
  for (var i = 0; i < idLength; i++) {
    id = (id << 8) | data[at + i];
  }
  final s = at + idLength;
  final sizeLength = _vintLength(data[s]);
  if (sizeLength > 8) throw const _Malformed();
  if (s + sizeLength > data.length) return null;
  final mask = 0xFF >> sizeLength;
  var value = data[s] & mask;
  var unknown = value == mask;
  for (var i = 1; i < sizeLength; i++) {
    value = (value << 8) | data[s + i];
    if (data[s + i] != 0xFF) unknown = false;
  }
  return _Element(id, unknown ? null : value, idLength + sizeLength);
}

int _uint(Uint8List data, int at, int size) {
  if (size > 8 || at + size > data.length) throw const _Malformed();
  var value = 0;
  for (var i = 0; i < size; i++) {
    value = (value << 8) | data[at + i];
  }
  return value;
}

/// Numéro de piste en tête d'un bloc (SimpleBlock ou Block).
int _blockTrack(Uint8List data, int at) {
  if (at >= data.length) throw const _Malformed();
  final length = _vintLength(data[at]);
  if (length > 8 || at + length > data.length) throw const _Malformed();
  var value = data[at] & (0xFF >> length);
  for (var i = 1; i < length; i++) {
    value = (value << 8) | data[at + i];
  }
  return value;
}

Uint8List _idBytes(int id) {
  final bytes = <int>[];
  var value = id;
  while (value > 0) {
    bytes.insert(0, value & 0xFF);
    value >>= 8;
  }
  return Uint8List.fromList(bytes);
}

/// Taille sur huit octets : fixe, elle se réécrit en place une fois connue.
Uint8List _size8(int size) {
  final bytes = Uint8List(8);
  bytes[0] = 0x01;
  var value = size;
  for (var i = 7; i >= 1; i--) {
    bytes[i] = value & 0xFF;
    value >>= 8;
  }
  return bytes;
}

Uint8List _ebml(int id, List<Uint8List> body) {
  final size = body.fold<int>(0, (sum, part) => sum + part.length);
  final out = BytesBuilder(copy: false)
    ..add(_idBytes(id))
    ..add(_size8(size));
  for (final part in body) {
    out.add(part);
  }
  return out.takeBytes();
}

/// Entier non signé, sur [width] octets — ou le moins possible.
Uint8List _ebmlUint(int id, int value, {int? width}) {
  var bytes = <int>[];
  var v = value;
  do {
    bytes.insert(0, v & 0xFF);
    v >>= 8;
  } while (v > 0);
  if (width != null) {
    bytes = [...List<int>.filled(math.max(0, width - bytes.length), 0), ...bytes];
  }
  return _ebml(id, [Uint8List.fromList(bytes)]);
}

/// Table des positions : Info, pistes, index. Les positions tiennent sur
/// huit octets fixes : la table se réécrit en place à la fin.
Uint8List _seekHead(int info, int tracks, int cues) {
  Uint8List seek(int id, int position) => _ebml(_idSeek, [
        _ebml(_idSeekId, [_idBytes(id)]),
        _ebmlUint(_idSeekPosition, position, width: 8),
      ]);
  return _ebml(_idSeekHead, [seek(_idInfo, info), seek(_idTracks, tracks), seek(_idCues, cues)]);
}

/// Une piste lue dans « Tracks ».
class _Track {
  const _Track(this.number, this.type, this.isDefault, this.bytes);

  final int number;
  final int type;
  final bool isDefault;
  final Uint8List bytes;
}

List<_Track> _tracks(Uint8List data) {
  final tracks = <_Track>[];
  var at = 0;
  while (at < data.length) {
    final element = _element(data, at);
    final size = element?.size;
    if (element == null || size == null) throw const _Malformed();
    final end = at + element.header + size;
    if (end > data.length) throw const _Malformed();
    if (element.id == _idTrackEntry) {
      var number = 0;
      var type = 0;
      var isDefault = true;
      var inner = at + element.header;
      while (inner < end) {
        final field = _element(data, inner);
        final fieldSize = field?.size;
        if (field == null || fieldSize == null) throw const _Malformed();
        final valueAt = inner + field.header;
        switch (field.id) {
          case _idTrackNumber:
            number = _uint(data, valueAt, fieldSize);
          case _idTrackType:
            type = _uint(data, valueAt, fieldSize);
          case _idFlagDefault:
            isDefault = _uint(data, valueAt, fieldSize) != 0;
        }
        inner = valueAt + fieldSize;
      }
      tracks.add(_Track(number, type, isDefault, Uint8List.sublistView(data, at, end)));
    }
    at = end;
  }
  return tracks;
}

Future<File> _extractMatroska(_Source source, String path, List<String> folders) async {
  // L'en-tête EBML, recopié tel quel.
  final head = await source.read(0, math.min(64, source.length));
  final ebml = _element(head, 0);
  final ebmlSize = ebml?.size;
  if (ebml == null || ebml.id != _idEbml || ebmlSize == null) throw const _Malformed();
  final ebmlBytes = await source.read(0, ebml.header + ebmlSize);

  var at = ebml.header + ebmlSize;
  final segmentHead = await source.read(at, math.min(12, source.length - at));
  final segment = _element(segmentHead, 0);
  if (segment == null || segment.id != _idSegment) throw const _Malformed();
  final segmentStart = at + segment.header;
  final segmentSize = segment.size;
  final segmentEnd =
      segmentSize == null ? source.length : math.min(segmentStart + segmentSize, source.length);

  // La sortie s'ouvre d'abord : sans piste son, elle est effacée aussitôt.
  final output = await _Output.open(path, 'mka', folders);
  return _writing(output, (out) async {
    await out.write(ebmlBytes);
    await out.write(_idBytes(_idSegment));
    final segmentSizeAt = out.position;
    await out.write(_size8(0));
    final dataStart = out.position;
    final seekHeadAt = out.position;
    await out.write(_seekHead(0, 0, 0));

    var infoPosition = 0;
    var tracksPosition = 0;
    int? audioTrack;
    final cues = <(int, int)>[];

    at = segmentStart;
    while (at < segmentEnd) {
      final headBytes = await source.read(at, math.min(12, segmentEnd - at));
      final element = _element(headBytes, 0);
      if (element == null) break; // fin coupée
      final bodyStart = at + element.header;
      final size = element.size;

      if (element.id == _idCluster) {
        final track = audioTrack;
        if (track == null) {
          // Des données avant la liste des pistes : rien ne dit lesquelles
          // sont du son.
          throw const _Malformed();
        }
        final (clusterEnd, timestamp, blocks) = size == null
            ? await _openCluster(source, bodyStart, segmentEnd, track)
            : await _knownCluster(source, bodyStart, math.min(bodyStart + size, segmentEnd), track);
        if (blocks.isNotEmpty) {
          cues.add((timestamp, out.position - dataStart));
          await out.write(_ebml(_idCluster, [_ebmlUint(_idTimestamp, timestamp), ...blocks]));
        }
        at = clusterEnd;
        source.step(at / source.length);
        continue;
      }

      // Seule une grappe peut avoir une taille inconnue.
      if (size == null) throw const _Malformed();
      final end = bodyStart + size;
      if (end > segmentEnd) break; // fin coupée
      switch (element.id) {
        case _idInfo || _idChapters || _idTags:
          if (size > 64 * 1024 * 1024) throw const _Malformed();
          if (element.id == _idInfo) infoPosition = out.position - dataStart;
          await out.write(await source.read(at, element.header + size));
        case _idTracks:
          if (size > 64 * 1024 * 1024) throw const _Malformed();
          final tracks = _tracks(await source.read(bodyStart, size));
          final audios = tracks.where((t) => t.type == 2).toList();
          if (audios.isEmpty) throw _noAudio;
          final chosen = audios.firstWhere((t) => t.isDefault, orElse: () => audios.first);
          audioTrack = chosen.number;
          tracksPosition = out.position - dataStart;
          await out.write(_ebml(_idTracks, [chosen.bytes]));
        default:
          // Index, table des positions, pièces jointes, bourrage : refaits
          // ou inutiles pour un son seul.
          break;
      }
      at = end;
      source.step(at / source.length);
    }

    if (audioTrack == null) throw _noAudio;
    if (cues.isEmpty) {
      throw const AudioExtractionException('Cette vidéo ne contient aucun son à extraire.');
    }

    // L'index : une entrée par grappe, pour qu'on puisse avancer dans le son.
    final cuesPosition = out.position - dataStart;
    await out.write(_ebml(_idCues, [
      for (final (time, position) in cues)
        _ebml(_idCuePoint, [
          _ebmlUint(_idCueTime, time),
          _ebml(_idCueTrackPositions, [
            _ebmlUint(_idCueTrack, audioTrack),
            _ebmlUint(_idCueClusterPosition, position),
          ]),
        ]),
    ]));

    await out.writeAt(seekHeadAt, _seekHead(infoPosition, tracksPosition, cuesPosition));
    await out.writeAt(segmentSizeAt, _size8(out.position - dataStart));
  });
}

/// Une grappe de taille connue, lue d'un bloc : sa fin, son horodatage, et
/// les blocs du son.
Future<(int, int, List<Uint8List>)> _knownCluster(_Source source, int start, int end, int track) async {
  if (end - start > 512 * 1024 * 1024) throw const _Malformed();
  final data = await source.read(start, end - start);
  var timestamp = 0;
  final blocks = <Uint8List>[];
  var at = 0;
  while (at < data.length) {
    final element = _element(data, at);
    final size = element?.size;
    if (element == null || size == null) break;
    final elementEnd = at + element.header + size;
    if (elementEnd > data.length) break; // fin coupée : ce qui précède compte
    final bodyStart = at + element.header;
    switch (element.id) {
      case _idTimestamp:
        timestamp = _uint(data, bodyStart, size);
      case _idSimpleBlock:
        if (_blockTrack(data, bodyStart) == track) blocks.add(Uint8List.sublistView(data, at, elementEnd));
      case _idBlockGroup:
        if (_groupTrack(data, bodyStart, elementEnd) == track) {
          blocks.add(Uint8List.sublistView(data, at, elementEnd));
        }
    }
    at = elementEnd;
  }
  return (end, timestamp, blocks);
}

/// Une grappe de taille inconnue (enregistrement en direct) : lue élément
/// par élément, jusqu'au début de la suivante.
Future<(int, int, List<Uint8List>)> _openCluster(_Source source, int start, int limit, int track) async {
  var timestamp = 0;
  final blocks = <Uint8List>[];
  var at = start;
  while (at < limit) {
    final head = await source.read(at, math.min(12, limit - at));
    final element = _element(head, 0);
    final size = element?.size;
    if (element == null || _segmentLevel.contains(element.id)) break;
    if (size == null) throw const _Malformed();
    final end = at + element.header + size;
    if (end > limit) {
      at = limit;
      break;
    }
    if (element.id == _idTimestamp || element.id == _idSimpleBlock || element.id == _idBlockGroup) {
      final data = await source.read(at, element.header + size);
      final bodyStart = element.header;
      switch (element.id) {
        case _idTimestamp:
          timestamp = _uint(data, bodyStart, size);
        case _idSimpleBlock:
          if (_blockTrack(data, bodyStart) == track) blocks.add(data);
        case _idBlockGroup:
          if (_groupTrack(data, bodyStart, data.length) == track) blocks.add(data);
      }
    }
    at = end;
  }
  return (at, timestamp, blocks);
}

/// Piste du « Block » d'un « BlockGroup », ou -1 s'il n'en a pas.
int _groupTrack(Uint8List data, int start, int end) {
  var at = start;
  while (at < end) {
    final element = _element(data, at);
    final size = element?.size;
    if (element == null || size == null) return -1;
    if (element.id == _idBlock) return _blockTrack(data, at + element.header);
    at += element.header + size;
  }
  return -1;
}
