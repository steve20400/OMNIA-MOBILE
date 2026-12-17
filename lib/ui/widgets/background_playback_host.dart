import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../core/services/background_playback.dart';
import '../../l10n/app_localizations.dart';

/// Tient la notification de lecture en service tant que l'application vit,
/// et lui donne les mots de l'interface.
///
/// Posé à la racine, au-dessus des écrans : la lecture écran verrouillé ne
/// dépend d'aucun écran en particulier. Il ne dessine rien.
class BackgroundPlaybackHost extends ConsumerWidget {
  const BackgroundPlaybackHost({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bridge = ref.watch(backgroundPlaybackProvider);
    if (bridge != null) {
      final l10n = AppLocalizations.of(context);
      bridge.labels = BackgroundLabels(
        channel: l10n.playbackChannelName,
        play: l10n.playbackActionPlay,
        pause: l10n.playbackActionPause,
        previous: l10n.playbackActionPrevious,
        next: l10n.playbackActionNext,
        close: l10n.playbackActionClose,
        videoWithoutPicture: l10n.audioOnlyNote,
      );
    }
    return const SizedBox.shrink();
  }
}
