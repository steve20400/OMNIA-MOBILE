import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../commands/player_command.dart';
import '../models/media_file.dart';
import '../models/media_type.dart';
import '../models/playback_state.dart';
import '../models/playback_status.dart';
import '../utils/connect_mode.dart';
import '../utils/pairing_code.dart';
import 'connect_transfer.dart';

/// Version du protocole d'OMNIA Connect.
///
/// Deux appareils qui ne parlent pas la même version ne doivent pas faire
/// semblant de se comprendre : un champ ajouté, renommé ou dont le sens
/// change passerait inaperçu jusqu'à ce qu'une commande parte de travers.
const int connectProtocolVersion = 1;

/// Taille maximale d'un message reçu, en octets.
///
/// Une commande de télécommande tient en quelques dizaines d'octets, un état
/// de lecture en quelques milliers. Au-delà, ce n'est plus une commande :
/// c'est une tentative de faire grossir la mémoire du lecteur.
const int connectMaxMessageBytes = 64 * 1024;

/// Message échangé sur le canal WebSocket d'OMNIA Connect.
class ConnectMessage {
  const ConnectMessage({
    required this.type,
    this.payload = const {},
    this.version = connectProtocolVersion,
    this.sequence = 0,
  });

  factory ConnectMessage.fromJson(Map<String, Object?> json) {
    final payload = json['payload'];
    return ConnectMessage(
      type: json['type'] as String? ?? 'unknown',
      payload: payload is Map<String, Object?> ? payload : const {},
      // Zéro quand le champ manque : l'émetteur est antérieur à l'enveloppe,
      // et on ne lui accorde pas le bénéfice du doute.
      version: (json['protocolVersion'] as num?)?.toInt() ?? 0,
      sequence: (json['seq'] as num?)?.toInt() ?? 0,
    );
  }

  final String type;
  final Map<String, Object?> payload;

  /// Version du protocole annoncée par l'émetteur.
  final int version;

  /// Numéro d'ordre, strictement croissant au sein d'une connexion.
  ///
  /// Il ferme la porte au rejeu : une commande captée sur le réseau et
  /// renvoyée telle quelle porte un numéro déjà vu, et part à la corbeille.
  final int sequence;

  Map<String, Object?> toJson() => {
        'protocolVersion': version,
        'seq': sequence,
        'type': type,
        'payload': payload,
      };

  /// Le message prêt à partir, dans son enveloppe numérotée.
  String envelope(int sequence) => jsonEncode({
        'protocolVersion': connectProtocolVersion,
        'seq': sequence,
        'type': type,
        'payload': payload,
      });

  String serialize() => jsonEncode(toJson());
}

/// Garde l'ordre des messages reçus sur une connexion.
///
/// Séparé du service pour être vérifiable seul : c'est la pièce qui décide
/// d'accepter ou de rejeter, et elle doit pouvoir être mise à l'épreuve sans
/// ouvrir de socket.
class ConnectMessageGate {
  int _lastSequence = 0;

  /// Vrai si [msg] doit être traité.
  ///
  /// Refuse une version de protocole étrangère, et tout numéro d'ordre déjà
  /// vu — rejeu, ou réémission d'un message capté.
  bool accepts(ConnectMessage msg) {
    if (msg.version != connectProtocolVersion) return false;
    if (msg.sequence <= _lastSequence) return false;
    _lastSequence = msg.sequence;
    return true;
  }
}

/// Service de communication locale Zero-Internet OMNIA Connect.
///
/// Permet la projection d'écran, la télécommande tactile et le streaming
/// direct de médias volumineux sur réseau local (Wi-Fi ou Hotspot) sans Internet.
class OmniaConnectService {
  OmniaConnectService({this.port = 41530});

  /// Connexions de commande acceptées en même temps.
  ///
  /// Un appairage relie deux appareils, rarement plus d'une poignée. Sans
  /// plafond, ouvrir des connexions en rafale faisait grossir la liste sans
  /// fin, et chacune gardait sa place en mémoire.
  static const int maxClients = 8;

  /// Spectateurs simultanés du partage d'écran.
  static const int maxScreenViewers = 4;

  /// Commandes acceptées par seconde et par connexion.
  static const int maxCommandsPerSecond = 40;

  /// Délai au bout duquel une connexion sans trafic est refermée.
  static const Duration idleTimeout = Duration(minutes: 5);

  final int port;

  HttpServer? _server;
  String? _sessionToken;

  /// Numéro d'ordre des messages que ce serveur émet.
  int _outgoing = 0;

  /// Dernier état de lecture local, tenu à jour par [followStates].
  PlaybackState _localState = const PlaybackState();
  StreamSubscription<PlaybackState>? _localStates;

  /// Vrai quand cet appareil reçoit une lecture en miroir et doit s'y caler.
  bool _mirroring = false;

  /// Vrai quand cet appareil projette en miroir et doit annoncer son état.
  bool _mirrorSending = false;
  /// Dernier état envoyé en miroir, et l'heure de son envoi.
  PlaybackState? _mirrorSent;
  DateTime _mirrorSentAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Envoi retenu parce qu'il arrivait trop tôt après le précédent.
  Timer? _mirrorFlush;

  /// Écart minimal entre deux envois du miroir.
  ///
  /// Un défilement ou un réglage de volume produit un état par image.
  /// Soixante millisecondes laissent passer seize états par seconde : assez
  /// pour que l'autre appareil suive le geste, sans noyer la liaison.
  static const Duration mirrorInterval = Duration(milliseconds: 60);
  final Set<WebSocket> _clients = {};

  final StreamController<PlayerCommand> _remoteCommands =
      StreamController<PlayerCommand>.broadcast();

  final StreamController<bool> _connectionState =
      StreamController<bool>.broadcast();

  Stream<PlayerCommand> get remoteCommands => _remoteCommands.stream;
  Stream<bool> get isConnectedStream => _connectionState.stream;

  bool get isRunning => _server != null;
  bool get hasConnectedClients => _clients.isNotEmpty;
  String? get sessionToken => _sessionToken;

  /// Secret à six chiffres de la session, affiché avec l'adresse pour une
  /// saisie à la main. Il remplace le jeton du QR code quand le scan échoue.
  String? get pairingPin => _pairingPin;
  String? _pairingPin;

  /// Essais faux du secret, et jusqu'à quand il n'est plus essayé : dix
  /// erreurs ferment la porte une minute. Un million de combinaisons à ce
  /// rythme demande des semaines.
  int _pinFailures = 0;
  DateTime? _pinLockedUntil;
  static const int _pinAttempts = 10;
  static const Duration _pinLockout = Duration(minutes: 1);

  /// Vrai si [address] est sur la machine même ou sur un réseau privé :
  /// boucle locale, 10/8, 172.16/12, 192.168/16, 169.254/16 (liaison
  /// directe), et leurs équivalents IPv6. « 172. » seul laissait passer des
  /// adresses publiques.
  static bool isPrivateAddress(InternetAddress? address) {
    if (address == null) return false;
    if (address.isLoopback || address.isLinkLocal) return true;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4 && bytes.length == 4) {
      return bytes[0] == 10 ||
          (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
          (bytes[0] == 192 && bytes[1] == 168) ||
          (bytes[0] == 169 && bytes[1] == 254);
    }
    if (address.type == InternetAddressType.IPv6 && bytes.isNotEmpty) {
      return (bytes[0] & 0xFE) == 0xFC; // fc00::/7
    }
    return false;
  }

  /// Vrai si [given] ouvre la liaison : le jeton du QR code, ou le secret à
  /// six chiffres pour un appareil du réseau privé.
  bool _admits(String? given, InternetAddress? from) {
    if (sameToken(given, _sessionToken)) return true;
    final pin = _pairingPin;
    if (pin == null || given == null || given.isEmpty || !isPrivateAddress(from)) return false;
    final now = DateTime.now();
    final locked = _pinLockedUntil;
    if (locked != null && now.isBefore(locked)) return false;
    if (sameToken(given, pin)) {
      _pinFailures = 0;
      return true;
    }
    if (++_pinFailures >= _pinAttempts) {
      _pinFailures = 0;
      _pinLockedUntil = now.add(_pinLockout);
    }
    return false;
  }

  /// Les fichiers que cet appareil propose à l'autre, servis sur
  /// [transferPath] et nulle part ailleurs.
  final OutgoingTransfers transfers = OutgoingTransfers();

  /// Les fichiers que l'appareil d'en face va pousser ici, une fois
  /// acceptés : servis sur [transferUploadPath].
  final IncomingUploads uploads = IncomingUploads();

  final StreamController<IncomingTransfer> _incomingTransfers =
      StreamController<IncomingTransfer>.broadcast();
  final StreamController<TransferReply> _transferReplies =
      StreamController<TransferReply>.broadcast();

  /// Fichiers proposés par l'appareil d'en face. Rien ne s'écrit sur le
  /// disque tant que l'utilisateur n'a pas accepté.
  Stream<IncomingTransfer> get incomingTransfers => _incomingTransfers.stream;

  /// Réponses de l'appareil d'en face aux fichiers proposés d'ici.
  Stream<TransferReply> get transferReplies => _transferReplies.stream;

  /// Vrai quand un autre appareil est relié, dans un sens ou dans l'autre :
  /// celui-ci s'est connecté à lui, ou lui à celui-ci.
  bool get hasPeer => client.connected || _clients.isNotEmpty;

  /// Propose [path] à l'appareil relié, et rend la proposition envoyée — ou
  /// `null` quand aucun appareil n'est relié ou que le fichier n'existe pas.
  ///
  /// Le fichier n'est servi qu'à celui qui présente le jeton de cette
  /// proposition, et seulement jusqu'à sa réponse finale ou son expiration.
  Future<TransferOffer?> offerFile(String path, {required String from}) async {
    if (!hasPeer) return null;
    final port = await start();
    final offer = transfers.offer(path, port: port, from: from);
    if (offer == null) return null;
    _sendToPeer(ConnectMessage(type: 'transferOffer', payload: offer.toPayload()));
    return offer;
  }

  /// Renvoie à l'appareil qui propose où en est sa proposition.
  void replyToTransfer(TransferReply reply) {
    _sendToPeer(ConnectMessage(type: 'transferReply', payload: reply.toPayload()));
  }

  /// Envoie [msg] à l'appareil relié, par la liaison qui existe.
  void _sendToPeer(ConnectMessage msg) {
    if (client.connected) {
      client.send(msg);
      return;
    }
    final serialized = msg.envelope(++_outgoing);
    for (final peer in _clients) {
      try {
        peer.add(serialized);
      } on Object {
        // Liaison coupée : la fermeture la retirera de la liste.
      }
    }
  }

  /// Proposition ou réponse reçue, d'un côté ou de l'autre de la liaison.
  ///
  /// [host] est l'adresse d'où vient la liaison, constatée ici : c'est là, et
  /// nulle part ailleurs, qu'on ira chercher le fichier.
  ///
  /// [viaServer] dit que le message est arrivé par le serveur de cet
  /// appareil : l'autre nous a joints, la réciproque n'est pas sûre. Un
  /// fichier qu'il propose sera alors poussé jusqu'ici par lui.
  void _onTransferMessage(ConnectMessage msg, String? host, {bool viaServer = false}) {
    switch (msg.type) {
      case 'transferOffer':
        final offer = TransferOffer.fromPayload(msg.payload);
        if (offer == null || host == null || host.isEmpty) return;
        if (!_incomingTransfers.isClosed) {
          _incomingTransfers.add(IncomingTransfer(offer: offer, host: host, pushed: viaServer));
        }
      case 'transferReply':
        final reply = TransferReply.fromPayload(msg.payload);
        if (reply == null) return;
        // Refusé, reçu ou échoué : le fichier n'a plus à être servi.
        if (reply.isFinal) transfers.close(reply.id);
        if (!_transferReplies.isClosed) _transferReplies.add(reply);
        // Accepté, avec un lieu de dépôt : c'est à nous de pousser.
        if (reply.wantsUpload) unawaited(_pushFile(reply, host));
    }
  }

  /// Pousse le fichier accepté par [reply] chez celui qui reçoit, à
  /// l'adresse [host] où cet appareil s'est lui-même connecté : le chemin
  /// est déjà ouvert, aucun pare-feu ne s'y oppose.
  Future<void> _pushFile(TransferReply reply, String? host) async {
    final port = reply.uploadPort;
    final token = reply.uploadToken;
    if (host == null || host.isEmpty || port == null || token == null) return;
    try {
      await transfers.push(reply.id, host: host, port: port, token: token);
      // La réponse finale, « reçu », viendra de celui qui reçoit.
    } on TransferException catch (e) {
      transfers.close(reply.id);
      if (!_transferReplies.isClosed) {
        _transferReplies.add(
          TransferReply(id: reply.id, kind: TransferReplyKind.failed, message: e.message),
        );
      }
    }
  }

  /// Démarre le serveur local et génère le jeton d'appairage éphémère.
  Future<int> start({InternetAddress? address}) async {
    if (_server != null) return _server!.port;

    _sessionToken = _generateToken();
    _pairingPin = _generatePin();
    _pinFailures = 0;
    _pinLockedUntil = null;
    final bindAddr = address ?? InternetAddress.anyIPv4;
    try {
      _server = await HttpServer.bind(bindAddr, port);
    } catch (_) {
      // Si le port 41530 est occupé, on alloue un port dynamique
      _server = await HttpServer.bind(bindAddr, 0);
    }
    _server?.idleTimeout = idleTimeout;

    _server!.listen(_handleRequest);
    return _server!.port;
  }

  /// Arrête le serveur et clôture toutes les connexions actives.
  Future<void> stop() async {
    _mirrorFlush?.cancel();
    _mirrorFlush = null;
    final activeClients = _clients.toList();
    _clients.clear();
    for (final client in activeClients) {
      try {
        await client.close();
      } catch (_) {}
    }
    await _server?.close(force: true);
    _server = null;
    _sessionToken = null;
    _pairingPin = null;
    _projections.clear();
    if (!_connectionState.isClosed) {
      _connectionState.add(false);
    }
  }

  /// Vérifie les prérequis réels du mode de liaison choisi.
  ///
  /// Les boutons de mode n'enregistraient qu'une préférence : rien ne
  /// contrôlait que le Wi-Fi était actif, qu'un point d'accès tournait ou
  /// qu'un lien PAN Bluetooth existait, et l'appairage échouait plus tard sans
  /// rien dire. Le rapport rendu ici porte soit l'adresse à annoncer, soit ce
  /// qui manque et la marche à suivre.
  Future<ConnectModeReport> inspectMode(ConnectMode mode) async {
    try {
      // Borné dans le temps : sur Android, lire les cartes réseau demande
      // l'accès à l'état du réseau et peut rester sans réponse. Sans borne,
      // l'interface resterait en « vérification » indéfiniment — un panneau
      // qui tourne sans fin vaut le bouton qui ne fait rien.
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      ).timeout(ConnectModeInspector.probeTimeout);
      return ConnectModeInspector.inspect(mode: mode, interfaces: interfaces);
    } catch (_) {
      return ConnectModeInspector.unavailable(mode);
    }
  }

  /// Adresse à annoncer pour [mode], ou `null` quand il n'y en a aucune.
  ///
  /// L'interface publiée suit réellement le mode : annoncer l'adresse Wi-Fi
  /// alors que le téléphone sert de point d'accès (ou l'inverse) rend le code
  /// d'appairage injoignable. En Bluetooth sans lien PAN, il n'y a rien à
  /// annoncer du tout.
  /// Toutes les adresses de cet appareil qu'un autre peut tenter, la plus
  /// probable en premier.
  ///
  /// Annoncer une seule adresse revient à parier sur la façon dont les deux
  /// appareils sont reliés — et le pari se perd dès qu'une box sépare ses
  /// bandes, ou qu'Android cache à l'application l'interface de son propre
  /// point d'accès. Les annoncer toutes laisse l'autre appareil trouver.
  Future<List<String>> candidateAddresses(ConnectMode mode) async {
    final liste = <String>[];
    final prefere = (await inspectMode(mode)).announcedAddress;
    if (prefere != null) liste.add(prefere);

    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final carte in interfaces) {
        // L'adresse des données mobiles est privée mais injoignable :
        // l'annoncer ferait perdre une tentative à l'autre appareil.
        if (ConnectModeInspector.isCellularInterface(carte.name.toLowerCase())) {
          continue;
        }
        for (final adresse in carte.addresses) {
          final ip = adresse.address;
          if (!liste.contains(ip) && _isPrivateAddress(ip)) liste.add(ip);
        }
      }
    } on Object {
      // Liste d'interfaces refusée : il reste l'adresse préférée, et le
      // repli ci-dessous.
    }

    // Android ne montre pas toujours l'interface de son propre point d'accès
    // à une application ordinaire. Sa passerelle, elle, ne change pas.
    if (mode == ConnectMode.hotspot && !liste.contains('192.168.43.1')) {
      liste.add('192.168.43.1');
    }
    return liste;
  }

  /// Vrai pour une adresse de réseau local, seule joignable par l'autre
  /// appareil : une adresse publique ne mène nulle part depuis chez soi.
  static bool _isPrivateAddress(String ip) {
    if (ip.startsWith('10.') || ip.startsWith('192.168.')) return true;
    if (!ip.startsWith('172.')) return false;
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final second = int.tryParse(parts[1]);
    return second != null && second >= 16 && second <= 31;
  }

  Future<String?> addressForMode(ConnectMode mode) async {
    final announced = (await inspectMode(mode)).announcedAddress;
    if (announced != null) return announced;
    return mode == ConnectMode.wifi ? '127.0.0.1' : null;
  }

  /// Génère le payload d'appairage QR Code.
  ///
  /// L'hôte publié suit le [mode] : c'est l'adresse que l'appareil distant
  /// devra joindre selon le type de liaison choisi.
  Future<String> getPairingPayload(
    String deviceName, {
    ConnectMode mode = ConnectMode.wifi,
  }) async {
    final adresses = await candidateAddresses(mode);
    final ip = adresses.isNotEmpty ? adresses.first : await addressForMode(mode);
    final listenPort = _server?.port ?? port;
    final map = {
      'protocol': 'omnia-connect',
      'version': '1.0',
      'name': deviceName,
      'host': ip ?? '',
      // Toutes les adresses, pour que l'autre appareil les essaie : celle qui
      // le joint dépend de la façon dont les deux sont reliés.
      'hosts': adresses,
      'port': listenPort,
      'token': _sessionToken ?? '',
    };
    return jsonEncode(map);
  }

  /// URL du flux HTTP par lequel cet appareil sert [path] au réseau local.
  ///
  /// Le jeton transmis est celui du serveur local : c'est lui qui autorise la
  /// lecture du fichier, l'appareil distant n'ayant aucun accès au stockage.
  static String buildStreamUrl({
    required String host,
    required int port,
    required String token,
    required String path,
    String id = '',
  }) {
    return Uri.http(
      '$host:$port',
      '/api/stream',
      <String, String>{'path': path, 'token': token, if (id.isNotEmpty) 'id': id},
    ).toString();
  }

  /// Les fichiers projetés depuis cet appareil, seuls servis sur
  /// `/api/stream` : chacun sous un identifiant et un jeton à lui.
  ///
  /// Le flux servait n'importe quel chemin à qui présentait le jeton de
  /// session — que reçoit tout appareil qui a scanné le QR code ou à qui
  /// l'on a projeté un média : il pouvait lire tout le disque, clés et
  /// mots de passe compris. Il ne sert plus que ce qu'on a projeté.
  final Map<String, ({String path, String token})> _projections = {};

  /// Les dernières projections restent servies, pas toutes : un appareil
  /// relié une soirée entière n'accumule pas des centaines de portes.
  static const int _maxProjections = 16;

  /// Autorise le flux de [path] et rend l'identifiant et le jeton qui
  /// l'ouvrent, et lui seul.
  ({String id, String token}) allowStream(String path) {
    for (final entry in _projections.entries) {
      if (entry.value.path == path) return (id: entry.key, token: entry.value.token);
    }
    while (_projections.length >= _maxProjections) {
      _projections.remove(_projections.keys.first);
    }
    final id = _generateToken().replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    final token = _generateToken();
    _projections[id] = (path: path, token: token);
    return (id: id, token: token);
  }

  /// Vrai si [host] est une adresse que l'appareil distant peut joindre.
  ///
  /// La boucle locale et l'adresse indéterminée ne joignent que l'appareil qui
  /// les annonce : les publier ferait échouer la projection sans rien dire.
  static bool isProjectableHost(String? host) {
    if (host == null || host.isEmpty) return false;
    return host != '127.0.0.1' && host != '0.0.0.0';
  }

  /// Demande à l'hôte appairé de lire [path], servi par cet appareil.
  ///
  /// Renvoie l'URL projetée, ou `null` quand la projection est impossible —
  /// pas d'appairage actif, chemin vide ou adresse injoignable — pour que
  /// l'interface puisse l'expliquer au lieu d'échouer en silence.
  /// [mirror] demande la lecture en miroir : l'autre appareil ne se contente
  /// alors pas d'ouvrir le fichier, il suit aussi ce qu'on y fait.
  Future<String?> projectFile(
    String path, {
    ConnectMode mode = ConnectMode.wifi,
    bool mirror = false,
  }) async {
    if (path.isEmpty || !client.connected) return null;

    final serverPort = await start();
    final host = await addressForMode(mode);
    if (!isProjectableHost(host)) return null;

    // Le nom seul, pour que l'autre appareil reconnaisse le type et
    // affiche le titre ; le chemin complet reste ici.
    final allowed = allowStream(path);
    final url = buildStreamUrl(
      host: host!,
      port: serverPort,
      token: allowed.token,
      path: p.basename(path),
      id: allowed.id,
    );
    _mirrorSending = mirror;
    _mirrorSent = null;
    client.projectStream(url, mirror: mirror);
    return url;
  }

  /// Les spectateurs de l'écran partagé, et les paramètres de décodage.
  final List<HttpResponse> _screenViewers = [];
  List<int>? _screenHeader;

  /// Sert l'écran partagé : un flux H.264 qui ne se termine jamais.
  ///
  /// Les paramètres de décodage partent en tête pour chaque spectateur, même
  /// arrivé en cours de route : sans eux, un lecteur ne décode rien et reste
  /// sur un écran noir sans dire pourquoi.
  Future<void> _handleScreenStream(HttpRequest request) async {
    if (!sameToken(request.uri.queryParameters['token'], _sessionToken)) {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
      return;
    }
    if (_screenViewers.length >= maxScreenViewers) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.contentType = ContentType('video', 'h264');
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    final header = _screenHeader;
    if (header != null) response.add(header);
    _screenViewers.add(response);
    try {
      await response.done;
    } on Object {
      // Le spectateur est parti : c'est la fin normale de ce flux.
    }
    _screenViewers.remove(response);
  }

  /// Pousse un morceau d'écran encodé vers les spectateurs.
  void feedScreenChunk(List<int> bytes, {required bool header}) {
    if (header) _screenHeader = List<int>.unmodifiable(bytes);
    for (final viewer in List<HttpResponse>.of(_screenViewers)) {
      try {
        viewer.add(bytes);
      } on Object {
        _screenViewers.remove(viewer);
      }
    }
  }

  /// Demande à l'hôte appairé d'afficher l'écran de cet appareil.
  ///
  /// Contrairement aux deux autres modes, rien n'est lu : c'est l'image de
  /// l'écran, encodée au vol, qui part sur le réseau.
  Future<String?> projectScreen({ConnectMode mode = ConnectMode.wifi}) async {
    if (!client.connected) return null;
    final serverPort = await start();
    final host = await addressForMode(mode);
    if (!isProjectableHost(host)) return null;
    final url = Uri.http(
      '$host:$serverPort',
      '/api/screen',
      <String, String>{'token': _sessionToken ?? ''},
    ).toString();
    _mirrorSending = false;
    client.projectStream(url);
    return url;
  }

  /// Diffuse l'état actuel de lecture aux clients appairés.
  /// Suit l'état de lecture local, hors de toute fenêtre.
  ///
  /// Sert des deux côtés de la liaison. L'appareil qui projette en miroir
  /// envoie cet état à l'autre ; celui qui reçoit s'en sert pour mesurer son
  /// écart avec ce qu'on lui annonce. Auparavant l'état ne partait que depuis
  /// la fenêtre OMNIA Connect, et s'arrêtait donc dès qu'on la fermait — ce
  /// qu'on fait précisément pour regarder.
  void followStates(Stream<PlaybackState> states) {
    unawaited(_localStates?.cancel());
    _localStates = states.listen(_onLocalState);
  }

  void _onLocalState(PlaybackState state) {
    _localState = state;
    if (hasConnectedClients) broadcastState(state);
    if (!_mirrorSending || !client.connected) return;
    if (!mirrorWorthSending(_mirrorSent, state)) return;

    final wait = mirrorInterval - DateTime.now().difference(_mirrorSentAt);
    if (wait <= Duration.zero) {
      _sendMirror(state);
      return;
    }
    // Trop tôt après le précédent : l'envoi est retenu, et c'est le dernier
    // état connu qui partira à l'heure. Le geste se termine toujours par sa
    // valeur finale, jamais par une valeur intermédiaire restée en chemin.
    _mirrorFlush ??= Timer(wait, () {
      _mirrorFlush = null;
      if (_mirrorSending && client.connected) _sendMirror(_localState);
    });
  }

  void _sendMirror(PlaybackState state) {
    _mirrorFlush?.cancel();
    _mirrorFlush = null;
    _mirrorSent = state;
    _mirrorSentAt = DateTime.now();
    client.sendMirrorState(state);
  }

  /// Vrai si [next] diffère assez de [sent] pour mériter un envoi.
  ///
  /// L'envoi était cadencé sur la seule position de lecture : un état ne
  /// partait que lorsqu'elle changeait de demi-seconde. Or en pause elle ne
  /// bouge plus — la pause elle-même ne partait donc jamais, ni le volume
  /// réglé à l'arrêt, ni le défilement d'un document, dont la position de
  /// lecture est immobile par nature. Seuls les grands sauts passaient,
  /// parce qu'ils changeaient de page.
  ///
  /// On regarde désormais ce qui a changé, quoi que ce soit.
  static bool mirrorWorthSending(PlaybackState? sent, PlaybackState next) {
    if (sent == null) return true;
    if (next.status != sent.status) return true;
    if (next.file?.path != sent.file?.path) return true;
    if ((next.volume - sent.volume).abs() > 0.5) return true;
    if (next.currentPage != sent.currentPage) return true;
    if ((next.scrollFraction - sent.scrollFraction).abs() > 0.0005) return true;
    // Le zoom aussi : pincer sur le téléphone ne faisait que défiler sur le
    // PC (retour du 30 décembre).
    if ((next.zoom - sent.zoom).abs() > 0.01) return true;
    final moved = (next.position - sent.position).inMilliseconds.abs();
    // En lecture, un battement par demi-seconde suffit à tenir les deux
    // appareils ensemble. À l'arrêt, la position ne bouge que si on la
    // déplace : le moindre déplacement compte.
    final playing = next.status == PlaybackStatus.playing;
    return moved >= (playing ? 500 : 100);
  }

  /// Cale la lecture locale sur celle de l'appareil qui projette.
  ///
  /// On converge vers l'état reçu plutôt que de rejouer les gestes : un geste
  /// perdu ou reçu deux fois décalerait les deux lectures pour de bon, alors
  /// qu'un état en retard se rattrape de lui-même au message suivant.
  void _applyMirrorState(Map<String, Object?> payload) {
    if (!_mirroring || _remoteCommands.isClosed) return;

    final playing = payload['status'] == PlaybackStatus.playing.name;

    final positionMs = (payload['positionMs'] as num?)?.toInt();
    if (positionMs != null) {
      final cible = Duration(milliseconds: positionMs);
      final ecart = (cible - _localState.position).abs();
      // En lecture, seul un écart visible mérite un saut : se recaler à
      // chaque message hacherait la lecture au lieu de la suivre. À l'arrêt,
      // la position reçue ne bouge que si on la déplace : on s'y cale
      // exactement, sans quoi avancer pas à pas ne suivait jamais.
      final seuil = playing
          ? const Duration(milliseconds: 1200)
          : const Duration(milliseconds: 150);
      if (ecart > seuil) {
        _remoteCommands.add(SeekAbsolute(cible));
      }
    }

    final volume = (payload['volume'] as num?)?.toDouble();
    if (volume != null && (volume - _localState.volume).abs() > 0.5) {
      _remoteCommands.add(SetVolume(volume));
    }

    // Le zoom avant la position : la place dans le document dépend du zoom,
    // et le défilement se calcule sur le zoom visé.
    final zoom = (payload['zoom'] as num?)?.toDouble();
    if (zoom != null && zoom.isFinite && zoom > 0 && (zoom - _localState.zoom).abs() > 0.01) {
      _remoteCommands.add(SetZoom(zoom));
    }

    final page = (payload['page'] as num?)?.toInt();
    final scroll = (payload['scrollFraction'] as num?)?.toDouble();
    // La position dans le document fait foi quand l'autre appareil la
    // publie : les deux fenêtres n'ont pas la même forme, et « la page
    // courante » n'y désigne pas forcément la même. Suivre les deux à la
    // fois ferait sauter la vue à chaque message. Un document lu page par
    // page, lui, ne publie pas de position : c'est sa page qu'on suit.
    final followsScroll = scroll != null && (scroll > 0 || (page ?? 1) <= 1);
    if (followsScroll) {
      if ((scroll - _localState.scrollFraction).abs() > 0.0005) {
        _remoteCommands.add(ScrollTo(scroll));
      }
    } else if (page != null && page > 0 && page != _localState.currentPage) {
      _remoteCommands.add(GoToPage(page));
    }

    if (playing != (_localState.status == PlaybackStatus.playing)) {
      _remoteCommands.add(const TogglePlay());
    }
  }

  void broadcastState(PlaybackState state) {
    if (_clients.isEmpty) return;

    final msg = ConnectMessage(
      type: 'state',
      payload: {
        'status': state.status.name,
        'title': state.file?.name ?? '',
        'positionMs': state.position.inMilliseconds,
        'durationMs': state.duration.inMilliseconds,
        'volume': state.volume,
        'page': state.currentPage,
        'pageCount': state.totalPages,
        'isDocument': state.isDocument,
      },
    );
    final serialized = msg.envelope(++_outgoing);
    for (final client in _clients) {
      try {
        client.add(serialized);
      } catch (_) {}
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    // En-têtes CORS pour le réseau local
    // Aucun en-tête CORS, et c'est voulu : OMNIA Connect ne parle qu'à
    // l'application OMNIA d'en face, jamais à une page web. Avec
    // « Access-Control-Allow-Origin: * », n'importe quel site visité sur
    // cet appareil pouvait interroger ce serveur depuis le navigateur, en
    // profitant de ce qu'il est sur le réseau local de la victime.

    if (request.method == 'OPTIONS') {
      request.response.statusCode = HttpStatus.methodNotAllowed;
      await request.response.close();
      return;
    }

    final path = request.uri.path;

    if (path == '/api/status') {
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'status': 'online',
        'service': 'OMNIA Connect',
        'version': '1.0',
      }));
      await request.response.close();
      return;
    }

    if (path == '/api/ws') {
      final token = request.uri.queryParameters['token'];
      if (!_admits(token, request.connectionInfo?.remoteAddress)) {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
        return;
      }

      if (WebSocketTransformer.isUpgradeRequest(request)) {
        // Un appairage relie deux appareils : au-delà d'une poignée, ce
        // n'est plus un usage, c'est une façon d'épuiser le serveur.
        if (_clients.length >= maxClients) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          await request.response.close();
          return;
        }
        final peerHost = request.connectionInfo?.remoteAddress.address;
        final socket = await WebSocketTransformer.upgrade(request);
        _handleClientSocket(socket, peerHost: peerHost);
        return;
      }
    }

    if (path == '/api/screen') {
      await _handleScreenStream(request);
      return;
    }

    if (path == transferPath) {
      await transfers.serve(request);
      return;
    }

    if (path == transferUploadPath) {
      await uploads.serve(request);
      return;
    }

    if (path == '/api/stream') {
      await _handleStreaming(request);
      return;
    }

    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  }

  void _handleClientSocket(WebSocket socket, {String? peerHost}) {
    _clients.add(socket);
    if (!_connectionState.isClosed) {
      _connectionState.add(true);
    }

    // L'ordre et la cadence se tiennent par connexion : deux appareils
    // appairés ne se gênent pas l'un l'autre, et celui qui s'emballe ne
    // pénalise que lui-même.
    final gate = ConnectMessageGate();
    var fenetre = DateTime.now();
    var recues = 0;

    socket.listen(
      (data) {
        try {
          if (data is! String || data.length > connectMaxMessageBytes) return;

          // Cadence : une télécommande tenue par une main produit quelques
          // commandes par seconde. Un millier n'en vient jamais.
          final maintenant = DateTime.now();
          if (maintenant.difference(fenetre) >= const Duration(seconds: 1)) {
            fenetre = maintenant;
            recues = 0;
          }
          if (++recues > maxCommandsPerSecond) return;

          final decoded = jsonDecode(data) as Map<String, Object?>;
          final msg = ConnectMessage.fromJson(decoded);
          if (!gate.accepts(msg)) return;
          _processRemoteMessage(msg, peerHost: peerHost);
        } catch (_) {}
      },
      onDone: () {
        _clients.remove(socket);
        if (!_connectionState.isClosed) {
          _connectionState.add(_clients.isNotEmpty);
        }
      },
      onError: (_) {
        _clients.remove(socket);
        if (!_connectionState.isClosed) {
          _connectionState.add(_clients.isNotEmpty);
        }
      },
    );
  }

  /// Un déplacement relatif au-delà d'une journée n'est plus un geste.
  static const double _maxSeekSeconds = 24 * 60 * 60;

  /// Et aucun média ne dure plus de cent jours.
  static const double _maxPositionMs = 100 * 24 * 60 * 60 * 1000;

  /// Le nombre porté par [value], ou `null` s'il n'y en a pas d'utilisable.
  ///
  /// Un `clamp` ne rattrape pas tout : appliqué à « pas un nombre », il rend
  /// « pas un nombre », et la valeur entrerait quand même dans le lecteur.
  static double? _finite(Object? value) {
    if (value is! num) return null;
    final number = value.toDouble();
    return number.isFinite ? number : null;
  }

  void _processRemoteMessage(ConnectMessage msg, {String? peerHost}) {
    if (_remoteCommands.isClosed) return;
    switch (msg.type) {
      case 'togglePlay':
        _remoteCommands.add(const TogglePlay());
        break;
      // Les valeurs venues du réseau sont bornées avant d'entrer dans le
      // lecteur. Rien ne les vérifiait : une position de mille ans ou un
      // volume de l'ordre du milliard partaient telles quelles vers le
      // moteur, qui n'a pas à se défendre tout seul.
      case 'seekRelative':
        final seconds = _finite(msg.payload['seconds']);
        if (seconds == null) break;
        _remoteCommands
            .add(SeekRelative(seconds.clamp(-_maxSeekSeconds, _maxSeekSeconds)));
        break;
      case 'seekAbsolute':
        final ms = _finite(msg.payload['positionMs']);
        if (ms == null) break;
        _remoteCommands.add(
          SeekAbsolute(
            Duration(milliseconds: ms.clamp(0, _maxPositionMs).toInt()),
          ),
        );
        break;
      case 'volumeRelative':
        final delta = _finite(msg.payload['delta']);
        if (delta == null) break;
        _remoteCommands.add(VolumeRelative(delta.clamp(-100.0, 100.0)));
        break;
      case 'next':
        _remoteCommands.add(const NextFile());
        break;
      case 'previous':
        _remoteCommands.add(const PreviousFile());
        break;
      case 'nextPage':
        _remoteCommands.add(const NextPage());
        break;
      case 'previousPage':
        _remoteCommands.add(const PreviousPage());
        break;
      case 'openRemoteStream':
        final url = msg.payload['url'];
        // Un flux réseau, et rien d'autre : un chemin local, « file:// » ou
        // l'un des protocoles internes de mpv ne passent pas. L'appareil
        // relié projette ; il ne fait pas ouvrir ce qu'il veut ici.
        final uri = url is String && url.length <= 4096 ? Uri.tryParse(url) : null;
        if (url is String && uri != null && (uri.scheme == 'http' || uri.scheme == 'https') && uri.host.isNotEmpty) {
          // Le mode se déclare à l'ouverture : l'appareil qui projette en
          // décide, celui qui reçoit s'y conforme.
          _mirroring = msg.payload['mirror'] == true;
          _remoteCommands.add(OpenFile(url));
        }
        break;
      case 'mirrorState':
        _applyMirrorState(msg.payload);
        break;
      case 'transferOffer':
      case 'transferReply':
        _onTransferMessage(msg, peerHost, viaServer: true);
        break;
    }
  }

  /// Diffusion multimédia avec support RFC 7233 (HTTP Range Requests).
  Future<void> _handleStreaming(HttpRequest request) async {
    final token = request.uri.queryParameters['token'];
    final allowed = _projections[request.uri.queryParameters['id']];

    // Seul un fichier projeté d'ici, avec son propre jeton.
    if (allowed == null || !sameToken(token, allowed.token)) {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
      return;
    }

    final file = File(allowed.path);
    if (!file.existsSync()) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }

    final totalSize = await file.length();
    final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      // L'en-tête vient du client : il peut être absurde autant que
      // malveillant. « bytes=abc- » levait une exception qui remontait au
      // serveur, et une plage renversée ou hors du fichier faisait échouer
      // la lecture elle-même. On répond désormais ce que prévoit la norme.
      final rangeParts = rangeHeader.substring(6).split('-');
      final start = int.tryParse(rangeParts[0]);
      final asked = rangeParts.length > 1 && rangeParts[1].isNotEmpty
          ? int.tryParse(rangeParts[1])
          : totalSize - 1;
      if (start == null || asked == null || start < 0 || start >= totalSize) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers
            .add(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
        await request.response.close();
        return;
      }
      // Une fin au-delà du fichier se ramène à sa dernière position, comme
      // le veut la RFC 7233 ; une fin avant le début, elle, n'a pas de sens.
      final end = asked >= totalSize ? totalSize - 1 : asked;
      if (end < start) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers
            .add(HttpHeaders.contentRangeHeader, 'bytes */$totalSize');
        await request.response.close();
        return;
      }

      final chunkLength = end - start + 1;
      request.response.statusCode = HttpStatus.partialContent;
      request.response.headers.add(HttpHeaders.acceptRangesHeader, 'bytes');
      request.response.headers.add(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$totalSize');
      request.response.headers.contentLength = chunkLength;

      final stream = file.openRead(start, end + 1);
      await request.response.addStream(stream);
      await request.response.close();
    } else {
      request.response.statusCode = HttpStatus.ok;
      request.response.headers.add(HttpHeaders.acceptRangesHeader, 'bytes');
      request.response.headers.contentLength = totalSize;
      await request.response.addStream(file.openRead());
      await request.response.close();
    }
  }

  OmniaConnectClient? _client;

  /// Client permettant de se connecter à une autre instance OMNIA distante.
  OmniaConnectClient get client =>
      _client ??= OmniaConnectClient(onTransferMessage: _onTransferMessage);

  /// Jeton de session : 256 bits tirés du générateur cryptographique.
  ///
  /// Seize octets suffisaient à un appairage de salon, mais ce jeton est la
  /// seule chose qui sépare un appareil invité d'un inconnu : autant qu'il
  /// reste hors de portée d'une recherche exhaustive, aujourd'hui comme dans
  /// dix ans.
  /// Six chiffres tirés au hasard cryptographique.
  String _generatePin() {
    final rand = Random.secure();
    return List.generate(6, (_) => rand.nextInt(10)).join();
  }

  String _generateToken() {
    final rand = Random.secure();
    final bytes = List<int>.generate(32, (_) => rand.nextInt(256));
    return base64Url.encode(bytes);
  }

  /// Comparaison de jetons à temps constant.
  ///
  /// Une comparaison ordinaire s'arrête au premier caractère qui diffère :
  /// le temps de réponse trahit alors le nombre de caractères justes, et le
  /// jeton se devine de proche en proche au lieu d'être cherché en entier.
  static bool sameToken(String? given, String? expected) {
    if (given == null || expected == null) return false;
    if (given.length != expected.length) return false;
    var difference = 0;
    for (var i = 0; i < given.length; i++) {
      difference |= given.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return difference == 0;
  }

  void dispose() {
    stop();
    _client?.dispose();
    if (!_remoteCommands.isClosed) _remoteCommands.close();
    if (!_connectionState.isClosed) _connectionState.close();
    if (!_incomingTransfers.isClosed) _incomingTransfers.close();
    if (!_transferReplies.isClosed) _transferReplies.close();
  }
}

/// Pourquoi une tentative de connexion a échoué, dit pour l'utilisateur.
///
/// Le message d'échec ne nommait que les adresses essayées : impossible, sur
/// une capture, de distinguer un pare-feu qui se tait, un port fermé et un
/// code périmé — trois causes, trois remèdes.
class ConnectFailure {
  const ConnectFailure(this.reason, {this.definitive = false});

  /// La cause, en quelques mots.
  final String reason;

  /// Vrai quand réessayer ne changera rien : l'autre appareil a répondu, et
  /// c'est pour refuser.
  final bool definitive;

  @override
  String toString() => reason;
}

/// La cause lisible de [error], levée par une tentative de connexion.
ConnectFailure describeConnectFailure(Object error) {
  if (error is TimeoutException) {
    return const ConnectFailure('pas de réponse — pare-feu, ou réseau qui isole les appareils');
  }
  if (error is WebSocketException) {
    // Le serveur a répondu, mais pas pour ouvrir la liaison : code refusé
    // (le PC a été relancé depuis le scan) ou trop d'appareils déjà reliés.
    return const ConnectFailure(
      'refusé par l’autre appareil — rescannez le QR code',
      definitive: true,
    );
  }
  if (error is SocketException) {
    final code = error.osError?.errorCode;
    // 111 : Linux et Android ; 61 : macOS ; Windows remonte selon la couche
    // 10061 (Winsock) ou 1225 (« The remote computer refused the network
    // connection »).
    if (const {111, 61, 10061, 1225}.contains(code)) {
      return const ConnectFailure('connexion refusée — OMNIA Connect est-il ouvert ?');
    }
    // 101 et 113 : Linux et Android ; 51 et 65 : macOS ; 10051, 10065, 1231
    // et 1232 : Windows.
    if (const {101, 113, 51, 65, 10051, 10065, 1231, 1232}.contains(code)) {
      return const ConnectFailure('adresse injoignable depuis ce réseau');
    }
    return ConnectFailure('erreur réseau : ${error.osError?.message ?? error.message}');
  }
  return const ConnectFailure('échec inattendu');
}

/// Client OMNIA Connect pour se connecter à une instance distante (Desktop ou Mobile)
/// et faire office de télécommande interactive ou de passerelle de projection.
class OmniaConnectClient {
  OmniaConnectClient({this.onTransferMessage});

  /// Reçoit les propositions de fichiers et leurs réponses venues de l'hôte,
  /// avec l'adresse de cet hôte.
  final void Function(ConnectMessage msg, String? host)? onTransferMessage;

  /// Pourquoi chaque adresse a échoué à la dernière tentative, dans l'ordre
  /// des essais. Vide après une connexion réussie.
  final Map<String, ConnectFailure> lastFailures = {};

  WebSocket? _socket;
  final StreamController<PlaybackState> _remoteStateController =
      StreamController<PlaybackState>.broadcast();
  final StreamController<bool> _connectionController =
      StreamController<bool>.broadcast();

  Stream<PlaybackState> get remoteState => _remoteStateController.stream;
  Stream<bool> get isConnected => _connectionController.stream;
  bool get connected => _socket != null;

  String? host;
  int? port;
  String? token;
  String? deviceName;

  /// Numéro d'ordre des messages que ce client émet : il repart de zéro à
  /// chaque connexion, comme le contrôle qui l'attend en face.
  int _outgoing = 0;

  /// Établit la connexion avec l'hôte distant via WebSocket.
  /// Essaie chaque adresse annoncée, la plus probable d'abord.
  ///
  /// Laquelle joint l'autre appareil dépend de la façon dont les deux sont
  /// reliés — Wi-Fi par une box, point d'accès, lien Bluetooth — et celui qui
  /// annonce ne peut pas le deviner. Au lieu de parier sur une, on les essaie.
  ///
  /// Deux passes : sur un Wi-Fi partagé et chargé, une tentative perdue ne
  /// dit rien de la suivante — c'est le « parfois ça marche, parfois non ».
  /// Un refus franc de l'autre appareil, lui, ne se réessaie pas.
  Future<bool> connectAny(PairingTarget target, {String? name}) async {
    lastFailures.clear();
    final hosts = <String>{
      for (final host in <String>[target.host, ...target.alternates])
        if (host.isNotEmpty) host,
    };
    for (var pass = 0; pass < 2; pass++) {
      if (pass > 0) {
        if (lastFailures.values.any((f) => f.definitive)) break;
        await Future<void>.delayed(const Duration(milliseconds: 800));
      }
      for (final host in hosts) {
        final ok = await connect(
          host: host,
          port: target.port,
          token: target.token,
          name: name,
        );
        if (ok) {
          lastFailures.clear();
          return true;
        }
      }
    }
    return false;
  }

  Future<bool> connect({
    required String host,
    required int port,
    required String token,
    String? name,
  }) async {
    await disconnect();
    this.host = host;
    this.port = port;
    this.token = token;
    deviceName = name;
    // Le contrôle d'ordre d'en face repart de zéro à chaque connexion : le
    // compteur doit le suivre, sans quoi la première commande d'une nouvelle
    // session serait prise pour un rejeu de la précédente.
    _outgoing = 0;

    try {
      final tokenParam = token.isNotEmpty ? '?token=$token' : '';
      final uri = Uri.parse('ws://$host:$port/api/ws$tokenParam');
      _socket = await WebSocket.connect(uri.toString()).timeout(
        const Duration(seconds: 4),
      );
      if (!_connectionController.isClosed) {
        _connectionController.add(true);
      }

      // Mêmes règles qu'à l'arrivée côté serveur : taille bornée, version du
      // protocole exigée, et ordre strictement croissant. Un état de lecture
      // rejoué ramènerait l'affichage en arrière.
      final gate = ConnectMessageGate();

      _socket!.listen(
        (data) {
          try {
            if (data is! String || data.length > connectMaxMessageBytes) return;
            final decoded = jsonDecode(data) as Map<String, Object?>;
            final msg = ConnectMessage.fromJson(decoded);
            if (!gate.accepts(msg)) return;
            if (msg.type == 'transferOffer' || msg.type == 'transferReply') {
              onTransferMessage?.call(msg, this.host);
              return;
            }
            if (decoded['type'] == 'state') {
              final payload = decoded['payload'] as Map<String, Object?>? ?? {};
              final state = PlaybackState(
                status: PlaybackStatus.values.byName(payload['status'] as String? ?? 'idle'),
                position: Duration(milliseconds: (payload['positionMs'] as num?)?.toInt() ?? 0),
                duration: Duration(milliseconds: (payload['durationMs'] as num?)?.toInt() ?? 0),
                volume: (payload['volume'] as num?)?.toDouble() ?? 100.0,
                currentPage: (payload['page'] as num?)?.toInt() ?? 0,
                totalPages: (payload['pageCount'] as num?)?.toInt() ?? 0,
                file: payload['title'] != null && (payload['title'] as String).isNotEmpty
                    ? MediaFile(
                        path: payload['title'] as String,
                        type: (payload['isDocument'] as bool? ?? false)
                            ? MediaType.doc
                            : MediaType.video,
                      )
                    : null,
              );
              if (!_remoteStateController.isClosed) {
                _remoteStateController.add(state);
              }
            }
          } catch (_) {}
        },
        onDone: () {
          _socket = null;
          if (!_connectionController.isClosed) {
            _connectionController.add(false);
          }
        },
        onError: (_) {
          _socket = null;
          if (!_connectionController.isClosed) {
            _connectionController.add(false);
          }
        },
      );
      return true;
    } catch (error) {
      _socket = null;
      lastFailures[host] = describeConnectFailure(error);
      if (!_connectionController.isClosed) {
        _connectionController.add(false);
      }
      return false;
    }
  }

  /// Envoie une commande de télécommande à l'hôte distant.
  void sendCommand(PlayerCommand command) {
    if (_socket == null) return;
    ConnectMessage? msg;
    if (command is TogglePlay) {
      msg = const ConnectMessage(type: 'togglePlay');
    } else if (command is SeekRelative) {
      msg = ConnectMessage(type: 'seekRelative', payload: {'seconds': command.seconds});
    } else if (command is SeekAbsolute) {
      msg = ConnectMessage(
          type: 'seekAbsolute', payload: {'positionMs': command.position.inMilliseconds});
    } else if (command is VolumeRelative) {
      msg = ConnectMessage(type: 'volumeRelative', payload: {'delta': command.delta});
    } else if (command is NextFile) {
      msg = const ConnectMessage(type: 'next');
    } else if (command is PreviousFile) {
      msg = const ConnectMessage(type: 'previous');
    } else if (command is NextPage) {
      msg = const ConnectMessage(type: 'nextPage');
    } else if (command is PreviousPage) {
      msg = const ConnectMessage(type: 'previousPage');
    }
    if (msg != null) {
      try {
        _socket!.add(msg.envelope(++_outgoing));
      } catch (_) {}
    }
  }

  /// Ordonne à l'hôte distant de charger et projeter un flux HTTP.
  void projectStream(String streamUrl, {bool mirror = false}) {
    if (_socket == null) return;
    final msg = ConnectMessage(
      type: 'openRemoteStream',
      payload: {'url': streamUrl, 'mirror': mirror},
    );
    try {
      _socket!.add(msg.envelope(++_outgoing));
    } catch (_) {}
  }

  /// Envoie [msg] tel quel à l'hôte, dans son enveloppe numérotée.
  void send(ConnectMessage msg) {
    if (_socket == null) return;
    try {
      _socket!.add(msg.envelope(++_outgoing));
    } on Object {
      // Liaison coupée : la fermeture préviendra l'interface.
    }
  }

  /// Annonce l'état de lecture à l'appareil qui nous suit en miroir.
  void sendMirrorState(PlaybackState state) {
    if (_socket == null) return;
    final msg = ConnectMessage(
      type: 'mirrorState',
      payload: {
        'status': state.status.name,
        'positionMs': state.position.inMilliseconds,
        'volume': state.volume,
        'page': state.currentPage,
        'scrollFraction': state.scrollFraction,
        // Relatif à la largeur de la page (document) ou à l'image entière :
        // les deux appareils l'entendent de la même façon, quelle que soit la
        // taille de leur écran.
        'zoom': state.zoom,
      },
    );
    try {
      _socket!.add(msg.envelope(++_outgoing));
    } catch (_) {}
  }

  /// Déconnecte le client du serveur distant.
  Future<void> disconnect() async {
    try {
      await _socket?.close();
    } catch (_) {}
    _socket = null;
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
  }

  void dispose() {
    disconnect();
    if (!_remoteStateController.isClosed) _remoteStateController.close();
    if (!_connectionController.isClosed) _connectionController.close();
  }
}
