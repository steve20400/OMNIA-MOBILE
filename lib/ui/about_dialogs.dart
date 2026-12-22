// Confidentialité et signalement d'un problème. Fichier identique dans les
// dépôts bureau et mobile.
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme/omnia_theme.dart';
import 'widgets/omnia_button.dart';

/// La politique de confidentialité, lisible sans connexion. Même texte que
/// PRIVACY.md, à la racine des dépôts — l'adresse que demandent les
/// boutiques d'applications.
const String privacyPolicyText = '''
OMNIA ne collecte aucune donnée personnelle.

• Aucun compte, aucune publicité, aucun traceur, aucune statistique d'utilisation.
• Vos fichiers restent sur votre appareil : OMNIA les lit sur place et ne les envoie nulle part.
• OMNIA Connect relie vos appareils directement, sur votre réseau local (Wi-Fi ou point d'accès), sans serveur intermédiaire. Un fichier n'est envoyé que si vous le choisissez, et l'autre appareil doit l'accepter.
• L'historique, les positions de reprise et les réglages sont enregistrés sur l'appareil seulement. Ils s'effacent dans les paramètres, et disparaissent à la désinstallation.

OMNIA ne se connecte à Internet que pour :
• vérifier s'il existe une nouvelle version, auprès de GitHub, qui héberge les versions d'OMNIA ;
• télécharger une mise à jour, si vous le demandez ;
• lire un flux en ligne, si vous en ouvrez un.
GitHub voit alors l'adresse de votre connexion, comme pour toute visite d'un site.''';

/// Ouvre la politique de confidentialité.
void showPrivacyDialog(BuildContext context) {
  final colors = context.colors;
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: colors.curtain,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Confidentialité', style: TextStyle(color: colors.screen)),
      content: SingleChildScrollView(
        child: Text(privacyPolicyText, style: TextStyle(color: colors.dust, height: 1.45)),
      ),
      actions: [OmniaButton(label: 'Fermer', onPressed: () => Navigator.of(ctx).pop())],
    ),
  );
}

/// Ce qu'un rapport de problème contient : la version et le système, rien de
/// personnel — ni nom de fichier, ni chemin, ni adresse.
String problemReport({required String version}) => [
      'OMNIA v$version',
      'Système : ${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      'Langue : ${Platform.localeName}',
      '',
      'Ce qui s’est passé :',
      '',
      'Ce qui était attendu :',
      '',
      'Étapes pour reproduire :',
    ].join('\n');

/// Prépare un signalement : un rapport à copier, et l'adresse où le déposer.
///
/// Sans rien envoyer de lui-même : c'est l'utilisateur qui colle le rapport,
/// et qui voit ce qu'il contient.
void showReportProblemDialog(
  BuildContext context, {
  required String version,
  required String issuesUrl,
}) {
  final colors = context.colors;
  final report = problemReport(version: version);
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: colors.curtain,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Text('Signaler un problème', style: TextStyle(color: colors.screen)),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Copiez ce rapport, complétez-le, puis déposez-le à cette adresse :',
              style: TextStyle(color: colors.dust, height: 1.4),
            ),
            const SizedBox(height: 6),
            SelectableText(issuesUrl, style: TextStyle(color: colors.projector)),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colors.velvet,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.seam),
              ),
              child: SelectableText(
                report,
                style: TextStyle(color: colors.screen, fontFamily: OmniaFonts.mono, fontSize: 12),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Il ne contient que la version d’OMNIA et le système : aucun nom de fichier, aucune donnée personnelle.',
              style: TextStyle(color: colors.dust, fontSize: 12),
            ),
          ],
        ),
      ),
      actions: [
        OmniaButton(
          label: 'Copier le rapport',
          icon: Icons.copy_rounded,
          primary: true,
          onPressed: () async {
            await Clipboard.setData(ClipboardData(text: '$report\n'));
            if (ctx.mounted) Navigator.of(ctx).pop();
          },
        ),
        OmniaButton(label: 'Fermer', onPressed: () => Navigator.of(ctx).pop()),
      ],
    ),
  );
}
