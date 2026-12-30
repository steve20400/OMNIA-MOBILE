import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/commands/player_command.dart';
import '../../core/models/app_preferences.dart';
import '../../core/providers.dart';
import '../../core/utils/connect_mode.dart';
import '../settings/settings_controls.dart';
import '../theme/omnia_theme.dart';

/// Les réglages de la liaison, à portée de main dans OMNIA Connect.
///
/// Retour du 30 décembre : pour projeter, il fallait passer par les
/// paramètres de l'application — mode de liaison, mode de projection —,
/// puis revenir scanner. Les mêmes choix sont ici, avant de se connecter ;
/// les paramètres les gardent aussi.
class ConnectLinkPanel extends ConsumerStatefulWidget {
  const ConnectLinkPanel({super.key, this.onLinkModeChanged, this.onCheck, this.checking = false});

  /// Le mode de liaison a changé : l'adresse annoncée en dépend, il faut la
  /// recalculer.
  final VoidCallback? onLinkModeChanged;

  /// Vérifier les prérequis et les adresses du mode choisi.
  final VoidCallback? onCheck;

  /// Une vérification est en cours.
  final bool checking;

  @override
  ConsumerState<ConnectLinkPanel> createState() => _ConnectLinkPanelState();
}

class _ConnectLinkPanelState extends ConsumerState<ConnectLinkPanel> {
  bool _open = false;

  void _change(AppPreferences Function(AppPreferences current) edit) {
    final before = ref.read(preferencesProvider);
    final command = UpdatePreferences.between(before, edit(before));
    if (command.changes.isNotEmpty) ref.dispatch(command);
  }

  static String _projectionLabel(String mode) => switch (mode) {
        'mirror' => 'Miroir',
        'screen' => 'Écran',
        _ => 'Fichier',
      };

  static String _linkHint(String mode) => switch (mode) {
        'hotspot' => "Cet appareil partage son point d'accès. Celui qui s'y "
            "connecte choisit Wi-Fi, pas Point d'accès.",
        'bluetooth' => 'Partage de connexion Bluetooth déjà établi dans les '
            "réglages du système. Lent : bon pour la télécommande, pas pour "
            'projeter.',
        _ => 'Les deux appareils sur le même réseau, par une box — ou celui '
            "qui se connecte au point d'accès d'un autre.",
      };

  static String _projectionHint(String mode) => switch (mode) {
        'mirror' => "Miroir : l'autre appareil lit la même chose et suit vos "
            'gestes — pause, avance, volume, page, défilement, zoom.',
        'screen' => "Écran : l'autre appareil voit l'image de cet écran, quoi "
            "que vous y fassiez. Le système demandera votre autorisation.",
        _ => "Fichier : l'autre appareil reçoit le fichier en qualité "
            "d'origine et le lit à son rythme.",
      };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    final p = ref.watch(preferencesProvider);
    final link = connectModeFromPreference(p.wirelessMode);

    return Container(
      decoration: BoxDecoration(
        color: colors.curtain,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colors.seam),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  Icon(Icons.tune_rounded, color: colors.projector, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${link.label} · Projection : ${_projectionLabel(p.projectionMode)}',
                      maxLines: 2,
                      style: type.bodyStrong.copyWith(color: colors.screen, fontSize: 13),
                    ),
                  ),
                  Icon(
                    _open ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    color: colors.dust,
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Mode de liaison', style: type.caption.copyWith(color: colors.dust)),
                  const SizedBox(height: 6),
                  OmniaSegmented<String>(
                    values: const ['wifi', 'hotspot', 'bluetooth'],
                    selected: p.wirelessMode,
                    labelOf: (v) => connectModeFromPreference(v).label,
                    onChanged: (v) {
                      _change((prefs) => prefs.copyWith(wirelessMode: v));
                      widget.onLinkModeChanged?.call();
                    },
                  ),
                  const SizedBox(height: 6),
                  Text(_linkHint(p.wirelessMode), style: type.caption.copyWith(color: colors.dust)),
                  const SizedBox(height: 14),
                  Text('Mode de projection', style: type.caption.copyWith(color: colors.dust)),
                  const SizedBox(height: 6),
                  OmniaSegmented<String>(
                    values: const ['file', 'mirror', 'screen'],
                    selected: p.projectionMode,
                    labelOf: _projectionLabel,
                    onChanged: (v) => _change((prefs) => prefs.copyWith(projectionMode: v)),
                  ),
                  const SizedBox(height: 6),
                  Text(_projectionHint(p.projectionMode), style: type.caption.copyWith(color: colors.dust)),
                  if (widget.onCheck != null) ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: widget.checking ? null : widget.onCheck,
                        icon: Icon(Icons.network_check_rounded, color: colors.projector, size: 18),
                        label: Text(
                          widget.checking ? 'Vérification…' : 'Vérifier les adresses',
                          style: TextStyle(color: colors.projector),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }
}
