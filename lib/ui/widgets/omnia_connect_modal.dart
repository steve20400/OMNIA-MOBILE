import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../core/commands/player_command.dart';
import '../../core/models/playback_state.dart';
import '../../core/models/playback_status.dart';
import '../../core/providers.dart';
import '../../core/services/omnia_connect_service.dart';
import '../../core/utils/connect_mode.dart';
import '../../core/utils/pairing_code.dart';
import '../projection.dart';
import '../theme/omnia_theme.dart';
import 'connect_link_panel.dart';
import 'connect_mode_notice.dart';
import 'connect_transfer_widgets.dart';
import 'omnia_button.dart';
import 'omnia_icon_button.dart';
import 'omnia_qr_code.dart';

/// Une touche de la télécommande : une petite vibration, pour piloter le PC
/// sans regarder l'écran, puis la commande.
void _pressRemote(OmniaConnectClient client, PlayerCommand command) {
  unawaited(HapticFeedback.selectionClick());
  client.sendCommand(command);
}

enum _ConnectTab { share, remote }

/// Dialogue interactif d'appairage, de télécommande et de projection OMNIA Connect (Zero-Internet).
class OmniaConnectModal extends ConsumerStatefulWidget {
  const OmniaConnectModal({super.key, this.initialPairingData, this.embedded = false});

  final String? initialPairingData;

  /// Vrai dans l'onglet OMNIA Connect de l'accueil : ni poignée, ni bouton
  /// « Fermer » — il n'y a rien à fermer, et fermer refermerait l'application
  /// entière.
  final bool embedded;

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const OmniaConnectModal(),
    );
  }

  @override
  ConsumerState<OmniaConnectModal> createState() => _OmniaConnectModalState();
}

class _OmniaConnectModalState extends ConsumerState<OmniaConnectModal> {
  _ConnectTab _activeTab = _ConnectTab.share;
  String? _pairingData;
  bool _isLoading = true;
  StreamSubscription<PlayerCommand>? _cmdSubscription;

  // Contrôleur de saisie pour la connexion manuelle / code
  final TextEditingController _ipController = TextEditingController();
  bool _isConnectingClient = false;
  String? _clientError;
  String? _projectionMessage;

  /// Contrôle des prérequis du mode de liaison choisi dans les réglages.
  ConnectModeReport? _modeReport;

  // Scanner caméra pour QR Code
  bool _isScanning = false;
  MobileScannerController? _scannerController;

  @override
  void initState() {
    super.initState();
    // Déjà relié au PC : c'est la télécommande et le bouton de projection
    // qu'on vient chercher, pas le code d'appairage. Il fallait sinon
    // changer d'onglet à chaque fois pour projeter le fichier suivant.
    if (ref.read(omniaConnectServiceProvider).client.connected) {
      _activeTab = _ConnectTab.remote;
    }
    if (widget.initialPairingData != null) {
      _pairingData = widget.initialPairingData;
      _isLoading = false;
    } else {
      _initConnect();
    }
  }

  @override
  void dispose() {
    _cmdSubscription?.cancel();
    _ipController.dispose();
    _scannerController?.dispose();
    super.dispose();
  }

  Future<void> _initConnect() async {
    final service = ref.read(omniaConnectServiceProvider);
    // Le mode de liaison choisi dans les réglages détermine l'adresse publiée :
    // Wi-Fi local, point d'accès servi par le téléphone, ou lien PAN Bluetooth.
    // Ses prérequis sont contrôlés pour ne jamais publier une adresse que le PC
    // ne peut pas joindre.
    final mode = connectModeFromPreference(
      ref.read(preferencesProvider).wirelessMode,
    );
    await service.start();
    final report = await service.inspectMode(mode);
    final payload = await service.getPairingPayload('OMNIA Mobile', mode: mode);

    // Les commandes distantes sont écoutées par le fournisseur du service,
    // pour que la liaison survive à la fermeture de cette fenêtre.

    if (mounted) {
      setState(() {
        _modeReport = report;
        _pairingData = payload;
        _isLoading = false;
      });
    }
  }

  /// Revérifie le mode de liaison et refait le code d'appairage : l'adresse
  /// annoncée dépend du mode choisi.
  void _refreshPairing() {
    if (!mounted) return;
    setState(() => _isLoading = true);
    unawaited(_initConnect());
  }

  /// Code court que l'autre appareil peut recopier quand le scan échoue.
  String? get _manualCode {
    final data = _pairingData;
    if (data == null) return null;
    final target = PairingCode.parse(data);
    if (target == null) return null;
    if (!OmniaConnectService.isProjectableHost(target.host)) return null;
    // Le secret de la session suit l'adresse : sans lui, l'autre appareil
    // est refusé.
    return PairingCode.format(
      host: target.host,
      port: target.port,
      pin: ref.read(omniaConnectServiceProvider).pairingPin ?? '',
    );
  }

  Future<void> _connectWithRawString(String raw) async {
    // Lecture tolérante : l'utilisateur recopie à l'œil ce que l'écran du PC
    // affiche. Le découpage naïf sur le premier deux-points laissait tomber le
    // jeton, et toute saisie avec une espace en trop échouait en silence.
    final target = PairingCode.parse(raw);
    if (target == null) {
      setState(() {
        _isScanning = false;
        _clientError = raw.trim().isEmpty
            ? 'Saisissez l\'adresse affichée sur le PC, par exemple '
                '192.168.1.24:41530-482913.'
            : 'Cette saisie ne contient pas d\'adresse lisible. Recopiez le '
                'code affiché sur le PC, par exemple 192.168.1.24:41530-482913.';
      });
      return;
    }

    setState(() {
      _isScanning = false;
      _isConnectingClient = true;
      _clientError = null;
    });

    final service = ref.read(omniaConnectServiceProvider);
    // Toutes les adresses annoncées sont essayées : celle qui joint le PC
    // dépend de la façon dont les deux appareils sont reliés.
    final success = await service.client.connectAny(
      target,
      name: 'OMNIA Mobile',
    );

    if (mounted) {
      setState(() {
        _isConnectingClient = false;
        if (!success) {
          // Les adresses essayées sont nommées : sans elles, impossible de
          // savoir si le PC a annoncé la bonne, ou si c'est la route qui
          // manque.
          // Chaque adresse avec sa cause : un pare-feu qui se tait, un port
          // fermé et un code périmé ne se règlent pas de la même façon.
          final essayees = service.client.lastFailures.entries
              .map((e) => '${e.key} (${e.value.reason})');
          // Le chemin qui ne demande rien au pare-feu : c'est le PC qui
          // se connecte au téléphone. Il ne fait alors que sortir.
          final code = _manualCode;
          final reverse = code == null
              ? "Autre solution, sans toucher au pare-feu : laissez le PC se "
                  "connecter au téléphone. Sur le PC, OMNIA Connect → "
                  "« Télécommande / Connexion », et tapez le code affiché ici "
                  "dans l'onglet « Mon QR Code »."
              : "Autre solution, sans toucher au pare-feu : laissez le PC se "
                  "connecter au téléphone. Sur le PC, OMNIA Connect → "
                  "« Télécommande / Connexion », et tapez : $code";
          _clientError =
              "Impossible de joindre l'appareil sur le port ${target.port}. "
              "Adresses essayées : ${essayees.join(', ')}. "
              "Si les deux appareils sont bien sur le même réseau, c'est le "
              "plus souvent le pare-feu du PC qui refuse les connexions "
              "entrantes. Sur le PC, la fenêtre OMNIA Connect propose "
              "d'autoriser OMNIA d'un clic. $reverse";
        }
      });
    }
  }

  /// Demande au PC appairé de lire le média ouvert sur le téléphone.
  ///
  /// Le téléphone sert lui-même le fichier en HTTP : l'adresse annoncée doit
  /// donc être celle que le PC peut joindre, ce que règle le mode de liaison.
  /// Le même envoi sert « Actualiser la projection » du menu à trois points.
  Future<void> _projectCurrent(String path) async {
    final message = await projectCurrentMedia(ref, path);
    if (!mounted) return;
    setState(() => _projectionMessage = message);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final service = ref.watch(omniaConnectServiceProvider);
    // Un autre mode de liaison — ici ou dans les paramètres — change
    // l'adresse à annoncer : le code d'appairage est refait.
    ref.listen<String>(
      preferencesProvider.select((p) => p.wirelessMode),
      (previous, next) {
        if (previous != next) _refreshPairing();
      },
    );

    final embedded = widget.embedded;
    return Container(
      decoration: embedded
          ? BoxDecoration(color: colors.velvet)
          : BoxDecoration(
              color: colors.curtain,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
              border: Border.all(color: colors.seam),
            ),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
      child: SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!embedded) ...[
                // Barre de préhension
                Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: colors.dust.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 16),
              ],

              Row(
                children: [
                  Icon(Icons.wifi_tethering_rounded, color: colors.projector, size: 28),
                  const SizedBox(width: 12),
                  Text(
                    'OMNIA Connect',
                    style: TextStyle(
                      fontFamily: OmniaFonts.ui,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                      color: colors.screen,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Les réglages de la liaison, sans passer par les paramètres
              // de l'application (retour du 30 décembre).
              ConnectLinkPanel(
                checking: _isLoading,
                onCheck: _refreshPairing,
              ),
              const SizedBox(height: 16),

              // Sélecteur d'onglets (Partager / Télécommande)
              Container(
                decoration: BoxDecoration(
                  color: colors.velvet,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: colors.seam),
                ),
                padding: const EdgeInsets.all(4),
                child: Row(
                  children: [
                    Expanded(
                      child: InkWell(
                        onTap: () {
                          _scannerController?.stop();
                          setState(() {
                            _activeTab = _ConnectTab.share;
                            _isScanning = false;
                          });
                        },
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _activeTab == _ConnectTab.share
                                ? colors.projector.withValues(alpha: 0.25)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Center(
                            child: Text(
                              'Mon QR Code',
                              style: TextStyle(
                                fontFamily: OmniaFonts.ui,
                                fontSize: 13,
                                fontWeight: _activeTab == _ConnectTab.share
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                                color: _activeTab == _ConnectTab.share
                                    ? colors.projector
                                    : colors.dust,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: InkWell(
                        onTap: () => setState(() => _activeTab = _ConnectTab.remote),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          decoration: BoxDecoration(
                            color: _activeTab == _ConnectTab.remote
                                ? colors.projector.withValues(alpha: 0.25)
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Center(
                            child: Text(
                              'Rejoindre un appareil',
                              style: TextStyle(
                                fontFamily: OmniaFonts.ui,
                                fontSize: 13,
                                fontWeight: _activeTab == _ConnectTab.remote
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                                color: _activeTab == _ConnectTab.remote
                                    ? colors.projector
                                    : colors.dust,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              if (_activeTab == _ConnectTab.share) ...[
                Text(
                  'Sur l\'autre appareil, scannez ce QR code. Un PC sans caméra tape le code '
                  'ci-dessous dans OMNIA Connect → « Télécommande / Connexion ».',
                  style: TextStyle(
                    fontFamily: OmniaFonts.ui,
                    fontSize: 13,
                    color: colors.dust,
                    height: 1.4,
                  ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  // Où en est le mode de liaison : soit l'adresse à annoncer,
                  // soit ce qui manque et quoi faire.
                  ConnectModeNotice(report: _modeReport, checking: _isLoading),
                  const SizedBox(height: 20),
                  if (_isLoading)
                  const CircularProgressIndicator()
                else if (_pairingData != null)
                  // La taille suit la densité de données du payload : avec son
                  // jeton, le code d'appairage demande une version élevée donc
                  // beaucoup de modules, et un code trop petit reste illisible
                  // même parfaitement encodé.
                  OmniaQrCode(
                    data: _pairingData!,
                    size: OmniaQrCode.recommendedSize(
                      _pairingData!,
                      devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                      maxSize: 260,
                    ),
                    color: colors.velvet,
                    backgroundColor: colors.screen,
                  ),
                const SizedBox(height: 16),
                // Code à recopier quand le scan échoue : le repli doit exister
                // des deux côtés, pas seulement sur le PC.
                if (_manualCode != null) ...[
                  _buildManualCode(colors),
                  const SizedBox(height: 16),
                ],
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      service.hasConnectedClients
                          ? Icons.check_circle_rounded
                          : Icons.hourglass_top_rounded,
                      size: 16,
                      color: colors.projector,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      service.hasConnectedClients
                          ? 'Périphérique connecté'
                          : 'En attente de connexion…',
                      style: TextStyle(
                        fontFamily: OmniaFonts.ui,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: service.hasConnectedClients ? colors.projector : colors.screen,
                      ),
                    ),
                  ],
                ),
              ] else ...[
                // Mode Télécommande / Rejoindre le PC
                _buildRemoteTab(colors, service),
              ],

              if (!embedded) ...[
                const SizedBox(height: 24),
                OmniaButton(
                  label: 'Fermer',
                  onPressed: () {
                    _scannerController?.stop();
                    Navigator.of(context).pop();
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Le code d'appairage en clair, à recopier sur l'autre appareil.
  ///
  /// Rien que des chiffres et deux séparateurs : aucune lettre, donc aucune
  /// confusion possible entre O et 0 ou entre l et 1 au moment de le taper.
  Widget _buildManualCode(OmniaColors colors) {
    final code = _manualCode!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.velvet,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.seam),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Si le scan ne prend pas, saisissez ce code sur l\'autre appareil',
            style: TextStyle(
              fontFamily: OmniaFonts.ui,
              fontSize: 11,
              color: colors.dust,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  code,
                  style: TextStyle(
                    fontFamily: OmniaFonts.mono,
                    fontSize: 20,
                    letterSpacing: 1.5,
                    fontWeight: FontWeight.bold,
                    color: colors.screen,
                  ),
                ),
              ),
              OmniaIconButton(
                icon: Icons.content_copy_rounded,
                tooltip: 'Copier le code',
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: code));
                  if (!mounted) return;
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    const SnackBar(
                      content: Text('Code d\'appairage copié.'),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteTab(OmniaColors colors, OmniaConnectService service) {
    if (!service.client.connected) {
      if (_isScanning) {
        return Column(
          children: [
            Text(
              'Pointez la caméra vers le QR Code affiché sur l\'écran de votre ordinateur.',
              style: TextStyle(
                fontFamily: OmniaFonts.ui,
                fontSize: 13,
                color: colors.screen,
                height: 1.4,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                height: 260,
                width: double.infinity,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    MobileScanner(
                      controller: _scannerController ??= MobileScannerController(
                        formats: const [BarcodeFormat.qrCode],
                        detectionSpeed: DetectionSpeed.noDuplicates,
                        facing: CameraFacing.back,
                      ),
                      onDetect: (capture) {
                        for (final barcode in capture.barcodes) {
                          final raw = barcode.rawValue;
                          if (raw != null && raw.isNotEmpty) {
                            _connectWithRawString(raw);
                            break;
                          }
                        }
                      },
                    ),
                    // Viseur stylisé
                    Container(
                      width: 200,
                      height: 200,
                      decoration: BoxDecoration(
                        border: Border.all(color: colors.projector, width: 2.5),
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_clientError != null) ...[
              const SizedBox(height: 8),
              Text(_clientError!, style: TextStyle(color: colors.alert, fontSize: 12), textAlign: TextAlign.center),
            ],
            const SizedBox(height: 16),
            OmniaButton(
              label: 'Annuler le scan',
              icon: Icons.close_rounded,
              onPressed: () {
                _scannerController?.stop();
                setState(() => _isScanning = false);
              },
            ),
          ],
        );
      }

      return Column(
        children: [
          Text(
            'Scannez le QR Code de l\'autre appareil — PC ou téléphone — ou tapez le '
            'code affiché à côté, pour le piloter, lui projeter un média ou lui envoyer '
            'des fichiers.',
            style: TextStyle(
              fontFamily: OmniaFonts.ui,
              fontSize: 13,
              color: colors.dust,
              height: 1.4,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          OmniaButton(
            label: 'Scanner le QR Code (caméra)',
            icon: Icons.qr_code_scanner_rounded,
            primary: true,
            onPressed: () async {
              try {
                const channel = MethodChannel('dev.omnia.mobile/permissions');
                // La caméra n'est demandée qu'ici, au moment de scanner.
                await channel.invokeMethod('requestPermissions', {'camera': true});
              } catch (_) {}
              if (mounted) {
                setState(() => _isScanning = true);
              }
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: Divider(color: colors.seam)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text('OU SAISIE MANUELLE', style: TextStyle(color: colors.dust, fontSize: 11, fontWeight: FontWeight.bold)),
              ),
              Expanded(child: Divider(color: colors.seam)),
            ],
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _ipController,
            style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.mono, fontSize: 14),
            decoration: InputDecoration(
              hintText: '192.168.1.X:41530-123456',
              hintStyle: TextStyle(color: colors.dust.withValues(alpha: 0.5)),
              filled: true,
              fillColor: colors.velvet,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: colors.seam),
              ),
              suffixIcon: IconButton(
                icon: Icon(Icons.content_paste_rounded, color: colors.projector, size: 20),
                tooltip: 'Coller depuis le presse-papier',
                onPressed: () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  if (data?.text != null && data!.text!.isNotEmpty) {
                    setState(() {
                      _ipController.text = data.text!;
                    });
                  }
                },
              ),
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            ),
          ),
          if (_clientError != null) ...[
            const SizedBox(height: 8),
            Text(_clientError!, style: TextStyle(color: colors.alert, fontSize: 12), textAlign: TextAlign.center),
          ],
          const SizedBox(height: 16),
          OmniaButton(
            label: _isConnectingClient ? 'Connexion en cours...' : 'Se connecter au PC',
            icon: Icons.link_rounded,
            onPressed: _isConnectingClient ? null : () => _connectWithRawString(_ipController.text),
          ),
        ],
      );
    }

    // Connecté à l'hôte distant : Pad de télécommande tactile
    return StreamBuilder<PlaybackState>(
      stream: service.client.remoteState,
      builder: (context, snapshot) {
        final remote = snapshot.data;
        final title = remote?.file?.name ?? 'Lecture sur PC';
        final isPlaying = remote?.status == PlaybackStatus.playing;

        return Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.check_circle_rounded, color: colors.projector, size: 16),
                const SizedBox(width: 8),
                Text(
                  'Connecté au grand écran',
                  style: TextStyle(
                    fontFamily: OmniaFonts.ui,
                    fontWeight: FontWeight.bold,
                    color: colors.screen,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: OmniaFonts.ui,
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: colors.projector,
              ),
            ),
            const SizedBox(height: 12),
            // Projection : le téléphone sert le fichier et demande au PC de le
            // lire. Sans ce bouton la fonction restait morte : le service
            // savait projeter, aucune interface ne l'appelait.
            Builder(
              builder: (context) {
                final local = ref.watch(playbackStateProvider).file;
                return Column(
                  children: [
                    OmniaButton(
                      label: local == null
                          ? 'Ouvrez un média pour le projeter'
                          : 'Projeter « ${local.name} » sur le PC',
                      icon: Icons.cast_rounded,
                      onPressed: local == null
                          ? null
                          : () => _projectCurrent(local.path),
                    ),
                    if (_projectionMessage != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _projectionMessage!,
                        style: TextStyle(
                          fontFamily: OmniaFonts.ui,
                          fontSize: 12,
                          color: colors.dust,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            TransferSendButton(
              peerLabel: 'le PC',
              deviceName: 'OMNIA Mobile',
              openFile: ref.watch(playbackStateProvider.select((s) => s.file?.path)),
            ),
            const SizedBox(height: 16),
            // Boutons de commande à distance
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                OmniaIconButton(
                  icon: Icons.replay_10_rounded,
                  tooltip: 'Recul 10s',
                  onPressed: () => _pressRemote(service.client, const SeekRelative(-10)),
                ),
                OmniaIconButton(
                  icon: Icons.skip_previous_rounded,
                  tooltip: 'Précédent',
                  onPressed: () => _pressRemote(service.client, const PreviousFile()),
                ),
                OmniaIconButton(
                  icon: isPlaying ? Icons.pause_circle_filled_rounded : Icons.play_circle_filled_rounded,
                  size: 52,
                  iconSize: 42,
                  active: true,
                  onPressed: () => _pressRemote(service.client, const TogglePlay()),
                ),
                OmniaIconButton(
                  icon: Icons.skip_next_rounded,
                  tooltip: 'Suivant',
                  onPressed: () => _pressRemote(service.client, const NextFile()),
                ),
                OmniaIconButton(
                  icon: Icons.forward_10_rounded,
                  tooltip: 'Avance 10s',
                  onPressed: () => _pressRemote(service.client, const SeekRelative(10)),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                OmniaIconButton(
                  icon: Icons.volume_down_rounded,
                  tooltip: 'Volume -',
                  onPressed: () => _pressRemote(service.client, const VolumeRelative(-5)),
                ),
                const SizedBox(width: 24),
                OmniaIconButton(
                  icon: Icons.volume_up_rounded,
                  tooltip: 'Volume +',
                  onPressed: () => _pressRemote(service.client, const VolumeRelative(5)),
                ),
              ],
            ),
            const SizedBox(height: 16),
            OmniaButton(
              label: 'Déconnecter la télécommande',
              onPressed: () async {
                await service.client.disconnect();
                if (mounted) setState(() {});
              },
            ),
          ],
        );
      },
    );
  }
}
