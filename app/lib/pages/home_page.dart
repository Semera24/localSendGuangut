import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/config/init.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/guangut/guangut_hub_page.dart';
import 'package:localsend_app/guangut/guangut_service.dart';
import 'package:localsend_app/guangut/mini_drop_zone_view.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/pages/tabs/send_tab.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/widget/responsive_builder.dart';
import 'package:refena_flutter/refena_flutter.dart';

enum HomeTab {
  receive(Icons.wifi),
  send(Icons.send),
  guangut(Icons.hub),
  settings(Icons.settings)
  ;

  const HomeTab(this.icon);

  final IconData icon;

  String get label {
    switch (this) {
      case HomeTab.receive:
        return t.receiveTab.title;
      case HomeTab.send:
        return t.sendTab.title;
      case HomeTab.guangut:
        return 'Guangut Hub';
      case HomeTab.settings:
        return t.settingsTab.title;
    }
  }
}

class HomePage extends StatefulWidget {
  final HomeTab initialTab;

  /// It is important for the initializing step
  /// because the first init clears the cache
  final bool appStart;

  const HomePage({
    required this.initialTab,
    required this.appStart,
    super.key,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with Refena {
  bool _dragAndDropIndicator = false;

  @override
  void initState() {
    super.initState();

    ensureRef((ref) async {
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(widget.initialTab));
      await postInit(context, ref, widget.appStart);
    });
  }

  @override
  Widget build(BuildContext context) {
    Translations.of(context); // rebuild on locale change
    final vm = context.watch(homePageControllerProvider);
    final guangutState = context.watch(guangutProvider);
    final guangutService = ref.notifier(guangutProvider);
    final isMac = Platform.isMacOS;

    final Widget content = guangutState.miniDropZoneMode
        ? const MiniDropZoneView()
        : DropTarget(
            onDragEntered: (_) {
              setState(() {
                _dragAndDropIndicator = true;
              });
            },
            onDragExited: (_) {
              setState(() {
                _dragAndDropIndicator = false;
              });
            },
            onDragDone: (event) async {
              // the drop may contain a mix of files and directories
              final droppedDirectories = event.files.where((file) => Directory(file.path).existsSync()).toList();
              final droppedFiles = event.files.where((file) => !Directory(file.path).existsSync()).toList();

              for (final directory in droppedDirectories) {
                await ref.redux(selectedSendingFilesProvider).dispatchAsync(AddDirectoryAction(directory.path));
              }

              if (droppedFiles.isNotEmpty) {
                await ref
                    .redux(selectedSendingFilesProvider)
                    .dispatchAsync(
                      AddFilesAction(
                        files: droppedFiles,
                        converter: CrossFileConverters.convertXFile,
                      ),
                    );
              }
              vm.changeTab(HomeTab.send);
            },
            child: ResponsiveBuilder(
              builder: (sizingInformation) {
                return Scaffold(
                  body: Row(
                    children: [
                      if (!sizingInformation.isMobile)
                        NavigationRail(
                          selectedIndex: vm.currentTab.index,
                          onDestinationSelected: (index) => vm.changeTab(HomeTab.values[index]),
                          extended: sizingInformation.isDesktop,
                          backgroundColor: Theme.of(context).cardColorWithElevation,
                          leading: sizingInformation.isDesktop
                              ? Column(
                                  children: [
                                    const SizedBox(height: 20),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                      child: Text(
                                        guangutState.settings.appDisplayName,
                                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                    const SizedBox(height: 20),
                                  ],
                                )
                              : null,
                          destinations: HomeTab.values.map((tab) {
                            return NavigationRailDestination(
                              icon: Icon(tab.icon),
                              label: Text(tab.label),
                            );
                          }).toList(),
                        ),
                      Expanded(
                        child: SafeArea(
                          left: sizingInformation.isMobile,
                          child: Stack(
                            children: [
                              PageView(
                                controller: vm.controller,
                                physics: const NeverScrollableScrollPhysics(),
                                children: const [
                                  ReceiveTab(),
                                  SendTab(),
                                  GuangutHubPage(),
                                  SettingsTab(),
                                ],
                              ),
                              if (_dragAndDropIndicator)
                                Container(
                                  width: double.infinity,
                                  decoration: BoxDecoration(
                                    color: Theme.of(context).scaffoldBackgroundColor,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      const Icon(Icons.file_download, size: 128),
                                      const SizedBox(height: 30),
                                      Text(t.sendTab.placeItems, style: Theme.of(context).textTheme.titleLarge),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  bottomNavigationBar: sizingInformation.isMobile
                      ? NavigationBar(
                          selectedIndex: vm.currentTab.index,
                          onDestinationSelected: (index) => vm.changeTab(HomeTab.values[index]),
                          destinations: HomeTab.values.map((tab) {
                            return NavigationDestination(icon: Icon(tab.icon), label: tab.label);
                          }).toList(),
                        )
                      : null,
                );
              },
            ),
          );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        SingleActivator(LogicalKeyboardKey.keyV, meta: isMac, control: !isMac, shift: true): () {
          unawaited(guangutService.pushCurrentClipboardNow());
        },
        SingleActivator(LogicalKeyboardKey.keyU, meta: isMac, control: !isMac, shift: true): () {
          unawaited(guangutService.sendClipboardUrlHandoff());
        },
        SingleActivator(LogicalKeyboardKey.keyD, meta: isMac, control: !isMac, shift: true): () {
          unawaited(guangutService.toggleMiniDropZone());
        },
        SingleActivator(LogicalKeyboardKey.keyP, meta: isMac, control: !isMac, shift: true): () {
          guangutService.toggleClipboardPaused();
        },
        SingleActivator(LogicalKeyboardKey.keyG, meta: isMac, control: !isMac, shift: true): () {
          vm.changeTab(HomeTab.guangut);
        },
      },
      child: Focus(
        autofocus: true,
        child: content,
      ),
    );
  }
}
