import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/commands/player_command.dart';
import 'package:omnia_mobile/core/models/media_file.dart';
import 'package:omnia_mobile/core/models/media_type.dart';
import 'package:omnia_mobile/core/models/playback_state.dart';
import 'package:omnia_mobile/core/models/playback_status.dart';
import 'package:omnia_mobile/core/services/background_playback.dart';

/// Une notification d'Android qui ne fait que retenir ce qu'on lui demande.
class _FakePlatform implements BackgroundPlatform {
  final shown = <Map<String, Object?>>[];
  var hidden = 0;
  void Function(String action, int? positionMs)? press;

  @override
  Future<void> show(Map<String, Object?> session) async => shown.add(session);

  @override
  Future<void> hide() async => hidden++;

  @override
  void listen(void Function(String action, int? positionMs) onAction) => press = onAction;
}

MediaFile _file(String path, MediaType type) => MediaFile(path: path, type: type);

PlaybackState _playing(
  MediaFile file, {
  bool audioOnly = false,
  Duration position = Duration.zero,
  PlaybackStatus status = PlaybackStatus.playing,
  List<String> playlist = const [],
}) =>
    PlaybackState(
      file: file,
      status: status,
      hasVideo: file.type == MediaType.video,
      audioOnly: audioOnly,
      position: position,
      duration: const Duration(minutes: 3),
      playlist: playlist,
    );

void main() {
  late _FakePlatform platform;
  late List<PlayerCommand> dispatched;
  late DateTime now;
  late BackgroundPlayback bridge;

  setUp(() {
    platform = _FakePlatform();
    dispatched = [];
    now = DateTime(2026, 12, 17, 20);
    bridge = BackgroundPlayback(
      dispatch: dispatched.add,
      platform: platform,
      hideDelay: const Duration(milliseconds: 20),
      now: () => now,
    );
  });

  tearDown(() => bridge.dispose());

  group('Quand la notification de lecture se montre', () {
    test('un son qui joue en a une', () {
      bridge.update(_playing(_file('/musique/piste.mp3', MediaType.audio), playlist: ['a', 'b']));
      expect(platform.shown, hasLength(1));
      expect(platform.shown.single['title'], 'piste');
      expect(platform.shown.single['playing'], isTrue);
      expect(platform.shown.single['canSkip'], isTrue);
      expect(platform.shown.single['text'], 'OMNIA');
    });

    test('une vidéo avec son image n’en a pas : elle se met en pause écran éteint', () {
      bridge.update(_playing(_file('/films/film.mp4', MediaType.video)));
      expect(platform.shown, isEmpty);
      expect(bridge.shown, isNull);
    });

    test('une vidéo écoutée sans l’image en a une, qui le dit', () {
      bridge.update(_playing(_file('/films/film.mp4', MediaType.video), audioOnly: true));
      expect(platform.shown, hasLength(1));
      expect(platform.shown.single['text'], const BackgroundLabels().videoWithoutPicture);
    });

    test('un document, une erreur ou rien d’ouvert n’en ont pas', () {
      bridge.update(_playing(_file('/docs/notice.pdf', MediaType.pdf)));
      bridge.update(
        _playing(_file('/musique/piste.mp3', MediaType.audio), status: PlaybackStatus.error),
      );
      bridge.update(const PlaybackState());
      expect(platform.shown, isEmpty);
    });

    test('un seul fichier : ni précédent ni suivant', () {
      bridge.update(_playing(_file('/musique/piste.mp3', MediaType.audio), playlist: ['a']));
      expect(platform.shown.single['canSkip'], isFalse);
    });
  });

  group('Ce qui la renvoie', () {
    test('la position qui avance d’elle-même ne la renvoie pas ; un saut, si', () {
      final file = _file('/musique/piste.mp3', MediaType.audio);
      bridge.update(_playing(file, position: const Duration(seconds: 10)));
      now = now.add(const Duration(seconds: 1));
      bridge.update(_playing(file, position: const Duration(seconds: 11)));
      expect(platform.shown, hasLength(1), reason: 'Android fait avancer la position seul.');

      bridge.update(_playing(file, position: const Duration(seconds: 40)));
      expect(platform.shown, hasLength(2), reason: 'Un saut doit se voir.');
      expect(platform.shown.last['positionMs'], 40000);
    });

    test('la pause la renvoie, avec sa position exacte', () {
      final file = _file('/musique/piste.mp3', MediaType.audio);
      bridge.update(_playing(file, position: const Duration(seconds: 10)));
      bridge.update(
        _playing(file, position: const Duration(seconds: 10), status: PlaybackStatus.paused),
      );
      expect(platform.shown, hasLength(2));
      expect(platform.shown.last['playing'], isFalse);
    });

    test('le chargement du fichier suivant ne la fait pas passer sur « pause »', () {
      bridge.update(_playing(_file('/musique/a.mp3', MediaType.audio)));
      bridge.update(
        _playing(_file('/musique/b.mp3', MediaType.audio), status: PlaybackStatus.loading),
      );
      expect(platform.shown.last['title'], 'b');
      expect(platform.shown.last['playing'], isTrue);
    });

    test('une autre langue la refait', () {
      bridge.update(_playing(_file('/musique/piste.mp3', MediaType.audio)));
      bridge.labels = const BackgroundLabels(play: 'Play', pause: 'Pause', close: 'Close');
      expect(platform.shown, hasLength(2));
      expect(platform.shown.last['play'], 'Play');
    });
  });

  group('Quand elle disparaît', () {
    test('fermer le fichier la retire, après un court délai', () async {
      bridge.update(_playing(_file('/musique/piste.mp3', MediaType.audio)));
      bridge.update(const PlaybackState());
      expect(platform.hidden, 0, reason: 'Pas tout de suite : un autre fichier peut suivre.');
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(platform.hidden, 1);
      expect(bridge.shown, isNull);
    });

    test('entre deux fichiers de la liste, elle reste', () async {
      bridge.update(_playing(_file('/musique/a.mp3', MediaType.audio)));
      bridge.update(const PlaybackState());
      bridge.update(_playing(_file('/musique/b.mp3', MediaType.audio)));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(platform.hidden, 0);
      expect(bridge.shown?.title, 'b');
    });

    test('rallumer l’image la retire', () async {
      final film = _file('/films/film.mp4', MediaType.video);
      bridge.update(_playing(film, audioOnly: true));
      bridge.update(_playing(film));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(platform.hidden, 1);
    });
  });

  group('Ses touches', () {
    test('deviennent des commandes du bus', () {
      platform.press!('pause', null);
      platform.press!('play', null);
      platform.press!('next', null);
      platform.press!('previous', null);
      platform.press!('stop', null);
      platform.press!('seek', 42000);
      expect(dispatched, [
        const Pause(),
        const Play(),
        const NextFile(),
        const PreviousFile(),
        const Stop(),
        const SeekAbsolute(Duration(seconds: 42)),
      ]);
    });

    test('une touche inconnue, ou un saut sans position, ne font rien', () {
      platform.press!('rewind', null);
      platform.press!('seek', null);
      expect(dispatched, isEmpty);
    });
  });
}
