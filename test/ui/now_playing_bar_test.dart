import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/commands/player_command.dart';
import 'package:omnia_mobile/core/models/media_file.dart';
import 'package:omnia_mobile/core/models/media_type.dart';
import 'package:omnia_mobile/core/models/playback_state.dart';
import 'package:omnia_mobile/core/models/playback_status.dart';
import 'package:omnia_mobile/core/providers.dart';
import 'package:omnia_mobile/l10n/app_localizations.dart';
import 'package:omnia_mobile/ui/theme/omnia_theme.dart';
import 'package:omnia_mobile/ui/widgets/now_playing_bar.dart';

/// État de lecture fixé d'avance : ni moteur ni service.
class _FixedState extends PlaybackStateNotifier {
  _FixedState(this.fixed);

  final PlaybackState fixed;

  @override
  PlaybackState build() => fixed;
}

PlaybackState _state(
  MediaType type, {
  bool minimized = true,
  bool audioOnly = false,
  PlaybackStatus status = PlaybackStatus.playing,
}) =>
    PlaybackState(
      file: MediaFile(
        path: type == MediaType.video ? '/films/concert.mp4' : '/musique/piste.mp3',
        type: type,
      ),
      status: status,
      hasVideo: type == MediaType.video,
      audioOnly: audioOnly,
      playerMinimized: minimized,
      position: const Duration(seconds: 30),
      duration: const Duration(minutes: 2),
    );

Future<ProviderContainer> _pump(WidgetTester tester, PlaybackState state) async {
  final container = ProviderContainer(
    overrides: [playbackStateProvider.overrideWith(() => _FixedState(state))],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildOmniaTheme(Brightness.dark),
        locale: const Locale('fr'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(bottomNavigationBar: NowPlayingBar()),
      ),
    ),
  );
  return container;
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('fr'));

  group('Le bandeau « en cours de lecture »', () {
    testWidgets('un son réduit derrière l’accueil dit ce qui joue', (tester) async {
      await _pump(tester, _state(MediaType.audio));
      expect(find.text('piste'), findsOneWidget);
      expect(find.text(l10n.nowPlayingPlaying), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
    });

    testWidgets('une vidéo écoutée sans l’image le dit', (tester) async {
      await _pump(tester, _state(MediaType.video, audioOnly: true));
      expect(find.text('concert'), findsOneWidget);
      expect(find.text(l10n.audioOnlyNote), findsOneWidget);
    });

    testWidgets('rien tant que le lecteur n’est pas réduit', (tester) async {
      await _pump(tester, _state(MediaType.audio, minimized: false));
      expect(find.text('piste'), findsNothing);
    });

    testWidgets('une vidéo avec son image ne se réduit pas', (tester) async {
      await _pump(tester, _state(MediaType.video));
      expect(find.text('concert'), findsNothing);
    });

    testWidgets('ses touches passent par le bus', (tester) async {
      final container = await _pump(tester, _state(MediaType.audio));
      final seen = <PlayerCommand>[];
      final sub = container.read(commandBusProvider).commands.listen(seen.add);
      addTearDown(sub.cancel);

      await tester.tap(find.text('piste'));
      await tester.tap(find.byTooltip(l10n.playbackActionPause));
      await tester.tap(find.byTooltip(l10n.mediaClose));
      await tester.pump();

      expect(seen, [const RestorePlayer(), const TogglePlay(), const Stop()]);
    });
  });

  group('L’état « lecteur réduit »', () {
    test('seul un son peut continuer derrière l’accueil', () {
      expect(_state(MediaType.audio).soundOnlySession, isTrue);
      expect(_state(MediaType.video, audioOnly: true).soundOnlySession, isTrue);
      expect(_state(MediaType.video).soundOnlySession, isFalse);
      expect(const PlaybackState().soundOnlySession, isFalse);
    });

    test('il passe par le JSON, et vaut faux par défaut', () {
      final minimized = _state(MediaType.audio);
      expect(PlaybackState.fromJson(minimized.toJson()).playerMinimized, isTrue);
      expect(PlaybackState.fromJson(const {}).playerMinimized, isFalse);
    });

    test('le lecteur n’est caché que pour un son réduit', () {
      expect(playerHiddenBehindHome(_state(MediaType.audio)), isTrue);
      expect(playerHiddenBehindHome(_state(MediaType.video)), isFalse);
      expect(playerHiddenBehindHome(_state(MediaType.audio, minimized: false)), isFalse);
    });
  });
}
