import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/models/media_file.dart';
import 'package:omnia_mobile/core/models/media_type.dart';
import 'package:omnia_mobile/core/services/audio_metadata_service.dart';
import 'package:omnia_mobile/l10n/app_localizations.dart';
import 'package:omnia_mobile/ui/audio_tags_provider.dart';
import 'package:omnia_mobile/ui/theme/omnia_theme.dart';
import 'package:omnia_mobile/ui/widgets/audio_stage.dart';

/// Aucun tag : pas de lecture de fichier dans ce test.
class _NoTags extends AudioTagsNotifier {
  @override
  AudioTags? build() => null;
}

Future<void> _pump(WidgetTester tester, MediaFile file, {required bool videoWithoutPicture}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [audioTagsProvider.overrideWith(_NoTags.new)],
      child: MaterialApp(
        theme: buildOmniaTheme(Brightness.dark),
        locale: const Locale('fr'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Material(
          child: AudioStage(file: file, videoWithoutPicture: videoWithoutPicture),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('fr'));

  testWidgets('une vidéo écoutée sans l’image le dit sous son titre', (tester) async {
    await _pump(
      tester,
      const MediaFile(path: '/films/concert.mp4', type: MediaType.video),
      videoWithoutPicture: true,
    );
    expect(find.text('concert'), findsOneWidget);
    expect(find.text(l10n.audioOnlyNote), findsOneWidget);
    expect(find.text(l10n.unknownArtist), findsNothing);
  });

  testWidgets('un son garde sa ligne d’artiste', (tester) async {
    await _pump(
      tester,
      const MediaFile(path: '/musique/piste.mp3', type: MediaType.audio),
      videoWithoutPicture: false,
    );
    expect(find.text(l10n.unknownArtist), findsOneWidget);
    expect(find.text(l10n.audioOnlyNote), findsNothing);
  });
}
