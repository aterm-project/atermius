import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart';

import '../../terminal/terminal_search.dart';

class TerminalSearchSession {
  TerminalSearchSession(this.terminal, {required this.onChanged}) {
    terminal.addListener(_onTerminalChanged);
  }

  static const _currentHighlightColor = Color(0xFF8A6620);
  static const _matchHighlightColor = Color(0xFF514A2F);

  final Terminal terminal;
  final VoidCallback onChanged;
  final controller = TerminalController();
  final scrollController = ScrollController();
  String _query = '';
  List<TerminalSearchMatch> matches = const [];
  final List<TerminalHighlight> _matchHighlights = [];
  int selectedIndex = -1;
  bool _resultsTruncated = false;
  bool _isSearching = false;
  bool _queryTooLong = false;
  TerminalHighlight? _selectedHighlight;
  Timer? _refreshTimer;

  /// True while a refresh is owed to the user's own query. Only that refresh
  /// scrolls to the selected hit: refreshes caused by new terminal output keep
  /// the hits current but leave the scroll position alone, otherwise a
  /// terminal that keeps printing would pull the view back to the selected
  /// hit every time the user scrolls away from it.
  bool _revealAfterRefresh = false;

  String get matchCountLabel => terminalSearchCountLabel(
    matchCount: matches.length,
    selectedIndex: selectedIndex,
    truncated: _resultsTruncated,
    searching: _isSearching,
    queryTooLong: _queryTooLong,
  );

  void updateQuery(String value) {
    _query = value;
    _refreshTimer?.cancel();
    _queryTooLong = false;
    _revealAfterRefresh = value.isNotEmpty;
    if (value.isEmpty) {
      _isSearching = false;
      _resultsTruncated = false;
      matches = const [];
      selectedIndex = -1;
      _clearHighlights();
      onChanged();
      return;
    }

    _isSearching = true;
    matches = const [];
    selectedIndex = -1;
    _clearHighlights();
    onChanged();
    _refreshTimer = Timer(const Duration(milliseconds: 160), _refreshMatches);
  }

  void _onTerminalChanged() {
    if (_query.isEmpty) return;
    _refreshTimer ??= Timer(const Duration(milliseconds: 120), _refreshMatches);
  }

  void _refreshMatches() {
    _refreshTimer = null;
    final reveal = _revealAfterRefresh;
    _revealAfterRefresh = false;
    final result = searchTerminalBuffer(terminal, _query);
    matches = result.matches;
    _resultsTruncated = result.truncated;
    _queryTooLong = result.queryTooLong;
    _isSearching = false;
    selectedIndex = refreshedSearchIndex(matches, _selectedHighlight?.p1);
    _paintMatches();
    onChanged();
    if (reveal && matches.isNotEmpty) _revealSelectedMatch();
  }

  void nextMatch() {
    if (matches.isEmpty) return;
    selectedIndex = (selectedIndex + 1) % matches.length;
    _paintSelectedMatch();
    _revealSelectedMatch();
    onChanged();
  }

  void previousMatch() {
    if (matches.isEmpty) return;
    selectedIndex = (selectedIndex - 1 + matches.length) % matches.length;
    _paintSelectedMatch();
    _revealSelectedMatch();
    onChanged();
  }

  void _paintSelectedMatch() {
    _selectedHighlight?.dispose();
    _selectedHighlight = null;
    if (selectedIndex < 0 || selectedIndex >= matches.length) return;
    final match = matches[selectedIndex];
    final buffer = terminal.buffer;
    if (match.start.y >= buffer.lines.length ||
        match.end.y >= buffer.lines.length) {
      return;
    }
    _selectedHighlight = controller.highlight(
      p1: buffer.createAnchorFromOffset(match.start),
      p2: buffer.createAnchorFromOffset(match.end),
      color: _currentHighlightColor,
    );
  }

  void _paintMatches() {
    _clearHighlights();
    final buffer = terminal.buffer;
    for (final match in matches) {
      if (match.start.y >= buffer.lines.length ||
          match.end.y >= buffer.lines.length) {
        continue;
      }
      _matchHighlights.add(
        controller.highlight(
          p1: buffer.createAnchorFromOffset(match.start),
          p2: buffer.createAnchorFromOffset(match.end),
          color: _matchHighlightColor,
        ),
      );
    }
    // The selected range is painted after all normal hit ranges, so its
    // stronger color remains visible while the other hits stay highlighted.
    _paintSelectedMatch();
  }

  void _clearHighlights() {
    _selectedHighlight?.dispose();
    _selectedHighlight = null;
    for (final highlight in _matchHighlights) {
      highlight.dispose();
    }
    _matchHighlights.clear();
  }

  void _revealSelectedMatch() {
    if (selectedIndex < 0 || selectedIndex >= matches.length) return;
    final row = matches[selectedIndex].start.y;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scrollController.hasClients) return;
      final position = scrollController.position;
      final totalHeight = position.maxScrollExtent + position.viewportDimension;
      final rowCount = terminal.buffer.lines.length;
      if (rowCount == 0) return;
      final rowHeight = totalHeight / rowCount;
      final target = (row * rowHeight - position.viewportDimension / 2).clamp(
        0.0,
        position.maxScrollExtent,
      );
      scrollController.jumpTo(target);
    });
  }

  void clearQuery() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _query = '';
    matches = const [];
    selectedIndex = -1;
    _resultsTruncated = false;
    _isSearching = false;
    _queryTooLong = false;
    _revealAfterRefresh = false;
    _clearHighlights();
  }

  void dispose() {
    _refreshTimer?.cancel();
    terminal.removeListener(_onTerminalChanged);
    clearQuery();
    controller.dispose();
    scrollController.dispose();
  }
}
