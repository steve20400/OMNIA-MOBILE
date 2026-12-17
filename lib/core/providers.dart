import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'commands/player_command.dart';
import 'commands/player_command_bus.dart';
import 'controllers/av_controller.dart';
import 'controllers/image_controller.dart';
import 'controllers/media_router.dart';
import 'controllers/pdf_controller.dart';
import 'controllers/text_controller.dart';
import 'models/app_preferences.dart';
import 'models/media_type.dart';
import 'models/playback_state.dart';
import 'models/playlist_state.dart';
import 'services/audio_extraction_service.dart';
import 'services/audio_metadata_service.dart';
import 'services/background_playback.dart';
import 'services/folder_scanner.dart';
import 'services/history_store.dart';
import 'services/media_library.dart';
import 'services/mobile_window_service.dart';
import 'services/omnia_connect_service.dart';
import 'services/playback_service.dart';
import 'services/playlist_service.dart';
import 'services/screen_wake.dart';
import 'services/screenshot_service.dart';
import 'services/settings_store.dart';
import 'services/system_integration.dart';
import 'services/update_service.dart';
import 'services/window_service.dart';

/// Arguments de lancement éventuels.
final launchArgumentsProvider = Provider<List<String>>((_) => const []);

/// Préférences persistantes (Hive). Surchargé dans `main()`.
final settingsStoreProvider = Provider<SettingsStore>(
  (_) => throw UnimplementedError('settingsStoreProvider doit être surchargé'),
);

/// Historique et positions de lecture. Surchargé dans `main()`.
final historyStoreProvider = Provider<HistoryStore>(
  (_) => throw UnimplementedError('historyStoreProvider doit être surchargé'),
);

final commandBusProvider = Provider<PlayerCommandBus>((ref) {
  final bus = PlayerCommandBus();
  ref.onDispose(bus.dispose);
  return bus;
});

final windowServiceProvider = Provider<WindowService>((ref) {
  final service = MobileWindowService();
  ref.onDispose(service.dispose);
  return service;
});

final systemIntegrationProvider =
    Provider<SystemIntegration>((_) => const AndroidSystemIntegration());

final folderScannerProvider =
    Provider<FolderScanner>((_) => const IsolateFolderScanner());

final screenWakeProvider = Provider<ScreenWake>((_) => const WakelockScreenWake());

/// La notification de lecture, qui garde le son en vie écran verrouillé.
/// Android seulement : ailleurs — et dans les tests —, il n'y a rien à tenir.
final backgroundPlaybackProvider = Provider<BackgroundPlayback?>((ref) {
  if (!Platform.isAndroid) return null;
  final bus = ref.watch(commandBusProvider);
  final bridge = BackgroundPlayback(
    // Une touche de la notification, de l'écran verrouillé ou d'un casque
    // passe par le bus, comme toute action.
    dispatch: (command) => bus.dispatch(command, source: CommandSource.system),
  );
  ref.listen<PlaybackState>(
    playbackStateProvider,
    (_, state) => bridge.update(state),
    fireImmediately: true,
  );
  ref.onDispose(bridge.dispose);
  return bridge;
});

/// Ce que contient le téléphone : ajouts récents et vignettes de l'accueil.
///
/// Hors d'Android — et donc dans les tests — il n'y a rien à interroger.
final mediaLibraryProvider = Provider<MediaLibrary>(
  (_) => Platform.isAndroid ? AndroidMediaLibrary() : const NoMediaLibrary(),
);

final screenshotServiceProvider = Provider<ScreenshotService>(
  (ref) => ScreenshotService(settings: ref.watch(settingsStoreProvider)),
);

/// Service de communication locale Zero-Internet OMNIA Connect.
final omniaConnectServiceProvider = Provider<OmniaConnectService>((ref) {
  final service = OmniaConnectService();
  ref.onDispose(service.dispose);
  return service;
});

/// Tient la liaison OMNIA Connect en vie, hors de toute fenêtre.
///
/// Les commandes reçues n'étaient écoutées, et l'état n'était envoyé, que tant
/// que la fenêtre OMNIA Connect restait ouverte — alors qu'on la ferme
/// précisément pour regarder. La télécommande cessait donc de répondre au pire
/// moment, et une lecture en miroir n'aurait pas survécu plus longtemps.
///
/// À part du service lui-même, et c'est important : le mettre dans le service
/// le ferait dépendre de la lecture, si bien que le moindre écran lisant ce
/// service — une bannière, une page de réglages — réveillerait le moteur de
/// lecture entier. Seule la racine de l'application observe ce fournisseur.
final connectLinkProvider = Provider<void>((ref) {
  final service = ref.watch(omniaConnectServiceProvider);
  final bus = ref.watch(commandBusProvider);
  final commandes = service.remoteCommands.listen(
    (cmd) => bus.dispatch(cmd, source: CommandSource.remote),
  );
  service.followStates(ref.watch(playbackServiceProvider).stream);

  // Partage d'écran : les morceaux encodés par le système vont au service,
  // qui les sert sur le réseau local. Le branchement est ici et non dans une
  // fenêtre, pour la même raison que le reste de la liaison.
  final fenetre = ref.watch(windowServiceProvider);
  if (fenetre is MobileWindowService) {
    final morceaux = fenetre.screenChunks.listen(
      (c) => service.feedScreenChunk(c.bytes, header: c.header),
    );
    ref.onDispose(morceaux.cancel);
  }

  ref.onDispose(commandes.cancel);
});

/// Service de mise à jour transparente in-app (GitHub Releases / CI).
final updateServiceProvider = Provider<UpdateService>((ref) {
  final service = UpdateService();
  ref.onDispose(service.dispose);
  return service;
});

final audioMetadataServiceProvider =
    Provider<AudioMetadataService>((_) => const IsolateAudioMetadataService());

final avControllerProvider = Provider<AvController>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  final controller = AvController(preferences: () => settings.preferences);
  ref.onDispose(controller.dispose);
  return controller;
});

final videoControllerProvider =
    Provider<VideoController>((ref) => ref.watch(avControllerProvider).videoController);

final textControllerProvider = Provider<TextController>((ref) {
  final settings = ref.watch(settingsStoreProvider);
  final controller = TextController(preferences: () => settings.preferences);
  ref.onDispose(controller.dispose);
  return controller;
});

final pdfControllerProvider = Provider<PdfController>((ref) {
  final controller = PdfController();
  ref.onDispose(controller.dispose);
  return controller;
});

final imageControllerProvider = Provider<ImageController>((ref) {
  final controller = ImageController();
  ref.onDispose(controller.dispose);
  return controller;
});

final mediaRouterProvider = Provider<MediaRouter>(
  (ref) => MediaRouter(
    [
      ref.watch(textControllerProvider),
      ref.watch(pdfControllerProvider),
      ref.watch(imageControllerProvider),
    ],
    // mpv ne démarre qu'au premier son ou à la première vidéo : l'accueil,
    // un PDF ou une photo n'en portent pas le poids (CHANTIERS T.6).
    lazy: [
      LazyMediaController(
        const {MediaType.video, MediaType.audio},
        () => ref.read(avControllerProvider),
      ),
    ],
  ),
);

final playlistServiceProvider = Provider<PlaylistService>((ref) {
  final router = ref.watch(mediaRouterProvider);
  final service = PlaylistService(
    bus: ref.watch(commandBusProvider),
    scanner: ref.watch(folderScannerProvider),
    history: ref.watch(historyStoreProvider),
    settings: ref.watch(settingsStoreProvider),
    // Savoir qu'une vidéo se lit ne doit pas démarrer le moteur.
    isPlayable: (path) => router.canOpen(MediaRouter.typeForPath(path)),
  );
  ref.onDispose(service.dispose);
  return service;
});

final playbackServiceProvider = Provider<PlaybackService>((ref) {
  final service = PlaybackService(
    bus: ref.watch(commandBusProvider),
    router: ref.watch(mediaRouterProvider),
    window: ref.watch(windowServiceProvider),
    playlist: ref.watch(playlistServiceProvider),
    history: ref.watch(historyStoreProvider),
    settings: ref.watch(settingsStoreProvider),
    screenshots: ref.watch(screenshotServiceProvider),
    audioExtraction: ref.watch(audioExtractionServiceProvider),
    system: ref.watch(systemIntegrationProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Le service qui extrait le son des vidéos, piloté par les commandes.
///
/// Sous Android, une vidéo reçue par « Ouvrir avec » n'est souvent qu'une
/// copie interne, que personne ne voit : son son va alors dans la Musique du
/// téléphone, et le système en est prévenu pour qu'il apparaisse aussitôt.
final audioExtractionServiceProvider = Provider<AudioExtractionService>((ref) {
  final android = Platform.isAndroid;
  final service = AudioExtractionService(
    fallbackFolders: android ? const ['/storage/emulated/0/Music/OMNIA'] : const [],
    isHiddenFolder: android ? (folder) => folder.startsWith('/data/') : null,
    onCreated: android
        ? (path) async {
            await const MethodChannel('dev.omnia.mobile/intent')
                .invokeMethod<bool>('scanFile', {'path': path});
          }
        : null,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Où en est l'extraction du son, pour l'interface.
final audioExtractionStatusProvider = StreamProvider<AudioExtractionStatus?>((ref) async* {
  final service = ref.watch(audioExtractionServiceProvider);
  yield service.current;
  yield* service.changes;
});

final playbackStateProvider =
    NotifierProvider<PlaybackStateNotifier, PlaybackState>(PlaybackStateNotifier.new);

class PlaybackStateNotifier extends Notifier<PlaybackState> {
  @override
  PlaybackState build() {
    final service = ref.watch(playbackServiceProvider);
    final sub = service.stream.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return service.state;
  }
}

final preferencesProvider =
    NotifierProvider<PreferencesNotifier, AppPreferences>(PreferencesNotifier.new);

class PreferencesNotifier extends Notifier<AppPreferences> {
  @override
  AppPreferences build() {
    final service = ref.watch(playbackServiceProvider);
    final sub = service.preferencesChanges.listen((p) => state = p);
    ref.onDispose(sub.cancel);
    return service.preferences;
  }
}

final playlistStateProvider =
    NotifierProvider<PlaylistStateNotifier, PlaylistState>(PlaylistStateNotifier.new);

class PlaylistStateNotifier extends Notifier<PlaylistState> {
  @override
  PlaylistState build() {
    ref.watch(playbackServiceProvider);
    final service = ref.watch(playlistServiceProvider);
    final sub = service.stream.listen((s) => state = s);
    ref.onDispose(sub.cancel);
    return service.state;
  }
}

extension DispatchX on WidgetRef {
  void dispatch(PlayerCommand command, {CommandSource source = CommandSource.ui}) {
    read(commandBusProvider).dispatch(command, source: source);
  }
}
