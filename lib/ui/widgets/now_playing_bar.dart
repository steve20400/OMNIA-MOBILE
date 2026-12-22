import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/commands/player_command.dart';
import '../../core/models/media_type.dart';
import '../../core/models/playback_state.dart';
import '../../core/providers.dart';
import '../../l10n/app_localizations.dart';
import '../theme/omnia_theme.dart';
import 'omnia_icon_button.dart';

/// Le son qui continue pendant qu'on parcourt l'accueil.
///
/// Retour du 21 décembre : un son, ou une vidéo écoutée sans l'image, doit se
/// comporter comme dans tout lecteur de musique. Le retour mène à la page
/// précédente, le son continue, et ce bandeau, posé au-dessus des onglets,
/// dit ce qui joue. Un toucher ramène à la lecture ; ses boutons mettent en
/// pause ou ferment.
///
/// Rien à l'écran tant que le lecteur n'est pas réduit.
class NowPlayingBar extends ConsumerWidget {
  const NowPlayingBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(playbackStateProvider);
    if (!state.playerMinimized || !state.soundOnlySession) {
      return const SizedBox.shrink();
    }
    final colors = context.colors;
    final type = context.type;
    final l10n = AppLocalizations.of(context);
    final file = state.file!;
    final listening = file.type == MediaType.video;
    final status = listening
        ? l10n.audioOnlyNote
        : (state.isPlaying ? l10n.nowPlayingPlaying : l10n.nowPlayingPaused);

    return Material(
      color: colors.curtain,
      child: InkWell(
        onTap: () => ref.dispatch(const RestorePlayer()),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // La progression, d'un trait : on voit où l'on en est sans
            // revenir à la lecture.
            LinearProgressIndicator(
              value: state.progress,
              minHeight: 2,
              color: colors.projector,
              backgroundColor: colors.seam,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                OmniaMetrics.space3,
                OmniaMetrics.space2,
                OmniaMetrics.space1,
                OmniaMetrics.space2,
              ),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: colors.projector.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      listening ? Icons.headphones_rounded : Icons.music_note_rounded,
                      color: colors.projector,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: OmniaMetrics.space3),
                  Expanded(
                    child: Semantics(
                      button: true,
                      label: l10n.nowPlayingResume,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            file.baseName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodyStrong.copyWith(color: colors.screen),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.caption.copyWith(color: colors.dust),
                          ),
                        ],
                      ),
                    ),
                  ),
                  OmniaIconButton(
                    icon: state.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    tooltip: state.isPlaying ? l10n.playbackActionPause : l10n.playbackActionPlay,
                    onPressed: () => ref.dispatch(const TogglePlay()),
                  ),
                  OmniaIconButton(
                    icon: Icons.close_rounded,
                    tooltip: l10n.mediaClose,
                    onPressed: () => ref.dispatch(const Stop()),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Le lecteur est-il réduit derrière l'accueil ? Seul un son — ou une vidéo
/// écoutée sans l'image — se réduit : une vidéo avec son image, un document
/// ou une photo restent à l'écran tant qu'ils sont ouverts.
bool playerHiddenBehindHome(PlaybackState state) =>
    state.playerMinimized && state.soundOnlySession;
