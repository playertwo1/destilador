import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Card editorial de estado vazio com ação direta opcional (>= 48 dp).
class ActionableEmptyState extends StatelessWidget {
  const ActionableEmptyState({
    super.key,
    required this.message,
    this.title,
    this.icon,
    this.actionLabel,
    this.actionIcon,
    this.onAction,
    this.actionButtonKey,
    this.primaryAction = false,
  });

  final String message;
  final String? title;
  final IconData? icon;
  final String? actionLabel;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final Key? actionButtonKey;
  final bool primaryAction;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(DestiladorTokens.space4),
      decoration: BoxDecoration(
        color: DestiladorColors.surface,
        borderRadius: BorderRadius.circular(DestiladorTokens.radiusLg),
        border: Border.all(color: DestiladorColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 28, color: DestiladorColors.textSecondary),
            const SizedBox(height: DestiladorTokens.space2),
          ],
          if (title != null && title!.trim().isNotEmpty) ...<Widget>[
            Text(title!, style: textTheme.titleMedium),
            const SizedBox(height: DestiladorTokens.space1),
          ],
          Text(
            message,
            style: textTheme.bodyMedium?.copyWith(
              color: DestiladorColors.textSecondary,
            ),
          ),
          if (actionLabel != null && onAction != null) ...<Widget>[
            const SizedBox(height: DestiladorTokens.space3),
            if (primaryAction)
              actionIcon != null
                  ? FilledButton.icon(
                      key: actionButtonKey,
                      onPressed: onAction,
                      icon: Icon(actionIcon, size: 18),
                      label: Text(actionLabel!),
                    )
                  : FilledButton(
                      key: actionButtonKey,
                      onPressed: onAction,
                      child: Text(actionLabel!),
                    )
            else
              actionIcon != null
                  ? OutlinedButton.icon(
                      key: actionButtonKey,
                      onPressed: onAction,
                      icon: Icon(actionIcon, size: 18),
                      label: Text(actionLabel!),
                    )
                  : OutlinedButton(
                      key: actionButtonKey,
                      onPressed: onAction,
                      child: Text(actionLabel!),
                    ),
          ],
        ],
      ),
    );
  }
}
