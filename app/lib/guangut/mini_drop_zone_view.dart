import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/guangut/guangut_service.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Compact always-on-top floating drop zone window for instant 0-click transfers.
class MiniDropZoneView extends StatefulWidget {
  const MiniDropZoneView({super.key});

  @override
  State<MiniDropZoneView> createState() => _MiniDropZoneViewState();
}

class _MiniDropZoneViewState extends State<MiniDropZoneView> {
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final state = context.watch(guangutProvider);
    final service = context.ref.notifier(guangutProvider);
    final targets = service.resolveTargets(singlePreferred: true);
    final targetLabel = targets.isNotEmpty ? targets.first.alias : 'No target selected';
    final theme = Theme.of(context);

    return Scaffold(
      body: DropTarget(
        onDragEntered: (_) => setState(() => _dragging = true),
        onDragExited: (_) => setState(() => _dragging = false),
        onDragDone: (details) async {
          setState(() => _dragging = false);
          for (final xFile in details.files) {
            if (!Directory(xFile.path).existsSync()) {
              await service.sendFileResumable(xFile.path);
            }
          }
        },
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _dragging ? theme.colorScheme.primaryContainer : theme.scaffoldBackgroundColor,
            border: Border.all(
              color: _dragging ? theme.colorScheme.primary : theme.dividerColor,
              width: _dragging ? 2.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Row(
                children: [
                  Icon(Icons.hub, size: 16, color: theme.colorScheme.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      state.settings.appDisplayName,
                      style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.bold),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Expand to full window',
                    icon: const Icon(Icons.open_in_full, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: () => service.toggleMiniDropZone(),
                  ),
                ],
              ),
              Expanded(
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        _dragging ? Icons.file_upload : Icons.cloud_upload_outlined,
                        size: 34,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _dragging ? 'Release to Send!' : 'Drop Files Here',
                        style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.bold),
                      ),
                      Text(
                        'Target: $targetLabel',
                        style: theme.textTheme.bodySmall,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    tooltip: 'Push Clipboard Now',
                    icon: const Icon(Icons.content_paste_go, size: 18),
                    onPressed: () => service.pushCurrentClipboardNow(),
                  ),
                  IconButton(
                    tooltip: 'Handoff URL from Clipboard',
                    icon: const Icon(Icons.open_in_browser, size: 18),
                    onPressed: () => service.sendClipboardUrlHandoff(),
                  ),
                  IconButton(
                    tooltip: state.clipboardPaused ? 'Resume Clipboard Sync' : 'Pause Clipboard Sync',
                    icon: Icon(state.clipboardPaused ? Icons.play_arrow : Icons.pause, size: 18),
                    onPressed: () => service.toggleClipboardPaused(),
                  ),
                  IconButton(
                    tooltip: 'Ping Paired Laptop',
                    icon: const Icon(Icons.notifications_active, size: 18),
                    onPressed: () => service.sendRemoteControl('ping'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
