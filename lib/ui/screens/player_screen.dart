import 'dart:async';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/commands/player_command.dart';
import '../../core/commands/player_command_bus.dart';
import '../../core/models/end_of_playback_mode.dart';
import '../../core/models/media_type.dart';
import '../../core/models/playback_state.dart';
import '../../core/models/playback_status.dart';
import '../../core/models/video_adjust.dart';
import '../../core/providers.dart';
import '../../core/services/mobile_window_service.dart';
import '../../core/services/screen_wake.dart';
import '../../core/utils/content_uri.dart';
import '../../core/utils/time_format.dart';
import '../../l10n/app_localizations.dart';
import '../file_dialogs.dart';
import '../osd/osd_controller.dart';
import '../osd/osd_message.dart';
import '../panel_controller.dart';
import '../settings/settings_screen.dart';
import '../sleep_timer_labels.dart';
import '../theme/omnia_theme.dart';
import '../widgets/beam_progress_bar.dart';
import '../widgets/control_bar.dart' show endModeIcon, endModeLabel;
import '../widgets/decoder_info_overlay.dart';
import '../widgets/document_bar.dart';
import '../widgets/home_menu_button.dart';
import '../widgets/image_bar.dart';
import '../widgets/mobile_bottom_playlist.dart';
import '../widgets/now_playing_bar.dart';
import '../widgets/omnia_connect_modal.dart';
import '../widgets/omnia_icon_button.dart';
import '../widgets/omnia_wordmark.dart';
import '../widgets/overlay_permission_dialog.dart';
import '../widgets/side_panel.dart';
import '../widgets/stage.dart';
import '../widgets/track_menus.dart' show pickSubtitleFile;
import 'home_shell.dart';

enum _DragGestureType { none, volume, brightness, scrub }

/// Scène de lecture mobile immersive avec rotation d'écran, verrouillage étanche
/// et barre latérale responsive (à gauche en paysage, en bas en portrait et mini-lecteur).
class PlayerScreen extends ConsumerStatefulWidget {
  const PlayerScreen({super.key, this.initialFile});

  final String? initialFile;

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen> with WidgetsBindingObserver {
  bool _controlsVisible = true;
  Timer? _hideTimer;

  // Gestes tactiles avancés
  _DragGestureType _gestureType = _DragGestureType.none;
  double _gestureStartX = 0.0;
  double _gestureStartY = 0.0;

  // Luminosité (0.0 à 1.0)
  double _screenBrightness = 1.0;
  bool _showBrightnessOsd = false;
  Timer? _brightnessTimer;

  // Volume OSD
  bool _showVolumeOsd = false;
  Timer? _volumeTimer;

  // Balayage horizontal (Scrubbing)
  bool _showScrubOsd = false;
  Duration _scrubOffset = Duration.zero;
  Duration _scrubTarget = Duration.zero;

  // Animation visuelle de saut rapide (Double-tap)
  bool _showDoubleTapLeft = false;
  bool _showDoubleTapRight = false;
  Timer? _doubleTapAnimTimer;

  // Verrouillage tactile étanche (Screen Lock)
  bool _isLocked = false;
  bool _showUnlockPill = false;
  Timer? _unlockPillTimer;

  // Accélération 2x par maintien prolongé (Hold-to-2x)
  bool _isHolding2x = false;
  double _preHoldSpeed = 1.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _startHideTimer();
    _initIntentListener();
    if (widget.initialFile != null && widget.initialFile!.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.dispatch(OpenFile(widget.initialFile!));
        }
      });
    }
  }

  /// Écoute les fichiers ouverts depuis d'autres applications Android via
  /// « Ouvrir avec ».
  ///
  /// La plateforme résout l'URI reçu sur un fil de fond et rend une fiche
  /// `{status, path, name}` : le nom réel accompagne le chemin, car un URI
  /// `content://` n'en porte aucun.
  Future<void> _initIntentListener() async {
    const channel = MethodChannel('dev.omnia.mobile/intent');

    channel.setMethodCallHandler((call) async {
      if (call.method == 'onFileOpened') {
        final Object? payload = call.arguments;
        _openResolvedFile(payload);
      }
    });

    final launched = widget.initialFile != null && widget.initialFile!.isNotEmpty;
    var opened = false;
    try {
      // L'écouteur est en place : la plateforme peut pousser les ouvertures
      // suivantes au lieu de les mettre de côté.
      await channel.invokeMethod<bool>('beginListening');
      // Puis on réclame ce qui attendait déjà, si l'écran d'accueil ne l'a pas
      // pris au passage.
      opened = _openResolvedFile(
        await channel.invokeMethod<Object?>('getInitialFile'),
      );
    } catch (_) {}
    // Rien n'est venu ni du lancement ni d'« Ouvrir avec » : c'est le cas où la
    // session précédente doit revenir.
    if (!opened && !launched) _restoreLastSession();
  }

  /// Ouvre le fichier décrit par une fiche de la plateforme. Toute fiche
  /// incomplète ou encore en cours de résolution est ignorée : l'écran
  /// d'accueil a déjà la charge d'attendre.
  /// Rend `true` quand un fichier a bien été ouvert : l'appelant sait alors
  /// qu'il n'a pas à restaurer la session précédente par-dessus.
  bool _openResolvedFile(Object? payload) {
    if (payload is! Map<Object?, Object?>) return false;
    if (payload['status'] != 'ready') return false;
    final path = payload['path'] as String?;
    if (path == null || path.isEmpty) return false;
    final name = payload['name'] as String?;
    if (name != null) rememberContentUriName(path, name);
    ref.dispatch(OpenFile(path));
    return true;
  }

  /// Rouvre le fichier de la session précédente.
  ///
  /// Android tue volontiers un lecteur vidéo laissé en arrière-plan. Au retour,
  /// OMNIA repartait de l'écran d'accueil et l'utilisateur perdait ce qu'il
  /// regardait. La préférence « reprendre la dernière session » existait
  /// pourtant, activée par défaut, et le chemin était bien enregistré à chaque
  /// ouverture : seule cette lecture au démarrage manquait, que seul le bureau
  /// faisait. La position, elle, est jalonnée au passage en arrière-plan, et la
  /// politique de reprise décide ensuite d'y revenir ou de la proposer.
  ///
  /// Un chemin qui n'existe plus comme fichier est ignoré, ce qui écarte au
  /// passage les URI `content://` reçus d'un partage : leur autorisation ne
  /// survit pas à la fermeture, et les rouvrir échouerait.
  void _restoreLastSession() {
    if (!mounted) return;
    if (!ref.read(preferencesProvider).restoreLastSession) return;
    final lastPath = ref.read(settingsStoreProvider).lastOpenPath;
    if (lastPath == null || lastPath.isEmpty) return;
    if (!File(lastPath).existsSync()) return;
    ref.dispatch(OpenFile(lastPath), source: CommandSource.system);
  }

  @override
  void dispose() {
    // Restaure la libre rotation du capteur quand on quitte le lecteur
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _brightnessTimer?.cancel();
    _volumeTimer?.cancel();
    _doubleTapAnimTimer?.cancel();
    _unlockPillTimer?.cancel();
    super.dispose();
  }

  void _startUnlockPillTimer() {
    _unlockPillTimer?.cancel();
    _unlockPillTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _showUnlockPill = false);
    });
  }

  void _toggleScreenOrientation(bool isLandscape) {
    if (isLandscape) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
      ]);
    } else {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  void _onLongPressStart(LongPressStartDetails details) {
    if (_isLocked) return;
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasVideo || playback.status != PlaybackStatus.playing) return;
    _preHoldSpeed = playback.speed;
    ref.dispatch(const SetSpeed(2.0));
    setState(() => _isHolding2x = true);
  }

  void _onLongPressEnd(LongPressEndDetails details) {
    if (_isHolding2x) {
      ref.dispatch(SetSpeed(_preHoldSpeed));
      setState(() => _isHolding2x = false);
    }
  }

  void _onLongPressCancel() {
    if (_isHolding2x) {
      ref.dispatch(SetSpeed(_preHoldSpeed));
      setState(() => _isHolding2x = false);
    }
  }

  /// Explique pourquoi le mini-lecteur ne s'est pas ouvert.
  ///
  /// La raison dépend de l'appareil : certains n'ont pas du tout l'image dans
  /// l'image — c'est une fonction optionnelle d'Android —, d'autres l'ont sans
  /// l'avoir autorisée. On pose la question au système plutôt que de deviner.
  Future<void> _announceMiniPlayerUnavailable() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final window = ref.read(windowServiceProvider);
    final caps = window is MobileWindowService
        ? await window.windowCapabilities()
        : const (pip: false, overlay: false);
    if (!mounted) return;

    // Pas d'image dans l'image, et la fenêtre superposée pas autorisée :
    // c'est le seul cas où l'utilisateur peut y faire quelque chose. On le
    // lui propose, au lieu de le lui annoncer — un message qui dit ce qui
    // manque sans dire où l'accorder ne sert à rien.
    if (window is MobileWindowService && !caps.pip && !caps.overlay) {
      await askOverlayPermission(context, window);
      return;
    }
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          caps.pip ? l10n.miniPlayerUnavailable : l10n.pictureInPictureFallback,
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      // Sauvegarde immédiate de la position au basculement en arrière-plan.
      // La lecture audio continue (exigence), mais la position est jalonnée
      // tout de suite : si le système tue le processus, rien n'est perdu
      // depuis le dernier enregistrement automatique.
      final service = ref.read(playbackServiceProvider);
      unawaited(service.saveCurrentPosition());
    }
  }

  void _startHideTimer() {
    final playback = ref.read(playbackStateProvider);
    // Une image se regarde d'un coup, ses commandes servent tout de suite :
    // elle garde sa barre. Un document se lit longtemps sans rien toucher, et
    // la barre y mangeait le bas de l'écran en permanence — ce qui se voit
    // surtout sur un téléphone, où la place manque.
    if (!playback.hasFile || playback.mediaType == MediaType.image) return;
    _hideTimer?.cancel();
    // Un peu plus long pour un document : s'effacer en quatre secondes y
    // serait aussi gênant que ne jamais s'effacer. Et seul un toucher la
    // rappelle — faire défiler ne compte pas comme une activité.
    final delai = playback.isDocument
        ? const Duration(seconds: 5)
        : const Duration(seconds: 4);
    _hideTimer = Timer(delai, () {
      if (mounted) setState(() => _controlsVisible = false);
    });
  }

  /// Vrai quand les barres de contrôle sont à l'écran.
  ///
  /// Sans fichier, ou sur une image, elles restent. Sur une vidéo comme sur
  /// un document, elles suivent [_controlsVisible] — et jamais tant que
  /// l'écran est verrouillé.
  bool _barsShown(PlaybackState playback) {
    if (_isLocked) return false;
    if (!playback.hasFile || playback.mediaType == MediaType.image) return true;
    return _controlsVisible;
  }

  /// Point et instant de la pression en cours sur un document.
  Offset? _documentTapOrigin;
  Duration _documentTapAt = Duration.zero;

  /// Au-delà, le doigt a glissé : c'est un défilement, pas un toucher.
  static const double _documentTapSlop = 18;

  /// Au-delà, c'est un appui long — une sélection de texte, pas un toucher.
  static const Duration _documentTapTime = Duration(milliseconds: 350);

  void _onDocumentPointerDown(PointerDownEvent event) {
    _documentTapOrigin = event.position;
    _documentTapAt = event.timeStamp;
  }

  /// Un toucher bref et immobile sur un document : la barre revient, ou s'en
  /// va.
  ///
  /// C'est le seul geste qui la rappelle. Faire défiler ou zoomer déplace le
  /// doigt et ne compte donc pas — sans quoi la barre reviendrait sans cesse
  /// pendant la lecture, précisément là où elle gêne.
  ///
  /// Lu sur les événements bruts, et non par un détecteur de gestes : le
  /// document capte lui-même défilement, zoom et sélection, et le toucher
  /// simple n'arrivait pas toujours jusqu'au détecteur de la scène.
  void _onDocumentPointerUp(PointerUpEvent event) {
    final origin = _documentTapOrigin;
    _documentTapOrigin = null;
    if (origin == null) return;
    final moved = (event.position - origin).distance;
    final held = event.timeStamp - _documentTapAt;
    if (moved > _documentTapSlop || held > _documentTapTime) return;
    _toggleControls();
  }

  void _toggleControls() {
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile) return;
    if (_isLocked) {
      setState(() {
        _showUnlockPill = true;
        _startUnlockPillTimer();
      });
      return;
    }
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _startHideTimer();
  }

  /// Tap simple n'importe où sur la scène.
  ///
  /// Fidèle au bureau, où un clic sur un média audio/vidéo chargé et sans
  /// erreur bascule directement lecture/pause (`canToggleByClick`). Un écran
  /// tactile n'a pas de survol pour rappeler les barres : le tap qui met en
  /// lecture/pause les révèle aussi, et elles se masquent d'elles-mêmes.
  ///
  /// Sur un document, une image ou l'accueil — qui ne « jouent » pas — le tap
  /// affiche/masque les contrôles comme avant, sans jamais lancer la lecture.
  void _onStageTap() {
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile) return;
    if (_isLocked) {
      setState(() {
        _showUnlockPill = true;
        _startUnlockPillTimer();
      });
      return;
    }
    // Le réglage « Un toucher met en pause » éteint, le toucher ne fait que
    // rappeler les commandes : la lecture continue.
    final canToggleByClick = playback.status != PlaybackStatus.error &&
        playback.mediaType.isAv &&
        ref.read(preferencesProvider).tapToPause;
    if (canToggleByClick) {
      ref.dispatch(const TogglePlay());
      setState(() => _controlsVisible = true);
      _startHideTimer();
      return;
    }
    // Un document a son propre lecteur de toucher, posé sur sa surface : le
    // traiter ici aussi basculerait la barre deux fois, donc pas du tout.
    if (playback.isDocument) return;
    _toggleControls();
  }

  void _onPanStart(DragStartDetails details, BoxConstraints constraints) {
    if (_isLocked) return;
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile || !playback.mediaType.isAv) return;
    _gestureStartX = details.localPosition.dx;
    _gestureStartY = details.localPosition.dy;
    _gestureType = _DragGestureType.none;
    _scrubOffset = Duration.zero;
  }

  void _onPanUpdate(DragUpdateDetails details, BoxConstraints constraints) {
    if (_isLocked) return;
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile || !playback.mediaType.isAv) return;

    final dx = details.localPosition.dx - _gestureStartX;
    final dy = details.localPosition.dy - _gestureStartY;
    final width = constraints.maxWidth;

    if (_gestureType == _DragGestureType.none) {
      // Détermination du type de geste
      if (dx.abs() > 20 && dx.abs() > dy.abs()) {
        _gestureType = _DragGestureType.scrub;
      } else if (dy.abs() > 20) {
        if (_gestureStartX < width * 0.4) {
          _gestureType = _DragGestureType.brightness;
        } else if (_gestureStartX > width * 0.6) {
          _gestureType = _DragGestureType.volume;
        }
      }
    }

    if (_gestureType == _DragGestureType.brightness) {
      final delta = -details.delta.dy / 250.0;
      setState(() {
        _screenBrightness = (_screenBrightness + delta).clamp(0.05, 1.0);
        _showBrightnessOsd = true;
      });
      _brightnessTimer?.cancel();
      _brightnessTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _showBrightnessOsd = false);
      });
    } else if (_gestureType == _DragGestureType.volume) {
      // Échelle de volume de 0% à 200% (boost audio matériel OMNIA)
      final delta = (-details.delta.dy / 250.0) * 100.0;
      final newVolume = (playback.volume + delta).clamp(PlaybackState.minVolume, PlaybackState.maxVolume);
      ref.dispatch(SetVolume(newVolume));
      setState(() {
        _showVolumeOsd = true;
      });
      _volumeTimer?.cancel();
      _volumeTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) setState(() => _showVolumeOsd = false);
      });
    } else if (_gestureType == _DragGestureType.scrub) {
      final duration = playback.duration;
      if (duration > Duration.zero) {
        final scrubFraction = (dx / width) * 90; // jusqu'à 90s par balayage
        final newOffset = Duration(seconds: scrubFraction.round());
        final targetMs = (playback.position.inMilliseconds + newOffset.inMilliseconds)
            .clamp(0, duration.inMilliseconds);
        setState(() {
          _scrubOffset = newOffset;
          _scrubTarget = Duration(milliseconds: targetMs);
          _showScrubOsd = true;
        });
      }
    }
  }

  void _onPanEnd(DragEndDetails details) {
    if (_isLocked) return;
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile || !playback.mediaType.isAv) return;

    if (_gestureType == _DragGestureType.scrub && _showScrubOsd) {
      ref.dispatch(SeekAbsolute(_scrubTarget));
      setState(() {
        _showScrubOsd = false;
      });
    }
    _gestureType = _DragGestureType.none;
  }

  void _triggerDoubleTap(TapDownDetails details, double width) {
    if (_isLocked) return;
    final playback = ref.read(playbackStateProvider);
    if (!playback.hasFile || !playback.mediaType.isAv) return;
    if (details.localPosition.dx < width * 0.35) {
      ref.dispatch(const SeekRelative(-10));
      setState(() => _showDoubleTapLeft = true);
      _doubleTapAnimTimer?.cancel();
      _doubleTapAnimTimer = Timer(const Duration(milliseconds: 650), () {
        if (mounted) setState(() => _showDoubleTapLeft = false);
      });
    } else if (details.localPosition.dx > width * 0.65) {
      ref.dispatch(const SeekRelative(10));
      setState(() => _showDoubleTapRight = true);
      _doubleTapAnimTimer?.cancel();
      _doubleTapAnimTimer = Timer(const Duration(milliseconds: 650), () {
        if (mounted) setState(() => _showDoubleTapRight = false);
      });
    } else if (ref.read(preferencesProvider).tapToPause) {
      ref.dispatch(const TogglePlay());
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final playback = ref.watch(playbackStateProvider);

    // L'affichage à l'écran partagé n'est pas monté sur mobile : un refus y
    // passerait inaperçu, et c'est ce qui faisait croire à un bouton mort. Le
    // bandeau, lui, s'affiche toujours — barre de contrôles visible ou non.
    ref.listen<OsdMessage?>(osdProvider, (_, message) {
      if (message is OsdMiniPlayerUnavailable) {
        unawaited(_announceMiniPlayerUnavailable());
      }
    });

    // L'écran reste allumé tant qu'une vidéo joue avec son image, et
    // seulement là — rien ne le faisait sur le téléphone, et il s'éteignait
    // en plein film. Écoutée sans l'image, la vidéo laisse le téléphone se
    // mettre en veille : c'est tout l'intérêt. « Toujours au premier plan »
    // garde l'écran allumé dans tous les cas.
    ref.listen<WakeNeed>(
      playbackStateProvider.select(
        (s) => s.alwaysOnTop ? WakeNeed.display : wakeNeedFor(s),
      ),
      (_, need) => ref.read(screenWakeProvider).setNeed(need),
    );

    // Réinitialise la luminosité et déverrouille l'écran à l'ouverture d'un nouveau fichier
    ref.listen<String?>(
      playbackStateProvider.select((s) => s.file?.path),
      (previous, next) {
        if (previous != next) {
          setState(() {
            _screenBrightness = 1.0;
            _controlsVisible = true;
            _isHolding2x = false;
            _isLocked = false;
          });
          _startHideTimer();
        }
      },
    );
    final l10n = AppLocalizations.of(context);
    final isPanelVisible = ref.watch(panelStateProvider.select((s) => s.visible));
    final isMini = playback.miniPlayer;

    // Rien d'ouvert : c'est l'accueil et ses quatre onglets. Le lecteur ne
    // prend tout l'écran que lorsqu'il a quelque chose à montrer, et rend la
    // main à l'accueil quand on ferme le média.
    // Lecteur réduit (retour du 21 décembre) : le son continue, l'accueil
    // revient, avec son bandeau « en cours de lecture ».
    if ((!playback.hasFile || playerHiddenBehindHome(playback)) && !isMini) {
      return const HomeShell();
    }

    return PopScope(
      // Un son, ou une vidéo écoutée sans l'image : le retour mène à l'accueil
      // et le son continue, comme dans tout lecteur de musique. Le reste garde
      // le retour d'Android.
      canPop: !playback.soundOnlySession,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.dispatch(const MinimizePlayer());
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: _systemBarsOverMedia(context, isPanelVisible),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final isLandscape = constraints.maxWidth > constraints.maxHeight;

              // RÈGLES DE DISPOSITION D'OMNIA (selon les directives exactes) :
              // 1. En mini-lecteur (Android) : la barre latérale/liste est TOUJOURS en dessous.
              // 2. En mode normal :
              //    - Si écran couché en largeur (Paysage) : la barre latérale est à GAUCHE.
              //    - Si écran debout (Portrait) : la barre latérale est EN DESSOUS.
              if (isMini) {
                return Column(
                  children: [
                    Expanded(
                      child: _buildStageAndControls(
                        context,
                        constraints,
                        playback,
                        colors,
                        l10n,
                        isLandscape,
                        isPanelVisible,
                      ),
                    ),
                    if (isPanelVisible)
                      MobileBottomPlaylist(available: constraints.maxHeight),
                  ],
                );
              }

              if (isLandscape) {
                // Mode Paysage couché : Barre latérale à GAUCHE
                return Row(
                  children: [
                    if (isPanelVisible)
                      const SizedBox(
                        width: 290,
                        child: SidePanel(drawer: false),
                      ),
                    Expanded(
                      child: _buildStageAndControls(
                        context,
                        constraints,
                        playback,
                        colors,
                        l10n,
                        isLandscape,
                        isPanelVisible,
                      ),
                    ),
                  ],
                );
              }

              // Mode Portrait debout : Barre latérale EN DESSOUS
              return Column(
                children: [
                  Expanded(
                    child: _buildStageAndControls(
                      context,
                      constraints,
                      playback,
                      colors,
                      l10n,
                      isLandscape,
                      isPanelVisible,
                    ),
                  ),
                  // Le tiroir prend la part de l'écran que l'utilisateur lui a
                  // réglée au doigt : la hauteur se mesure sur ce que la scène et
                  // lui se partagent, et non sur l'écran entier.
                  if (isPanelVisible)
                    MobileBottomPlaylist(available: constraints.maxHeight),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Barres du système sur l'écran de lecture : icônes claires sur le voile
  /// sombre du haut. En bas, en portrait, la liste de lecture suit le thème
  /// de l'interface, et les icônes avec elle.
  SystemUiOverlayStyle _systemBarsOverMedia(BuildContext context, bool isPanelVisible) {
    final portrait = MediaQuery.orientationOf(context) == Orientation.portrait;
    final lightUi = Theme.of(context).brightness == Brightness.light;
    final darkNavigationIcons = isPanelVisible && portrait && lightUi;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarIconBrightness:
          darkNavigationIcons ? Brightness.dark : Brightness.light,
    );
  }

  /// Le thème de tout ce qui se pose sur le média : toujours sombre.
  static final ThemeData _overMediaTheme = buildOmniaTheme(Brightness.dark);

  Widget _buildStageAndControls(
    BuildContext context,
    BoxConstraints constraints,
    PlaybackState playback,
    // Les couleurs de l'interface ne servent pas ici : voir plus bas.
    OmniaColors _,
    AppLocalizations l10n,
    bool isLandscape,
    bool isPanelVisible,
  ) {
    // Les commandes flottent sur l'image, posées sur des voiles noirs : elles
    // restent sombres en thème clair comme en thème mixte. Sans cela, leurs
    // textes passaient au foncé sur le voile, illisibles. La scène, elle,
    // suit le thème (voir [_buildStage]).
    const colors = OmniaColors.dark;
    final bool enableAvGestures = playback.hasFile && playback.mediaType.isAv;

    return Theme(
      data: _overMediaTheme,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: playback.hasFile ? _onStageTap : null,
        onDoubleTapDown: enableAvGestures
            ? (details) => _triggerDoubleTap(details, constraints.maxWidth)
            : null,
        onLongPressStart: enableAvGestures ? _onLongPressStart : null,
        onLongPressEnd: enableAvGestures ? _onLongPressEnd : null,
        onLongPressCancel: enableAvGestures ? _onLongPressCancel : null,
        onPanStart: enableAvGestures
            ? (details) => _onPanStart(details, constraints)
            : null,
        onPanUpdate: enableAvGestures
            ? (details) => _onPanUpdate(details, constraints)
            : null,
        onPanEnd: enableAvGestures ? _onPanEnd : null,
        child: Stack(
          children: [
            // Surface média (AbsorbPointer quand verrouillé pour bloquer les gestes internes)
            Positioned.fill(
              child: AbsorbPointer(
                absorbing: _isLocked,
                // Le toucher d'un document se lit ici, sur sa surface même —
                // voir [_onDocumentPointerUp]. L'écouteur ne retire rien au
                // document : il regarde passer les événements.
                child: Listener(
                  // Opaque : le toucher compte aussi là où le document ne peint
                  // rien — ses marges, ou sa surface pendant qu'il se charge.
                  behavior: HitTestBehavior.opaque,
                  onPointerDown:
                      playback.isDocument ? _onDocumentPointerDown : null,
                  onPointerUp: playback.isDocument ? _onDocumentPointerUp : null,
                  onPointerCancel: playback.isDocument
                      ? (_) => _documentTapOrigin = null
                      : null,
                  child: _buildStage(playback),
                ),
              ),
            ),

            // Indicateur de maintien 2x
            if (_isHolding2x && !_isLocked)
              Positioned(
                top: 54,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: colors.projector, width: 1.5),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.fast_forward_rounded, color: colors.projector, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          '2x Vitesse rapide',
                          style: TextStyle(
                            fontFamily: OmniaFonts.ui,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                            color: colors.screen,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            // Ligne de diagnostic du décodage, allumée dans les paramètres.
            // Posée en haut à gauche, sous la barre d'état : elle ne recouvre ni
            // les commandes ni les sous-titres.
            if (ref.watch(preferencesProvider).showDecoderInfo &&
                playback.showsVideo &&
                !_isLocked)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 8,
                left: 12,
                child: const IgnorePointer(child: DecoderInfoOverlay()),
              ),

            // Filtre de luminosité logicielle (actif UNIQUEMENT sur la vidéo pour ne jamais assombrir documents ou images)
            if (_screenBrightness < 1.0 && playback.mediaType == MediaType.video)
              Positioned.fill(
                child: IgnorePointer(
                  child: Container(
                    color: Colors.black.withValues(
                      alpha: (1.0 - _screenBrightness).clamp(0.0, 0.9),
                    ),
                  ),
                ),
              ),

            // OSD Luminosité (Gauche)
            if (_showBrightnessOsd && !_isLocked && playback.hasFile && playback.mediaType.isAv)
              Positioned(
                left: 24,
                top: constraints.maxHeight / 2 - 60,
                child: _buildOsdPill(
                  icon: Icons.brightness_6_rounded,
                  label: '${(_screenBrightness * 100).round()}%',
                  progress: _screenBrightness,
                  colors: colors,
                ),
              ),

            // OSD Volume (Droite) — Supporte l'échelle jusqu'à 200% (boost audio)
            if (_showVolumeOsd && !_isLocked && playback.hasFile && playback.mediaType.isAv)
              Positioned(
                right: 24,
                top: constraints.maxHeight / 2 - 60,
                child: _buildOsdPill(
                  icon: playback.volume == 0
                      ? Icons.volume_off_rounded
                      : (playback.volume > 100 ? Icons.volume_up_rounded : Icons.volume_down_rounded),
                  label: '${playback.volume.round()}%',
                  progress: (playback.volume / PlaybackState.maxVolume).clamp(0.0, 1.0),
                  colors: colors,
                  boost: playback.volume > 100,
                ),
              ),

            // OSD Scrubbing (Centre)
            if (_showScrubOsd && !_isLocked && playback.hasFile && playback.mediaType.isAv)
              Center(
                child: _buildScrubOsd(playback, colors),
              ),

            // Animation visuelle de saut rapide gauche (-10s)
            if (_showDoubleTapLeft && !_isLocked && playback.hasFile && playback.mediaType.isAv)
              Positioned(
                left: 40,
                top: constraints.maxHeight / 2 - 40,
                child: _buildDoubleTapIndicator(Icons.replay_10_rounded, '-10 s', colors),
              ),

            // Animation visuelle de saut rapide droite (+10s)
            if (_showDoubleTapRight && !_isLocked && playback.hasFile && playback.mediaType.isAv)
              Positioned(
                right: 40,
                top: constraints.maxHeight / 2 - 40,
                child: _buildDoubleTapIndicator(Icons.forward_10_rounded, '+10 s', colors),
              ),

            // Barres de contrôle superposées.
            //
            // Sur une image elles restent : on la regarde d'un coup, et ses
            // commandes servent tout de suite. Sur un document elles s'effacent
            // comme sur une vidéo — la condition disait l'inverse, « toujours
            // visibles », si bien que le minuteur d'effacement tournait pour
            // rien et que la barre mangeait le bas de l'écran en permanence.
            Positioned.fill(
              child: AbsorbPointer(
                absorbing: _isLocked,
                child: AnimatedOpacity(
                  key: const ValueKey('player-bars'),
                  opacity: _barsShown(playback) ? 1.0 : 0.0,
                  duration: const Duration(milliseconds: 250),
                  child: IgnorePointer(
                    ignoring: !_barsShown(playback),
                    child: SafeArea(
                      // Toucher une barre la garde : sans cela elle s'effaçait
                      // sous le doigt, au milieu d'une série de pages tournées.
                      // L'écouteur ne reçoit que ce qui atteint une barre — le
                      // vide entre les deux reste au document.
                      child: Listener(
                        onPointerDown: (_) {
                          if (_controlsVisible) _startHideTimer();
                        },
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            // Barre supérieure (Retour, Titre, Rotation, Playlist, OMNIA Connect, Verrou, PiP)
                            _buildTopBar(playback, colors, isLandscape, isPanelVisible),

                            // Barre inférieure contextuelle (Vidéo, Document, ou Image)
                            _buildBottomControls(playback, colors, l10n),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),

            // Languette latérale gauche (PanelEdgeTab) pour ouvrir la barre latérale / playlist
            if (!isPanelVisible && !_isLocked)
              const Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Center(child: PanelEdgeTab()),
              ),

            // Quand l'écran est verrouillé : barrière tactile totale absorbante
            // Tout tap n'importe où sur l'écran affiche le widget de déverrouillage
            if (_isLocked)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    setState(() {
                      _showUnlockPill = true;
                      _startUnlockPillTimer();
                    });
                  },
                  child: const SizedBox.expand(),
                ),
              ),

            // Bouton flottant de déverrouillage écran (seul élément interactif quand verrouillé)
            if (_isLocked && _showUnlockPill)
              Positioned(
                top: 60,
                left: 20,
                child: InkWell(
                  onTap: () {
                    setState(() {
                      _isLocked = false;
                      _showUnlockPill = false;
                      _controlsVisible = true;
                      _startHideTimer();
                    });
                  },
                  borderRadius: BorderRadius.circular(24),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.88),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: colors.projector, width: 1.5),
                      boxShadow: [
                        BoxShadow(
                          color: colors.projector.withValues(alpha: 0.35),
                          blurRadius: 12,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.lock_open_rounded, color: colors.projector, size: 18),
                        const SizedBox(width: 8),
                        Text(
                          'Déverrouiller l’écran',
                          style: TextStyle(
                            color: colors.screen,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildStage(PlaybackState playback) {
    // La scène suit le thème de l'interface — sombre, clair ou mixte —, et
    // non celui, toujours sombre, des commandes posées dessus.
    return Theme(data: Theme.of(context), child: const Stage());
  }

  Future<void> _triggerPip(PlaybackState playback) async {
    // Le passage en Picture-in-Picture est demandé par le service de lecture
    // (_enterMiniPlayer), une seule fois et seulement à l'entrée. Le refaire
    // ici — y compris quand l'utilisateur sort du mini-lecteur — remettait la
    // fenêtre flottante en place au moment même où il voulait la quitter :
    // c'est ce qui donnait l'impression que le bouton n'a aucun effet.
    ref.dispatch(const ToggleMiniPlayer());
  }

  Widget _buildTopBar(
    PlaybackState playback,
    OmniaColors colors,
    bool isLandscape,
    bool isPanelVisible,
  ) {
    if (!playback.hasFile) {
      // Barre supérieure sur l'accueil : Logo, Titre, OMNIA Connect et Paramètres en haut à droite (SANS bouton retour)
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        decoration: BoxDecoration(
          color: colors.curtain.withValues(alpha: 0.95),
          border: Border(bottom: BorderSide(color: colors.seam)),
        ),
        child: Row(
          children: [
            const OmniaWordmark(size: 18),
            const Spacer(),
            OmniaIconButton(
              icon: Icons.wifi_tethering_rounded,
              tooltip: 'OMNIA Connect',
              onPressed: () => OmniaConnectModal.show(context),
            ),
            const SizedBox(width: 4),
            OmniaIconButton(
              icon: Icons.settings_rounded,
              tooltip: 'Paramètres',
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SettingsOverlay(standalone: true),
                  ),
                );
              },
            ),
          ],
        ),
      );
    }

    // Barre supérieure lors de la lecture d'un fichier : Retour vers l'accueil, Titre, Rotation, Paramètres
    //
    // Posée sur l'image, elle doit rester lisible quelle que soit l'image —
    // un ciel blanc, une page de PDF — et quel que soit le thème : chaque
    // bouton a sa pastille sombre et une icône blanche, le titre son ombre,
    // et le voile descend plus bas.
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.black.withValues(alpha: 0.78),
            Colors.black.withValues(alpha: 0.38),
            Colors.transparent,
          ],
          stops: const [0, 0.6, 1],
        ),
      ),
      child: Row(
        children: [
          // Un son continue derrière l'accueil ; le reste se ferme.
          _OverMediaButton(
            icon: Icons.arrow_back_rounded,
            tooltip: playback.soundOnlySession
                ? AppLocalizations.of(context).playerMinimize
                : AppLocalizations.of(context).mediaClose,
            onPressed: () => ref.dispatch(
              playback.soundOnlySession ? const MinimizePlayer() : const Stop(),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              playback.file?.name ?? 'OMNIA',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: OmniaFonts.ui,
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: Colors.white,
                shadows: [Shadow(color: Color(0xA6000000), blurRadius: 8)],
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Écouter sans l'image : un toucher, et le téléphone peut se
          // verrouiller sans arrêter le son.
          if (playback.hasVideo) ...[
            _OverMediaButton(
              icon: playback.audioOnly ? Icons.videocam_rounded : Icons.headphones_rounded,
              tooltip: playback.audioOnly
                  ? AppLocalizations.of(context).audioOnlyShowPicture
                  : AppLocalizations.of(context).audioOnlyListen,
              onPressed: () => ref.dispatch(const ToggleAudioOnly()),
            ),
            const SizedBox(width: 6),
          ],
          if (playback.showsVideo) ...[
            _OverMediaButton(
              icon: Icons.picture_in_picture_alt_rounded,
              tooltip: 'Mode flottant (PiP)',
              onPressed: () => _triggerPip(playback),
            ),
            const SizedBox(width: 6),
          ],
          _OverMediaButton(
            icon: Icons.settings_rounded,
            tooltip: 'Paramètres',
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const SettingsOverlay(standalone: true),
                ),
              );
            },
          ),
          const SizedBox(width: 6),
          // Le même menu qu'à l'accueil, au même endroit : ouvrir un
          // fichier, ouvrir un dossier, tourner l'écran — sur un document
          // comme sur une vidéo.
          const _OverMediaPuck(child: HomeMenuButton(color: Colors.white)),
        ],
      ),
    );
  }

  Widget _buildBottomControls(PlaybackState playback, OmniaColors colors, AppLocalizations l10n) {
    if (!playback.hasFile) {
      return const SizedBox.shrink();
    }
    if (playback.isDocument) {
      return const DocumentBar();
    }
    if (playback.mediaType == MediaType.image) {
      return const ImageBar();
    }

    // Vidéo et Audio
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Colors.black.withValues(alpha: 0.8), Colors.transparent],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Barre de progression
          BeamProgressBar(
            progress: playback.progress,
            duration: playback.duration,
            onSeek: (pos) => ref.dispatch(SeekAbsolute(pos)),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              OmniaIconButton(
                icon: Icons.replay_10_rounded,
                onPressed: () => ref.dispatch(const SeekRelative(-10)),
              ),
              OmniaIconButton(
                icon: Icons.skip_previous_rounded,
                onPressed: () => ref.dispatch(const PreviousFile()),
              ),
              OmniaIconButton(
                icon: playback.status == PlaybackStatus.playing
                    ? Icons.pause_circle_filled_rounded
                    : Icons.play_circle_filled_rounded,
                size: 52,
                iconSize: 42,
                active: true,
                onPressed: () => ref.dispatch(const TogglePlay()),
              ),
              OmniaIconButton(
                icon: Icons.skip_next_rounded,
                onPressed: () => ref.dispatch(const NextFile()),
              ),
              OmniaIconButton(
                icon: Icons.forward_10_rounded,
                onPressed: () => ref.dispatch(const SeekRelative(10)),
              ),
              OmniaIconButton(
                icon: Icons.more_vert_rounded,
                tooltip: 'Options de lecture',
                onPressed: () => _showPlaybackOptionsMenu(context, playback, colors, l10n),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // Ligne secondaire : timecode et sélecteur de vitesse rapide
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '${playback.position.inMinutes}:${(playback.position.inSeconds % 60).toString().padLeft(2, '0')} / ${playback.duration.inMinutes}:${(playback.duration.inSeconds % 60).toString().padLeft(2, '0')}',
                  style: TextStyle(
                    fontFamily: OmniaFonts.mono,
                    fontSize: 12,
                    color: colors.dust,
                  ),
                ),
                InkWell(
                  onTap: () => _showSpeedSelector(context, playback, colors),
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: colors.velvet.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: colors.seam),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.speed_rounded, color: colors.projector, size: 14),
                        const SizedBox(width: 4),
                        Text(
                          '${playback.speed.toStringAsFixed(playback.speed == playback.speed.roundToDouble() ? 0 : 2)}x',
                          style: TextStyle(
                            fontFamily: OmniaFonts.mono,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: colors.screen,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showPlaybackOptionsMenu(
    BuildContext context,
    PlaybackState playback,
    OmniaColors _,
    AppLocalizations l10n,
  ) {
    // Une feuille suit le thème de l'interface, et non celui, toujours
    // sombre, des commandes posées sur le média.
    final colors = context.colors;
    final isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.78,
          ),
          decoration: BoxDecoration(
            color: colors.curtain,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border.all(color: colors.seam),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 12),
                // Poignée de tirage
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.dust.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
                  child: Row(
                    children: [
                      Icon(Icons.tune_rounded, color: colors.projector, size: 20),
                      const SizedBox(width: 10),
                      Text(
                        'Options de lecture',
                        style: TextStyle(
                          fontFamily: OmniaFonts.ui,
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                          color: colors.screen,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: colors.dust, size: 20),
                        onPressed: () => Navigator.of(sheetContext).pop(),
                      ),
                    ],
                  ),
                ),
                Divider(color: colors.seam, height: 1),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    children: [
                      // Paramètres OMNIA
                      ListTile(
                        leading: Icon(Icons.settings_outlined, color: colors.projector),
                        title: Text('Paramètres OMNIA', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text('Général, lecture, réseau et interface', style: TextStyle(color: colors.dust, fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => const SettingsOverlay(standalone: true)),
                          );
                        },
                      ),

                      // OMNIA Connect (Projection & Télécommande)
                      ListTile(
                        leading: Icon(Icons.wifi_tethering_rounded, color: colors.projector),
                        title: Text('OMNIA Connect (Zero-Internet)', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text('Scanner QR Code, télécommande et projection PC', style: TextStyle(color: colors.dust, fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          OmniaConnectModal.show(context);
                        },
                      ),

                      // Mode flottant (PiP)
                      ListTile(
                        leading: Icon(Icons.picture_in_picture_alt_rounded, color: colors.projector),
                        title: Text('Mode flottant (Picture-in-Picture)', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text('Continuer la lecture par-dessus d’autres applications', style: TextStyle(color: colors.dust, fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _triggerPip(playback);
                        },
                      ),

                      // Écouter sans l'image
                      if (playback.hasVideo)
                        ListTile(
                          leading: Icon(Icons.headphones_rounded, color: colors.projector),
                          title: Text(l10n.audioOnlyListen, style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          subtitle: Text(l10n.audioOnlyHint, style: TextStyle(color: colors.dust, fontSize: 12)),
                          trailing: Switch(
                            value: playback.audioOnly,
                            onChanged: (_) {
                              Navigator.of(sheetContext).pop();
                              ref.dispatch(const ToggleAudioOnly());
                            },
                          ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            ref.dispatch(const ToggleAudioOnly());
                          },
                        ),

                      // Pivoter l'écran
                      ListTile(
                        leading: Icon(Icons.screen_rotation_rounded, color: colors.projector),
                        title: Text('Pivoter l\'écran', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text(isLandscape ? 'Basculer en mode Portrait' : 'Basculer en mode Paysage', style: TextStyle(color: colors.dust, fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _toggleScreenOrientation(isLandscape);
                        },
                      ),

                      // Verrouiller l'écran
                      ListTile(
                        leading: Icon(Icons.lock_outline_rounded, color: colors.projector),
                        title: Text('Verrouiller l’écran tactile', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text('Bloque les gestes accidentels pendant le visionnage', style: TextStyle(color: colors.dust, fontSize: 12)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          setState(() {
                            _isLocked = true;
                            _controlsVisible = false;
                            _showUnlockPill = true;
                            _startUnlockPillTimer();
                          });
                        },
                      ),

                      Divider(color: colors.seam),

                      // Vitesse de lecture
                      ListTile(
                        leading: Icon(Icons.speed_rounded, color: colors.projector),
                        title: Text('Vitesse de lecture', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        trailing: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: colors.projector.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${formatSpeed(playback.speed)}×',
                            style: TextStyle(color: colors.projector, fontWeight: FontWeight.bold, fontFamily: OmniaFonts.mono),
                          ),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _showSpeedSelector(context, playback, colors);
                        },
                      ),

                      // Fin du fichier : enchaîner, répéter, boucler le dossier
                      // ou s'arrêter, sans passer par les paramètres de
                      // l'application (retour du 30 décembre).
                      if (playback.mediaType.isAv)
                        ListTile(
                          leading: Icon(endModeIcon(playback.endMode), color: colors.projector),
                          title: Text(l10n.endModeLabel, style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          trailing: Text(
                            endModeLabel(l10n, playback.endMode),
                            style: TextStyle(color: colors.dust, fontSize: 13),
                          ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showEndModeSelector(context, playback);
                          },
                        ),

                      // Format d'image / Aspect Ratio
                      ListTile(
                        leading: Icon(Icons.aspect_ratio_rounded, color: colors.projector),
                        title: Text('Format d’image', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        trailing: Text(
                          _aspectModeLabel(playback.aspectMode),
                          style: TextStyle(color: colors.dust, fontSize: 13),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          _showAspectModeSelector(context, playback, colors);
                        },
                      ),

                      // Pistes audio
                      // Toujours là sur un son ou une vidéo : on ne le
                      // voyait qu'avec des pistes déjà annoncées.
                      if (playback.mediaType.isAv)
                        ListTile(
                          leading: Icon(Icons.audiotrack_rounded, color: colors.projector),
                          title: Text('Piste audio', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          trailing: Text(
                            playback.audioTracks.firstWhereOrNull((t) => t.id == playback.audioTrackId)?.label ??
                                (playback.audioTracks.length == 1 ? playback.audioTracks.first.label : 'Auto'),
                            style: TextStyle(color: colors.dust, fontSize: 13),
                          ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showAudioTrackSelector(context, playback, colors);
                          },
                        ),

                      // Sous-titres
                      // Toujours là sur une vidéo : sans sous-titres intégrés,
                      // on peut en charger depuis un fichier.
                      if (playback.hasVideo)
                        ListTile(
                          leading: Icon(Icons.subtitles_rounded, color: colors.projector),
                          title: Text('Sous-titres', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          trailing: Text(
                            playback.subtitleTracks.firstWhereOrNull((t) => t.id == playback.subtitleTrackId)?.label ?? 'Désactivés',
                            style: TextStyle(color: colors.dust, fontSize: 13),
                          ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showSubtitleTrackSelector(context, playback, colors);
                          },
                        ),

                      // Rotation vidéo 90°
                      ListTile(
                        leading: Icon(Icons.rotate_right_rounded, color: colors.projector),
                        title: Text('Rotation vidéo (90°)', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          ref.dispatch(const RotateVideo());
                        },
                      ),

                      // Capture d'écran (Image)
                      ListTile(
                        leading: Icon(Icons.camera_alt_outlined, color: colors.projector),
                        title: Text('Prendre une capture d’écran', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          ref.dispatch(const TakeScreenshot());
                        },
                      ),

                      // Minuterie de sommeil : une pause dans un moment, ou à
                      // la fin du fichier.
                      if (playback.mediaType.isAv)
                        ListTile(
                          leading: Icon(Icons.bedtime_outlined, color: colors.projector),
                          title: Text(l10n.sleepTimer, style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          trailing: Text(
                            sleepTimerLabel(l10n, playback),
                            style: TextStyle(color: playback.sleepTimerActive ? colors.projector : colors.dust, fontSize: 13),
                          ),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            _showSleepTimerSelector(context, playback);
                          },
                        ),

                      // Boucle A-B
                      ListTile(
                        leading: Icon(Icons.repeat_rounded, color: colors.projector),
                        title: Text('Boucle A-B', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        subtitle: Text(
                          playback.loopA != null
                              ? (playback.loopB != null ? 'Boucle active (A-B)' : 'Point A défini')
                              : 'Définir un intervalle répété',
                          style: TextStyle(color: colors.dust, fontSize: 12),
                        ),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          ref.dispatch(const CycleAbLoop());
                        },
                      ),

                      Divider(color: colors.seam),

                      // Créer un fichier audio à partir de la vidéo
                      // (retour du 21 décembre : le bouton n'était pas trouvé).
                      if (playback.mediaType == MediaType.video &&
                          playback.file != null &&
                          !playback.file!.path.startsWith('http') &&
                          !isContentUri(playback.file!.path))
                        ListTile(
                          leading: Icon(Icons.audio_file_rounded, color: colors.projector),
                          title: Text(l10n.extractAudioTitle, style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                          subtitle: Text(l10n.extractAudioHint, style: TextStyle(color: colors.dust, fontSize: 12)),
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            ref.dispatch(ExtractAudio(playback.file!.path));
                          },
                        ),

                      // Fermer le média
                      ListTile(
                        leading: Icon(Icons.stop_circle_outlined, color: colors.projector),
                        title: Text(l10n.mediaClose, style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          ref.dispatch(const Stop());
                        },
                      ),

                      Divider(color: colors.seam),

                      // Ouvrir un fichier
                      ListTile(
                        leading: Icon(Icons.file_open_rounded, color: colors.projector),
                        title: Text('Ouvrir un fichier...', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          pickAndOpenFile(ref);
                        },
                      ),

                      // Ouvrir un dossier
                      ListTile(
                        leading: Icon(Icons.folder_open_rounded, color: colors.projector),
                        title: Text('Ouvrir un dossier...', style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.ui, fontWeight: FontWeight.w600)),
                        onTap: () {
                          Navigator.of(sheetContext).pop();
                          pickAndOpenFolder(ref);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String _aspectModeLabel(AspectMode mode) => switch (mode) {
        AspectMode.auto => 'Auto',
        AspectMode.wide => '16:9',
        AspectMode.standard => '4:3',
        AspectMode.fill => 'Remplir',
      };

  void _showAspectModeSelector(BuildContext context, PlaybackState playback, OmniaColors _) {
    final colors = context.colors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Format d’image', style: TextStyle(color: colors.screen, fontWeight: FontWeight.bold, fontSize: 16)),
              ),
              Divider(color: colors.seam, height: 1),
              ...AspectMode.values.map((mode) {
                final isSelected = playback.aspectMode == mode;
                return ListTile(
                  title: Text(_aspectModeLabel(mode), style: TextStyle(color: isSelected ? colors.projector : colors.screen, fontWeight: isSelected ? FontWeight.bold : FontWeight.normal)),
                  trailing: isSelected ? Icon(Icons.check_rounded, color: colors.projector) : null,
                  onTap: () {
                    ref.dispatch(SetAspectMode(mode));
                    Navigator.of(ctx).pop();
                  },
                );
              }),
            ],
          ),
        );
      },
    );
  }

  /// Un en-tête de feuille : une icône et un titre.
  Widget _sheetTitle(OmniaColors colors, IconData icon, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Row(
        children: [
          Icon(icon, color: colors.projector, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: TextStyle(fontFamily: OmniaFonts.ui, fontWeight: FontWeight.bold, fontSize: 16, color: colors.screen),
            ),
          ),
        ],
      ),
    );
  }

  /// Une ligne de choix, cochée quand elle est retenue.
  Widget _sheetChoice(
    OmniaColors colors,
    String label, {
    required bool selected,
    required VoidCallback? onTap,
    IconData? icon,
  }) {
    return ListTile(
      leading: icon == null ? null : Icon(icon, color: selected ? colors.projector : colors.dust),
      title: Text(
        label,
        style: TextStyle(
          color: onTap == null ? colors.dust : (selected ? colors.projector : colors.screen),
          fontWeight: selected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
      trailing: selected ? Icon(Icons.check_rounded, color: colors.projector) : null,
      onTap: onTap,
    );
  }

  void _showAudioTrackSelector(BuildContext context, PlaybackState playback, OmniaColors _) {
    final colors = context.colors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _sheetTitle(colors, Icons.audiotrack_rounded, 'Piste audio'),
              if (playback.audioTracks.length > 1)
                _sheetChoice(
                  colors,
                  'Automatique',
                  selected: playback.audioTrackId == null,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    ref.dispatch(const SetAudioTrack(null));
                  },
                ),
              if (playback.audioTracks.isEmpty)
                _sheetChoice(colors, 'Aucune piste annoncée par ce fichier', selected: false, onTap: null)
              else
                for (final track in playback.audioTracks)
                  _sheetChoice(
                    colors,
                    track.label,
                    // Une seule piste : c'est celle qu'on entend.
                    selected: playback.audioTrackId == track.id || playback.audioTracks.length == 1,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      ref.dispatch(SetAudioTrack(track.id));
                    },
                  ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  void _showSubtitleTrackSelector(BuildContext context, PlaybackState playback, OmniaColors _) {
    final colors = context.colors;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _sheetTitle(colors, Icons.subtitles_rounded, 'Sous-titres'),
              _sheetChoice(
                colors,
                'Désactivés',
                selected: playback.subtitleTrackId == null,
                onTap: () {
                  Navigator.of(ctx).pop();
                  ref.dispatch(const SetSubtitleTrack(null));
                },
              ),
              for (final track in playback.subtitleTracks)
                _sheetChoice(
                  colors,
                  track.label,
                  selected: playback.subtitleTrackId == track.id,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    ref.dispatch(SetSubtitleTrack(track.id));
                  },
                ),
              Divider(color: colors.seam, height: 1),
              // Un fichier de sous-titres (.srt, .ass, .vtt…) à côté de la
              // vidéo, ou téléchargé : il s'ajoute aux pistes.
              _sheetChoice(
                colors,
                'Charger un fichier de sous-titres…',
                icon: Icons.file_open_rounded,
                selected: false,
                onTap: () {
                  Navigator.of(ctx).pop();
                  unawaited(pickSubtitleFile(ref));
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// Fin du fichier : enchaîner, répéter, boucler le dossier ou s'arrêter.
  void _showEndModeSelector(BuildContext context, PlaybackState playback) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _sheetTitle(colors, Icons.repeat_rounded, l10n.endModeLabel),
              for (final mode in EndOfPlaybackMode.values)
                _sheetChoice(
                  colors,
                  endModeLabel(l10n, mode),
                  icon: endModeIcon(mode),
                  selected: playback.endMode == mode,
                  onTap: () {
                    Navigator.of(ctx).pop();
                    ref.dispatch(SetLoopMode(mode));
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// Les choix de la minuterie de sommeil.
  void _showSleepTimerSelector(BuildContext context, PlaybackState playback) {
    final colors = context.colors;
    final l10n = AppLocalizations.of(context);
    Widget choice(String label, bool selected, PlayerCommand command, BuildContext sheetContext) {
      return ListTile(
        title: Text(label, style: TextStyle(color: selected ? colors.projector : colors.screen)),
        trailing: selected ? Icon(Icons.check_rounded, color: colors.projector) : null,
        onTap: () {
          Navigator.of(sheetContext).pop();
          ref.dispatch(command);
        },
      );
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    Icon(Icons.bedtime_outlined, color: colors.projector, size: 20),
                    const SizedBox(width: 10),
                    Text(
                      l10n.sleepTimer,
                      style: TextStyle(fontFamily: OmniaFonts.ui, fontWeight: FontWeight.bold, fontSize: 16, color: colors.screen),
                    ),
                  ],
                ),
              ),
              choice(l10n.sleepTimerOff, !playback.sleepTimerActive, const SetSleepTimer(), sheetContext),
              for (final minutes in sleepTimerChoices)
                choice('$minutes min', false, SetSleepTimer(minutes: minutes), sheetContext),
              choice(l10n.sleepTimerEndOfFile, playback.sleepAtEndOfFile, const SetSleepTimer(endOfFile: true), sheetContext),
            ],
          ),
        ),
      ),
    );
  }

  /// La vitesse, au pas de 0,05 : 1, 1,05, 1,1… et autant pour ralentir
  /// (retour du 30 décembre : de 1 à 1,25 d'un coup, c'était trop).
  void _showSpeedSelector(BuildContext context, PlaybackState playback, OmniaColors _) {
    final colors = context.colors;
    const presets = [0.5, 0.75, 0.9, 1.0, 1.1, 1.25, 1.5, 2.0];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: colors.curtain,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          // La feuille suit la vitesse : chaque cran se voit aussitôt.
          child: Consumer(
            builder: (context, ref, _) {
              final speed = ref.watch(playbackStateProvider.select((s) => s.speed));
              final label = '${formatSpeed(speed)}×';
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(child: _sheetTitle(colors, Icons.speed_rounded, 'Vitesse de lecture')),
                      IconButton(
                        icon: Icon(Icons.close_rounded, color: colors.dust),
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      OmniaIconButton(
                        icon: Icons.remove_rounded,
                        size: 52,
                        iconSize: 28,
                        tooltip: 'Plus lent (−0,05)',
                        onPressed: speed > PlaybackState.minSpeed
                            ? () => ref.dispatch(const SpeedRelative(-PlaybackState.speedStep))
                            : null,
                      ),
                      SizedBox(
                        width: 120,
                        child: Text(
                          label,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontFamily: OmniaFonts.mono,
                            fontSize: 28,
                            fontWeight: FontWeight.bold,
                            color: colors.projector,
                          ),
                        ),
                      ),
                      OmniaIconButton(
                        icon: Icons.add_rounded,
                        size: 52,
                        iconSize: 28,
                        tooltip: 'Plus rapide (+0,05)',
                        onPressed: speed < PlaybackState.maxSpeed
                            ? () => ref.dispatch(const SpeedRelative(PlaybackState.speedStep))
                            : null,
                      ),
                    ],
                  ),
                  Slider(
                    value: speed.clamp(PlaybackState.minSpeed, PlaybackState.maxSpeed),
                    min: PlaybackState.minSpeed,
                    max: PlaybackState.maxSpeed,
                    // Un cran tous les 0,05.
                    divisions: ((PlaybackState.maxSpeed - PlaybackState.minSpeed) / PlaybackState.speedStep).round(),
                    label: label,
                    onChanged: (v) => ref.dispatch(SetSpeed(PlaybackState.roundSpeed(v))),
                  ),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in presets)
                        ChoiceChip(
                          label: Text('${formatSpeed(s)}×'),
                          selected: (speed - s).abs() < 0.001,
                          selectedColor: colors.projector.withValues(alpha: 0.3),
                          labelStyle: TextStyle(
                            color: (speed - s).abs() < 0.001 ? colors.projector : colors.screen,
                            fontWeight: (speed - s).abs() < 0.001 ? FontWeight.bold : FontWeight.normal,
                          ),
                          onSelected: (_) => ref.dispatch(SetSpeed(s)),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildOsdPill({
    required IconData icon,
    required String label,
    required double progress,
    required OmniaColors colors,
    bool boost = false,
  }) {
    final activeColor = boost ? Colors.amberAccent : colors.projector;
    return Container(
      width: 48,
      height: 140,
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: colors.curtain.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: boost ? Colors.amberAccent : colors.seam),
      ),
      child: Column(
        children: [
          Icon(icon, color: activeColor, size: 20),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontFamily: OmniaFonts.mono,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: boost ? Colors.amberAccent : colors.screen,
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: RotatedBox(
              quarterTurns: 3,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  backgroundColor: colors.velvet,
                  valueColor: AlwaysStoppedAnimation(activeColor),
                  minHeight: 6,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildScrubOsd(PlaybackState playback, OmniaColors colors) {
    final sign = _scrubOffset.inSeconds >= 0 ? '+' : '';
    final deltaStr = '$sign${_scrubOffset.inSeconds} s';
    final targetMinutes = (_scrubTarget.inSeconds / 60).floor();
    final targetSeconds = (_scrubTarget.inSeconds % 60).toString().padLeft(2, '0');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: colors.curtain.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colors.seam),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            deltaStr,
            style: TextStyle(
              fontFamily: OmniaFonts.mono,
              fontSize: 20,
              fontWeight: FontWeight.bold,
              color: colors.projector,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '$targetMinutes:$targetSeconds',
            style: TextStyle(
              fontFamily: OmniaFonts.mono,
              fontSize: 14,
              color: colors.screen,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDoubleTapIndicator(IconData icon, String label, OmniaColors colors) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: colors.curtain.withValues(alpha: 0.75),
        shape: BoxShape.circle,
        border: Border.all(color: colors.projector.withValues(alpha: 0.5)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: colors.projector, size: 28),
          const SizedBox(height: 2),
          Text(
            label,
            style: TextStyle(
              fontFamily: OmniaFonts.ui,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              color: colors.screen,
            ),
          ),
        ],
      ),
    );
  }
}

/// La pastille sombre d'un bouton posé sur l'image : sans elle, une icône
/// claire se perd sur un ciel blanc, une icône sombre sur une nuit.
class _OverMediaPuck extends StatelessWidget {
  const _OverMediaPuck({required this.child});

  /// Taille du bouton : un doigt l'atteint sans viser.
  static const double size = 44;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Center(child: child),
      ),
    );
  }
}

/// Un bouton de la barre du haut, sur sa pastille, icône blanche.
class _OverMediaButton extends StatelessWidget {
  const _OverMediaButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return _OverMediaPuck(
      child: OmniaIconButton(
        icon: icon,
        tooltip: tooltip,
        onPressed: onPressed,
        size: _OverMediaPuck.size,
        iconSize: 22,
        color: Colors.white,
        borderRadius: BorderRadius.circular(_OverMediaPuck.size / 2),
      ),
    );
  }
}
