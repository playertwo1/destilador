import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Banner de erro inline com botão opcional de nova tentativa acessível (>= 48 dp).
class InlineErrorBanner extends StatelessWidget {
  const InlineErrorBanner({
    super.key,
    required this.message,
    this.title,
    this.onRetry,
    this.retryLabel = 'Tentar novamente',
    this.retryButtonKey,
  });

  final String message;
  final String? title;
  final VoidCallback? onRetry;
  final String retryLabel;
  final Key? retryButtonKey;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(DestiladorTokens.space3),
        decoration: BoxDecoration(
          color: const Color(0xFF2D1E1E),
          borderRadius: BorderRadius.circular(DestiladorTokens.radiusSm),
          border: Border.all(color: DestiladorColors.danger),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Padding(
                  padding: EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.error_outline,
                    color: DestiladorColors.danger,
                    size: 20,
                  ),
                ),
                const SizedBox(width: DestiladorTokens.space2),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      if (title != null &&
                          title!.trim().isNotEmpty) ...<Widget>[
                        Text(
                          title!,
                          style: textTheme.titleSmall?.copyWith(
                            color: DestiladorColors.danger,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: DestiladorTokens.space1),
                      ],
                      Text(
                        message,
                        style: textTheme.bodyMedium?.copyWith(
                          color: DestiladorColors.danger,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (onRetry != null) ...<Widget>[
              const SizedBox(height: DestiladorTokens.space3),
              OutlinedButton.icon(
                key: retryButtonKey,
                onPressed: onRetry,
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(retryLabel),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
