import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';

import 'core/models/app_preferences.dart';
import 'core/providers.dart';
import 'core/utils/remote_media.dart';
import 'core/services/history_store.dart';
import 'core/services/local_storage.dart';
import 'core/services/settings_store.dart';
import 'l10n/app_localizations.dart';
import 'ui/app_close.dart';
import 'ui/screens/splash_screen.dart';
import 'ui/theme/omnia_theme.dart';
import 'ui/widgets/audio_extraction_banner.dart';
import 'ui/widgets/background_playback_host.dart';
import 'ui/widgets/connect_transfer_widgets.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Mode edge-to-edge moderne sous Android & iOS
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  // Initialisation du stockage local persistant (Hive)
  SettingsStore settings;
  HistoryStore history;
  try {
    await initialiseLocalStorage();
    final dataDir = await localStorageDirectory();
    settings = await HiveSettingsStore.open();
    history = await HiveHistoryStore.open(dataDirectory: dataDir);
  } catch (_) {
    settings = MemorySettingsStore();
    history = MemoryHistoryStore();
  }

  // Les copies de médias projetés d'une session précédente n'ont plus lieu
  // d'être : personne ne les effaçait jusqu'ici.
  unawaited(purgeReceivedMedia());

  runApp(
    ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(settings),
        historyStoreProvider.overrideWithValue(history),
        launchArgumentsProvider.overrideWithValue(args),
      ],
      child: const OmniaMobileApp(),
    ),
  );
}

/// Barres du système sur un fond sombre : icônes claires.
const _barsOnDark = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  systemNavigationBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.light,
  statusBarBrightness: Brightness.dark,
  systemNavigationBarIconBrightness: Brightness.light,
);

/// Barres du système sur un fond clair : icônes foncées.
const _barsOnLight = SystemUiOverlayStyle(
  statusBarColor: Colors.transparent,
  systemNavigationBarColor: Colors.transparent,
  statusBarIconBrightness: Brightness.dark,
  statusBarBrightness: Brightness.light,
  systemNavigationBarIconBrightness: Brightness.dark,
);

/// Racine de l'application OMNIA Mobile.
class OmniaMobileApp extends ConsumerStatefulWidget {
  const OmniaMobileApp({super.key});

  @override
  ConsumerState<OmniaMobileApp> createState() => _OmniaMobileAppState();
}

class _OmniaMobileAppState extends ConsumerState<OmniaMobileApp> {
  StreamSubscription<void>? _transferSub;

  @override
  void initState() {
    super.initState();
    // Un fichier proposé par le PC relié : la demande s'affiche où qu'on
    // soit dans OMNIA, et rien ne s'écrit sans réponse.
    _transferSub = listenForIncomingTransfers(ref, rootNavigatorKey);
  }

  @override
  void dispose() {
    _transferSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // La liaison OMNIA Connect vit ici, à la racine : les commandes reçues et
    // l'état envoyé ne dépendent plus de la fenêtre OMNIA Connect, qu'on ferme
    // précisément pour regarder.
    ref.watch(connectLinkProvider);
    final themeMode = ref.watch(preferencesProvider.select((p) => p.themeMode));

    return MaterialApp(
      navigatorKey: rootNavigatorKey,
      title: 'OMNIA',
      debugShowCheckedModeBanner: false,
      // L'extraction du son se suit de partout : son bandeau est posé
      // au-dessus des écrans, et non dans l'un d'eux.
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        // Icônes de la barre d'état lisibles sur le fond de l'interface. Le
        // lecteur pose les siennes, claires, sur le voile sombre du média.
        value: Theme.of(context).brightness == Brightness.dark ? _barsOnDark : _barsOnLight,
        child: Stack(
          children: [
            ?child,
            const AudioExtractionBanner(),
            // La notification de lecture : écouter écran verrouillé.
            const BackgroundPlaybackHost(),
          ],
        ),
      ),
      theme: buildOmniaTheme(Brightness.light),
      darkTheme: buildOmniaTheme(Brightness.dark),
      // Mixte : l'interface claire ; l'espace du média devient noir de
      // lui-même (MediaStageTheme).
      themeMode: switch (themeMode) {
        AppThemeMode.dark => ThemeMode.dark,
        AppThemeMode.light || AppThemeMode.mixed => ThemeMode.light,
        AppThemeMode.system => ThemeMode.system,
      },
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const SplashScreen(),
    );
  }
}
