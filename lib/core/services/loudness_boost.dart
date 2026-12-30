import 'package:flutter/services.dart';

/// L'amplification au-delà de 100 % sous Android : l'effet LoudnessEnhancer
/// du système, posé sur la session audio confiée à mpv
/// (`audiotrack-session-id`). Côté Android : LoudnessBoost.kt.
///
/// Retour du 30 décembre : au-delà de 120-130 %, le son grésillait, quand VLC
/// reste propre jusqu'à 200 %. La libmpv d'Android n'embarque ni
/// amplificateur ni limiteur de FFmpeg : mpv amplifiait seul, et écrêtait.
/// L'effet du système amplifie, et compresse ce qui dépasserait au lieu de
/// l'écrêter.
class LoudnessBoost {
  LoudnessBoost._(this.session);

  static const MethodChannel _channel = MethodChannel('dev.omnia.mobile/audio');

  /// La session audio de mpv.
  final int session;

  /// Le dernier gain accepté, pour ne pas le redemander à chaque cran.
  int? _sent;

  /// Une session audio pour mpv, l'effet déjà essayé dessus ; `null` si le
  /// téléphone refuse l'une ou l'autre.
  static Future<LoudnessBoost?> create() async {
    try {
      final id = await _channel.invokeMethod<int>('newSession');
      if (id == null || id <= 0) return null;
      final boost = LoudnessBoost._(id);
      return await boost.setGain(0) ? boost : null;
    } on Object {
      return null;
    }
  }

  /// Règle le gain, en millibels (100 mB = 1 dB) ; 0 coupe l'effet. Faux si
  /// le système le refuse.
  Future<bool> setGain(int millibels) async {
    if (millibels == _sent) return true;
    try {
      final ok = await _channel.invokeMethod<bool>(
            'setGain',
            {'session': session, 'millibels': millibels},
          ) ??
          false;
      if (ok) _sent = millibels;
      return ok;
    } on Object {
      return false;
    }
  }
}
