# Chantiers OMNIA

Inventaire des bugs et des fonctionnalités à venir, rangé par ordre de
travail. Couvre les deux dépôts : `OMNIA-Descktop` et `OMNIA-MOBILE`.

Source : tests de Steve des 3, 4, 7, 19 et 23 novembre, des 17, 22 et 30
décembre 2026. Dernière mise à jour : 30 décembre 2026.

**Échéance : mise en ligne sur les plateformes avant le 1er janvier 2027.**

**Règle d'ordre** : on descend la liste. Les régressions d'abord — ce qui
marchait et ne marche plus coûte plus cher que ce qui n'a jamais marché. Les
fonctionnalités ne commencent qu'une fois tous les bugs réglés.

---

## Où on en est

Chaque point porte deux cases. La première se coche quand la correction est
écrite et que la CI la compile ; la seconde quand **Steve l'a vue marcher**.
Seule la seconde vaut « réglé » : je ne peux pas lancer l'application ici.

| | Corrigé, compilé | Confirmé au test |
|---|---|---|
| 0.1 Mini-lecteur sans boutons | ✅ | — |
| 0.2 Curseur qui disparaît | ✅ | — |
| 1.1 Mini-lecteur figé au redimensionnement | ✅ | — |
| 1.2 Fenêtre floue | en partie | — |
| 1.3 Bords de fenêtre invisibles | ✅ | — |
| 1.4 Fermeture pas assez rapide | ✅ | — |
| 2.1 Fond noir de l'icône mobile | ✅ | — |
| 2.2 Fichiers voisins absents | ✅ | — |
| 2.3 Défilement en fenêtre flottante | ✅ | — |
| 2.4 Barre des documents sur mobile | ✅ | — |
| 3.1 Mode « Point d'accès » | ✅ | — |
| 3.2 Pare-feu | ✅ | — |
| 3.3 Lecture miroir | ✅ | — |
| 3.4 Erreur intermittente en Wi-Fi | message précisé, capture attendue | — |
| 4.1 Accueil mobile à quatre onglets | ✅ | — |
| 4.2 Actualiser la projection | ✅ | — |
| 4.3 Transfert de fichiers | ✅ | — |

---

## U. Retours du 30 décembre

Steve a testé les versions du 22 décembre (bureau v0.1.256, mobile
v0.1.188) : onze points, plus la veille d'Ubuntu signalée en cours de route.
Rien n'est compilé ici : la CI compile, Steve confirme. Bureau : vert en
**v0.1.257**.

### U.1 — Ubuntu : la machine se met en veille pendant une vidéo

Sans geste au clavier ni à la souris, la machine s'endormait en pleine
vidéo. OMNIA ne demandait l'inhibition qu'au portail du bureau
(`org.freedesktop.portal.Inhibit`, par wakelock_plus), et rien du tout
pendant un son.

- [x] Linux : la demande part par trois voies, chacune essayée à part —
      le gestionnaire de session de GNOME (`org.gnome.SessionManager`,
      veille et inactivité), l'économiseur d'écran
      (`org.freedesktop.ScreenSaver`, KDE, XFCE…) et le portail
      (`linux_screen_wake.dart`)
- [x] Pour tout, pas seulement la vidéo (`wakeNeedFor`, `screen_wake.dart`,
      identique dans les deux dépôts) : une vidéo qui joue garde l'écran
      allumé ; un son, ou une vidéo écoutée sans l'image, garde la machine
      éveillée et laisse l'écran s'éteindre ; un document ou une image en
      plein écran garde l'écran allumé ; en pause, rien
- [ ] À confirmer sous Ubuntu : une vidéo, puis un son, plus longtemps que
      le délai de mise en veille réglé dans Paramètres → Énergie

### U.2 — Mobile : le défilement se fige après une rotation

À chaque changement de largeur, la vue se recadrait deux fois — tout de
suite, puis 50 ms plus tard — avec la géométrie d'avant la rotation : le
défilement en cours s'interrompait, ou la vue partait hors du document.

- [x] Un seul recadrage, 300 ms après le dernier changement de largeur, puis
      retour à la même place dans le document (`pdf_stage.dart`)

### U.3 — Mobile : la fin du fichier dans le menu ⋮

- [x] Entrée « Fin de lecture » pour un son ou une vidéo : s'arrêter,
      passer au suivant, répéter le fichier, boucler sur le dossier — les
      modes du bureau, sans passer par les paramètres

### U.4 — La vitesse au pas de 0,05

De 1 à 1,25 d'un coup, c'était trop.

- [x] Les deux : pas de 0,05 dans les deux sens (1 ; 1,05 ; 1,1… et 0,95 ;
      0,9…) pour les touches, les menus et la vitesse par défaut des
      paramètres ; préréglages de 0,8 à 1,25 de 0,05 en 0,05
      (`PlaybackState.roundSpeed`)
- [x] Mobile : sélecteur −/+ 0,05, curseur cranté de 0,25 à 4, préréglages ;
      la feuille suit la vitesse en direct

### U.5 — Pistes audio et sous-titres toujours visibles

- [x] Mobile, menu ⋮ : « Piste audio » pour tout son ou vidéo, même avec une
      seule piste ou aucune annoncée ; « Sous-titres » pour toute vidéo,
      avec « Charger un fichier de sous-titres… »
- [x] Bureau : le bouton de piste audio de la barre apparaît dès qu'une vidéo
      s'affiche, et le menu contextuel a toujours son sous-menu (ils
      n'apparaissaient qu'à partir de deux pistes). Les sous-titres y
      étaient déjà pour toute vidéo

### U.6 — Projection miroir : le zoom

Pincer pour zoomer sur le téléphone ne faisait que défiler sur le PC : le
zoom ne partait pas.

- [x] Le zoom part avec l'état du miroir, et l'appareil qui suit l'applique
      avant la position. Dans tous les sens : téléphone → téléphone,
      téléphone → machine, machine → téléphone, machine → machine — le
      service est le même des deux côtés
- [x] Image : le pincement (écran ou pavé tactile) rejoint le zoom de la
      lecture, sur les deux ; double-toucher réajuste et oublie le pincement
- [x] PDF : le défilement reçu se calcule sur le zoom visé — il annulait le
      zoom encore en cours d'animation

### U.7 — Mobile : le son grésille au-delà de 120-130 %

VLC reste propre jusqu'à 200 % (son maximum). La libmpv d'Android
(libmpv-android-video-build v1.1.7) n'embarque que les filtres FFmpeg
`overlay` et `equalizer` : ni amplificateur, ni limiteur. mpv amplifiait
par son volume, et écrêtait.

- [x] Au-delà de 100 %, l'effet LoudnessEnhancer d'Android, posé sur la
      session audio de mpv (`audiotrack-session-id`) : la loi de VLC, +18 dB
      à 200 %, compressée au lieu d'écrêtée ; mpv reste à 100 %
      (`LoudnessBoost.kt`, `loudness_boost.dart`)
- [x] Si le téléphone refuse l'effet : l'ancienne courbe (+10 dB à 200 %)
- [ ] À confirmer à l'oreille : 150 % puis 200 % sur un morceau déjà fort

### U.8 — Mini-lecteur : la lecture s'arrêtait en quittant l'application

media_kit met la vidéo en pause quand l'application passe en arrière-plan
(`pauseUponEnteringBackgroundMode`, vrai par défaut).

- [x] Mobile : plus de pause dans le mini-lecteur (ni à l'écoute sans
      l'image) ; ailleurs, quitter l'application met toujours en pause
- [x] Bureau : une fenêtre réduite ou cachée ne met jamais en pause

### U.9 — Mobile : OMNIA Connect, la liaison sans passer par les paramètres

- [x] Panneau dépliable en haut d'OMNIA Connect : mode de liaison (Wi-Fi,
      point d'accès, Bluetooth), mode de projection (fichier, miroir,
      écran), et « Vérifier les adresses », qui refait le code
      d'appairage. Changer de liaison le refait aussi
      (`connect_link_panel.dart`) ; les paramètres gardent les mêmes choix

### U.10 — Mobile : la batterie

- Rien de continu trouvé en dehors de la lecture elle-même. Laissé en
  l'état, comme convenu ; une option « économie d'énergie » (moins
  d'effets, position rafraîchie moins souvent) reste possible plus tard

### U.11 — Ubuntu : publier en snap

- [x] Guide pour Claude Code sur la machine Ubuntu de Steve, dans le dépôt
      bureau : `docs/deploiement-snap-ubuntu.pdf` (et sa version texte,
      `docs/DEPLOIEMENT_SNAP.md`) — contexte, licence, compte et nom
      (`omnia-player`), construction, vérifications, publication
- [x] Brouillon `snap/snapcraft.yaml` (dépôt bureau) : FFmpeg et libmpv
      compilés en LGPL, avec des garde-fous qui arrêtent la construction
      sinon ; la libmpv2 et le FFmpeg d'Ubuntu, sous GPL, n'y entrent pas
- [x] Dans un snap, la mise à jour intégrée se coupe : c'est snapd qui met
      OMNIA à jour (`UpdateService.managedBySnap`)
- [ ] Construire, essayer et publier sur Ubuntu ; puis
      `THIRD_PARTY_NOTICES.md` et l'écran Licences pour le cas du snap

---

## T. Retours du 17 décembre

Steve a testé le dernier bureau avec un mobile plus ancien : les APK du 24
novembre n'avaient pas été construits (S.1). Les remarques arrivent en
plusieurs lots ; certaines reprennent des points déjà traités — celles du
24 novembre sont en S.8 à S.10.

### T.1 — Les deux compilations doivent passer

- [x] Bureau : vert, dernière version publiée **v0.1.252** (Windows et
      Linux)
- [x] Mobile : vert, dernière version publiée **v0.1.182** — la v0.1.180
      était la première depuis le 24 novembre. Le cache Gradle a suffi ; la publication, qui avait
      échoué une fois sans rien dire, se retente désormais et dit sa cause

### T.2 — Envoyer un fichier : la barre reste à 0 %

Relier les appareils et la télécommande marchaient parfaitement ; seul
l'envoi de fichiers restait à 0 %.

- [x] Cause la plus probable : un téléphone d'avant le 23 novembre ne sait
      pas « pousser » un fichier vers le PC. Le PC à jour attendait le
      fichier ; l'ancien téléphone attendait que le PC vienne le chercher.
      Désormais, sans nouvelles de l'expéditeur au bout de 15 secondes,
      celui qui reçoit va lui-même chercher le fichier : les deux versions
      se comprennent
- [ ] À confirmer au test, avec les deux applications à jour

### T.3 — Mobile : le mini-lecteur ne revient pas en grand

Ouvrir une vidéo depuis le gestionnaire de fichiers (« Ouvrir avec »),
passer en mini-lecteur, puis revenir en grand : l'application revenait à
son accueil, et le mini-lecteur continuait de jouer par-dessus. Ouverte
d'abord depuis OMNIA, la même vidéo revenait bien.

- [x] Cause : Android logeait l'OMNIA lancé par le gestionnaire de fichiers
      dans la tâche de ce gestionnaire — un second exemplaire, avec son
      propre moteur de lecture. L'agrandissement ramenait l'autre, resté à
      l'accueil. OMNIA n'existe plus qu'en un exemplaire (« singleTask ») :
      un fichier ouvert de l'extérieur arrive dans celui qui tourne déjà,
      et c'est lui qui revient en grand. Un moteur de lecture en moins en
      mémoire, au passage
- [ ] À confirmer au test

### T.4 — Licence de libmpv : vérifier, sans rien changer

Vérifié le 17 décembre dans les sources des bibliothèques réellement
embarquées. Rien n'a été modifié. Je ne suis pas juriste : c'est une
lecture technique des licences, à confirmer si l'enjeu commercial grandit.

- [x] **Android : LGPL.** OMNIA embarque la variante « default » de
      `media-kit/libmpv-android-video-build` v1.1.7, construite avec
      `-Dgpl=false` (mpv) et `--disable-gpl --disable-nonfree
      --enable-version3` (FFmpeg) : mpv en LGPL 2.1 ou plus, FFmpeg en
      LGPL 3. Une application fermée peut l'utiliser, sous conditions (voir
      plus bas)
- [x] **Windows : GPL — non conforme en l'état.** OMNIA embarque
      `mpv-dev-x86_64-20230924-git-652a1dd.7z` (media_kit_libs_windows_video
      1.0.11). Ce build date d'avant le 27 février 2024, jour où media_kit
      a remplacé `--enable-gpl` par `--disable-gpl` et ajouté `-Dgpl=false`
      (commit `b13bb9c7`) : il est donc sous GPL. Et media_kit n'a publié
      aucun build Windows plus récent. Distribuer une bibliothèque GPL avec
      une application « Tous droits réservés » est ce que la GPL interdit
- [x] **Linux : zone grise.** L'archive ne contient pas libmpv : le script
      d'installation prend celle de la distribution, construite en GPL
      (Ubuntu, Debian). OMNIA ne la distribue pas, mais pour la FSF, un
      programme lié à une bibliothèque GPL forme avec elle une œuvre
      dérivée, même livrée à part
- [x] **Le fichier LICENSE d'OMNIA interdit la décompilation.** La LGPL
      (2.1 § 6, 3 § 4) exige que les conditions d'une application liée à
      une bibliothèque LGPL autorisent sa modification et l'ingénierie
      inverse nécessaire pour la déboguer. La clause est à assortir d'une
      exception pour les bibliothèques LGPL — même sous Android
- [x] **Aucune mention des bibliothèques tierces** n'accompagne les
      applications : ni texte des licences LGPL/GPL, ni avis « utilise mpv
      et FFmpeg », ni lien vers leurs sources. La LGPL le demande
- [x] **Décision de Steve (17 décembre) : le choix A** — passer Windows à
      une libmpv LGPL, avec l'exception dans LICENSE et l'écran « Licences ».
      OMNIA reste « Tous droits réservés »
- [x] Windows : libmpv construite sous LGPL par zhongfly/mpv-winbuild
      (variante « lgpl ») — mpv au commit `af4a2cd749`, FFmpeg `43ba63865`.
      Ce dépôt ne garde ses versions que deux semaines : la CI la recopie
      une fois pour toutes, avec les sources de mpv et de FFmpeg, dans la
      pré-version `libmpv-lgpl-20261222` du dépôt bureau, d'où la
      compilation la télécharge (empreinte SHA-256 vérifiée). La pré-version
      n'est jamais « la dernière » : la mise à jour intégrée ne la voit pas
- [x] Elle est complète : la libmpv d'avant, réduite, ne lisait pas les
      images brutes et n'avait ni amplificateur ni limiteur (voir T.9). Le
      lancement réel de Windows lit désormais aussi une vidéo, et compte les
      couleurs à l'écran pour vérifier que l'image s'affiche
- [x] LICENSE (bureau et mobile) : les interdictions ne s'appliquent pas aux
      bibliothèques tierces ; celles sous LGPL peuvent être modifiées et
      remplacées, et l'ingénierie inverse est permise dans la seule mesure
      nécessaire pour déboguer ces modifications
- [x] THIRD_PARTY_NOTICES.md (bureau et mobile) et Paramètres → Licences :
      chaque bibliothèque, sa licence, l'adresse de son code source ; les
      paquets Dart y figurent d'eux-mêmes
- [ ] Linux : toujours la libmpv du système (zone grise ci-dessus)
- [ ] Pour être irréprochable : joindre aussi les sources de chaque
      dépendance LGPL contenue dans libmpv (libplacebo, fribidi…), et le
      texte intégral des licences dans l'application — pour l'instant, des
      liens vers gnu.org et les textes joints aux archives de sources

### T.5 — Extraire le son d'une vidéo

- [x] **Extraire le son** : clic droit sur une vidéo → « Extraire le son »
      (bureau et mobile), ou menu ⋮ d'une vidéo de l'accueil (mobile). Un
      nouveau fichier est créé à côté : « nom (son).m4a » pour un MP4 ou un
      MOV, « nom (son).mka » pour un MKV ou un WebM — jamais par-dessus un
      fichier existant. La vidéo n'est ouverte qu'en lecture : elle reste
      intacte. Un bandeau suit l'avancement, permet d'annuler, puis
      d'écouter le son ou d'ouvrir son dossier
- [x] Le son est **recopié tel quel**, sans réencodage : même qualité, et
      l'extraction va à la vitesse du disque. Écrit en Dart, sans FFmpeg ni
      libmpv : rien à ajouter côté licence, et ça marche aussi sous Windows
- [x] Sous Android, une vidéo reçue par « Ouvrir avec » n'est qu'une copie
      interne invisible : son son va dans Musique/OMNIA, et le système en
      est prévenu pour qu'il apparaisse tout de suite
- [x] Vérifié par la CI sur des fichiers fabriqués octet par octet, et sur
      de vraies vidéos créées par FFmpeg puis relues par ffprobe (MP4 table
      en tête et en fin, MOV en PCM, MKV en FLAC, WebM en Opus) : rien que
      le son, autant de paquets qu'à l'origine
- [ ] Pas encore : AVI, FLV, WMV, MPEG-TS et les MP4 fragmentés — OMNIA le
      dit en nommant le format
- [ ] À confirmer au test

Précision de Steve : « lire une vidéo uniquement en audio » n'est pas
l'extraction, mais un mode d'écoute — couper l'image, par exemple pour
mettre le téléphone en veille, puis la retrouver.

- [x] **Écouter sans l'image** : sur le téléphone, le bouton casque en haut
      de la lecture, ou ⋮ → « Écouter sans l'image » ; sur le bureau, le
      bouton casque de la barre et le clic droit. La piste vidéo n'est plus
      décodée du tout — c'est ce qui épargne la batterie —, le son continue
      sans coupure, la scène montre la vue d'un son. Le même bouton rallume
      l'image, là où en est le son. Le mode suit la liste de lecture et
      s'arrête à la fermeture du lecteur
- [x] **Téléphone verrouillé** : une vidéo avec son image se met en pause
      quand l'écran s'éteint ; sans l'image, elle continue. Une notification
      de lecture le permet — sans elle, Android gèle l'application peu après
      le verrouillage. Elle sert aussi aux sons, et porte lecture/pause,
      précédent, suivant et fermer, sur l'écran verrouillé comme pour un
      casque. Ses touches passent par le bus de commandes
- [x] Vérifié par la CI Linux sur le vrai moteur : une vraie vidéo, l'image
      coupée, le son qui avance, l'image qui revient au même endroit, la
      vidéo suivante elle aussi sans l'image, et la fermeture qui la rend
- [ ] À confirmer au test : écran verrouillé, plusieurs minutes, puis
      retour à l'image
- [ ] Limite connue : certains téléphones (Xiaomi, Huawei, Samsung en
      économie d'énergie forte) arrêtent quand même les applications en
      arrière-plan. Si le son s'arrête chez Steve, il faudra autoriser OMNIA
      dans les réglages de batterie du téléphone

### T.6 — Ne charger que ce qui sert

- [x] Bureau : le moteur de lecture (mpv) ne démarre qu'au premier son ou
      à la première vidéo (S.2)
- [x] Mobile : il démarrait avec l'application, même pour l'accueil, un PDF
      ou une photo. Il est maintenant créé, comme sur le bureau, à la
      première ouverture d'un son ou d'une vidéo ; la fermeture ne le crée
      plus pour l'arrêter. Et un fichier ouvert depuis un gestionnaire de
      fichiers ne lance plus un second exemplaire d'OMNIA (T.3)
- [x] Les autres modules — PDF, images, texte — ne réservent rien tant
      qu'aucun fichier de leur type n'est ouvert : un document se charge à
      l'ouverture et se libère à la fermeture
- [ ] À mesurer sur le téléphone de Steve (mémoire au repos, avant et après)

### T.7 — Mobile : le réglage du thème est branché (S.8)

Décision de Steve : le brancher.

- [x] Sombre, Clair, **Mixte** et Système, comme sur le bureau. En Mixte,
      l'interface est claire et l'espace du média — vidéo, image, PDF,
      son — noir
- [x] Sur le téléphone, les commandes flottent sur l'image, posées sur des
      voiles noirs : elles restent sombres dans tous les thèmes, sans quoi
      leurs textes seraient foncés sur le voile. Les feuilles d'options et
      la liste de lecture suivent le thème
- [x] Barre d'état : icônes foncées sur fond clair, claires sur la lecture
- [ ] À confirmer au test, écran par écran

### T.8 — Mobile : l'écran s'éteignait en pleine vidéo

Trouvé en préparant T.5 : rien ne gardait l'écran du téléphone allumé
pendant une vidéo — la règle existait, mais n'était branchée que sur le
bureau.

- [x] L'écran reste allumé tant qu'une vidéo joue avec son image, et
      seulement là. En pause, sur un son ou une vidéo écoutée sans l'image,
      il peut s'éteindre
- [ ] À confirmer au test


### T.9 — Bureau : le volume au-delà de 100 %

Retour du 17 décembre : le « 200 % » d'OMNIA sonnait comme 120 à 130 % dans
VLC, et dès 130 % le son grésillait, alors que VLC reste propre à 200 %.

- [x] Cause du niveau : en novembre (R.5), le 200 % avait été adouci à
      ×3,2 (+10 dB) parce que ×8 saturait. VLC, lui, multiplie par 8 à
      200 % : (volume / 100)³
- [x] Cause du grésillement : OMNIA amplifiait avec le volume de mpv, qui
      s'applique après tous les filtres. Les crêtes qui dépassaient le
      maximum numérique étaient coupées net
- [x] Désormais : la loi de VLC jusqu'à 200 % (×8), et l'amplification
      passe par un filtre suivi d'un limiteur, qui rabaisse les crêtes en
      douceur au lieu de les couper. Jusqu'à 100 %, rien ne change. Le gain
      se règle dans le filtre sans le refaire : pas de coupure à chaque cran
- [x] Vérifié par la CI sur le vrai moteur, sous Linux et sous Windows :
      mpv écrit ce qu'il ferait entendre, et l'on mesure ×8 à 200 %, ×3,4 à
      150 %, aucun échantillon saturé sur un son fort à 200 %, et un son
      intact jusqu'à 100 %
- [x] **Windows, trouvé par la CI le 17 décembre** : la libmpv d'alors,
      réduite, n'avait ni l'amplificateur ni le limiteur de FFmpeg. Au-delà
      de 100 %, le moteur ne jouait plus rien (v0.1.254). Corrigé par la
      libmpv LGPL complète (T.4) ; la vérification sous Windows est
      désormais bloquante : une version qui n'y arrive pas n'est pas publiée
- [ ] À confirmer à l'oreille, avec les mêmes vidéos que dans VLC
- [ ] Mobile : sa libmpv (Android) n'embarque ni amplificateur ni limiteur
      de FFmpeg. Il garde la courbe adoucie de R.5 ; à revoir si le même
      écart se fait entendre sur le téléphone

### T.10 — Bureau : fermer OMNIA en plein écran

Retour du 22 décembre : en plein écran, la barre de titre disparaît, et
avec elle le bouton de fermeture ; il fallait repasser en fenêtre ou en
mini-lecteur pour fermer l'application.

- [x] En plein écran, deux boutons en haut à droite : quitter le plein
      écran, et fermer OMNIA (même chemin que la barre de titre : un
      document modifié demande d'abord s'il faut l'enregistrer). Ils
      suivent les contrôles : visibles au moindre mouvement, effacés
      pendant le film
- [ ] À confirmer au test

### T.11 — La marque OMNIA

Retour du 21 décembre : plus de grand « O » devant le nom, seulement
« OMNIA », soigné, sur le bureau comme sur le mobile.

- [x] Une même marque pour les deux : capitales larges et espacées, dans la
      police de l'interface à sa graisse pleine, que la lumière du
      projecteur traverse jusqu'au « A » ambré. En-tête de l'accueil mobile
      (sans le carré « O »), écrans de démarrage, barre de titre du bureau
- [x] Au passage : les paramètres du mobile affichaient « v0.1.0 » quelle
      que soit la version ; ils affichent désormais la vraie
- [ ] À confirmer à l'œil


### T.12 — Mobile : un son continue derrière l'accueil

Retour du 21 décembre : une vidéo écoutée sans l'image doit se comporter
comme un son. Le retour mène à la page précédente, le son continue, et un
cadre dit ce qui joue ; un toucher y ramène.

- [x] Un son, ou une vidéo écoutée sans l'image : le retour d'Android et la
      flèche ← en haut de la lecture réduisent le lecteur. L'accueil
      revient, le son continue
- [x] Un bandeau « en cours de lecture » au-dessus des onglets : titre,
      progression, lecture/pause et fermer. Un toucher ramène à la lecture.
      Ouvrir un autre fichier ou fermer le média rend le lecteur en grand.
      Tout passe par le bus : MinimizePlayer, RestorePlayer
- [x] Une vidéo avec son image, un document, une photo : rien ne change
- [x] Menu ⋮ de la lecture : « Créer un fichier audio » sur une vidéo — le
      bouton d'extraction n'avait pas été trouvé — et « Fermer le média ».
      Sur le bureau, c'est le clic droit sur la vidéo → « Extraire le son »
- [ ] À confirmer au test

### T.13 — Mobile : la carte SD n'apparaissait pas

Retour du 18 décembre : la mémoire interne apparaissait, pas la carte SD.

- [x] OMNIA demandait les stockages au seul gestionnaire de volumes
      d'Android, que certains téléphones renseignent mal. Il les cherche
      aussi par le dossier propre à l'application sur chaque volume
      externe, que donne Android sans permission, et par les volumes que
      connaît le magasin de médias
- [ ] À confirmer au test : si la carte n'apparaît toujours pas, dire où
      on la cherche (onglet Dossiers, accueil…) et le modèle du téléphone


### T.14 — Ce qui manquait encore, de la liste du 22 décembre

Steve a transmis une liste de fonctions qui « font la différence ». Faites
celles qui ne mettent rien d'existant en danger :

- [x] **Minuterie de sommeil** (bureau et mobile) : une pause dans 15, 30,
      45, 60, 90 ou 120 minutes, ou à la fin du fichier, sans enchaîner.
      Bureau : clic droit sur la scène ; mobile : menu ⋮ de la lecture.
      Commande SetSleepTimer, sur le bus
- [x] **Touches média du clavier** : « piste suivante » et « piste
      précédente » s'ajoutent à « lecture/pause », qui marchait déjà
- [x] **Télécommande** : une petite vibration à chaque bouton, pour piloter
      le PC sans regarder l'écran
- [x] **Confidentialité** : PRIVACY.md à la racine des deux dépôts — l'adresse
      à donner aux boutiques —, et le même texte dans Paramètres →
      Confidentialité, lisible sans connexion
- [x] **Signaler un problème** (Paramètres) : un rapport à copier, avec la
      version et le système, rien de personnel, et l'adresse où le déposer
- [x] **Permissions au bon moment** : la caméra n'est plus demandée au
      premier lancement, seulement au moment de scanner un QR code ; la
      permission du micro, déclarée mais jamais utilisée, est retirée
- [x] Déjà là : lecture en arrière-plan et contrôles sur l'écran verrouillé
      (T.5), gestes du lecteur mobile (glisser pour avancer, luminosité à
      gauche, volume à droite, double toucher ±10 s), écran allumé pendant
      la vidéo seulement (T.8), un APK par architecture, vérification de
      nouvelle version
- [ ] Plus tard, à décider avec Steve (risque ou temps) : contrôles média du
      système hors de la fenêtre (Windows et le menu son d'Ubuntu),
      reconnexion automatique au dernier PC, transferts qui reprennent après
      une coupure, boutons de volume du téléphone vers le PC, palette de
      commandes (Ctrl+K), réglages mémorisés par fichier, accueil du premier
      lancement, conversion vers MP3/Opus (il faudrait un encodeur ; OMNIA
      recopie le son tel quel)
- [ ] À confirmer au test

---

## S. Retours du 23 novembre — avant la mise en ligne

Steve a testé le bureau ; le mobile n'a pas pu l'être, l'APK n'ayant pas été
construit. Rangés par ordre de travail.

### S.1 — L'APK du 19 novembre n'a pas été construit

Un seul test en échec (la page Paramètres au format téléphone lisait l'état
de lecture, qui démarre media_kit, absent des tests) : la CI s'arrête avant
la construction de l'APK.

- [x] Test corrigé (`63e0365`)
- [x] APK construit par la CI : version v0.1.161
- [ ] 24 novembre : les deux APK suivants n'ont pas été construits, et le
      téléphone a été testé avec une ancienne version. Le code n'y était
      pour rien : Maven Central refusait les téléchargements de Gradle
      (« 429 Too Many Requests »). Les dépendances de Gradle sont désormais
      gardées en cache d'une exécution à l'autre, et une compilation qui
      échoue pour une raison de réseau est relancée deux fois. APK
      publié le 17 décembre : v0.1.180

### S.2 — Ubuntu : la machine plante toujours

Après 30 à 40 minutes sans souci, les plantages reprennent, de plus en plus
rapprochés. VLC aussi a fini par planter la machine, plus tard : la cause
n'est peut-être pas OMNIA seul (chaleur, mémoire, pilote graphique). Steve
fera faire un diagnostic de la machine par une session Claude Code sous
Ubuntu et me le transmettra.

- [x] Lire le diagnostic de la machine (24 novembre, session Claude Code
      sur l'Ubuntu de Steve, un Latitude E6420) : **le pilote graphique
      Intel (i915) quand il décode la vidéo lui-même (VAAPI, pilote i965)
      sur la puce Sandy Bridge**. Six gels sur six pendant une vidéo
      décodée ainsi — sous VLC comme sous OMNIA —, échecs d'allocation de
      surfaces juste avant, puis verrouillage complet sans un mot du noyau.
      Écartés : chaleur (66 °C, aucun ralentissement), mémoire (40 % utilisée
      six minutes avant le gel, aucun OOM), défaut matériel (aucune erreur
      machine). Aggravants : VT-d qui met i915 en mode dégradé, le second
      GPU NVIDIA (nouveau) réveillé des dizaines de fois par session
- [x] OMNIA coupe d'office le décodage matériel sur les puces Intel
      Ironlake et Sandy Bridge sous Linux, reconnues à leur identifiant ; le
      processeur décode à leur place. Réglage « Décodage matériel »
      (Automatique / Activé / Désactivé) dans Paramètres → Lecture, et sous
      Linux « Rendu vidéo par la carte graphique » en dernier recours
- [ ] Côté machine, à décider par Steve : libérer le disque (la racine est
      pleine à 100 %, ce qui efface aussi les journaux), lire VLC sans
      décodage matériel (`vlc --avcodec-hw=none`), `intel_iommu=igfx_off`,
      et dans le BIOS « Integrated only » pour éteindre le GPU NVIDIA
- [x] Le moteur mpv — ses fils, sa surface vidéo, son contexte graphique
      sous Linux — n'est plus créé dans une fenêtre qui n'affiche que des
      documents : avec deux PDF et une vidéo, un moteur au lieu de trois
- [ ] Alléger encore si le diagnostic désigne autre chose

### S.3 — Notes dans les PDF, lisibles partout

Poser un commentaire, l'enregistrer dans le PDF ; une note écrite par OMNIA
se lit dans les autres lecteurs, et une note écrite ailleurs se lit dans
OMNIA. Bureau et mobile. (Suite de R.13.)

- [x] Bureau : moteur pdfium, commandes, enregistrement sûr (`b97b268`)
- [x] Bureau : bouton « Ajouter une note », clic sur la page, marqueurs,
      relire, modifier, supprimer
- [x] Commenter un passage de texte sélectionné : il est surligné, et le
      commentaire s'y attache (annotation « Surlignage » de la norme, lue
      par Acrobat et les autres). Par « Commenter » à côté de « Copier »,
      ou par le bouton des notes, qui devient « Commenter la sélection »
- [x] Mobile : bouton, toucher sur la page, marqueurs, relire, modifier,
      supprimer. Un PDF reçu par « Ouvrir avec » n'est qu'une copie dans
      les fichiers d'OMNIA : on n'y propose pas de note, elle se perdrait

### S.4 — Lire une vidéo dont le téléchargement est incomplet

VLC lit une vidéo encore en cours de téléchargement, ou dont le
téléchargement s'est arrêté ; OMNIA non.

- [x] Ouvrir les fichiers partiels (`.part`, `.crdownload`…) et ceux qui
      grossissent encore, sur le bureau et le mobile : la marque du
      navigateur s'efface, un nom muet se reconnaît à ses premiers octets,
      et mpv suit de lui-même un fichier qui grossit

### S.5 — Interconnexion, comme Xender

Tout appareil qui a OMNIA doit pouvoir envoyer à tout autre : téléphone ↔
PC, PC ↔ PC, téléphone ↔ téléphone, sans blocage du pare-feu. Depuis un
fichier ouvert, OMNIA Connect doit proposer de l'envoyer, en plus des trois
modes de projection.

- [x] Envoyer le fichier ouvert depuis OMNIA Connect (bureau et mobile)
- [x] Un fichier passe toujours par le chemin que la liaison a ouvert :
      quand celui qui envoie s'est connecté à l'autre, il pousse le fichier
      au lieu d'attendre qu'on vienne le chercher. Le pare-feu d'un PC
      laisse sortir, pas entrer : l'envoi ne s'y heurte plus
- [x] Tous les cas d'appairage : chaque appareil sait héberger (QR et
      code) et rejoindre (scan ou code) ; téléphone ↔ PC, PC ↔ PC et
      téléphone ↔ téléphone passent par les mêmes écrans, reformulés pour
      ne plus supposer « le PC » en face
- [x] Le chemin sans pare-feu : quand le téléphone ne joint pas le PC, il
      propose que le PC se connecte à lui en tapant son code. Le PC ne
      fait alors que sortir ; avec le dépôt poussé, projection mise à
      part, tout passe — envois de fichiers compris, dans les deux sens

### S.6 — Sécurité et bugs

- [x] OMNIA Connect laissait entrer sans jeton tout appareil du réseau
      local : n'importe qui sur le même Wi-Fi pouvait piloter OMNIA. Le
      code à recopier porte désormais un secret à six chiffres tiré à
      chaque session (« 192.168.1.24:41530-482913 »), dix essais faux
      ferment la porte une minute, et « réseau local » ne laisse plus
      passer d'adresses publiques en 172.x. **Les deux applications
      doivent être à jour pour se relier.**
- [x] Le flux de projection servait n'importe quel fichier du disque à
      qui présentait le jeton de session (tout appareil qui avait scanné le
      QR code, ou à qui l'on avait projeté un média) : clés et mots de passe
      compris. Il ne sert plus que les fichiers projetés, chacun sous un
      identifiant et un jeton à lui ; le chemin complet ne quitte plus
      l'appareil
- [x] Un appareil relié pouvait faire ouvrir n'importe quelle adresse au
      lecteur (chemin local, `file://`, protocoles internes de mpv) : seuls
      les flux `http`/`https` passent
- [x] La mise à jour du bureau écrivait l'installateur dans le dossier
      temporaire commun, sous un nom prévisible, puis l'exécutait sans
      contrôle : un autre compte de la machine pouvait y glisser le sien.
      Elle télécharge désormais dans un dossier privé tiré au hasard, en
      https seulement, et n'exécute que si la taille et l'empreinte SHA-256
      publiée avec la version correspondent. Sans paquet pour le système,
      elle le dit au lieu de simuler un téléchargement
- [x] Un document projeté se copiait sans limite de taille : un appareil
      relié pouvait remplir le disque. Borne de 2 Gio
- [x] « Son sans image » sur une autre machine Ubuntu : le rendu matériel
      démarrait sans savoir transmettre l'image à Flutter (partage
      EGLImage refusé par le pilote) — et une fonction absente du pilote
      fait arrêter le programme par libepoxy. Le module vidéo teste
      désormais ce partage avant de l'utiliser, et passe de lui-même au
      rendu logiciel s'il échoue
- [x] OMNIA nettoie ses propres fichiers, et seulement les siens : les
      affiches de l'accueil sont bornées (600, les plus récemment vues
      gardées) ; les copies de documents projetés et les téléchargements de
      mise à jour sont effacés après 12 heures — plus tôt, une autre
      fenêtre ouverte pouvait perdre la copie qu'elle affichait
- [x] Le script d'installation Linux installe lui-même libmpv quand elle
      manque (apt, dnf, zypper ou pacman), et dit clairement quand la
      distribution est trop ancienne (libmpv 1 seulement, Ubuntu 22.04 par
      exemple)
- [ ] Ubuntu 22.04 et autres distributions à libmpv 1 : OMNIA, compilé sur
      Ubuntu 24.04, y demande libmpv 2. Une seconde archive Linux,
      compilée sur 22.04, les couvrirait
- [ ] Relire le reste du code à la recherche de failles et de bugs non vus
- [x] La cause de chaque extrait raté remonte désormais en annotation
- [x] **Extraits sous Windows : ils fonctionnent** depuis la libmpv LGPL
      complète (T.4) — CI du 22 décembre, étape « Extrait écrit par
      libmpv » au vert sous Windows pour la première fois. Le message
      « pas encore disponibles sous Windows » est retiré
- [x] Extraits sous Linux : **ils fonctionnent** avec le vrai moteur
      (extrait écrit, lisible, sans fichier de travail laissé, cache
      rendu). La CI du 24 novembre a relevé deux défauts, corrigés : en
      pause, OMNIA pouvait commencer un extrait — la dernière position
      envoyée par mpv arrivait juste après la pause et passait pour de la
      lecture ; et l'essai de vidéo brute ne défilait pas, media_kit coupant
      la vidéo quand aucune fenêtre ne l'affiche (défaut du test seul)

### S.7 — Mobile : les aperçus de l'accueil clignotent parfois

Retour du 24 novembre, sur la rangée horizontale « Ajoutés récemment ».

- [x] À chaque retour dans l'application — volet des notifications,
      fenêtre d'autorisation, écran rallumé —, la rangée se relisait en
      repassant par des cases vides : tous les aperçus disparaissaient
      puis revenaient. L'ancienne liste reste désormais affichée pendant la
      relecture (la vue « Tout afficher » aussi)
- [x] Une case qui revenait à l'écran en défilant passait une trame par
      l'icône d'attente, même quand son aperçu était déjà en mémoire. Elle
      l'affiche maintenant d'emblée, et l'icône reste dessous pendant le
      décodage au lieu d'un trou transparent. La grande image de reprise
      en haut de l'accueil profite du même raccourci
- [x] Le hall du bureau avait le même défaut pour les affiches de vidéos :
      même correction. Au passage, les affiches gardées en mémoire sont
      bornées (240, les plus récemment vues) ; jusque-là, une longue séance
      à parcourir des milliers de vidéos les gardait toutes

### S.8 — Un troisième thème : « Mixte »

Retour du 24 novembre : en thème clair, tout ce que le média ne couvre pas
devenait blanc — les bandes autour d'une vidéo, le tour d'une image, le fond
entre les pages d'un PDF.

- [x] Bureau : thème **Mixte** dans Paramètres → Général → Thème.
      L'interface reste claire (barre de titre, panneau, commandes), et
      l'espace du média — vidéo, image, PDF, son — est noir, mini-lecteur
      compris. Le thème clair, lui, ne change pas
- [x] **Mobile : le réglage du thème est branché** (décision de Steve, 17
      décembre) — voir T.7

### S.9 — Windows : la fenêtre ne se redimensionne pas par le haut

- [x] La barre de titre masquée laisse au système les bords gauche, droit
      et bas, mais étend l'application jusqu'au sommet de la fenêtre : plus
      aucun bord haut où l'attraper. OMNIA fournit désormais lui-même le
      bord haut et ses deux coins, comme il fournit déjà les quatre bords
      sous Linux ; les clics sur la barre de titre passent toujours, et un
      glissement pris par le bord ne déplace pas la fenêtre en même temps

### S.10 — Une bande noire au-delà du trait gris du bord

- [x] Windows : la couleur de fond donnée à la fenêtre au démarrage
      (sombre) était appliquée par window_manager à toute la fenêtre, y
      compris aux huit pixels de bord que le système garde autour de
      l'application pour la redimensionner, et qui doivent rester
      invisibles. D'où le noir au-delà du trait gris, à gauche, à droite et
      en bas. Cette couleur n'est plus donnée sous Windows : l'application
      peint son propre fond
- [ ] Linux : la fenêtre n'a aucun bord autour de l'application (OMNIA
      dessine les siens) ; rien de tel n'y est attendu. À confirmer au test

---

## R. Retours du 19 novembre — à traiter avant tout le reste

Steve a testé la refonte : « intéressante », mais pas encore au niveau d'un
lanceur de jeux. L'application approche de sa mise en ligne : chaque point
doit être propre. Rangés par ordre de travail.

### R.1 — Ubuntu : la machine entière plante (le plus urgent)

Trois fenêtres ouvertes — deux documents, une vidéo — et la machine se fige
environ toutes les dix minutes ; seul le bouton de redémarrage la relance.
Steve a cessé d'utiliser OMNIA. Risque aussi sous Windows.

- [ ] Trouver ce qui grossit ou tourne sans fin (mémoire, processeur,
      carte graphique) avec trois fenêtres ouvertes
- [ ] Le corriger, et le prouver par un essai d'endurance en CI
- [ ] Confirmé au test

### R.2 — Interconnexion et pare-feu (prendre le temps)

Toujours le pare-feu. Souhait : quand le téléphone scanne le QR code du PC
(par exemple via le point d'accès), le PC affiche une demande pour laisser
passer OMNIA, ou ajoute la règle qui autorise l'appareil, sans aller la
créer à la main dans le pare-feu.

- [x] Autoriser OMNIA dans le pare-feu à l'installation (Windows et Linux).
      Windows : l'installateur demande les droits d'administrateur et pose
      la règle ; Linux : `install.sh` ouvre le port avec ufw ou firewalld
- [x] Sur le PC, dès que le code d'appairage s'affiche : si le pare-feu
      bloque, la demande d'autorisation vient d'elle-même (Windows et Linux)
- [ ] Revoir tout le parcours de connexion, mode par mode
- [ ] Confirmé au test

### R.3 — Le hall du bureau : au niveau d'une PS5

- [x] Mode « Affiche » : le changement de fond doit être franc, pas léger
- [x] Mode « Image » : l'image ne couvrait qu'une petite partie du fond ;
      elle doit couvrir toute la fenêtre
- [x] Nouveau mode « Aperçu » : l'aperçu du fichier survolé (image de la
      vidéo, page du document, la photo) d'un côté, et un dégradé tiré de
      ses couleurs de l'autre. Sans fichier : un beau dégradé de couleurs
- [x] Thème clair : le hall doit y être aussi beau qu'en sombre (le fond
      ne changeait plus)
- [x] Bande d'affiches : défiler à la souris. Pas de barre de défilement
      (elle abîmerait le design) : le curseur collé au bord gauche ou droit
      fait défiler dans ce sens
- [ ] Propositions de design et de fonctionnalités pour l'esthétique
      « lanceur de jeux »

### R.4 — Bureau : le visualiseur d'images

Après une rotation, même au zoom maximal, l'image reste centrée avec du
noir des deux côtés. Le grand côté de l'image doit pouvoir occuper toute la
largeur de l'écran.

- [x] Ajustement et zoom qui tiennent compte de la rotation (double clic :
      le grand côté remplit l'écran)
- [ ] Confirmé au test

### R.5 — Son au-delà de 100 %

Vers 200 %, le son se dégrade, alors que VLC reste propre au même niveau.
Vérifier aussi le mobile.

- [x] Une courbe de volume plus douce au-delà de 100 % (bureau et mobile) :
      200 % vaut +10 dB, au lieu de +18 dB qui écrêtait
- [ ] Confirmé au test

### R.6 — Mini-lecteur du bureau : l'affichage du volume

En mode normal, régler le volume affiche son niveau en haut ; dans le
mini-lecteur, plus rien.

- [x] L'affichage du volume dans le mini-lecteur

### R.7 — Réglage « Toucher l'écran met en pause »

Bureau et mobile, audio et vidéo : un réglage pour activer ou non la pause
par un clic ou un toucher sur l'image. Désactivé, l'écran reste utilisable
normalement, mais la lecture continue.

- [x] Le réglage, sur les deux plateformes : Paramètres → Lecture, « Un
      clic (un toucher) sur l'image met en pause »

### R.8 — Mobile : la carte mémoire n'apparaît pas dans Dossiers

Le téléphone a un stockage interne et une carte mémoire ; seul le stockage
interne s'affiche.

- [x] Lister tous les volumes, carte mémoire comprise : demandés à Android
      (gestionnaire de stockage) et non plus lus dans « /storage », que
      les versions récentes refusent ; chaque carte sous son nom

### R.9 — Mobile : la page Paramètres ne prend pas tout l'écran

Avant, elle glissait de gauche à droite avec une croix pour la fermer ;
dans l'onglet, elle ne remplit plus l'écran.

- [x] La page des paramètres en plein écran dans son onglet, bien rangée :
      de bord à bord, les sections en onglets nommés qui défilent en haut
      sur téléphone, en colonne sur tablette

### R.10 — Mobile : boutons du haut peu visibles sur une image ou une vidéo

Les boutons en haut (mini-lecteur, paramètres) manquent de contraste.

- [x] Un fond plus foncé derrière eux : chaque bouton sur sa pastille
      sombre, icônes blanches en thème clair aussi, voile prolongé,
      boutons de 44 points

### R.11 — Mobile : la même refonte que le bureau

- [x] Le hall du mobile, avec ses modes de fond, en sombre et en clair :
      Aperçu (la séance en scène, l'image nette fondue dans le dégradé de
      ses couleurs, bouton « Reprendre »), Affiche, Image (copiée dans
      OMNIA), Uni ; réglage dans Paramètres → Général

### R.13 — Commenter les PDF

Demande du 19 novembre : pouvoir insérer des commentaires dans un PDF.
Jusqu'ici, le PDF n'était jamais modifiable. pdfium, déjà embarqué, sait
créer des annotations et enregistrer le document.

- [x] Ajouter une note à un endroit de la page, la relire, la modifier, la
      supprimer ; enregistrer dans le PDF (lisible par les autres lecteurs)
- [ ] Bureau, puis mobile — suite en S.3

### R.12 — Transfert de fichiers : expliquer à Steve comment s'en servir

Steve ne l'a pas encore essayé.

- [x] Déjà codé (4.3) ; mode d'emploi donné dans la conversation

---

## 0. Régressions — ça marchait avant

### 0.1 — Bureau : le mini-lecteur n'a plus aucun bouton

En mode mini-lecteur, les boutons apparaissaient un instant puis
disparaissaient totalement. Plus de fermeture, plus d'épinglage, plus de zoom.

> « Dès qu'on se met en mode mini-lecteur, les boutons apparaissent un
> moment, après ça a disparu totalement. […] Il y a une personne qui a cassé
> quelque chose là-bas qu'il ne fallait pas. »

**Cause** (`3d6c736`) : deux, et il fallait les deux. Un document effaçait sa
barre dans le mini-lecteur comme ailleurs, alors que ses commandes sont tout
ce qu'il a. Et le clic du mini-lecteur passait par la fonction dont un
document coupe justement le réveil : rien ne pouvait les rappeler.

- [x] Corrigé, compilé
- [ ] Confirmé au test

### 0.2 — Bureau : le curseur de la souris disparaît avec la barre

> « Ce qui était dit de demander de faire disparaître au bout de 5 secondes
> d'inactivité, c'est uniquement la barre de dessous là. Le curseur devait
> rester intact. »

**La règle voulue, pour mémoire** : seule la barre s'efface, au bout de cinq
secondes. Faire défiler ne la ramène pas. Seul un **clic** dans la fenêtre la
ramène. Le curseur ne disparaît jamais sur un document.

**Cause** (`3d6c736`) : le code effaçait le pointeur avec les commandes sans
distinguer une vidéo d'un document.

- [x] Corrigé, compilé
- [ ] Confirmé au test

---

## 1. Bureau

### 1.1 — Le mini-lecteur plante au redimensionnement

Signalé depuis le 3 novembre, corrigé deux fois à côté avant de trouver.

**Cause réelle** (`549ef71`) : à chaque image d'un redimensionnement, la vue
PDF demande un ajustement à la largeur. Il était exécuté par un zoom **animé**
dont la fin était **attendue** dans la file des commandes. Or pdfrx remet son
animation à zéro à chaque changement de taille, et une animation annulée ne se
termine jamais. La file étant strictement ordonnée, cette première commande
suspendue emportait toutes les suivantes : plus de défilement, plus de zoom,
plus de sortie du mini-lecteur.

L'ajustement se fait désormais sans animation, et plus aucune commande
n'attend la fin d'une animation. Deux filets restent en place au cas où : les
appels à la fenêtre sont bornés (`7e0c67a`), et une commande qui ne répond pas
en soixante secondes est abandonnée **en disant son nom** (`76244e5`).

> Si un message « la commande … n'a pas abouti » apparaît un jour, il désigne
> le coupable : me l'envoyer tel quel.

- [x] Corrigé, compilé
- [ ] Confirmé au test

### 1.2 — La fenêtre devient floue

À l'agrandissement rapide, et parfois à l'ouverture d'un fichier.

> « Ce genre de petits bugs là ne doit pas exister. »

**Cause** (`549ef71`) : la même que 1.1 pour l'agrandissement — tant que les
ajustements animés se succédaient, la page restait en transition entre deux
tailles. Et à l'ouverture, le média entrait à 98,5 % de sa taille dans un
fondu : rééchantillonné, donc mou le temps de la transition.

**Ce qui peut rester** : sous Windows, pendant qu'on étire une fenêtre, le
système montre l'ancienne image étirée tant que la nouvelle n'est pas
dessinée. Les deux retards ci-dessus sont corrigés ; il peut subsister un
flou bref à l'agrandissement rapide. Le suspect suivant est connu : le
greffon de fenêtre (`window_manager`) répond à Windows qu'il n'a rien à
redessiner quand la fenêtre change de taille. Le corriger demande d'embarquer
ce greffon dans le projet, et risque d'échanger le flou contre un
clignotement — à n'essayer que si le test le demande, dans un commit à part.

- [x] Deux causes corrigées, compilées
- [ ] Test : dire si le flou persiste, et **où** — document ou vidéo, Windows
      ou Ubuntu, en étirant le bord ou en agrandissant d'un coup

### 1.3 — On ne distingue pas les bords de la fenêtre

> « Lorsque j'essaie de redimensionner une des fenêtres, je n'arrive même pas
> à savoir où la fenêtre commence. […] Sur Ubuntu, comme mon fond d'écran est
> noir, les bordures ne se distinguent même pas du fond d'écran. Je suis
> obligé de passer l'application au thème clair avant de pouvoir la
> redimensionner. »

**Cause** (`a027e12`) : la barre de titre du système est masquée, donc le
système ne dessine plus de bord, et rien ne l'avait remplacé. OMNIA dessine
maintenant un trait, d'une couleur prise à l'écart du fond de l'application
**et** d'un bureau sombre.

- [x] Corrigé, compilé
- [ ] Confirmé au test — notamment deux fenêtres superposées, et Ubuntu sur
      fond noir

### 1.4 — La fermeture n'est pas encore assez rapide

La référence est VLC.

> « Je ne veux pas une application de basse gamme, je veux une application
> qui soit une référence. »

**Cause** (`de9cc83`) : la fenêtre restait affichée pendant qu'OMNIA coupait
le son puis enregistrait son état — jusqu'à plus de trois secondes dans le
pire cas. Elle disparaît maintenant à l'instant du clic, en même temps que le
son ; l'enregistrement se fait derrière, fenêtre déjà invisible. Rien n'est
perdu : ce qui était enregistré l'est toujours.

- [x] Corrigé, compilé
- [ ] Confirmé au test

---

## 2. Mobile

### 2.1 — L'arrière-plan noir de l'icône ne part pas

Écarté par les tests de Steve : redémarrage, vidage du cache,
**désinstallation complète puis réinstallation**. Ce n'était donc pas le cache
du lanceur, contrairement à ce que j'avais conclu le 3 novembre.

**Cause réelle** (`485dd05`) : j'avais rendu le fond de l'icône adaptative
transparent pour qu'elle n'ait « pas de fond ». Or un lanceur découpe les deux
couches à sa forme, et là où elles sont toutes deux transparentes il peint du
**noir**, pas le fond d'écran. Android impose une plaque : on n'en choisit que
la couleur.

L'icône a désormais une plaque claire (le blanc chaud de la palette), et le
moniteur y prend un cadre prune pour rester lisible. Le dessin est aussi rendu
plus petit, pour ne pas être rogné par un lanceur à icônes rondes.

**À savoir** : une icône Android *sans aucune plaque* n'existe pas depuis
Android 8. Si la plaque claire ne convient pas, sa couleur se change en une
ligne — dire laquelle.

- [x] Corrigé, compilé
- [ ] Confirmé au test

### 2.2 — Les fichiers voisins manquent à l'ouverture depuis l'extérieur

En ouvrant un fichier depuis le gestionnaire de fichiers (« Ouvrir avec →
OMNIA »), le menu latéral ne montrait pas les autres fichiers du même dossier.

**Cause** (`c154067`) : un gestionnaire de fichiers partage par son propre
fournisseur, dont OMNIA ne savait pas tirer le vrai chemin ; il se rabattait
sur MediaStore, qui ne montre que les médias — un document n'y avait donc
jamais de voisins. Le chemin est maintenant lu dans l'adresse elle-même, et
vérifié (existence, nom, taille) avant d'être utilisé.

- [x] Corrigé, compilé
- [ ] Confirmé au test — dire depuis **quel gestionnaire de fichiers**, si
      cela ne marche pas : chacun a sa façon d'écrire ses adresses

### 2.3 — Pas de défilement du document en mini-lecteur

> « Il ne croit pas que quelqu'un peut arriver à lire le document en mode de
> mini-lecteur. À moins s'il est sur une grosse tablette. Mais il va quand
> même falloir arranger ça. »

**Cause** (`1ca8d0a`) : la fenêtre flottante montrait une image fixe de la
page, et le geste partait faire défiler la vue de l'application — qui ne
dessine rien tant qu'elle est en arrière-plan. Rien ne pouvait donc bouger.

Le défilement se fait maintenant dans la fenêtre même. Tirer au-delà du bas
ou du haut tourne la page. La fenêtre d'un document est en hauteur (3:4) et
non plus en 16:9. Un fichier texte y affiche son texte, et non son seul titre.

- [x] Corrigé, compilé
- [ ] Confirmé au test

### 2.4 — La barre des documents ne s'efface pas

> « Tu dois implémenter ça comme tu as fait pour le lecteur vidéo. »

**Cause** (`02966e1`) : le minuteur tournait bien depuis `9f65c9d`, mais
l'affichage l'ignorait — une condition disait « sur un document, toujours
visible ». Steve avait raison : ce n'était pas fait.

Même règle que sur le bureau : cinq secondes, le défilement ne la rappelle
pas, un toucher bref la rappelle.

- [x] Corrigé, compilé
- [ ] Confirmé au test

---

## 3. Interconnexion

### 3.1 — Le mode « Point d'accès » refuse toujours

> « Le problème à ce niveau, c'est juste peut-être au niveau du bouton.
> Parce que j'ai essayé la connexion, ça a pris instantanément. »

**Cause** (`fcf0954`, `8d45d9f`) : Steve avait vu juste. Le mode exigeait de
reconnaître une interface de partage de connexion. Or des deux appareils
reliés, un seul partage — l'autre n'a qu'une adresse Wi-Fi ordinaire — et
celui qui partage ne montre pas toujours son interface. L'adresse trouvée est
désormais acceptée. Celle des données mobiles, privée mais injoignable, n'est
plus annoncée : elle coûtait une tentative perdue à chaque appairage.

- [x] Corrigé, compilé
- [ ] Confirmé au test

### 3.2 — Le pare-feu : il a fallu le désactiver

> « Si on désactive notre pare-feu, on est exposé. »

> « Si un équipement essaie de se connecter via OMNIA Connect, ça envoie une
> notification à notre machine pour dire que telle personne veut se
> connecter. Si on accepte, ça part créer une règle qui permet de projeter
> sans désactiver le pare-feu. »

**Une limite à connaître** : quand le pare-feu bloque, la demande de connexion
n'arrive jamais jusqu'à OMNIA — c'est justement ce que « bloquer » veut dire.
L'application ne peut donc pas afficher « tel appareil veut se connecter »
pour une connexion que le pare-feu a déjà refusée. La règle doit exister
**avant**. D'où deux pièces distinctes :

- [x] L'installateur pose la règle (`c0d6d92`) — mais seulement pour une
      installation « pour tous les utilisateurs »
- [x] OMNIA vérifie le pare-feu à l'ouverture d'OMNIA Connect et, s'il
      bloque, propose d'autoriser OMNIA d'un clic (`32293e7`). Windows demande
      la confirmation d'administrateur ; un refus ne change rien.
- [ ] Confirmé au test : pare-feu **allumé**, ouvrir OMNIA Connect sur le PC,
      cliquer « Autoriser OMNIA dans le pare-feu », puis appairer
- [ ] Demander l'accord à l'arrivée d'un appareil **inconnu** — c'est une
      protection de plus, à faire avec le chantier de sécurité 7.1

**Ce que le test a révélé en chemin** : la règle de l'installateur pouvait ne
servir à rien. Quand on ferme sans répondre la boîte de Windows « le pare-feu
a bloqué certaines fonctionnalités », Windows crée des règles d'**interdiction**
pour l'application — et une interdiction l'emporte toujours sur une
autorisation. Le bouton retire donc d'abord celles qui visent OMNIA.

**À garder en tête** : la règle rend le serveur d'OMNIA Connect joignable
depuis le réseau, y compris un réseau public. Il ne tourne que lorsque la
fenêtre OMNIA Connect a été ouverte, mais ses protections restent celles
décrites en 7.1 — raison de plus pour ne pas laisser ce chantier attendre.

### 3.3 — La lecture miroir ne suit pas les petits gestes

| Geste | Avant |
|---|---|
| Avance brusque (2ᵉ → 10ᵉ minute) | suivait |
| Avance lente à la molette | ne suivait pas |
| Saut de page (1 → 30) | suivait |
| Défilement lent d'un document | ne suivait pas |
| Pause sur le mobile | ne suivait pas |
| Volume | suivait parfois |

> « J'ai l'impression que l'envoi des commandes n'est pas temps réel. […] On
> ne peut pas me dire que c'est un problème de connexion. »

**Cause** (`1cd7279`, `ede071a`) : ce n'était pas le réseau, et Steve avait
raison sur le rythme. L'envoi était cadencé sur la seule position de lecture :
un état ne partait que lorsqu'elle changeait de demi-seconde. En pause elle ne
bouge plus — la pause elle-même ne partait donc jamais. Et la position de
lecture d'un document est immobile par nature : seuls les changements de page
passaient.

L'envoi regarde maintenant ce qui a changé, quoi que ce soit, et part en
soixante millisecondes au plus. Le lecteur PDF publie sa position dans le
document, et non plus sa seule page.

- [x] Corrigé, compilé
- [ ] Confirmé au test — pause, volume, avance lente, défilement lent

### 3.4 — Message d'erreur intermittent en Wi-Fi

Sur un Wi-Fi partagé avec d'autres appareils, l'appairage marche parfois et
échoue parfois, avec un message. **Capture d'écran attendue de Steve.**

Le correctif 3.1 peut y avoir changé quelque chose : l'adresse des données
mobiles n'est plus essayée en premier.

- [x] En attendant la capture, ce qui vaut quelle que soit la cause :
      l'appairage fait deux passes sur toutes les adresses annoncées (une
      tentative perdue sur un Wi-Fi chargé ne condamne plus la suivante),
      et le message d'échec donne, pour chaque adresse, **sa cause** : pas
      de réponse (pare-feu, ou réseau qui isole les appareils), connexion
      refusée (OMNIA Connect fermé), refus de l'autre appareil (rescanner le
      QR code), ou adresse injoignable. Le PC essaie désormais lui aussi
      toutes les adresses du téléphone, et non plus la première seule.
- [ ] Capture du message au prochain échec : il dira maintenant laquelle
      de ces causes est en jeu.

---

## 4. Fonctionnalités — seulement après les bugs

### 4.1 — Refonte de l'accueil mobile

Référence citée : Visual Player.

**Menu de navigation en bas, quatre onglets** — aucune application mobile
d'aujourd'hui n'en est dépourvue.

1. **Accueil**
   - Défilement **horizontal** : fichiers récemment ajoutés au téléphone,
     tous types confondus. Bouton « Tout afficher » qui déploie la liste
     complète sur toute la page.
   - Défilement **vertical** : fichiers récemment ouverts (l'existant).
   - **Aperçus (previews)** partout : vidéos comme documents.
   - Le chemin d'accès sort de la ligne — « ce n'est pas esthétique ».
     Il passe dans un **menu à trois points** par fichier : détails,
     emplacement, ouvrir le dossier contenant.
2. **Dossiers** — parcourir le téléphone depuis l'application, chercher un
   fichier ou un dossier, l'ouvrir d'un clic.
3. **OMNIA Connect** — voir 4.2.
4. **Paramètres** — déplacés du haut vers le bas.

**Menu à trois points en haut à droite**, présent en permanence (accueil,
document, vidéo) : Ouvrir un fichier, Ouvrir un dossier, Rotation d'écran.
Les boutons « Ouvrir fichier » et « Ouvrir dossier » quittent l'accueil.

**Fait, première version** :
- [x] Quatre onglets en bas : Accueil, Dossiers, Connect, Paramètres. Ils
      occupent l'écran tant qu'aucun média n'est ouvert ; le lecteur prend la
      place à l'ouverture et la rend à la fermeture, sur l'onglet quitté.
- [x] Accueil : bande horizontale « Ajoutés récemment » (lue dans la
      bibliothèque d'Android) avec « Tout afficher » ; liste « Ouverts
      récemment » avec aperçu, barre d'avancement et « Reprise à 12:05 sur
      40:00 » à la place du chemin.
- [x] Aperçus : image de la vidéo, pochette de la musique, photo, première
      page du PDF. Les documents texte gardent l'icône de leur type.
- [x] Menu à trois points par fichier : Ouvrir, Ouvrir l'emplacement (qui
      bascule sur l'onglet Dossiers, dans le bon dossier), Détails.
- [x] Dossiers : parcourir les stockages, chercher dans le dossier et ses
      sous-dossiers, ouvrir d'un toucher, « Lire tout le dossier ».
- [x] Menu à trois points en haut à droite, à l'accueil comme dans le
      lecteur ; les deux gros boutons flottants ont disparu.
- [ ] Confirmé au test

**Ce que la refonte a révélé** : l'ancien écran d'accueil n'était affiché
nulle part. Ce que Steve voyait était l'état vide du lecteur. La demande
d'autorisation du mini-lecteur au premier lancement (`007185d`) vivait dans
cet écran fantôme : elle ne s'est donc jamais déclenchée. Elle est maintenant
dans l'accueil réel.

**À savoir** : sans l'accès à « tous les fichiers », Android ne montre à OMNIA
que les vidéos, musiques et images. Les documents n'apparaissent alors ni
dans « Ajoutés récemment » ni dans les dossiers ; l'onglet Dossiers le dit et
propose d'accorder l'accès. C'est désormais la justification de cette
autorisation, signalée par l'audit de sécurité (7.2).

### 4.2 — Projeter sans rescanner

Aujourd'hui, changer de fichier oblige à rescanner le QR : l'appareil distant
continue d'afficher l'ancien fichier.

> « Je dois juste cliquer sur le bouton de projection. J'actualise. »

- [x] Première étape : déjà relié au PC, OMNIA Connect s'ouvre directement
      sur la télécommande et son bouton « Projeter », au lieu du code
      d'appairage. Changer de fichier puis projeter ne demande plus de
      rescanner.
- [x] « Actualiser la projection » dans le menu à trois points en haut à
      droite, en première ligne, dès qu'un média est ouvert et que le
      téléphone est relié au PC. Un toucher envoie le média en cours, dans
      le mode de projection choisi (fichier, miroir ou écran) ; le résultat
      s'affiche en bas de l'écran. Plus besoin de rouvrir OMNIA Connect.
- [x] La liaison tient hors de la fenêtre OMNIA Connect : elle était déjà
      portée par l'application entière, pas par la fenêtre.
- [ ] Confirmé au test : changer de fichier, puis menu → « Actualiser la
      projection », et le PC affiche le nouveau fichier.

OMNIA Connect reste également accessible depuis les paramètres : l'onglet
est un raccourci, pas un déplacement.

### 4.3 — Transfert de fichiers

Transférer un fichier d'un appareil à l'autre, avec choix du dossier de
destination, sur n'importe lequel des trois modes de liaison.

**Fait, première version** :
- [x] « Envoyer un fichier au PC » dans OMNIA Connect sur le téléphone, une
      fois relié ; « Envoyer un fichier au téléphone » dans la fenêtre OMNIA
      Connect du PC, dès qu'un téléphone est relié. Le fichier part par la
      liaison en place, quel que soit son mode (Wi-Fi, point d'accès,
      Bluetooth).
- [x] Celui qui reçoit voit qui envoie, le nom et la taille, et choisit :
      Refuser, ou Recevoir — avec le dossier de destination, modifiable par
      « Changer ». Par défaut : `Téléchargements/OMNIA`. Le dernier dossier
      choisi est repris jusqu'à la fermeture d'OMNIA.
- [x] Barre d'avancement, « Annuler », puis « Ouvrir » (si OMNIA sait le
      lire) et, sur PC, « Afficher dans le dossier ». Sur le téléphone, le
      fichier reçu apparaît aussitôt dans la galerie et l'accueil.
- [x] L'expéditeur suit : proposé, en cours, arrivé, refusé ou échoué.
- [ ] Confirmé au test, dans les deux sens

**Sécurité, choisie d'office** tant que les décisions de 7.1 attendent :
- rien ne s'écrit sans que la personne devant l'appareil qui reçoit ait
  accepté, et une seule demande s'affiche à la fois (une autre est refusée
  d'office : un appareil du réseau ne peut pas couvrir l'écran de fenêtres) ;
- l'expéditeur ne sert que le fichier proposé, sous un jeton propre à cette
  proposition, jusqu'à la réponse finale ou 30 minutes au plus — jamais un
  chemin choisi par l'autre ;
- le fichier est cherché à l'adresse d'où vient la liaison, pas à une
  adresse dictée par le message ;
- le nom reçu est assaini (« ../../x » reste dans le dossier choisi), un
  fichier existant n'est jamais écrasé, la taille annoncée est exigée à
  l'octet près, et un transfert interrompu ne laisse aucun fichier tronqué.

**À savoir** : sur le téléphone, ranger ailleurs que dans `Download` demande
l'accès à « tous les fichiers ». Un appareil resté sur une version
antérieure ignore la proposition : l'expéditeur le dit au bout de deux
minutes sans réponse.

---

## 5. Refonte des interfaces — quand tout le reste est réglé

Ne commence **qu'une fois toutes les fonctionnalités en place et tous les
bugs réglés**. C'est une refonte, pas une retouche, et elle touche les deux
plateformes.

> « Côté IHM, l'application est nulle. […] Côté back-end, tout ce qui tourne
> en arrière-plan, je peux dire c'est bon. »

> « Pour un grand public, je ne vois pas en quoi quelqu'un devrait installer
> ça alors qu'il peut se contenter de VLC. »

**La référence visée, dite explicitement** : l'interface d'accueil d'une
console — PlayStation, Nintendo — et surtout les façades d'émulateurs, leur
page de bibliothèque de jeux. L'accueil qu'on parcourt, les vignettes qui
défilent, le fond personnalisable.

> « Je veux une interface que des gens pourront ouvrir rien que pour la
> laisser sur leur bureau, parce que je veux quelque chose de beau. »

Priorité : le bureau est « carrément très moche » ; le mobile est moins
urgent, et sa refonte d'accueil est déjà cadrée en 4.1.

- [x] Références retenues : l'accueil PS5 (fond tiré du jeu sélectionné),
      celui de la Switch (bande de grandes tuiles, la sélection agrandie et
      cerclée), les façades d'émulateurs en plein écran — Playnite,
      LaunchBox Big Box, ES-DE — (fiche du jeu au-dessus de la bande, fond
      flouté, navigation à la manette)
- [x] Maquette montrée le 17 novembre, **validée par Steve** : « le design
      que tu m'as montré est bon ». Exigences rappelées : tout responsive,
      aucun texte qui déborde, bonne ergonomie, marges et espacements soignés
- [x] Bureau, accueil : « le hall ». Bande d'affiches des médias récents
      (image tirée du film par libmpv, pochette, première page du PDF, la
      photo), sélection éclairée par le projecteur, fond qui suit la
      sélection, fiche de la séance (titre, où l'on en est, Reprendre),
      rayons (Tout, Vidéos, Musique, Documents, Images), heure et date.
      Clavier : ← → Entrée, comme à la manette. Détail dans `DESIGN.md` §7
- [x] Fond d'écran personnalisable : affiche sélectionnée, image à soi, ou
      uni (Paramètres → Général → Fond de l'accueil)
- [x] Images des films : vérifiées en CI contre le vrai libmpv, sous Windows
      et sous Linux. Le libmpv livré sous Windows n'a pas le filtre de
      réduction : l'extracteur s'en passe alors, l'image arrive plus grande
- [x] Palette : plus aucune couleur hors de DESIGN.md (verts, rouges divers
      remplacés par l'ambre du projecteur, la Poussière ou l'Alerte)
- [ ] Manette de jeu : la navigation est prête (← → Entrée), il reste à lire
      la manette elle-même. Demande un greffon natif, et le nom des boutons
      change d'une manette à l'autre : à faire avec la manette de Steve sous
      la main pour l'essayer
- [x] Rayons remplis aussi par les dossiers personnels (Vidéos, Musique,
      Images, Documents ; « Vidéos » et « Musique » d'un Ubuntu en français
      compris) : un premier lancement n'ouvre plus sur un hall vide. Parcours
      borné (3 niveaux, 3 secondes, dossiers cachés et corbeille sautés), hors
      de l'interface. Désactivable : Paramètres → Général → Fichiers de vos
      dossiers
- [x] Panneau du dossier et liste du mini-lecteur : chaque fichier a sa
      petite affiche, cerclée d'ambre pour celui en cours. Les images des
      vidéos se tirent d'abord pour ce qui est à l'écran ; ce qu'on a fait
      défiler est abandonné, pas calculé pour rien
- [x] Mobile, accueil : en tête, la carte « Reprendre » de la dernière
      séance entamée — son image en grand, cerclée d'ambre, le titre, où
      l'on en est, le faisceau, un bouton lecture de 48 px —, sur un fond
      tiré de la même image. Hauteur bornée (160 à 300 px), titre coupé net
      avec un grand texte
- [ ] Refonte page par page, la suite : lecteur, paramètres, fenêtres
      OMNIA Connect
- [ ] Confirmé au test

---

## 6. Horizon

### 6.1 — Lanceur de jeux PC

Le même soin d'interface, appliqué à une bibliothèque de jeux. OMNIA sert
d'entraînement : on apprend la façade ici avant de la faire là-bas.

> « J'avais vu l'interface, waouh, ça m'a impressionné. On aurait dit qu'on
> était sur une PlayStation, et il manipulait même avec les manettes. »

Les projets plus lointains ont leurs propres fichiers :
[`PROJET-LABORATOIRE-VIRTUEL.md`](PROJET-LABORATOIRE-VIRTUEL.md) et
[`PROJET-MONDE-GENERE.md`](PROJET-MONDE-GENERE.md).

---

## 7. Sécurité — décisions en attente

Audit du 4 novembre. Les failles faibles et moyennes sont corrigées
(`ec62097`, `2502901`). Restent :

### 7.1 — Critiques

- [ ] **Clé de signature Android publiée** dans un dépôt public, avec son
      mot de passe écrit en clair dans `android/app/build.gradle` (valeur de
      repli des variables d'environnement). **Décision attendue** :
      générer une nouvelle clé (impose une désinstallation/réinstallation aux
      utilisateurs actuels) ou garder celle-ci en sachant qu'elle est
      publique. La clé est dans l'historique git : la retirer du HEAD ne
      suffit pas.
- [x] **Tout appareil du réseau local est admis sans jeton** sur `/api/ws`
      — corrigé le 23 novembre (S.6) : jeton du QR code ou secret à six
      chiffres
- [x] **Lecture de n'importe quel fichier** via `/api/stream?path=` —
      corrigé (S.6) : seuls les fichiers projetés sont servis
- [x] **`openRemoteStream` ouvre n'importe quelle URL** dictée par le client
      — corrigé (S.6) : `http` et `https` seulement

### 7.2 — Élevées

- [ ] Tout circule en clair : pas de TLS
- [x] En attendant, plus de fausse promesse : OMNIA Connect et les
      Paramètres annonçaient un « chiffrement de session » qui n'existe pas.
      Ils disent maintenant que la liaison passe par le réseau local, sans
      Internet, et n'est pas chiffrée — à réserver à un réseau de confiance
- [ ] `REQUEST_INSTALL_PACKAGES` et `MANAGE_EXTERNAL_STORAGE` à justifier ou
      retirer
- [ ] Les trois interrupteurs d'OMNIA Connect ne sont lus nulle part :
      décoratifs, et tous à `true` par défaut
- [ ] `usesCleartextTraffic="true"`, aucun `networkSecurityConfig`
- [ ] Aucune minification ni obfuscation

### 7.3 — Licence des binaires

Vérifié le 4 novembre. Côté Windows, OMNIA embarque
`mpv-dev-x86_64-20230924-git-652a1dd.7z`, et non le paquet `mpv-dev-lgpl-*`
que l'auteur amont documente comme le seul sous LGPL. Un build mpv standard
est GPL : le distribuer avec une application « Tous droits réservés » est ce
que la GPL interdit. Android et Linux ne posent pas ce problème.

**Décision attendue** : basculer le build Windows sur la variante LGPL et
respecter ses obligations, publier OMNIA sous GPL, ou assumer.

Revérifié le 17 décembre (T.4) : confirmé pour Windows, avec la date du
changement chez media_kit. Android est bien en LGPL ; Linux est une zone
grise ; et le LICENSE d'OMNIA, qui interdit la décompilation, contredit la
LGPL même sous Android.

---
