import 'dart:async';

import 'package:flutter/material.dart';

import '../app_controller.dart';
import 'app_theme.dart';
import 'workspace_widgets.dart';

class DetailLine extends StatelessWidget {
  const DetailLine({
    super.key,
    required this.label,
    required this.value,
    this.mono = true,
  });
  final String label;
  final String value;

  /// Identifiers are monospaced; names and dates are not.
  final bool mono;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: MediaQuery.sizeOf(context).width < 480 ? 96 : 150,
          child: Text(
            label,
            style: TextStyle(fontSize: 11, color: context.palette.muted),
          ),
        ),
        Expanded(
          child: Semantics(
            label: value,
            child: SelectableText(
              value,
              style: TextStyle(
                fontSize: 11,
                fontFamily: mono ? 'monospace' : null,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class WorkspaceWarning extends StatelessWidget {
  const WorkspaceWarning({super.key, required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(11),
    decoration: BoxDecoration(
      color: context.palette.tinted(
        context.palette.orange,
        base: workspaceBlockFill(context),
      ),
      borderRadius: BorderRadius.circular(workspaceBlockRadius(context)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.warning_amber_rounded,
          color: context.palette.orange,
          size: 18,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.palette.orange,
              fontSize: 11,
              height: 1.45,
            ),
          ),
        ),
      ],
    ),
  );
}

class PublicFingerprint extends StatefulWidget {
  const PublicFingerprint({
    super.key,
    required this.app,
    required this.encodedKey,
    required this.color,
  });

  final AppController app;
  final String? encodedKey;
  final Color color;

  @override
  State<PublicFingerprint> createState() => _PublicFingerprintState();
}

class _PublicFingerprintState extends State<PublicFingerprint> {
  Future<String>? _fingerprint;

  @override
  void initState() {
    super.initState();
    _loadFingerprint();
  }

  @override
  void didUpdateWidget(covariant PublicFingerprint oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.encodedKey != widget.encodedKey ||
        oldWidget.app != widget.app) {
      _loadFingerprint();
    }
  }

  void _loadFingerprint() {
    final encodedKey = widget.encodedKey;
    _fingerprint = encodedKey == null
        ? null
        : widget.app.publicKeyFingerprint(encodedKey);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.encodedKey == null) return const SelectableText('—');
    return FutureBuilder<String>(
      future: _fingerprint,
      builder: (context, snapshot) {
        final value = snapshot.hasError
            ? 'Fingerprint unavailable'
            : snapshot.data ?? 'Calculating SHA-256…';
        return SelectableText(
          value,
          style: TextStyle(
            color: widget.color,
            fontFamily: 'monospace',
            fontSize: 12,
          ),
        );
      },
    );
  }
}
