// Copyright (C) 2026 rustyraven <rustyraven@extera.xyz>
// SPDX-License-Identifier: AGPL-3.0-only

library;

/// Native-file JSON codec for the user routing rules: the exact format the
/// Routes settings tab writes on Export (encodeRoutingRules) and parses on
/// Import (decodeRoutingRules), see lib/pages/settings_routes_tab.dart.
///
/// The file shape is a plain JSON array holding every rule's
/// [RoutingRule.toJson] persistence map, one per array element, in
/// priority order (the first element matches first at connect time).
/// Parsing is per-element normalizing through [RoutingRule.fromJson] and
/// strict otherwise: a non-array top level or any non-rule element fails
/// the whole import instead of silently dropping it.
import 'dart:convert';

import 'routing_rule.dart';

/// Encodes [rules] as a two-space-indented JSON array of every rule's
/// [RoutingRule.toJson] map, preserving the list (priority) order. The
/// output is a complete self-contained file: re-decoding it with
/// [decodeRoutingRules] reproduces an equal [RoutingRule] list.
String encodeRoutingRules(List<RoutingRule> rules) {
  return const JsonEncoder.withIndent('  ')
      .convert(<Object?>[for (final RoutingRule rule in rules) rule.toJson()]);
}

/// Decodes a routing-rules file [source] produced by [encodeRoutingRules]:
/// the top level must be a JSON array and EVERY element must parse as a
/// [RoutingRule] ([RoutingRule.fromJson]); anything else - invalid JSON, a
/// non-array top level, or a non-rule entry - throws a [FormatException]
/// (the import is failed whole, entries are never skipped). Order is
/// preserved; the empty array is valid and decodes to an empty list.
List<RoutingRule> decodeRoutingRules(String source) {
  final Object? decoded = jsonDecode(source);
  if (decoded is! List) {
    throw FormatException('Expected a JSON array of routing rules', source);
  }
  final List<RoutingRule> rules = <RoutingRule>[];
  for (final Object? entry in decoded) {
    final RoutingRule? rule = RoutingRule.fromJson(entry);
    if (rule == null) {
      throw FormatException('Expected a routing rule entry', source);
    }
    rules.add(rule);
  }
  return rules;
}
