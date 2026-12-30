// Courbe de volume. Fichier identique dans les dépôts bureau et mobile.
import 'dart:math' as math;

/// Gain d'amplitude que VLC applique au volume [percent] : (volume / 100)³.
/// 100 % rend le son tel quel ; 200 % le multiplie par 8, soit +18 dB.
double vlcGain(double percent) {
  final p = percent.clamp(0.0, 200.0) / 100;
  return p * p * p;
}

/// L'amplification que le bureau ajoute au-delà de 100 % : la loi de VLC,
/// 1 jusqu'à 100 %. Elle passe par un filtre suivi d'un limiteur
/// (audio_chain.dart), et non par le volume de mpv, qui écrêtait.
///
/// Retour du 17 décembre : avec la courbe adoucie ci-dessous, le « 200 % »
/// d'OMNIA sonnait comme 120 à 130 % dans VLC, et le son grésillait déjà vers
/// 130 %.
double boostGainFor(double percent) => percent <= 100 ? 1.0 : vlcGain(percent);

/// Le gain que l'effet LoudnessEnhancer d'Android ajoute au volume [percent],
/// en millibels (100 mB = 1 dB) : la loi de VLC au-delà de 100 %, soit
/// +18 dB à 200 % ; 0 jusqu'à 100 %.
///
/// Retour du 30 décembre : sur le téléphone, le son grésillait au-delà de
/// 120-130 %. Sa libmpv n'embarque ni amplificateur ni limiteur de FFmpeg ;
/// l'effet du système amplifie, et compresse ce qui dépasserait au lieu de
/// l'écrêter (loudness_boost.dart).
int boostMillibelsFor(double percent) {
  final gain = boostGainFor(percent);
  if (gain <= 1) return 0;
  return (2000 * math.log(gain) / math.ln10).round();
}

/// Gain du mobile à 200 %, en décibels, quand le téléphone refuse l'effet
/// ci-dessus : +10 dB. mpv amplifie alors seul, par son volume, avec cette
/// courbe adoucie (CHANTIERS R.5).
const double boostDecibelsAt200 = 10;

/// Le volume à confier à mpv pour le pourcentage [percent] d'OMNIA.
///
/// mpv applique une courbe cubique : son gain vaut (volume / 100)³. Jusqu'à
/// 100 %, on la garde — c'est elle qui rend les petits volumes fins. Au-delà,
/// la suivre faisait de « 200 % » un gain de 8 (+18 dB) : n'importe quel son
/// normal écrêtait, et la qualité s'effondrait. OMNIA vise un gain mesuré,
/// qui monte régulièrement jusqu'à +10 dB à 200 % (CHANTIERS R.5).
double mpvVolumeFor(double percent) {
  if (percent <= 100) return percent;
  final decibels = (percent - 100) / 100 * boostDecibelsAt200;
  final amplitude = math.pow(10, decibels / 20).toDouble();
  return 100 * math.pow(amplitude, 1 / 3).toDouble();
}

/// L'inverse : le pourcentage d'OMNIA que représente le volume [mpv] de mpv,
/// arrondi au demi-point (le moteur rend des décimales sans intérêt).
double percentForMpvVolume(double mpv) {
  if (mpv <= 100) return mpv;
  final amplitude = math.pow(mpv / 100, 3).toDouble();
  final decibels = 20 * math.log(amplitude) / math.ln10;
  final percent = 100 + decibels / boostDecibelsAt200 * 100;
  return (percent * 2).round() / 2;
}
