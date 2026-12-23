import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../terminal/connect_progress.dart';
import 'app_theme.dart';
import 'workspace_chrome_surface.dart';

/// Wraps a session pane with its initial-connection surface. While an attempt
/// is loading, failed or stopped, an opaque panel with the real stage and the
/// three controls (stop loading / retry / close) covers [child]; [child] stays
/// mounted at the same position so desktop/terminal state is not rebuilt when
/// the attempt succeeds.
///
/// A question the connection waits on ([ConnectProgress.question], such as an
/// SSH host key review) is shown by [questionBuilder] over this pane only:
/// the rest of the window, other tabs and split panes stay usable.
class ConnectProgressView extends StatelessWidget {
  const ConnectProgressView({
    super.key,
    required this.progress,
    required this.title,
    required this.child,
    required this.onStop,
    required this.onRetry,
    required this.onClose,
    this.detail,
    this.canRetry,
    this.onEdit,
    this.onTemporaryJump,
    this.temporaryJumpName,
    this.questionBuilder,
  });

  /// Builds the open [ConnectProgress.question] of this tab; [answer] answers
  /// it. Null when the owner never asks inside the pane.
  final Widget Function(
    BuildContext context,
    Object request,
    ValueChanged<bool> answer,
  )?
  questionBuilder;

  /// Opens the editor of the target Host; shown in every phase. Null when the
  /// tab has no editable saved Host (console, read-only Vault).
  final VoidCallback? Function()? onEdit;

  /// Lets the user pick a temporary jump host and retries through it; shown
  /// once the attempt failed or was stopped. Null for non-SSH tabs.
  final VoidCallback? Function()? onTemporaryJump;

  /// Name of the temporary jump host this tab currently connects through.
  final String? Function()? temporaryJumpName;

  final ConnectProgress progress;

  /// Host/console display name.
  final String title;

  /// Optional non-secret endpoint line, for example `SSH · user@host:22`.
  final String? detail;
  final Widget child;
  final VoidCallback onStop, onRetry, onClose;

  /// Evaluated whenever the surface rebuilds. False when the owner's
  /// account/Vault/profile scope no longer matches the tab, so a retry would
  /// need authority the tab does not have.
  final bool Function()? canRetry;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: progress,
    child: child,
    builder: (context, child) {
      final visible = progress.isVisible;
      final question = questionBuilder == null ? null : progress.question;
      final covered = visible || question != null;
      // Lets a question tell whether the keyboard is in this pane.
      return Focus(
        canRequestFocus: false,
        skipTraversal: true,
        child: Stack(
          fit: StackFit.expand,
          children: [
            IgnorePointer(
              ignoring: covered,
              child: ExcludeSemantics(excluding: covered, child: child),
            ),
            if (visible)
              Visibility(
                visible: question == null,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: ConnectProgressPane(
                  progress: progress,
                  title: title,
                  detail: detail,
                  canRetry: canRetry?.call() ?? true,
                  onEdit: onEdit?.call(),
                  onTemporaryJump: onTemporaryJump?.call(),
                  temporaryJumpName: temporaryJumpName?.call(),
                  onStop: onStop,
                  onRetry: onRetry,
                  onClose: onClose,
                ),
              ),
            if (question != null)
              _PaneQuestion(
                key: ObjectKey(question),
                answer: (approved) => progress.answer(question, approved),
                child: Builder(
                  builder: (context) => questionBuilder!(
                    context,
                    question.request,
                    (approved) => progress.answer(question, approved),
                  ),
                ),
              ),
          ],
        ),
      );
    },
  );
}

/// A question shown over one pane: a scrim that covers only this pane, the
/// question in front of it, and the keyboard focus while the pane may take
/// it. Escape answers no, as it does for a dialog.
class _PaneQuestion extends StatefulWidget {
  const _PaneQuestion({super.key, required this.answer, required this.child});

  final ValueChanged<bool> answer;
  final Widget child;

  @override
  State<_PaneQuestion> createState() => _PaneQuestionState();
}

class _PaneQuestionState extends State<_PaneQuestion> {
  final _focus = FocusScopeNode(debugLabel: 'Pane question');

  @override
  void initState() {
    super.initState();
    // The question takes the keyboard only from its own pane (or when
    // nothing has it), never from another tab or split pane the user is
    // typing in. Hidden tabs cannot take it at all.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focus.canRequestFocus) return;
      final pane = Focus.maybeOf(context, createDependency: false);
      final primary = FocusManager.instance.primaryFocus;
      if (pane?.hasFocus == true ||
          primary == null ||
          primary is FocusScopeNode) {
        _focus.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Positioned.fill(
    child: ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ModalBarrier(dismissible: false, color: Colors.black38),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  widget.answer(false),
            },
            child: FocusScope(
              node: _focus,
              child: PaneWidthFloor(minWidth: 280, child: widget.child),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Lays [child] out at least [minWidth] wide and scales it into a narrower
/// pane: side by side panes on a phone otherwise broke a card into one letter
/// per line.
class PaneWidthFloor extends StatelessWidget {
  const PaneWidthFloor({
    super.key,
    required this.minWidth,
    required this.child,
  });

  final double minWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      if (width >= minWidth || width <= 0 || !constraints.maxHeight.isFinite) {
        return child;
      }
      return FittedBox(
        child: SizedBox(
          width: minWidth,
          height: constraints.maxHeight * minWidth / width,
          child: child,
        ),
      );
    },
  );
}

class ConnectProgressPane extends StatelessWidget {
  const ConnectProgressPane({
    super.key,
    required this.progress,
    required this.title,
    required this.onStop,
    required this.onRetry,
    required this.onClose,
    this.detail,
    this.canRetry = true,
    this.onEdit,
    this.onTemporaryJump,
    this.temporaryJumpName,
  });

  final ConnectProgress progress;
  final String title;
  final String? detail;
  final bool canRetry;
  final VoidCallback? onEdit, onTemporaryJump;
  final String? temporaryJumpName;
  final VoidCallback onStop, onRetry, onClose;

  static String stageLabel(AppLocalizations l10n, ConnectStage stage) =>
      switch (stage) {
        ConnectStage.preparing => l10n.connectProgressStagePreparing,
        ConnectStage.connecting => l10n.connectProgressStageConnecting,
        ConnectStage.verifyingHost => l10n.connectProgressStageVerifyingHost,
        ConnectStage.awaitingUser => l10n.connectProgressStageAwaitingUser,
        ConnectStage.authenticating => l10n.connectProgressStageAuthenticating,
        ConnectStage.startingSession =>
          l10n.connectProgressStageStartingSession,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.palette;
    final phase = progress.phase;
    final loading = phase == ConnectPhase.loading;
    final failed = phase == ConnectPhase.failed;
    final heading = switch (phase) {
      ConnectPhase.failed => l10n.connectProgressFailedTo(title),
      ConnectPhase.cancelled => l10n.connectProgressStoppedTitle,
      _ => l10n.connectProgressConnectingTo(title),
    };
    final message = loading
        ? stageLabel(l10n, progress.stage)
        : failed
        ? (progress.error ?? l10n.terminalStateFailed)
        : l10n.connectProgressStoppedDetail;
    return Material(
      key: const ValueKey('connect_progress_pane'),
      color: connectionSurfaceColor(context),
      child: LayoutBuilder(
        builder: (context, constraints) => _content(
          context,
          l10n: l10n,
          palette: palette,
          heading: heading,
          message: message,
          loading: loading,
          failed: failed,
          // Split panes and phone sidebars can leave very little width: the
          // controls become icon buttons (same keys, tooltips) instead of
          // overflowing.
          compact: constraints.maxWidth < 260 || constraints.maxHeight < 220,
          // A small phone: only Retry keeps its label and the host's name and
          // address are cut short, so the reason of the failure above the
          // buttons stays readable.
          tight:
              constraints.maxWidth < 360 &&
              constraints.maxHeight <
                  MediaQuery.textScalerOf(context).scale(440),
        ),
      ),
    );
  }

  Widget _content(
    BuildContext context, {
    required AppLocalizations l10n,
    required AppPalette palette,
    required String heading,
    required String message,
    required bool loading,
    required bool failed,
    required bool compact,
    required bool tight,
  }) {
    final stop = loading ? onStop : null;
    final retry = !loading && canRetry ? onRetry : null;
    // Offered once an attempt ended: retry through another SSH Host without
    // changing the saved Host.
    final jump = !loading && canRetry ? onTemporaryJump : null;
    final edit = onEdit;
    final controls = compact || tight
        ? <Widget>[
            // Tonal like the theme's outlined buttons: a fill, no ring.
            IconButton.outlined(
              key: const ValueKey('connect_progress_stop'),
              tooltip: l10n.connectProgressStop,
              onPressed: stop,
              style: IconButton.styleFrom(
                side: BorderSide.none,
                backgroundColor: palette.fill,
                disabledBackgroundColor: palette.fill.withValues(
                  alpha: palette.fill.a * .6,
                ),
              ),
              icon: const Icon(Icons.stop_rounded),
            ),
            if (compact)
              IconButton.filled(
                key: const ValueKey('connect_progress_retry'),
                tooltip: l10n.connectProgressRetry,
                onPressed: retry,
                icon: const Icon(Icons.refresh_rounded),
              )
            else
              FilledButton.icon(
                key: const ValueKey('connect_progress_retry'),
                onPressed: retry,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(l10n.connectProgressRetry),
              ),
            IconButton(
              key: const ValueKey('connect_progress_close'),
              tooltip: l10n.connectProgressClose,
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded),
            ),
            if (jump != null)
              IconButton(
                key: const ValueKey('connect_progress_temporary_jump'),
                tooltip: l10n.connectProgressTemporaryJump,
                onPressed: jump,
                icon: const Icon(Icons.alt_route_rounded),
              ),
            if (edit != null)
              IconButton(
                key: const ValueKey('connect_progress_edit'),
                tooltip: l10n.editHost,
                onPressed: edit,
                icon: const Icon(Icons.edit_outlined),
              ),
          ]
        : <Widget>[
            OutlinedButton.icon(
              key: const ValueKey('connect_progress_stop'),
              onPressed: stop,
              icon: const Icon(Icons.stop_rounded, size: 18),
              label: Text(l10n.connectProgressStop),
            ),
            FilledButton.icon(
              key: const ValueKey('connect_progress_retry'),
              onPressed: retry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(l10n.connectProgressRetry),
            ),
            TextButton.icon(
              key: const ValueKey('connect_progress_close'),
              onPressed: onClose,
              icon: const Icon(Icons.close_rounded, size: 18),
              label: Text(l10n.connectProgressClose),
            ),
            if (jump != null)
              OutlinedButton.icon(
                key: const ValueKey('connect_progress_temporary_jump'),
                onPressed: jump,
                icon: const Icon(Icons.alt_route_rounded, size: 18),
                label: Text(l10n.connectProgressTemporaryJump),
              ),
            if (edit != null)
              OutlinedButton.icon(
                key: const ValueKey('connect_progress_edit'),
                onPressed: edit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: Text(l10n.editHost),
              ),
          ];
    final info = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Same thin bar language as the entry splash's top preload
        // strip: a restored terminal stays a small inline indicator instead
        // of introducing a second, differently styled spinner.
        if (loading)
          SizedBox(
            width: 140,
            child: LinearProgressIndicator(
              minHeight: 2,
              backgroundColor: palette.muted.withValues(alpha: .2),
              semanticsLabel: l10n.connectProgressStageConnecting,
            ),
          )
        else if (!tight)
          Icon(
            failed ? Icons.error_outline_rounded : Icons.stop_circle_outlined,
            size: 30,
            color: failed ? palette.red : palette.muted,
          ),
        if (loading || !tight) const SizedBox(height: 12),
        Text(
          heading,
          key: const ValueKey('connect_progress_title'),
          maxLines: tight ? 2 : null,
          overflow: tight ? TextOverflow.ellipsis : null,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
        if (!tight && detail != null && detail!.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            detail!,
            textAlign: TextAlign.center,
            maxLines: tight ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
        ],
        if (temporaryJumpName != null) ...[
          const SizedBox(height: 4),
          Text(
            l10n.connectProgressViaTemporaryJump(temporaryJumpName!),
            key: const ValueKey('connect_progress_via_jump'),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
        ],
        SizedBox(height: tight ? 8 : 12),
        Semantics(
          liveRegion: true,
          child: Text(
            message,
            key: ValueKey(
              loading
                  ? 'connect_progress_stage'
                  : failed
                  ? 'connect_progress_error'
                  : 'connect_progress_stopped',
            ),
            textAlign: TextAlign.center,
            style: TextStyle(color: failed ? palette.red : null, height: 1.4),
          ),
        ),
        // On a small phone the address follows the reason.
        if (tight && detail != null && detail!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            detail!,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
        ],
        if (!loading && !canRetry) ...[
          const SizedBox(height: 8),
          Text(
            l10n.connectProgressRetryUnavailable,
            key: const ValueKey('connect_progress_retry_unavailable'),
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.muted, fontSize: 12),
          ),
        ],
      ],
    );
    // The text scrolls when the pane is short; the controls stay visible
    // directly below it.
    return Padding(
      padding: EdgeInsets.all(compact ? 8 : 16),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: _ScrollingText(child: info)),
              SizedBox(height: compact ? 8 : 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: compact ? 4 : 8,
                runSpacing: compact ? 4 : 8,
                children: controls,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Scrolls text that does not fit, with the scrollbar showing that there is
/// more: without it a long reason only looks cut off.
class _ScrollingText extends StatefulWidget {
  const _ScrollingText({required this.child});

  final Widget child;

  @override
  State<_ScrollingText> createState() => _ScrollingTextState();
}

class _ScrollingTextState extends State<_ScrollingText> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _controller,
    thumbVisibility: true,
    child: SingleChildScrollView(
      controller: _controller,
      child: widget.child,
    ),
  );
}

/// Non-secret one-line endpoint for the progress surface, e.g.
/// `SSH · deploy@example.test:22`. Passwords and keys are never included.
String connectProgressDetail(HostRecord host) {
  final user = host.protocol == HostProtocol.ssh && host.username.isNotEmpty
      ? '${host.username}@'
      : '';
  return '${host.protocol.label} · $user${host.endpoint}';
}
