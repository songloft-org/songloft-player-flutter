import 'package:flutter/material.dart';

import '../../../../l10n/app_localizations.dart';
import '../../data/jsplugin_api.dart';

String registryInstallStageLabel(
  AppLocalizations l10n,
  RegistryInstallStage? stage,
) => switch (stage) {
  RegistryInstallStage.queued => l10n.jspluginInstallQueued,
  RegistryInstallStage.downloading => l10n.jspluginInstallDownloading,
  RegistryInstallStage.installing => l10n.jspluginInstallInstalling,
  RegistryInstallStage.activating => l10n.jspluginInstallActivating,
  null => l10n.commonLoading,
};

Future<bool> confirmRegistryOverwrite(
  BuildContext context, {
  required String message,
}) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder:
        (context) => AlertDialog(
          title: Text(l10n.jspluginConflictDialogTitle),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.jspluginConflictDialogConfirm),
            ),
          ],
        ),
  );
  return confirmed ?? false;
}
