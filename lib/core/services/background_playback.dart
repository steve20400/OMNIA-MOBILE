import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../commands/player_command.dart';
import '../models/media_type.dart';
import '../models/playback_state.dart';
import '../models/playback_status.dart';

/// Les mots de la notification de lecture, dans la langue d'OMNIA.
///
/// Android ne connaît pas la langue choisie dans l'application : tout ce
/// qu'il affiche lui est envoyé tout traduit.
@immutable
class BackgroundLabels {
  const BackgroundLabels({
    this.channel = 'Lecture en cours',
    this.play = 'Lire',
    this.pause = 'Pause',
    this.previous = 'Précédent',
    this.next = 'Suivant',
    this.close = 'Fermer',
    this.videoWithoutPicture = 'Vidéo écoutée sans l’image',
  });

  /// Nom de la catégorie de notifications, dans les réglages d'Android.
  final String channel;
  final String play;
  final String pause;
  final String previous;
  final String next;
  final String close;

  /// Ligne sous le titre d'une vidéo écoutée sans l'image.
  final String videoWithoutPicture;

  Map<String, Object?> toMap() => {
        'channel': channel,
        'play': play,
        'pause': pause,
        'previous': previous,
        'next': next,
        'close': close,
      };

  @override
  bool operator ==(Object other) =>
      other is BackgroundLabels &&
      other.channel == channel &&
      other.play == play &&
      other.pause == pause &&
      other.previous == previous &&
      other.next == next &&
      other.close == close &&
      other.videoWithoutPicture == videoWithoutPicture;

  @override
  int get hashCode =>
      Object.hash(channel, play, pause, previous, next, close, videoWithoutPicture);
}

/// Ce que la notification de lecture et l'écran verrouillé montrent.
@immutable
class BackgroundSession {
  const BackgroundSession({
    required this.title,
    required this.videoWithoutPicture,
    required this.playing,
    required this.position,
    required this.duration,
    required this.speed,
    required this.canSkip,
  });

  final String title;

  /// Une vidéo écoutée sans l'image, et non un son.
  final bool videoWithoutPicture;

  final bool playing;
  final Duration position;
  final Duration duration;
  final double speed;

  /// La liste a plus d'un fichier : précédent et suivant ont un sens.
  final bool canSkip;

  /// La session à tenir pour [state], ou `null` quand rien ne doit continuer
  /// écran verrouillé.
  ///
  /// Un son, ou une vidéo qu'on écoute sans l'image. Une vidéo avec son image
  /// se met en pause quand l'écran s'éteint — c'est le comportement de la
  /// surface vidéo — et n'a donc rien à faire en arrière-plan.
  static BackgroundSession? of(PlaybackState state) {
    final file = state.file;
    if (file == null) return null;
    if (state.status == PlaybackStatus.idle || state.status == PlaybackStatus.error) {
      return null;
    }
    final videoWithoutPicture = file.type == MediaType.video && state.audioOnly;
    if (file.type != MediaType.audio && !videoWithoutPicture) return null;
    return BackgroundSession(
      title: file.baseName,
      videoWithoutPicture: videoWithoutPicture,
      // Entre deux fichiers de la liste, le chargement compte comme une
      // lecture : la notification ne clignote pas sur « pause ».
      playing: state.status == PlaybackStatus.playing ||
          state.status == PlaybackStatus.loading,
      position: state.position,
      duration: state.duration,
      speed: state.speed,
      canSkip: state.playlist.length > 1,
    );
  }

  /// Même chose à montrer, hormis la position.
  bool sameShape(BackgroundSession other) =>
      other.title == title &&
      other.videoWithoutPicture == videoWithoutPicture &&
      other.playing == playing &&
      other.duration == duration &&
      other.speed == speed &&
      other.canSkip == canSkip;

  Map<String, Object?> toMap(BackgroundLabels labels) => {
        'title': title,
        'text': videoWithoutPicture ? labels.videoWithoutPicture : 'OMNIA',
        'playing': playing,
        'positionMs': position.inMilliseconds,
        'durationMs': duration.inMilliseconds,
        'speed': speed,
        'canSkip': canSkip,
        ...labels.toMap(),
      };
}

/// Ce que la plateforme sait faire de la notification de lecture.
abstract interface class BackgroundPlatform {
  Future<void> show(Map<String, Object?> session);
  Future<void> hide();

  /// Les touches de la notification, de l'écran verrouillé ou d'un casque :
  /// `play`, `pause`, `next`, `previous`, `stop`, ou `seek` avec sa position.
  void listen(void Function(String action, int? positionMs) onAction);
}

/// La notification d'Android, par le canal de l'application.
class ChannelBackgroundPlatform implements BackgroundPlatform {
  const ChannelBackgroundPlatform([
    this._channel = const MethodChannel('dev.omnia.mobile/playback'),
  ]);

  final MethodChannel _channel;

  @override
  Future<void> show(Map<String, Object?> session) async {
    try {
      await _channel.invokeMethod<bool>('show', session);
    } on Object catch (e) {
      // Sans notification, la lecture continue : seule la garantie de
      // continuer écran verrouillé est perdue.
      debugPrint('OMNIA : notification de lecture impossible ($e)');
    }
  }

  @override
  Future<void> hide() async {
    try {
      await _channel.invokeMethod<bool>('hide');
    } on Object {
      // Activité déjà détruite : la notification est partie avec elle.
    }
  }

  @override
  void listen(void Function(String action, int? positionMs) onAction) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onMediaAction') return null;
      final arguments = call.arguments;
      if (arguments is! Map) return null;
      final action = arguments['action'];
      final position = arguments['positionMs'];
      if (action is String) onAction(action, position is int ? position : null);
      return null;
    });
  }
}

/// Garde la lecture vivante écran verrouillé, sous Android.
///
/// Android gèle une application passée en arrière-plan qui ne déclare rien :
/// le son s'arrêtait peu après le verrouillage. Pendant qu'un son joue — ou
/// une vidéo écoutée sans l'image —, OMNIA montre donc une notification de
/// lecture, qui la déclare. Ses touches, celles de l'écran verrouillé et
/// celles d'un casque deviennent des commandes du bus, comme un toucher dans
/// l'application.
class BackgroundPlayback {
  BackgroundPlayback({
    required this.dispatch,
    BackgroundPlatform platform = const ChannelBackgroundPlatform(),
    this.hideDelay = const Duration(milliseconds: 1500),
    DateTime Function()? now,
  })  : _platform = platform,
        _now = now ?? DateTime.now {
    _platform.listen(_onAction);
  }

  /// Envoie une commande sur le bus.
  final void Function(PlayerCommand command) dispatch;

  /// Délai avant de retirer la notification. Entre deux fichiers de la
  /// liste, la lecture s'interrompt un instant : la retirer puis la remettre
  /// échouerait écran verrouillé, Android refusant alors de la rétablir.
  final Duration hideDelay;

  final BackgroundPlatform _platform;
  final DateTime Function() _now;

  BackgroundLabels _labels = const BackgroundLabels();
  BackgroundSession? _shown;
  DateTime _shownAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _hideTimer;
  bool _disposed = false;

  /// Les mots de la notification ; une langue qui change la refait.
  BackgroundLabels get labels => _labels;
  set labels(BackgroundLabels value) {
    if (value == _labels) return;
    _labels = value;
    final shown = _shown;
    if (shown != null) _show(shown);
  }

  /// Ce qui est montré en ce moment, `null` sans notification.
  BackgroundSession? get shown => _shown;

  /// Suit l'état de lecture.
  void update(PlaybackState state) {
    if (_disposed) return;
    final next = BackgroundSession.of(state);
    if (next == null) {
      _scheduleHide();
      return;
    }
    _hideTimer?.cancel();
    _hideTimer = null;
    if (_needsShow(next)) _show(next);
  }

  /// Renvoie la session quand elle a changé. La position seule ne compte que
  /// si elle a sauté : le système la fait avancer lui-même depuis la
  /// dernière envoyée, au rythme de la lecture.
  bool _needsShow(BackgroundSession next) {
    final shown = _shown;
    if (shown == null || !shown.sameShape(next)) return true;
    final elapsed = _now().difference(_shownAt);
    final expected = shown.playing ? shown.position + elapsed * shown.speed : shown.position;
    return (next.position - expected).abs() > const Duration(seconds: 2);
  }

  void _show(BackgroundSession session) {
    _shown = session;
    _shownAt = _now();
    unawaited(_platform.show(session.toMap(_labels)));
  }

  void _scheduleHide() {
    if (_shown == null || _hideTimer != null) return;
    _hideTimer = Timer(hideDelay, () {
      _hideTimer = null;
      _shown = null;
      unawaited(_platform.hide());
    });
  }

  void _onAction(String action, int? positionMs) {
    if (_disposed) return;
    final command = switch (action) {
      'play' => const Play(),
      'pause' => const Pause(),
      'toggle' => const TogglePlay(),
      'next' => const NextFile(),
      'previous' => const PreviousFile(),
      'stop' => const Stop(),
      'seek' when positionMs != null => SeekAbsolute(Duration(milliseconds: positionMs)),
      _ => null,
    };
    if (command != null) dispatch(command);
  }

  void dispose() {
    _disposed = true;
    _hideTimer?.cancel();
    _hideTimer = null;
    if (_shown != null) {
      _shown = null;
      unawaited(_platform.hide());
    }
  }
}
