// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:ghost_proxy/utils/l10n.dart';
import 'package:provider/provider.dart';

import '../controllers/connection_controller.dart';
import '../controllers/logs_controller.dart';
import '../theme.dart';
import '../utils/format.dart';
import 'desktop_content.dart';
import 'shell_navigation.dart';

/// Severity filters shown as chips; "All" plus every known entry type.
const List<String> kLogLevelFilters = <String>[
  'all',
  'process',
  'debug',
  'info',
  'warning',
  'error',
];

/// Live log viewer: entries from the sing-box process output and the Clash API
/// log stream, with level filter chips, auto-scroll, and clear.
class LogsPage extends StatefulWidget {
  const LogsPage({super.key});

  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  final ScrollController _scrollController = ScrollController();
  final Set<String> _selectedTypes = <String>{'all'};
  bool _autoScroll = true;
  bool _selectionMode = false;
  int _lastEntryCount = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_handleUserScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_handleUserScroll);
    _scrollController.dispose();
    super.dispose();
  }

  /// Disengages auto-scroll as soon as the reader drags away from the tail,
  /// so new entries cannot yank the view back down.
  void _handleUserScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.userScrollDirection ==
            ScrollDirection.forward &&
        _scrollController.offset < _scrollController.position.maxScrollExtent &&
        _autoScroll) {
      setState(() {
        _autoScroll = false;
      });
    }
  }

  void _jumpToBottom() {
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    }
  }

  void _onChipSelected(bool selected, String type) {
    setState(() {
      if (type == 'all') {
        if (selected) {
          _selectedTypes
            ..clear()
            ..add('all');
        } else {
          // "All" cannot be deselected directly; fall back to a common case.
          _selectedTypes
            ..clear()
            ..add('info');
        }
      } else {
        _selectedTypes.remove('all');
        if (selected) {
          _selectedTypes.add(type);
        } else {
          _selectedTypes.remove(type);
          if (_selectedTypes.isEmpty) {
            _selectedTypes.add('all');
          }
        }
      }
    });
  }

  bool _matches(String type) =>
      _selectedTypes.contains('all') || _selectedTypes.contains(type);

  Color _typeColor(BuildContext context, String type) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    return switch (type) {
      'error' => colorScheme.error,
      'warning' => GhostStatusColors.of(context).warning,
      'debug' => colorScheme.secondary,
      _ => colorScheme.onSurfaceVariant,
    };
  }

  /// Localized display label for one [type] filter chip. The raw filter
  /// identifier stays the logic value; only the rendered label changes.
  String _filterChipLabel(String type) {
    return switch (type) {
      'all' => context.l10n.logsFilterAll,
      'process' => context.l10n.logsFilterProcess,
      'debug' => context.l10n.logsFilterDebug,
      'info' => context.l10n.logsFilterInfo,
      'warning' => context.l10n.logsFilterWarning,
      _ => context.l10n.logsFilterError,
    };
  }

  /// One plain-text line per entry, matching the on-screen rendering, so the
  /// clipboard and the selection-mode view contain what the reader sees.
  String _logText(List<LogEntry> entries) => entries
      .map(
        (LogEntry entry) =>
            '${formatTimestamp(entry.receivedAt)} [${entry.type}] '
            '${entry.payload}',
      )
      .join('\n');

  /// Puts every currently visible log line on the clipboard.
  Future<void> _copyAllLogs(List<LogEntry> entries) async {
    await Clipboard.setData(ClipboardData(text: _logText(entries)));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(context.l10n.logsCopied)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    final LogsController logs = context.watch<LogsController>();
    final bool streaming =
        context.watch<ConnectionController>().status ==
        ConnectionStatus.connected;
    final List<LogEntry> entries = logs.entries
        .where((LogEntry entry) => _matches(entry.type))
        .toList(growable: false);
    if (_autoScroll && entries.length != _lastEntryCount) {
      _lastEntryCount = entries.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _autoScroll) {
          _jumpToBottom();
        }
      });
    }
    return Scaffold(
      appBar: AppBar(
        leading: shellAppBarLeading(context, allowPushedRoute: true),
        title: Text(context.l10n.navLogs),
        actions: <Widget>[
          IconButton(
            tooltip: _selectionMode
                ? context.l10n.logsExitSelectMode
                : context.l10n.logsSelectAll,
            icon: Icon(
              _selectionMode ? Icons.select_all : Icons.select_all_outlined,
            ),
            onPressed: () {
              setState(() {
                _selectionMode = !_selectionMode;
              });
            },
          ),
          IconButton(
            tooltip: context.l10n.logsCopyAllTooltip,
            icon: const Icon(Icons.copy_all),
            onPressed: entries.isEmpty ? null : () => _copyAllLogs(entries),
          ),
          IconButton(
            tooltip: _autoScroll
                ? context.l10n.logsAutoScrollOn
                : context.l10n.logsAutoScrollOff,
            icon: Icon(
              _autoScroll
                  ? Icons.vertical_align_bottom
                  : Icons.vertical_align_center_outlined,
            ),
            onPressed: () {
              setState(() {
                _autoScroll = !_autoScroll;
              });
              if (_autoScroll && mounted) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) {
                    _jumpToBottom();
                  }
                });
              }
            },
          ),
          IconButton(
            tooltip: context.l10n.logsClearTooltip,
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: logs.entries.isEmpty
                ? null
                : () {
                    context.read<LogsController>().clear();
                  },
          ),
        ],
      ),
      body: shellPushedDrawerSwipe(
        context,
        DesktopContent(
          child: Column(
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: SizedBox(
                  height: 40,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: <Widget>[
                      for (final String type in kLogLevelFilters)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: FilterChip(
                            label: Text(_filterChipLabel(type)),
                            selected: _selectedTypes.contains(type),
                            onSelected: (bool selected) =>
                                _onChipSelected(selected, type),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: <Widget>[
                    Icon(
                      streaming ? Icons.sensors : Icons.sensors_off,
                      size: 16,
                      color: streaming
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        logs.streamError == null
                            ? (streaming
                                  ? context.l10n.logsStreaming
                                  : context.l10n.logsNotStreaming)
                            : logs.streamError!,
                        style: textTheme.bodySmall?.copyWith(
                          color: logs.streamError == null
                              ? colorScheme.onSurfaceVariant
                              : colorScheme.error,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(
                      context.l10n.logsEntriesCount(entries.length),
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.article_outlined,
                              size: 48,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 12),
                            Text(context.l10n.logsEmpty),
                          ],
                        ),
                      )
                    : _selectionMode
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(
                          12,
                          8,
                          12,
                          shellFloatingPanelClearance,
                        ),
                        child: SelectableText(
                          _logText(entries),
                          style: textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurface,
                            fontFamily: 'monospace',
                            height: 1.3,
                          ),
                        ),
                      )
                    : ListView.builder(
                        controller: _scrollController,
                        padding: const EdgeInsets.fromLTRB(
                          12,
                          8,
                          12,
                          shellFloatingPanelClearance,
                        ),
                        itemCount: entries.length,
                        itemBuilder: (BuildContext context, int index) {
                          final LogEntry entry = entries[index];
                          return SelectableText.rich(
                            TextSpan(
                              children: <TextSpan>[
                                TextSpan(
                                  text: '${formatTimestamp(entry.receivedAt)} ',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: colorScheme.outline,
                                    fontFeatures: const <FontFeature>[
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                                TextSpan(
                                  text: '[${entry.type}] ',
                                  style: textTheme.bodySmall?.copyWith(
                                    color: _typeColor(context, entry.type),
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                TextSpan(
                                  text: entry.payload,
                                  style: textTheme.bodySmall?.copyWith(
                                    color: colorScheme.onSurface,
                                    fontFamily: 'monospace',
                                    height: 1.3,
                                  ),
                                ),
                              ],
                            ),
                            maxLines: 3,
                            minLines: 1,
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
