// La minuterie de sommeil. Fichier identique dans les dépôts bureau et mobile.
import '../core/models/playback_state.dart';
import '../l10n/app_localizations.dart';

/// Les durées proposées, en minutes.
const List<int> sleepTimerChoices = [15, 30, 45, 60, 90, 120];

/// Ce que dit la minuterie : désactivée, « à la fin du fichier », ou le
/// temps qui reste, arrondi à la minute supérieure.
String sleepTimerLabel(AppLocalizations l10n, PlaybackState state, {DateTime? now}) {
  if (state.sleepAtEndOfFile) return l10n.sleepTimerEndOfFile;
  final end = state.sleepTimerEnd;
  if (end == null) return l10n.sleepTimerOff;
  final left = end.difference(now ?? DateTime.now());
  final minutes = left.isNegative ? 1 : (left.inSeconds / 60).ceil().clamp(1, 24 * 60);
  return '${l10n.sleepTimerStopsIn} $minutes min';
}
