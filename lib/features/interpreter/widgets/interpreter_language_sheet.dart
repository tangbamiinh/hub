import 'package:flutter/material.dart';

import '../../../core/models/translation_language.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_font_weights.dart';
import '../services/interpreter_languages.dart';

/// Picks which languages may be heard.
///
/// One language is the strongest setting: it is pushed into the ASR request
/// itself. Two or three keep the provider's own detection and rely on the
/// script filter, which is the only lever every backend has.
Future<List<String>?> showInterpreterLanguageSheet(
  BuildContext context, {
  required List<String> selected,
  required List<String> supported,
}) {
  final picked = List<String>.of(selected);
  return showModalBottomSheet<List<String>>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final cs = Theme.of(sheetContext).colorScheme;
      final l10n = AppLocalizations.of(sheetContext)!;
      return StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Text(
                  l10n.interpreterPageLanguages,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: AppFontWeights.emphasis,
                    color: cs.onSurface,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Text(
                  l10n.interpreterPageLanguagesHint,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.35,
                    color: cs.onSurface.withValues(alpha: 0.55),
                  ),
                ),
              ),
              for (final code in InterpreterLanguagePool.all)
                Builder(
                  builder: (_) {
                    final canUse = supported.contains(code);
                    final isSelected = picked.contains(code);
                    return SwitchListTile.adaptive(
                      dense: true,
                      value: isSelected && canUse,
                      title: Text(
                        _label(l10n, code),
                        style: TextStyle(
                          fontSize: 14,
                          color: canUse
                              ? cs.onSurface
                              : cs.onSurface.withValues(alpha: 0.35),
                        ),
                      ),
                      subtitle: canUse
                          ? null
                          : Text(
                              l10n.interpreterPageLanguagesUnsupported,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: cs.onSurface.withValues(alpha: 0.4),
                              ),
                            ),
                      onChanged: canUse
                          ? (value) {
                              if (value) {
                                picked.add(code);
                              } else if (picked.length > 1) {
                                picked.remove(code);
                              }
                              setSheetState(() {});
                            }
                          : null,
                    );
                  },
                ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: FilledButton(
                  onPressed: () => Navigator.of(sheetContext).pop(picked),
                  child: Text(
                    MaterialLocalizations.of(sheetContext).okButtonLabel,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

String _label(AppLocalizations l10n, String code) {
  switch (code) {
    case 'en':
      return l10n.languageDisplayEnglish;
    case 'vi':
      return l10n.languageDisplayVietnamese;
    case 'zh':
      return l10n.languageDisplaySimplifiedChinese;
    default:
      for (final language in supportedLanguages) {
        if (language.code == code) return language.displayName;
      }
      return code;
  }
}
