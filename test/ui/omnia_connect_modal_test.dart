import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omnia_mobile/core/providers.dart';
import 'package:omnia_mobile/core/services/settings_store.dart';
import 'package:omnia_mobile/l10n/app_localizations.dart';
import 'package:omnia_mobile/ui/theme/omnia_theme.dart';
import 'package:omnia_mobile/ui/widgets/connect_link_panel.dart';
import 'package:omnia_mobile/ui/widgets/omnia_connect_modal.dart';
import 'package:omnia_mobile/ui/widgets/omnia_qr_code.dart';

void main() {
  testWidgets('OmniaConnectModal renders QR code and connection status', (tester) async {
    const testPayload = '{"protocol":"omnia-connect","name":"Test Mobile","port":41530}';

    await tester.pumpWidget(
      ProviderScope(
        // Le panneau de liaison lit les préférences : mode de liaison et
        // mode de projection.
        overrides: [settingsStoreProvider.overrideWithValue(MemorySettingsStore())],
        child: MaterialApp(
          theme: buildOmniaTheme(Brightness.dark),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('fr'),
          home: const Scaffold(
            body: OmniaConnectModal(
              initialPairingData: testPayload,
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Vérifie le titre
    expect(find.text('OMNIA Connect'), findsOneWidget);

    // Vérifie le QR code
    expect(find.byType(OmniaQrCode), findsOneWidget);

    // Vérifie le bouton Fermer
    expect(find.text('Fermer'), findsOneWidget);

    // Les réglages de la liaison, sans passer par les paramètres (retour du
    // 30 décembre) : repliés, puis dépliés d'un toucher.
    expect(find.byType(ConnectLinkPanel), findsOneWidget);
    expect(find.text('Mode de liaison'), findsNothing);
    await tester.tap(find.byIcon(Icons.tune_rounded));
    await tester.pumpAndSettle();
    expect(find.text('Mode de liaison'), findsOneWidget);
    expect(find.text('Mode de projection'), findsOneWidget);
  });
}
