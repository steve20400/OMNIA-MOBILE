# Bibliothèques tierces d'OMNIA

OMNIA — bureau et mobile — s'appuie sur des bibliothèques tierces. Chacune
reste sous sa propre licence : les conditions du fichier `LICENSE` d'OMNIA ne
s'appliquent pas à elles. La même liste est consultable dans l'application,
dans Paramètres → Licences.

Fichier identique dans les dépôts bureau et mobile.

## Lecture audio et vidéo : mpv et FFmpeg

| Plateforme | Bibliothèque embarquée | Licence | Code source correspondant |
|---|---|---|---|
| Windows | `libmpv-2.dll`, construite par zhongfly/mpv-winbuild (variante « lgpl », x86_64) — mpv au commit `af4a2cd74959`, FFmpeg au commit `43ba63865` | mpv : LGPL 2.1 ou ultérieure ; FFmpeg : LGPL 3 | [Version `libmpv-lgpl-20261222` du dépôt OMNIA](https://github.com/steve20400/OMNIA-Descktop/releases/tag/libmpv-lgpl-20261222) : archive de la bibliothèque et archives des sources de mpv et de FFmpeg |
| Android | `libmpv.so`, construite par media-kit/libmpv-android-video-build v1.1.7, variante « default » (mpv `-Dgpl=false`, FFmpeg `--disable-gpl --disable-nonfree --enable-version3`) | mpv : LGPL 2.1 ou ultérieure ; FFmpeg : LGPL 3 | [libmpv-android-video-build v1.1.7](https://github.com/media-kit/libmpv-android-video-build/tree/v1.1.7) |
| Linux | aucune : OMNIA utilise la libmpv installée par le système | celle de la distribution | celui de la distribution |

**Remplacer la bibliothèque.** La LGPL permet de modifier ces bibliothèques
et de les remplacer par sa propre version : sous Windows, c'est le fichier
`libmpv-2.dll`, à côté d'`omnia.exe` ; sous Android, `libmpv.so`, dans l'APK.
Le fichier `LICENSE` d'OMNIA autorise l'ingénierie inverse dans la seule
mesure nécessaire pour déboguer de telles modifications.

**Textes des licences.** [LGPL 2.1](https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html),
[LGPL 3](https://www.gnu.org/licenses/lgpl-3.0.html). Ils sont aussi joints
aux archives de sources : `LICENSE.LGPL` pour mpv, `COPYING.LGPLv3` pour
FFmpeg.

## Autres bibliothèques natives

- **libass** (licence ISC) — affichage des sous-titres, contenu dans libmpv.
- **Dépendances de libmpv** (décodeurs, rendu, polices) — chacune sous sa
  propre licence ; leur liste et leurs versions figurent avec les sources
  ci-dessus, et pour Windows sur la
  [page de construction](https://github.com/zhongfly/mpv-winbuild/actions/runs/51052156239).
- **ANGLE** (licence BSD à trois clauses) — affichage de la vidéo sous
  Windows, fourni par media_kit.
- **PDFium** (licence BSD à trois clauses) — rendu des documents PDF, fourni
  par pdfrx.

## Paquets Dart et Flutter

Flutter (licence BSD à trois clauses), media_kit (MIT), Riverpod (MIT),
Hive CE (Apache 2.0), pdfrx (MIT) et les autres paquets utilisés : leurs
licences complètes sont rassemblées automatiquement dans l'écran
« Licences » de l'application.
