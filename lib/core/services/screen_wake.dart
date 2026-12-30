// La veille de l'écran et de la machine. Fichier identique dans les dépôts
// bureau et mobile.
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/media_type.dart';
import '../models/playback_state.dart';

/// Ce qu'OMNIA demande au système pendant qu'il lit.
enum WakeNeed {
  /// Rien : l'écran s'éteint et la machine se met en veille comme d'habitude.
  none,

  /// La machine reste éveillée, l'écran peut s'éteindre : un son qui joue.
  /// Retour du 30 décembre : sous Ubuntu, la machine se mettait en veille en
  /// pleine écoute, faute de geste au clavier ou à la souris.
  system,

  /// L'écran reste allumé : une vidéo qui joue, ou un document, une image
  /// regardés en plein écran — on les lit sans toucher à rien.
  display,
}

/// Empêche l'écran, ou la machine, de se mettre en veille.
///
/// Derrière une interface pour que le core reste testable sans plugin, et
/// pour qu'une plateforme sans support (ou un échec du plugin) n'interrompe
/// jamais la lecture.
abstract interface class ScreenWake {
  /// L'écran reste allumé ([keepAwake]) ou non.
  Future<void> setKeepAwake(bool keepAwake);

  /// Ce que la lecture demande au système : voir [WakeNeed].
  Future<void> setNeed(WakeNeed need);
}

/// Implémentation par `wakelock_plus` (Windows, macOS, Android).
///
/// Elle ne sait que garder l'écran allumé. Pour un son, rien de plus n'est
/// nécessaire : Windows reste éveillé de lui-même tant qu'un son joue, et
/// Android a la notification de lecture, qui tient la machine éveillée.
class WakelockScreenWake implements ScreenWake {
  const WakelockScreenWake();

  @override
  Future<void> setKeepAwake(bool keepAwake) => setNeed(keepAwake ? WakeNeed.display : WakeNeed.none);

  @override
  Future<void> setNeed(WakeNeed need) async {
    try {
      await WakelockPlus.toggle(enable: need == WakeNeed.display);
    } on Object {
      // Pas de service de veille disponible (session sans D-Bus, par exemple) :
      // l'écran s'éteindra peut-être, la lecture continue.
    }
  }
}

/// Implémentation d'enregistrement, pour les tests.
class RecordingScreenWake implements ScreenWake {
  final List<bool> calls = [];
  final List<WakeNeed> needs = [];

  @override
  Future<void> setKeepAwake(bool keepAwake) async => calls.add(keepAwake);

  @override
  Future<void> setNeed(WakeNeed need) async => needs.add(need);
}

/// Règle de l'écran seul : il reste allumé pendant la lecture d'une vidéo.
/// Un fichier audio, une pause, une erreur : l'écran peut s'éteindre.
bool shouldKeepScreenAwake({required bool playing, required bool hasVideo}) =>
    playing && hasVideo;

/// Ce que [state] demande au système.
///
/// - Une vidéo qui joue avec son image : l'écran reste allumé.
/// - Un document ou une image en plein écran : l'écran reste allumé aussi —
///   on les lit sans geste, comme on regarde un film.
/// - Un son qui joue, ou une vidéo écoutée sans l'image : la machine reste
///   éveillée, l'écran peut s'éteindre.
/// - Le reste — pause, arrêt, document dans sa fenêtre — : rien.
WakeNeed wakeNeedFor(PlaybackState state) {
  if (!state.hasFile) return WakeNeed.none;
  if (shouldKeepScreenAwake(playing: state.isPlaying, hasVideo: state.showsVideo)) {
    return WakeNeed.display;
  }
  final still = state.isDocument || state.mediaType == MediaType.image;
  if (still && state.fullscreen) return WakeNeed.display;
  if (state.isPlaying && state.mediaType.isAv) return WakeNeed.system;
  return WakeNeed.none;
}
