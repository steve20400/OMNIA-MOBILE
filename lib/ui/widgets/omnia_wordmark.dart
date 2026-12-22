// La marque OMNIA. Fichier identique dans les dépôts bureau et mobile.
import 'package:flutter/material.dart';

import '../theme/omnia_theme.dart';

/// Le nom d'OMNIA, dessiné comme une marque.
///
/// Retour du 21 décembre : plus de grand « O » dans un carré devant le nom,
/// seulement « OMNIA », mais soigné. Capitales larges et espacées, dans la
/// police de l'interface à sa graisse pleine ; la lumière du projecteur
/// traverse le mot de gauche à droite, et finit sur le « A » en ambre.
class OmniaWordmark extends StatelessWidget {
  const OmniaWordmark({super.key, this.size = 18, this.muted = false});

  /// Hauteur des capitales, en pixels logiques.
  final double size;

  /// Plus discret : dans la barre de titre, où le nom n'est qu'un repère.
  final bool muted;

  /// Le style du mot, pour mesurer la place qu'il prend.
  static TextStyle styleFor(double size) => TextStyle(
        fontFamily: OmniaFonts.ui,
        fontSize: size,
        height: 1,
        fontWeight: FontWeight.w700,
        // La police est variable : la graisse se règle sur son axe, sans
        // gras simulé.
        fontVariations: const [FontVariation('wght', 720)],
        letterSpacing: size * 0.32,
      );

  /// Largeur du mot à la taille [size], espacement final compris.
  static double widthFor(BuildContext context, double size) {
    final painter = TextPainter(
      text: TextSpan(text: 'OMNIA', style: styleFor(size)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final start = muted ? colors.dust : colors.screen;
    final end = muted ? colors.projector.withValues(alpha: 0.85) : colors.projector;
    return Semantics(
      label: 'OMNIA',
      excludeSemantics: true,
      child: ShaderMask(
        blendMode: BlendMode.srcIn,
        shaderCallback: (bounds) => LinearGradient(
          colors: [start, start, end],
          stops: const [0, 0.55, 1],
        ).createShader(bounds),
        child: Text('OMNIA', maxLines: 1, softWrap: false, style: styleFor(size)),
      ),
    );
  }
}
