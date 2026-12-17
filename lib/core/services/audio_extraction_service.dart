import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'audio_extractor.dart';

/// Où en est l'extraction du son d'une vidéo.
class AudioExtractionStatus {
  const AudioExtractionStatus({
    required this.source,
    this.progress = 0,
    this.output,
    this.error,
  });

  /// La vidéo dont le son est extrait — elle n'est jamais modifiée.
  final String source;

  /// Avancement, de 0 à 1.
  final double progress;

  /// Le fichier créé, une fois l'extraction réussie.
  final String? output;

  /// Pourquoi l'extraction a échoué, dit pour l'utilisateur.
  final String? error;

  bool get running => output == null && error == null;
}

/// Fonction qui extrait : [extractAudio], remplaçable dans les tests.
typedef AudioExtractor = Future<File> Function(
  String source, {
  List<String>? folders,
  void Function(double fraction)? onProgress,
  bool Function()? cancelled,
});

/// Extrait le son des vidéos, une à la fois, et dit où il en est.
///
/// Piloté par les commandes [ExtractAudio], [CancelAudioExtraction] et
/// [DismissAudioExtraction] : l'interface ne l'appelle jamais directement.
class AudioExtractionService {
  AudioExtractionService({
    this.fallbackFolders = const [],
    this.isHiddenFolder,
    this.onCreated,
    AudioExtractor? extractor,
  }) : _extract = extractor ?? extractAudio;

  /// Dossiers où écrire quand celui de la vidéo refuse l'écriture.
  final List<String> fallbackFolders;

  /// Vrai pour un dossier que l'utilisateur ne voit pas : sous Android, la
  /// copie interne d'un fichier reçu par « Ouvrir avec ». Le son va alors
  /// directement dans le premier repli.
  final bool Function(String folder)? isHiddenFolder;

  /// Prévenu du fichier créé : sous Android, pour l'annoncer au système.
  final Future<void> Function(String path)? onCreated;

  final AudioExtractor _extract;
  final StreamController<AudioExtractionStatus?> _changes =
      StreamController<AudioExtractionStatus?>.broadcast();

  AudioExtractionStatus? _current;
  bool _cancelRequested = false;

  /// L'extraction en cours ou la dernière terminée, `null` sinon.
  AudioExtractionStatus? get current => _current;

  Stream<AudioExtractionStatus?> get changes => _changes.stream;

  void _set(AudioExtractionStatus? status) {
    _current = status;
    if (!_changes.isClosed) _changes.add(status);
  }

  /// Extrait le son de [source]. Sans effet si une extraction est déjà en
  /// cours : une seule à la fois, le disque n'en irait pas plus vite.
  Future<void> start(String source) async {
    if (_current?.running ?? false) return;
    _cancelRequested = false;
    _set(AudioExtractionStatus(source: source));
    var lastShown = DateTime.fromMillisecondsSinceEpoch(0);
    var progress = 0.0;
    try {
      final file = await _extract(
        source,
        folders: [
          if (!(isHiddenFolder?.call(p.dirname(source)) ?? false)) p.dirname(source),
          ...fallbackFolders,
        ],
        onProgress: (fraction) {
          progress = fraction;
          // Dix fois par seconde suffisent à une barre d'avancement.
          final now = DateTime.now();
          if (now.difference(lastShown).inMilliseconds < 100) return;
          lastShown = now;
          _set(AudioExtractionStatus(source: source, progress: fraction));
        },
        cancelled: () => _cancelRequested,
      );
      final created = onCreated;
      if (created != null) {
        try {
          await created(file.path);
        } on Object {
          // Le fichier est bien là ; le système le verra plus tard.
        }
      }
      _set(AudioExtractionStatus(source: source, progress: 1, output: file.path));
    } on AudioExtractionException catch (e) {
      _set(AudioExtractionStatus(source: source, progress: progress, error: e.message));
    } on Object {
      _set(AudioExtractionStatus(
        source: source,
        progress: progress,
        error: 'L’extraction a échoué de façon inattendue.',
      ));
    }
  }

  /// Arrête l'extraction en cours : rien n'en reste sur le disque.
  void cancel() {
    if (_current?.running ?? false) _cancelRequested = true;
  }

  /// Retire le résultat affiché. Une extraction en cours continue.
  void dismiss() {
    if (_current?.running ?? false) return;
    _set(null);
  }

  void dispose() => _changes.close();
}
