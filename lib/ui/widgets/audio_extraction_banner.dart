import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/commands/player_command.dart';
import '../../core/providers.dart';
import '../theme/omnia_theme.dart';

/// Bandeau de l'extraction du son : l'avancement, puis le fichier créé — à
/// écouter ou à retrouver dans son dossier —, ou la raison d'un échec.
///
/// Posé au-dessus de tout l'écran : une extraction lancée depuis l'accueil
/// comme depuis la lecture se suit de partout.
class AudioExtractionBanner extends ConsumerWidget {
  const AudioExtractionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(audioExtractionStatusProvider).valueOrNull;
    if (status == null) return const SizedBox.shrink();
    final colors = context.colors;
    final type = context.type;
    final name = p.basename(status.source);
    final output = status.output;
    final error = status.error;

    final String title;
    final String detail;
    if (output != null) {
      final beside = p.dirname(output) == p.dirname(status.source);
      title = 'Son extrait';
      detail = beside
          ? '« ${p.basename(output)} », à côté de la vidéo. La vidéo n’a pas été modifiée.'
          : '« ${p.basename(output)} », dans ${p.dirname(output)}. '
              'La vidéo n’a pas été modifiée.';
    } else if (error != null) {
      title = 'Le son n’a pas pu être extrait';
      detail = error;
    } else {
      title = 'Extraction du son… ${(status.progress * 100).round()} %';
      detail = '« $name » — la vidéo n’est pas modifiée.';
    }

    Widget action(String label, VoidCallback onPressed) => TextButton(
          onPressed: onPressed,
          child: Text(label, style: type.secondary.copyWith(color: colors.projector)),
        );

    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(OmniaMetrics.space4),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Material(
              color: colors.curtain,
              elevation: 8,
              borderRadius: OmniaMetrics.overlayRadius,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  OmniaMetrics.space4,
                  OmniaMetrics.space3,
                  OmniaMetrics.space2,
                  OmniaMetrics.space2,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          error != null ? Icons.error_outline_rounded : Icons.music_note_rounded,
                          size: 20,
                          color: error != null ? colors.alert : colors.projector,
                        ),
                        const SizedBox(width: OmniaMetrics.space2),
                        Expanded(
                          child: Text(
                            title,
                            style: type.bodyStrong.copyWith(color: colors.screen),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: OmniaMetrics.space1),
                    Text(
                      detail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: type.secondary.copyWith(color: colors.dust),
                    ),
                    if (status.running) ...[
                      const SizedBox(height: OmniaMetrics.space2),
                      Padding(
                        padding: const EdgeInsets.only(right: OmniaMetrics.space2),
                        child: LinearProgressIndicator(
                          value: status.progress,
                          color: colors.projector,
                          backgroundColor: colors.seam,
                        ),
                      ),
                    ],
                    Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        children: [
                          if (status.running)
                            action('Annuler', () => ref.dispatch(const CancelAudioExtraction())),
                          if (output != null) ...[
                            action('Écouter', () {
                              ref.dispatch(const DismissAudioExtraction());
                              ref.dispatch(OpenFile(output));
                            }),
                            action('Ouvrir l’emplacement', () => ref.dispatch(RevealInFolder(output))),
                          ],
                          if (!status.running)
                            action('Fermer', () => ref.dispatch(const DismissAudioExtraction())),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
