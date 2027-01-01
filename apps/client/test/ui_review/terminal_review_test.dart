// Screenshots and automatic findings of the terminal page; see support.dart.
import 'dart:async';

import 'package:aterm_client/app_controller.dart';
import 'package:aterm_client/domain/vault_preference.dart';
import 'package:aterm_client/l10n/l10n.dart';
import 'package:aterm_client/terminal/terminal_size_follow.dart';
import 'package:aterm_client/terminal/terminal_tools.dart';
import 'package:aterm_client/ui/session_workspace.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:aterm_client/ui/app_notice.dart';

import 'support.dart';
import 'terminal_fixture.dart';

const _phoneKeyboard = 300.0;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadUiFonts);

  Future<void> page(
    WidgetTester tester,
    String name,
    UiVariant variant, {
    VaultTerminalThemeChoice terminal = VaultTerminalThemeChoice.atermDark,
    required Future<Future<void> Function()?> Function(TerminalFixture) setup,
  }) async {
    final fixture = await TerminalFixture.create(terminal: terminal);
    final act = await setup(fixture);
    final found = await reviewUi(
      tester,
      name: name,
      variant: variant,
      home: fixture.shell,
      act: act,
    );
    tester.view.resetViewInsets();
    await fixture.dispose(tester);
    expect(found.where((f) => f.startsWith('EXCEPTION')), isEmpty);
  }

  const dialogVariants = [0, 1, 3, 4];

  for (final variant in uiVariants) {
    testWidgets('connected ${variant.name}', (tester) async {
      await page(
        tester,
        'connected',
        variant,
        setup: (f) async {
          await f.connect(tester);
          return null;
        },
      );
    });

    testWidgets('light terminal ${variant.name}', (tester) async {
      await page(
        tester,
        'light_terminal',
        variant,
        terminal: VaultTerminalThemeChoice.light,
        setup: (f) async {
          await f.connect(tester);
          return null;
        },
      );
    });

    for (final section in TerminalToolsSection.values) {
      testWidgets('tools ${section.name} ${variant.name}', (tester) async {
        await page(
          tester,
          'tools_${section.name}',
          variant,
          setup: (f) async {
            await f.connect(tester);
            return () async {
              await _openTools(tester);
              if (section != TerminalToolsSection.search) {
                await tester.tap(
                  find.byKey(
                    ValueKey('terminal-tools-section-${section.name}'),
                  ),
                );
              } else {
                await tester.enterText(
                  find.byKey(const ValueKey('terminal-sidebar-query')),
                  'postgres',
                );
                await tester.testTextInput.receiveAction(TextInputAction.search);
              }
            };
          },
        );
      });
    }

    testWidgets('connecting ${variant.name}', (tester) async {
      await page(
        tester,
        'connecting',
        variant,
        setup: (f) async {
          await f.connecting(tester, longHost);
          return null;
        },
      );
    });

    testWidgets('failed ${variant.name}', (tester) async {
      await page(
        tester,
        'failed',
        variant,
        setup: (f) async {
          await f.connecting(tester, longHost);
          return () async {
            f.pending.last.completeError(
              StateError(
                'SocketException: Connection refused (OS Error: Connection '
                'refused, errno = 111), address = 2001:db8::1, port = 22022',
              ),
            );
          };
        },
      );
    });

    testWidgets('lost ${variant.name}', (tester) async {
      await page(
        tester,
        'lost',
        variant,
        setup: (f) async {
          await f.connect(tester);
          return () async {
            await tester.runAsync(() => f.connections.last.drop());
          };
        },
      );
    });

    testWidgets('host key ${variant.name}', (tester) async {
      await page(
        tester,
        'host_key',
        variant,
        setup: (f) async {
          final id = await f.connecting(tester, dbHost);
          return () async {
            unawaited(
              f.app.askTrustHostApproval!(
                KnownHostApprovalRequest(
                  host: 'db-primary.internal.example',
                  port: 22,
                  algorithm: 'ssh-ed25519',
                  fingerprint:
                      'SHA256:3f9a1c0e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9',
                  previouslyRevoked: false,
                  tabId: id,
                ),
              ),
            );
          };
        },
      );
    });
  }

  for (final index in dialogVariants) {
    final variant = uiVariants[index];

    testWidgets('host key changed ${variant.name}', (tester) async {
      await page(
        tester,
        'host_key_changed',
        variant,
        setup: (f) async {
          final id = await f.connecting(tester, dbHost);
          return () async {
            unawaited(
              f.app.askTrustHostApproval!(
                KnownHostApprovalRequest(
                  host: 'db-primary.internal.example',
                  port: 22,
                  algorithm: 'ssh-ed25519',
                  fingerprint:
                      'SHA256:3f9a1c0e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9',
                  previouslyRevoked: false,
                  changed: true,
                  savedKeys: const [
                    (
                      algorithm: 'ssh-ed25519',
                      fingerprint:
                          'SHA256:9c0d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7d8b0e1c2a9',
                    ),
                  ],
                  tabId: id,
                ),
              ),
            );
          };
        },
      );
    });

    testWidgets('function menu ${variant.name}', (tester) async {
      await page(
        tester,
        'menu',
        variant,
        setup: (f) async {
          await f.connect(tester, longHost);
          return () async {
            await _openMenu(tester);
          };
        },
      );
    });

    testWidgets('split ${variant.name}', (tester) async {
      await page(
        tester,
        'split',
        variant,
        setup: (f) async {
          final first = await f.connect(tester);
          final second = await f.connect(tester, longHost);
          final third = await f.connect(tester, webHost);
          return () async {
            final layout = tester
                .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
                .controller;
            layout.activate(first);
            layout.split(second, first, SessionSplitEdge.right);
            layout.split(third, second, SessionSplitEdge.right);
          };
        },
      );
    });

    testWidgets('split host key and lost ${variant.name}', (tester) async {
      await page(
        tester,
        'split_states',
        variant,
        setup: (f) async {
          final first = await f.connect(tester);
          final second = await f.connecting(tester, longHost);
          final third = await f.connect(tester, webHost);
          return () async {
            final layout = tester
                .widget<SessionWorkspaceView>(find.byType(SessionWorkspaceView))
                .controller;
            layout.activate(first);
            layout.split(second, first, SessionSplitEdge.right);
            layout.split(third, second, SessionSplitEdge.right);
            await tester.pump();
            unawaited(
              f.app.askTrustHostApproval!(
                KnownHostApprovalRequest(
                  host: 'a-very-long-host-name.internal.example',
                  port: 22022,
                  algorithm: 'ssh-ed25519',
                  fingerprint:
                      'SHA256:3f9a1c0e8b7d6a5f4e3d2c1b0a9f8e7d6c5b4a3f2e1d0c9',
                  previouslyRevoked: true,
                  tabId: second,
                ),
              ),
            );
            await tester.runAsync(() => f.connections.last.drop());
          };
        },
      );
    });

    testWidgets('shared size ${variant.name}', (tester) async {
      await page(
        tester,
        'size_badge',
        variant,
        setup: (f) async {
          final id = await f.connect(tester);
          f.app.terminalTabFor(id)!.sizeFollow.value =
              const TerminalSizeFollow(200, 50, canTake: true);
          return null;
        },
      );
    });

    testWidgets('tools empty ${variant.name}', (tester) async {
      await page(
        tester,
        'tools_empty',
        variant,
        setup: (f) async {
          await f.connect(tester);
          f.app.snippets.clear();
          return () async {
            await _openTools(tester);
          };
        },
      );
    });

    testWidgets('quick command editor ${variant.name}', (tester) async {
      await page(
        tester,
        'quick_editor',
        variant,
        setup: (f) async {
          await f.connect(tester);
          return () async {
            await _openTools(tester);
            await tester.tap(
              find.byKey(const ValueKey('terminal-tools-section-commands')),
            );
            await settleUi(tester);
            await tester.tap(find.byKey(const ValueKey('terminal-quick-add')));
            await settleUi(tester);
            await tester.tap(find.byType(FilledButton).last);
          };
        },
      );
    });

    testWidgets('selection menu ${variant.name}', (tester) async {
      await page(
        tester,
        'selection_menu',
        variant,
        setup: (f) async {
          await f.connect(tester);
          return () async {
            final view = find.byType(TerminalView).first;
            final at = tester.getTopLeft(view) + const Offset(60, 40);
            if (variant.platform == TargetPlatform.android) {
              await tester.longPressAt(at);
            } else {
              await tester.tapAt(
                at,
                buttons: kSecondaryButton,
                kind: PointerDeviceKind.mouse,
              );
              await settleUi(tester);
              for (final entry in ['copy', 'paste', 'select-all']) {
                expect(
                  find.byWidgetPredicate(
                    (w) =>
                        w is PopupMenuItem<String> &&
                        (w.value ?? '').startsWith('terminal-$entry-'),
                  ),
                  findsOneWidget,
                );
              }
            }
          };
        },
      );
    });

    if (variant.platform == TargetPlatform.android) {
      testWidgets('keybar more ${variant.name}', (tester) async {
        await page(
          tester,
          'keybar_more',
          variant,
          setup: (f) async {
            await f.connect(tester);
            return () async {
              await tester.tap(find.text(currentL10n.keybarMore).last);
            };
          },
        );
      });
    }

    if (variant.platform == TargetPlatform.android) {
      testWidgets('keyboard ${variant.name}', (tester) async {
        await page(
          tester,
          'keyboard',
          variant,
          setup: (f) async {
            await f.connect(tester);
            return () async {
              tester.view.viewInsets = const FakeViewPadding(
                bottom: _phoneKeyboard,
              );
            };
          },
        );
      });

      testWidgets('keyboard host key ${variant.name}', (tester) async {
        await page(
          tester,
          'keyboard_tools',
          variant,
          setup: (f) async {
            await f.connect(tester);
            return () async {
              await _openTools(tester);
              tester.view.viewInsets = const FakeViewPadding(
                bottom: _phoneKeyboard,
              );
            };
          },
        );
      });
    }
  }
}

Future<void> _openMenu(WidgetTester tester) async {
  final handle = find.byWidgetPredicate(
    (w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('pane-handle-'),
  );
  await tester.tap(handle.first);
  await settleUi(tester);
  await tester.tap(find.byKey(const ValueKey('terminal_function_menu')).first);
}

Future<void> _openTools(WidgetTester tester) async {
  await _openMenu(tester);
  await settleUi(tester);
  await tester.tap(find.text(_searchLabel()).last);
  await settleUi(tester);
  // The "connected" notice covers the tools' header, and its timer does not
  // run on the test's clock; a click takes it down.
  while (find.byType(AppNoticeCard).evaluate().isNotEmpty) {
    await tester.tap(find.byType(AppNoticeCard).first);
    await settleUi(tester);
  }
}

String _searchLabel() => currentL10n.searchTerminalScrollback;
