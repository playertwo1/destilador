import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Menu suspenso compacto em formato de chip com alvo mínimo de toque de 48x48dp,
/// compartilhado entre Biblioteca (Fontes e Destaques) e Busca.
class FilterChipDropdown extends StatelessWidget {
  const FilterChipDropdown({
    super.key,
    required this.label,
    required this.selected,
    required this.items,
    required this.onSelected,
    this.tooltip,
  });

  final String label;
  final bool selected;
  final List<PopupMenuEntry<String>> items;
  final ValueChanged<String> onSelected;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final palette = DestiladorThemeColors.of(context);
    return PopupMenuButton<String>(
      tooltip: tooltip ?? label,
      onSelected: onSelected,
      itemBuilder: (_) => items,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: DestiladorTokens.minTouchTarget,
          minWidth: DestiladorTokens.minTouchTarget,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: DestiladorTokens.space3,
            vertical: DestiladorTokens.space2,
          ),
          decoration: BoxDecoration(
            color: selected ? palette.selectedSurface : palette.surface,
            borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
            border: Border.all(
              color: selected ? palette.action : palette.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected ? palette.action : palette.text,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.arrow_drop_down,
                size: 18,
                color: selected ? palette.action : palette.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
