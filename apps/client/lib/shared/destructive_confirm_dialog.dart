import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Exibe um diálogo editorial escuro de confirmação para ações destrutivas.
///
/// Retorna `true` somente quando o usuário confirma explicitamente.
Future<bool> showDestructiveConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String? itemLabel,
  String cancelLabel = 'Cancelar',
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final textTheme = Theme.of(dialogContext).textTheme;
      final palette = DestiladorThemeColors.of(dialogContext);
      return AlertDialog(
        key: const Key('destructive_confirm_dialog'),
        title: Text(title, style: textTheme.titleLarge),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (itemLabel != null &&
                    itemLabel.trim().isNotEmpty) ...<Widget>[
                  Text(itemLabel.trim(), style: textTheme.titleMedium),
                  const SizedBox(height: DestiladorTokens.space2),
                ],
                Text(
                  message,
                  style: textTheme.bodyMedium?.copyWith(
                    color: palette.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          TextButton(
            key: const Key('destructive_confirm_cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel),
          ),
          FilledButton(
            key: const Key('destructive_confirm_accept'),
            style: FilledButton.styleFrom(
              backgroundColor: palette.danger,
              foregroundColor: palette.onDanger,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel),
          ),
        ],
      );
    },
  );
  return confirmed == true;
}
