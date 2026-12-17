import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/models/playback_state.dart';

void main() {
  group('Écouter sans l’image', () {
    test('une vidéo écoutée sans l’image n’a plus d’image à l’écran', () {
      const listened = PlaybackState(
        hasVideo: true,
        audioOnly: true,
        videoWidth: 1920,
        videoHeight: 1080,
      );
      expect(listened.showsVideo, isFalse);
      expect(listened.videoAspect, isNull, reason: 'Le mini-lecteur prend la forme d’un son.');

      final watched = listened.copyWith(audioOnly: false);
      expect(watched.showsVideo, isTrue);
      expect(watched.videoAspect, closeTo(16 / 9, 1e-9));
    });

    test('un son n’a jamais d’image, mode ou non', () {
      expect(const PlaybackState().showsVideo, isFalse);
      expect(const PlaybackState(audioOnly: true).showsVideo, isFalse);
    });

    test('le mode passe par le JSON de la télécommande', () {
      const listened = PlaybackState(hasVideo: true, audioOnly: true);
      expect(PlaybackState.fromJson(listened.toJson()).audioOnly, isTrue);
      // Un état venu d'une version qui ne connaissait pas ce mode.
      expect(PlaybackState.fromJson(const {'hasVideo': true}).audioOnly, isFalse);
    });
  });
}
