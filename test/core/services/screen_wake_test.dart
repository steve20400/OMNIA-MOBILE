import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/models/media_file.dart';
import 'package:omnia_mobile/core/models/media_type.dart';
import 'package:omnia_mobile/core/models/playback_state.dart';
import 'package:omnia_mobile/core/models/playback_status.dart';
import 'package:omnia_mobile/core/services/screen_wake.dart';

PlaybackState _state(
  MediaType type, {
  PlaybackStatus status = PlaybackStatus.playing,
  bool audioOnly = false,
  bool fullscreen = false,
}) =>
    PlaybackState(
      file: MediaFile(path: '/medias/fichier', type: type),
      status: status,
      hasVideo: type == MediaType.video,
      audioOnly: audioOnly,
      fullscreen: fullscreen,
    );

void main() {
  test('l’écran reste allumé pendant une vidéo qui joue, et seulement là', () {
    expect(shouldKeepScreenAwake(playing: true, hasVideo: true), isTrue);
    expect(shouldKeepScreenAwake(playing: false, hasVideo: true), isFalse);
    expect(shouldKeepScreenAwake(playing: true, hasVideo: false), isFalse);
    expect(shouldKeepScreenAwake(playing: false, hasVideo: false), isFalse);
  });

  group('Ce que la lecture demande au système (retour du 30 décembre)', () {
    test('une vidéo qui joue : l’écran reste allumé', () {
      expect(wakeNeedFor(_state(MediaType.video)), WakeNeed.display);
    });

    test('un son qui joue : la machine reste éveillée, l’écran peut s’éteindre', () {
      expect(wakeNeedFor(_state(MediaType.audio)), WakeNeed.system);
      expect(wakeNeedFor(_state(MediaType.video, audioOnly: true)), WakeNeed.system);
    });

    test('un document ou une image en plein écran : l’écran reste allumé', () {
      expect(wakeNeedFor(_state(MediaType.pdf, fullscreen: true)), WakeNeed.display);
      expect(wakeNeedFor(_state(MediaType.image, fullscreen: true)), WakeNeed.display);
      expect(wakeNeedFor(_state(MediaType.pdf)), WakeNeed.none);
    });

    test('en pause ou sans fichier : rien', () {
      expect(wakeNeedFor(_state(MediaType.video, status: PlaybackStatus.paused)), WakeNeed.none);
      expect(wakeNeedFor(_state(MediaType.audio, status: PlaybackStatus.paused)), WakeNeed.none);
      expect(wakeNeedFor(const PlaybackState()), WakeNeed.none);
    });
  });

  test('l’implémentation d’enregistrement note chaque appel', () async {
    final wake = RecordingScreenWake();
    await wake.setKeepAwake(true);
    await wake.setKeepAwake(false);
    expect(wake.calls, [true, false]);
    await wake.setNeed(WakeNeed.system);
    expect(wake.needs, [WakeNeed.system]);
  });
}
