// L'écran « Licences ». Fichier identique dans les dépôts bureau et mobile.
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Adresse des sources de la libmpv embarquée sous Windows : une version du
/// dépôt OMNIA, où la CI la recopie avec le code de mpv et de FFmpeg.
const String windowsLibmpvSources =
    'https://github.com/steve20400/OMNIA-Descktop/releases/tag/libmpv-lgpl-20261222';

/// Adresse des sources de la libmpv embarquée sous Android.
const String androidLibmpvSources =
    'https://github.com/media-kit/libmpv-android-video-build/tree/v1.1.7';

const String _lgpl21 = 'https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html';
const String _lgpl3 = 'https://www.gnu.org/licenses/lgpl-3.0.html';

const String _mpvNotice = '''
mpv (libmpv) — lecture audio et vidéo. https://mpv.io

Sous Windows et Android, OMNIA embarque une libmpv construite sous la GNU Lesser General Public License, version 2.1 ou ultérieure (LGPL), sans aucune partie sous GPL. Sous Linux, OMNIA utilise la libmpv installée par le système, sous la licence choisie par la distribution.

Vous pouvez modifier cette bibliothèque et la remplacer par votre propre version, selon les termes de la LGPL : c'est le fichier libmpv-2.dll, à côté d'omnia.exe, sous Windows ; libmpv.so, dans l'APK, sous Android.

Code source correspondant :
- Windows (mpv au commit af4a2cd74959) : $windowsLibmpvSources
- Android (libmpv-android-video-build v1.1.7, variante « default ») : $androidLibmpvSources

Texte de la licence : $_lgpl21''';

const String _ffmpegNotice = '''
FFmpeg — décodage des formats audio et vidéo. https://ffmpeg.org

Embarqué dans libmpv sous Windows et Android, construit sans aucune partie sous GPL ni non libre : FFmpeg y est sous la GNU Lesser General Public License, version 3 (LGPL). Sous Linux, OMNIA utilise le FFmpeg du système.

Vous pouvez le modifier et le remplacer, avec la libmpv qui le contient, selon les termes de la LGPL.

Code source correspondant :
- Windows (FFmpeg au commit 43ba63865) : $windowsLibmpvSources
- Android : $androidLibmpvSources

Texte de la licence : $_lgpl3''';

const String _libassNotice = '''
libass — affichage des sous-titres, embarqué dans libmpv.

Copyright © les contributeurs de libass. Licence ISC : https://github.com/libass/libass/blob/master/COPYING

Permission to use, copy, modify, and/or distribute this software for any purpose with or without fee is hereby granted, provided that the above copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.''';

const String _dependenciesNotice = '''
Les autres bibliothèques contenues dans libmpv (décodeurs, rendu, polices) restent sous leur propre licence. Leur liste et leurs versions exactes figurent avec le code source, aux adresses ci-dessus.

Sous Windows, l'affichage de la vidéo passe aussi par ANGLE (licence BSD à trois clauses), fourni par media_kit. Les documents PDF sont rendus par PDFium (licence BSD à trois clauses), fourni par pdfrx.''';

bool _registered = false;

/// Inscrit les bibliothèques natives dans le registre des licences de
/// Flutter, une seule fois.
///
/// Le registre ne rassemble de lui-même que les paquets Dart : mpv et FFmpeg
/// n'y figuraient pas, alors que la LGPL demande de les mentionner, avec
/// l'adresse de leur code source.
void registerNativeLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(
    () => Stream<LicenseEntry>.fromIterable(const [
      LicenseEntryWithLineBreaks(['mpv (libmpv)'], _mpvNotice),
      LicenseEntryWithLineBreaks(['FFmpeg'], _ffmpegNotice),
      LicenseEntryWithLineBreaks(['libass'], _libassNotice),
      LicenseEntryWithLineBreaks(['Bibliothèques natives'], _dependenciesNotice),
    ]),
  );
}

/// Ouvre l'écran des licences : OMNIA, puis chaque bibliothèque et sa
/// licence, paquets Dart compris.
void showOmniaLicenses(BuildContext context, {required String version}) {
  registerNativeLicenses();
  showLicensePage(
    context: context,
    applicationName: 'OMNIA',
    applicationVersion: 'v$version',
    applicationLegalese: '© 2026 STEVE AUREL MANFO. Tous droits réservés.\n'
        'Les bibliothèques ci-dessous restent sous leur propre licence. '
        'Celles sous LGPL — mpv, FFmpeg — peuvent être modifiées et remplacées.',
  );
}
