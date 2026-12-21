import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// Pure-offline network-config Diff engine (zero third-party dependencies):
/// block-aware large-file LCS, side-by-side pairing, inline token diff,
/// indentation parent-header preservation, dynamic noise filters,
/// heuristic vendor patch/rollback drafts, and Unified/Markdown/HTML export.

@immutable
class ConfigDiffOptions {
  const ConfigDiffOptions({
    this.ignoreBlank = true,
    this.ignoreComments = false,
    this.ignoreSeparators = false,
    this.ignoreDynamicHeaders = true,
    this.ignoreExtraWhitespace = false,
    this.ignoreCase = false,
    this.ignoreSecrets = false,
    this.trimTrailing = true,
    this.customIgnorePattern = '',
  });

  final bool ignoreBlank;
  final bool ignoreComments;
  final bool ignoreSeparators;
  final bool ignoreDynamicHeaders;
  final bool ignoreExtraWhitespace;
  final bool ignoreCase;
  final bool ignoreSecrets;
  final bool trimTrailing;
  final String customIgnorePattern;

  ConfigDiffOptions copyWith({
    bool? ignoreBlank,
    bool? ignoreComments,
    bool? ignoreSeparators,
    bool? ignoreDynamicHeaders,
    bool? ignoreExtraWhitespace,
    bool? ignoreCase,
    bool? ignoreSecrets,
    bool? trimTrailing,
    String? customIgnorePattern,
  }) =>
      ConfigDiffOptions(
        ignoreBlank: ignoreBlank ?? this.ignoreBlank,
        ignoreComments: ignoreComments ?? this.ignoreComments,
        ignoreSeparators: ignoreSeparators ?? this.ignoreSeparators,
        ignoreDynamicHeaders: ignoreDynamicHeaders ?? this.ignoreDynamicHeaders,
        ignoreExtraWhitespace: ignoreExtraWhitespace ?? this.ignoreExtraWhitespace,
        ignoreCase: ignoreCase ?? this.ignoreCase,
        ignoreSecrets: ignoreSecrets ?? this.ignoreSecrets,
        trimTrailing: trimTrailing ?? this.trimTrailing,
        customIgnorePattern: customIgnorePattern ?? this.customIgnorePattern,
      );
}

enum DiffRowKind { equal, added, removed, modified }

@immutable
class DiffSpan {
  const DiffSpan(this.text, {this.changed = false});
  final String text;
  final bool changed;
}

@immutable
class DiffRow {
  const DiffRow({
    required this.kind,
    this.leftLine,
    this.rightLine,
    this.leftText,
    this.rightText,
    this.leftSpans = const [],
    this.rightSpans = const [],
    this.blockHeader,
  });

  final DiffRowKind kind;
  final int? leftLine;
  final int? rightLine;
  final String? leftText;
  final String? rightText;
  final List<DiffSpan> leftSpans;
  final List<DiffSpan> rightSpans;
  final String? blockHeader;

  bool get isChange => kind != DiffRowKind.equal;
}

@immutable
class DiffBlockSummary {
  const DiffBlockSummary({
    required this.header,
    required this.firstRowIndex,
    required this.added,
    required this.removed,
    required this.modified,
  });

  final String header;
  final int firstRowIndex;
  final int added;
  final int removed;
  final int modified;

  int get totalChanges => added + removed + modified;
}

@immutable
class ConfigDiffResult {
  const ConfigDiffResult({
    required this.rows,
    required this.blocks,
    required this.changeRowIndices,
    required this.added,
    required this.removed,
    required this.modified,
    required this.unchanged,
    this.regexError,
    this.usedBlockAlignment = false,
  });

  final List<DiffRow> rows;
  final List<DiffBlockSummary> blocks;
  final List<int> changeRowIndices;
  final int added;
  final int removed;
  final int modified;
  final int unchanged;
  final String? regexError;
  final bool usedBlockAlignment;
}

sealed class VisibleDiffItem {
  const VisibleDiffItem();
}

final class DiffRowItem extends VisibleDiffItem {
  const DiffRowItem(this.row, this.rowIndex);
  final DiffRow row;
  final int rowIndex;
}

final class BlockHeaderItem extends VisibleDiffItem {
  const BlockHeaderItem(this.header);
  final String header;
}

final class FoldPlaceholderItem extends VisibleDiffItem {
  const FoldPlaceholderItem({
    required this.foldId,
    required this.hiddenCount,
    required this.startRow,
    required this.endRow,
  });
  final int foldId;
  final int hiddenCount;
  final int startRow;
  final int endRow;
}

class _PrepLine {
  const _PrepLine({
    required this.no,
    required this.raw,
    required this.key,
    required this.indent,
    required this.isTopHeader,
    this.blockHeader,
  });
  final int no;
  final String raw;
  final String key;
  final int indent;
  final bool isTopHeader;
  final String? blockHeader;
}

class _RawOp {
  const _RawOp({required this.kind, this.left, this.right});
  final String kind; // 'eq' | 'del' | 'add'
  final _PrepLine? left;
  final _PrepLine? right;
}

class ConfigDiffEngine {
  static final RegExp _separatorRe = RegExp(r'^[#!=\-*~_\s]+$');
  static final RegExp _dynamicRe = RegExp(
    r'^(?:[!#]\s*)?(?:last configuration change|nvram config last updated|last updated|time:|current configuration\s*:|command:|!version|version\s+\d|building configuration|software,\s*version|clock datetime|configuration last changed|##\s*last commit)',
    caseSensitive: false,
  );
  static final RegExp _secretRe = RegExp(
    r'\b(?:cipher|secret|password|pre-shared-key|authentication-key|snmp-server\s+community|snmp-agent\s+community|encrypted-password|key-string)\b',
    caseSensitive: false,
  );
  static final RegExp _wsRunRe = RegExp(r'\s+');
  static final RegExp _tokenRe = RegExp(r'\s+|[A-Za-z0-9_./:-]+|.', unicode: true);
  static final RegExp _blockCloseRe = RegExp(r'^(?:quit|exit|end|return|\}|!|#)$', caseSensitive: false);
  static const int _dpCellLimit = 1500000;

  static int _leadingIndent(String s) {
    var i = 0;
    while (i < s.length && (s.codeUnitAt(i) == 32 || s.codeUnitAt(i) == 9)) {
      i++;
    }
    return i;
  }

  static bool _isComment(String trimmed) =>
      trimmed.startsWith('!') ||
      trimmed.startsWith('#') ||
      trimmed.startsWith('//') ||
      trimmed.startsWith('--');

  static List<_PrepLine> _prepare(String src, ConfigDiffOptions opts, RegExp? customRe) {
    final cleaned = src.isNotEmpty && src.codeUnitAt(0) == 0xFEFF ? src.substring(1) : src;
    final rawLines = cleaned.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    final out = <_PrepLine>[];
    String? currentBlock;
    for (var i = 0; i < rawLines.length; i++) {
      final raw = rawLines[i];
      final trimmed = raw.trim();
      final indent = _leadingIndent(raw);
      final isComment = _isComment(trimmed);
      final isSep = trimmed.isNotEmpty && _separatorRe.hasMatch(trimmed);
      final isClose = trimmed.isNotEmpty && _blockCloseRe.hasMatch(trimmed);

      // Track structural top-level block header even when lines are filtered.
      var isTopHeader = false;
      if (trimmed.isNotEmpty && indent == 0) {
        if (isClose || isSep || isComment) {
          if (isClose || isSep) currentBlock = null;
        } else {
          // Peek ahead: treat as section header if followed by indented line or opens '{'.
          var hasChild = trimmed.endsWith('{');
          if (!hasChild && i + 1 < rawLines.length) {
            final next = rawLines[i + 1];
            final nt = next.trim();
            if (nt.isNotEmpty && _leadingIndent(next) > 0 && !_separatorRe.hasMatch(nt)) {
              hasChild = true;
            }
          }
          if (hasChild) {
            currentBlock = trimmed;
            isTopHeader = true;
          } else {
            currentBlock = null;
          }
        }
      }

      if (opts.ignoreBlank && trimmed.isEmpty) continue;
      if (opts.ignoreComments && isComment) continue;
      if (opts.ignoreSeparators && isSep) continue;
      if (opts.ignoreDynamicHeaders && _dynamicRe.hasMatch(trimmed)) continue;
      if (opts.ignoreSecrets && _secretRe.hasMatch(raw)) continue;
      if (customRe != null && customRe.hasMatch(raw)) continue;

      var key = opts.trimTrailing ? raw.trimRight() : raw;
      if (opts.ignoreExtraWhitespace) {
        key = key.trim().replaceAll(_wsRunRe, ' ');
      }
      if (opts.ignoreCase) {
        key = key.toLowerCase();
      }
      out.add(_PrepLine(
        no: i + 1,
        raw: raw,
        key: key,
        indent: indent,
        isTopHeader: isTopHeader,
        blockHeader: isTopHeader ? trimmed : currentBlock,
      ));
    }
    return out;
  }

  static ConfigDiffResult compute(
    String before,
    String after, {
    ConfigDiffOptions opts = const ConfigDiffOptions(),
  }) {
    RegExp? customRe;
    String? regexError;
    if (opts.customIgnorePattern.trim().isNotEmpty) {
      try {
        customRe = RegExp(opts.customIgnorePattern.trim());
      } on FormatException catch (e) {
        regexError = '忽略正则无效：${e.message}';
      }
    }

    final a = _prepare(before, opts, customRe);
    final b = _prepare(after, opts, customRe);
    var usedBlock = false;
    final ops = _diffSlice(a, b, onBlockFallback: () => usedBlock = true);
    final rows = _pairOps(ops);

    var added = 0;
    var removed = 0;
    var modified = 0;
    var unchanged = 0;
    final changeIndices = <int>[];
    final blockAcc = <String, ({int firstIdx, int add, int rem, int mod})>{};

    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      switch (r.kind) {
        case DiffRowKind.equal:
          unchanged++;
        case DiffRowKind.added:
          added++;
          changeIndices.add(i);
        case DiffRowKind.removed:
          removed++;
          changeIndices.add(i);
        case DiffRowKind.modified:
          modified++;
          changeIndices.add(i);
      }
      if (r.isChange) {
        final hdr = r.blockHeader ?? '全局 / 顶级配置';
        final prev = blockAcc[hdr];
        blockAcc[hdr] = (
          firstIdx: prev?.firstIdx ?? i,
          add: (prev?.add ?? 0) + (r.kind == DiffRowKind.added ? 1 : 0),
          rem: (prev?.rem ?? 0) + (r.kind == DiffRowKind.removed ? 1 : 0),
          mod: (prev?.mod ?? 0) + (r.kind == DiffRowKind.modified ? 1 : 0),
        );
      }
    }

    final blocks = [
      for (final e in blockAcc.entries)
        DiffBlockSummary(
          header: e.key,
          firstRowIndex: e.value.firstIdx,
          added: e.value.add,
          removed: e.value.rem,
          modified: e.value.mod,
        ),
    ];

    return ConfigDiffResult(
      rows: rows,
      blocks: blocks,
      changeRowIndices: changeIndices,
      added: added,
      removed: removed,
      modified: modified,
      unchanged: unchanged,
      regexError: regexError,
      usedBlockAlignment: usedBlock,
    );
  }

  static List<_RawOp> _diffSlice(
    List<_PrepLine> a,
    List<_PrepLine> b, {
    VoidCallback? onBlockFallback,
  }) {
    final m = a.length;
    final n = b.length;
    var p = 0;
    while (p < m && p < n && a[p].key == b[p].key) {
      p++;
    }
    var s = 0;
    while (s < (m - p) && s < (n - p) && a[m - 1 - s].key == b[n - 1 - s].key) {
      s++;
    }

    final out = <_RawOp>[];
    for (var i = 0; i < p; i++) {
      out.add(_RawOp(kind: 'eq', left: a[i], right: b[i]));
    }

    final am = m - p - s;
    final bn = n - p - s;
    if (am == 0) {
      for (var j = 0; j < bn; j++) {
        out.add(_RawOp(kind: 'add', right: b[p + j]));
      }
    } else if (bn == 0) {
      for (var i = 0; i < am; i++) {
        out.add(_RawOp(kind: 'del', left: a[p + i]));
      }
    } else if (am * bn <= _dpCellLimit) {
      _appendFlatLcs(a, p, am, b, p, bn, out);
    } else {
      onBlockFallback?.call();
      _appendBlockAlignedDiff(a.sublist(p, p + am), b.sublist(p, p + bn), out);
    }

    for (var i = 0; i < s; i++) {
      out.add(_RawOp(kind: 'eq', left: a[m - s + i], right: b[n - s + i]));
    }
    return out;
  }

  static void _appendFlatLcs(
    List<_PrepLine> a,
    int aOff,
    int am,
    List<_PrepLine> b,
    int bOff,
    int bn,
    List<_RawOp> out,
  ) {
    final stride = bn + 1;
    final dp = Int32List((am + 1) * stride);
    for (var i = am - 1; i >= 0; i--) {
      final ak = a[aOff + i].key;
      final row = i * stride;
      final nextRow = row + stride;
      for (var j = bn - 1; j >= 0; j--) {
        if (ak == b[bOff + j].key) {
          dp[row + j] = dp[nextRow + j + 1] + 1;
        } else {
          final down = dp[nextRow + j];
          final right = dp[row + j + 1];
          dp[row + j] = down >= right ? down : right;
        }
      }
    }
    var i = 0;
    var j = 0;
    while (i < am && j < bn) {
      if (a[aOff + i].key == b[bOff + j].key) {
        out.add(_RawOp(kind: 'eq', left: a[aOff + i], right: b[bOff + j]));
        i++;
        j++;
      } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
        out.add(_RawOp(kind: 'del', left: a[aOff + i]));
        i++;
      } else {
        out.add(_RawOp(kind: 'add', right: b[bOff + j]));
        j++;
      }
    }
    while (i < am) {
      out.add(_RawOp(kind: 'del', left: a[aOff + i]));
      i++;
    }
    while (j < bn) {
      out.add(_RawOp(kind: 'add', right: b[bOff + j]));
      j++;
    }
  }

  static List<({String headerKey, List<_PrepLine> lines})> _splitBlocks(List<_PrepLine> src) {
    final blocks = <({String headerKey, List<_PrepLine> lines})>[];
    var cur = <_PrepLine>[];
    String curKey = '';
    for (final line in src) {
      final startsNew = line.indent == 0 && (line.isTopHeader || cur.length >= 64);
      if (startsNew && cur.isNotEmpty) {
        blocks.add((headerKey: curKey, lines: cur));
        cur = <_PrepLine>[];
      }
      if (cur.isEmpty) {
        curKey = line.isTopHeader
            ? line.key
            : (line.blockHeader != null ? 'hdr_${line.blockHeader}' : '__chunk_${line.key}');
      }
      cur.add(line);
    }
    if (cur.isNotEmpty) {
      blocks.add((headerKey: curKey, lines: cur));
    }
    return blocks;
  }

  static void _appendBlockAlignedDiff(List<_PrepLine> a, List<_PrepLine> b, List<_RawOp> out) {
    final ba = _splitBlocks(a);
    final bb = _splitBlocks(b);
    final m = ba.length;
    final n = bb.length;
    if (m * n > _dpCellLimit || (m <= 1 && n <= 1)) {
      // Extreme monolithic fallback: anchor on unique matching lines first.
      _appendPatienceLite(a, b, out);
      return;
    }
    final stride = n + 1;
    final dp = Int32List((m + 1) * stride);
    for (var i = m - 1; i >= 0; i--) {
      final hk = ba[i].headerKey;
      final row = i * stride;
      final nextRow = row + stride;
      for (var j = n - 1; j >= 0; j--) {
        if (hk == bb[j].headerKey) {
          dp[row + j] = dp[nextRow + j + 1] + 1;
        } else {
          final down = dp[nextRow + j];
          final right = dp[row + j + 1];
          dp[row + j] = down >= right ? down : right;
        }
      }
    }
    var i = 0;
    var j = 0;
    while (i < m && j < n) {
      if (ba[i].headerKey == bb[j].headerKey) {
        final la = ba[i].lines;
        final lb = bb[j].lines;
        if (la.length * lb.length <= _dpCellLimit) {
          out.addAll(_diffSlice(la, lb));
        } else {
          _appendPatienceLite(la, lb, out);
        }
        i++;
        j++;
      } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
        for (final l in ba[i].lines) {
          out.add(_RawOp(kind: 'del', left: l));
        }
        i++;
      } else {
        for (final l in bb[j].lines) {
          out.add(_RawOp(kind: 'add', right: l));
        }
        j++;
      }
    }
    while (i < m) {
      for (final l in ba[i].lines) {
        out.add(_RawOp(kind: 'del', left: l));
      }
      i++;
    }
    while (j < n) {
      for (final l in bb[j].lines) {
        out.add(_RawOp(kind: 'add', right: l));
      }
      j++;
    }
  }

  /// Linear-time anchor diff using lines that appear exactly once on both sides.
  static void _appendPatienceLite(List<_PrepLine> a, List<_PrepLine> b, List<_RawOp> out) {
    final posA = <String, int>{};
    for (var i = 0; i < a.length; i++) {
      final k = a[i].key;
      posA[k] = posA.containsKey(k) ? -1 : i;
    }
    final posB = <String, int>{};
    for (var j = 0; j < b.length; j++) {
      final k = b[j].key;
      posB[k] = posB.containsKey(k) ? -1 : j;
    }
    var ai = 0;
    var bi = 0;
    final anchors = <(int, int)>[];
    for (var i = 0; i < a.length; i++) {
      final k = a[i].key;
      if (posA[k] == i) {
        final jb = posB[k] ?? -1;
        if (jb >= 0) anchors.add((i, jb));
      }
    }
    // Keep strictly increasing j sequence greedily (LIS would also work; greedy stays O(n)).
    var lastJ = -1;
    for (final (i, j) in anchors) {
      if (j <= lastJ) continue;
      lastJ = j;
      for (var x = ai; x < i; x++) {
        out.add(_RawOp(kind: 'del', left: a[x]));
      }
      for (var y = bi; y < j; y++) {
        out.add(_RawOp(kind: 'add', right: b[y]));
      }
      out.add(_RawOp(kind: 'eq', left: a[i], right: b[j]));
      ai = i + 1;
      bi = j + 1;
    }
    for (var x = ai; x < a.length; x++) {
      out.add(_RawOp(kind: 'del', left: a[x]));
    }
    for (var y = bi; y < b.length; y++) {
      out.add(_RawOp(kind: 'add', right: b[y]));
    }
  }

  static List<DiffRow> _pairOps(List<_RawOp> ops) {
    final rows = <DiffRow>[];
    var i = 0;
    while (i < ops.length) {
      final op = ops[i];
      if (op.kind == 'eq') {
        rows.add(DiffRow(
          kind: DiffRowKind.equal,
          leftLine: op.left!.no,
          rightLine: op.right!.no,
          leftText: op.left!.raw,
          rightText: op.right!.raw,
          blockHeader: op.right!.blockHeader ?? op.left!.blockHeader,
        ));
        i++;
        continue;
      }
      final dels = <_PrepLine>[];
      final adds = <_PrepLine>[];
      while (i < ops.length && ops[i].kind != 'eq') {
        if (ops[i].kind == 'del') {
          dels.add(ops[i].left!);
        } else {
          adds.add(ops[i].right!);
        }
        i++;
      }
      final pairCount = math.min(dels.length, adds.length);
      for (var k = 0; k < pairCount; k++) {
        final l = dels[k];
        final r = adds[k];
        if (dels.length == 1 && adds.length == 1 || _similarity(l.raw, r.raw) >= 0.35) {
          final (ls, rs) = diffInlineTokens(l.raw, r.raw);
          rows.add(DiffRow(
            kind: DiffRowKind.modified,
            leftLine: l.no,
            rightLine: r.no,
            leftText: l.raw,
            rightText: r.raw,
            leftSpans: ls,
            rightSpans: rs,
            blockHeader: r.blockHeader ?? l.blockHeader,
          ));
        } else {
          rows.add(DiffRow(
            kind: DiffRowKind.removed,
            leftLine: l.no,
            leftText: l.raw,
            blockHeader: l.blockHeader,
          ));
          rows.add(DiffRow(
            kind: DiffRowKind.added,
            rightLine: r.no,
            rightText: r.raw,
            blockHeader: r.blockHeader,
          ));
        }
      }
      for (var k = pairCount; k < dels.length; k++) {
        final l = dels[k];
        rows.add(DiffRow(
          kind: DiffRowKind.removed,
          leftLine: l.no,
          leftText: l.raw,
          blockHeader: l.blockHeader,
        ));
      }
      for (var k = pairCount; k < adds.length; k++) {
        final r = adds[k];
        rows.add(DiffRow(
          kind: DiffRowKind.added,
          rightLine: r.no,
          rightText: r.raw,
          blockHeader: r.blockHeader,
        ));
      }
    }
    return rows;
  }

  static double _similarity(String a, String b) {
    final ta = a.trim().split(_wsRunRe).where((e) => e.isNotEmpty).toList();
    final tb = b.trim().split(_wsRunRe).where((e) => e.isNotEmpty).toList();
    if (ta.isEmpty || tb.isEmpty) return 0;
    final setA = ta.toSet();
    final inter = tb.where(setA.contains).length;
    return (2.0 * inter) / (ta.length + tb.length);
  }

  /// Computes inline word/token-level diff spans for a modified pair of lines.
  static (List<DiffSpan> left, List<DiffSpan> right) diffInlineTokens(String left, String right) {
    final lt = _tokenRe.allMatches(left).map((m) => m.group(0)!).toList();
    final rt = _tokenRe.allMatches(right).map((m) => m.group(0)!).toList();
    final m = lt.length;
    final n = rt.length;

    List<DiffSpan> merge(List<DiffSpan> raw) {
      if (raw.isEmpty) return const [];
      final out = <DiffSpan>[raw.first];
      for (var i = 1; i < raw.length; i++) {
        final cur = raw[i];
        final prev = out.last;
        if (prev.changed == cur.changed) {
          out[out.length - 1] = DiffSpan('${prev.text}${cur.text}', changed: prev.changed);
        } else {
          out.add(cur);
        }
      }
      return out;
    }

    if (m * n > 4000) {
      var p = 0;
      while (p < m && p < n && lt[p] == rt[p]) {
        p++;
      }
      var s = 0;
      while (s < m - p && s < n - p && lt[m - 1 - s] == rt[n - 1 - s]) {
        s++;
      }
      final ls = <DiffSpan>[
        if (p > 0) DiffSpan(lt.sublist(0, p).join()),
        if (m - p - s > 0) DiffSpan(lt.sublist(p, m - s).join(), changed: true),
        if (s > 0) DiffSpan(lt.sublist(m - s).join()),
      ];
      final rs = <DiffSpan>[
        if (p > 0) DiffSpan(rt.sublist(0, p).join()),
        if (n - p - s > 0) DiffSpan(rt.sublist(p, n - s).join(), changed: true),
        if (s > 0) DiffSpan(rt.sublist(n - s).join()),
      ];
      return (ls, rs);
    }

    final stride = n + 1;
    final dp = Int32List((m + 1) * stride);
    for (var i = m - 1; i >= 0; i--) {
      for (var j = n - 1; j >= 0; j--) {
        if (lt[i] == rt[j]) {
          dp[i * stride + j] = dp[(i + 1) * stride + j + 1] + 1;
        } else {
          final d = dp[(i + 1) * stride + j];
          final r = dp[i * stride + j + 1];
          dp[i * stride + j] = d >= r ? d : r;
        }
      }
    }
    final ls = <DiffSpan>[];
    final rs = <DiffSpan>[];
    var i = 0;
    var j = 0;
    while (i < m && j < n) {
      if (lt[i] == rt[j]) {
        ls.add(DiffSpan(lt[i]));
        rs.add(DiffSpan(rt[j]));
        i++;
        j++;
      } else if (dp[(i + 1) * stride + j] >= dp[i * stride + j + 1]) {
        ls.add(DiffSpan(lt[i], changed: true));
        i++;
      } else {
        rs.add(DiffSpan(rt[j], changed: true));
        j++;
      }
    }
    while (i < m) {
      ls.add(DiffSpan(lt[i], changed: true));
      i++;
    }
    while (j < n) {
      rs.add(DiffSpan(rt[j], changed: true));
      j++;
    }
    return (merge(ls), merge(rs));
  }

  /// Builds the virtual-scroll display list with optional fold placeholders and parent block headers.
  static List<VisibleDiffItem> buildVisibleItems(
    List<DiffRow> rows, {
    required bool onlyChanges,
    required bool foldContext,
    int contextLines = 3,
    Set<int> expandedFoldIds = const {},
  }) {
    if (rows.isEmpty) return const [];
    final keep = List<bool>.filled(rows.length, !onlyChanges && !foldContext);
    if (onlyChanges) {
      for (var i = 0; i < rows.length; i++) {
        if (rows[i].isChange) keep[i] = true;
      }
    } else if (foldContext) {
      for (var i = 0; i < rows.length; i++) {
        if (!rows[i].isChange) continue;
        final lo = math.max(0, i - contextLines);
        final hi = math.min(rows.length - 1, i + contextLines);
        for (var k = lo; k <= hi; k++) {
          keep[k] = true;
        }
      }
    }

    final out = <VisibleDiffItem>[];
    String? lastShownHeader;
    var i = 0;
    while (i < rows.length) {
      if (!keep[i]) {
        final start = i;
        while (i < rows.length && !keep[i]) {
          i++;
        }
        final count = i - start;
        if (onlyChanges) {
          lastShownHeader = null;
          continue;
        }
        if (expandedFoldIds.contains(start) || count <= 2) {
          for (var k = start; k < i; k++) {
            final r = rows[k];
            final txt = (r.rightText ?? r.leftText ?? '').trim();
            if (r.blockHeader != null && txt == r.blockHeader) lastShownHeader = r.blockHeader;
            out.add(DiffRowItem(r, k));
          }
        } else {
          out.add(FoldPlaceholderItem(foldId: start, hiddenCount: count, startRow: start, endRow: i - 1));
          lastShownHeader = null;
        }
        continue;
      }

      final r = rows[i];
      final txt = (r.rightText ?? r.leftText ?? '').trim();
      final hdr = r.blockHeader;
      if ((onlyChanges || foldContext) && hdr != null && hdr != txt && lastShownHeader != hdr) {
        out.add(BlockHeaderItem(hdr));
        lastShownHeader = hdr;
      } else if (hdr != null && txt == hdr) {
        lastShownHeader = hdr;
      } else if (hdr == null) {
        lastShownHeader = null;
      }
      out.add(DiffRowItem(r, i));
      i++;
    }
    return out;
  }

  /// Generates heuristic incremental push and rollback drafts (NEVER auto-executed).
  static ({String patch, String rollback}) generatePatchAndRollback(
    ConfigDiffResult res, {
    String vendor = 'huawei', // huawei | h3c | cisco | ruijie | juniper
  }) {
    final neg = (vendor == 'huawei' || vendor == 'h3c')
        ? 'undo'
        : (vendor == 'juniper' ? 'delete' : 'no');
    final close = (vendor == 'huawei' || vendor == 'h3c') ? 'quit' : (vendor == 'juniper' ? '' : '!');
    final comment = (vendor == 'huawei' || vendor == 'h3c' || vendor == 'juniper') ? '#' : '!';

    String negateLine(String trimmed) {
      if (vendor == 'juniper') {
        if (trimmed.startsWith('set ')) return 'delete ${trimmed.substring(4)}';
        if (trimmed.startsWith('delete ')) return 'set ${trimmed.substring(7)}';
        return 'delete $trimmed';
      }
      if (trimmed.toLowerCase().startsWith('$neg ')) {
        return trimmed.substring(neg.length + 1).trim();
      }
      return '$neg $trimmed';
    }

    String buildScript(String title, bool reverse) {
      final buf = StringBuffer()
        ..writeln('$comment ================================================================')
        ..writeln('$comment $title ($vendor)')
        ..writeln('$comment [警告] 启发式草稿：下发前必须人工复核语法与依赖顺序，切勿盲目粘贴执行！')
        ..writeln('$comment ================================================================');
      String? openBlock;
      void enterBlock(String? hdr, bool indented) {
        final target = (indented && hdr != null && hdr != '全局 / 顶级配置') ? hdr : null;
        if (openBlock == target) return;
        if (openBlock != null && close.isNotEmpty) buf.writeln(close);
        if (target != null) buf.writeln(target);
        openBlock = target;
      }

      for (final r in res.rows) {
        if (!r.isChange) continue;
        final isIndented = _leadingIndent(r.rightText ?? r.leftText ?? '') > 0;
        final lt = r.leftText?.trim() ?? '';
        final rt = r.rightText?.trim() ?? '';
        if (lt.isEmpty && rt.isEmpty) continue;
        if (r.kind == DiffRowKind.modified) {
          final targetLine = reverse ? lt : rt;
          final oldLine = reverse ? rt : lt;
          enterBlock(r.blockHeader, isIndented);
          buf.writeln(isIndented ? ' $targetLine  $comment 替换: $oldLine' : '$targetLine  $comment 替换: $oldLine');
        } else if ((!reverse && r.kind == DiffRowKind.added) || (reverse && r.kind == DiffRowKind.removed)) {
          final line = reverse ? lt : rt;
          if (line.isNotEmpty) {
            enterBlock(r.blockHeader, isIndented);
            buf.writeln(isIndented ? ' $line' : line);
          }
        } else {
          final line = reverse ? rt : lt;
          if (line.isNotEmpty && !_blockCloseRe.hasMatch(line)) {
            enterBlock(r.blockHeader, isIndented);
            final cmd = negateLine(line);
            buf.writeln(isIndented ? ' $cmd' : cmd);
          }
        }
      }
      if (openBlock != null && close.isNotEmpty) buf.writeln(close);
      if (res.changeRowIndices.isEmpty) {
        buf.writeln('$comment 无配置差异。');
      }
      return buf.toString().trimRight();
    }

    return (
      patch: buildScript('增量下发草案 (Before -> After)', false),
      rollback: buildScript('回滚恢复草案 (After -> Before)', true),
    );
  }

  static String formatUnified(
    List<DiffRow> rows, {
    String beforeName = 'before.cfg',
    String afterName = 'after.cfg',
  }) {
    final buf = StringBuffer()
      ..writeln('--- $beforeName')
      ..writeln('+++ $afterName');
    for (final r in rows) {
      switch (r.kind) {
        case DiffRowKind.equal:
          buf.writeln(' ${r.rightText ?? r.leftText ?? ""}');
        case DiffRowKind.removed:
          buf.writeln('-${r.leftText ?? ""}');
        case DiffRowKind.added:
          buf.writeln('+${r.rightText ?? ""}');
        case DiffRowKind.modified:
          buf.writeln('-${r.leftText ?? ""}');
          buf.writeln('+${r.rightText ?? ""}');
      }
    }
    return buf.toString();
  }

  static String formatMarkdownReport(
    ConfigDiffResult res, {
    String beforeName = 'before.cfg',
    String afterName = 'after.cfg',
  }) {
    final buf = StringBuffer()
      ..writeln('# NetPulse 配置变更审计报告')
      ..writeln()
      ..writeln('- **变更前 (A)**：`$beforeName`')
      ..writeln('- **变更后 (B)**：`$afterName`')
      ..writeln('- **变更统计**：`+${res.added}` 新增 · `-${res.removed}` 删除 · `~${res.modified}` 修改 · `${res.unchanged}` 未变')
      ..writeln();
    if (res.blocks.isNotEmpty) {
      buf.writeln('## 变更块目录');
      for (final b in res.blocks) {
        buf.writeln('- `${b.header}`（+${b.added} / -${b.removed} / ~${b.modified}）');
      }
      buf.writeln();
    }
    buf.writeln('## 差异详情');
    buf.writeln('```diff');
    final vis = buildVisibleItems(res.rows, onlyChanges: false, foldContext: true);
    for (final item in vis) {
      if (item is FoldPlaceholderItem) {
        buf.writeln('@@ ... 隐藏 ${item.hiddenCount} 行未变上下文 ... @@');
      } else if (item is BlockHeaderItem) {
        buf.writeln('  ${item.header}');
      } else if (item is DiffRowItem) {
        final r = item.row;
        switch (r.kind) {
          case DiffRowKind.equal:
            buf.writeln(' ${r.rightText ?? r.leftText ?? ""}');
          case DiffRowKind.removed:
            buf.writeln('-${r.leftText ?? ""}');
          case DiffRowKind.added:
            buf.writeln('+${r.rightText ?? ""}');
          case DiffRowKind.modified:
            buf.writeln('-${r.leftText ?? ""}');
            buf.writeln('+${r.rightText ?? ""}');
        }
      }
    }
    buf.writeln('```');
    return buf.toString();
  }

  static String _escHtml(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&#39;');

  static String _renderSpansHtml(String? text, List<DiffSpan> spans, String cls) {
    if (text == null) return '';
    if (spans.isEmpty) return _escHtml(text);
    final buf = StringBuffer();
    for (final sp in spans) {
      final t = _escHtml(sp.text);
      buf.write(sp.changed ? '<mark class="$cls">$t</mark>' : t);
    }
    return buf.toString();
  }

  /// Generates a single self-contained offline HTML side-by-side audit report.
  static String formatHtmlReport(
    ConfigDiffResult res, {
    String beforeName = 'before.cfg',
    String afterName = 'after.cfg',
    bool foldContext = true,
  }) {
    final vis = buildVisibleItems(res.rows, onlyChanges: false, foldContext: foldContext);
    final toc = res.blocks
        .map((b) =>
            '<a class="pill" href="#r${b.firstRowIndex}">${_escHtml(b.header)} (+${b.added}/-${b.removed}/~${b.modified})</a>')
        .join(' ');
    final bodyRows = StringBuffer();
    for (final item in vis) {
      if (item is FoldPlaceholderItem) {
        bodyRows.writeln('<tr class="fold"><td colspan="4">⋯ 省略 ${item.hiddenCount} 行相同上下文 ⋯</td></tr>');
      } else if (item is BlockHeaderItem) {
        bodyRows.writeln('<tr class="hdr"><td colspan="4">${_escHtml(item.header)}</td></tr>');
      } else if (item is DiffRowItem) {
        final r = item.row;
        final lc = (r.kind == DiffRowKind.removed || r.kind == DiffRowKind.modified) ? 'del' : '';
        final rc = (r.kind == DiffRowKind.added || r.kind == DiffRowKind.modified) ? 'add' : '';
        bodyRows.writeln(
          '<tr id="r${item.rowIndex}">'
          '<td class="ln">${r.leftLine ?? ""}</td>'
          '<td class="code $lc">${_renderSpansHtml(r.leftText, r.leftSpans, "mdel")}</td>'
          '<td class="ln">${r.rightLine ?? ""}</td>'
          '<td class="code $rc">${_renderSpansHtml(r.rightText, r.rightSpans, "madd")}</td>'
          '</tr>',
        );
      }
    }
    return '''<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<title>NetPulse 配置对比报告 - ${_escHtml(beforeName)} vs ${_escHtml(afterName)}</title>
<style>
  body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif;margin:20px;background:#f8fafc;color:#0f172a}
  .meta{background:#fff;border:1px solid #e2e8f0;border-radius:10px;padding:14px 18px;margin-bottom:14px}
  h1{font-size:18px;margin:0 0 8px}
  .stats span{display:inline-block;padding:2px 8px;border-radius:99px;font-size:12px;font-family:monospace;margin-right:6px}
  .sa{background:#dcfce7;color:#166534}.sr{background:#fee2e2;color:#991b1b}.sm{background:#fef3c7;color:#92400e}.se{background:#e2e8f0;color:#334155}
  .toc{margin-top:10px;display:flex;flex-wrap:wrap;gap:6px}
  .pill{text-decoration:none;font-size:12px;font-family:monospace;background:#f1f5f9;color:#1e293b;padding:3px 8px;border-radius:6px;border:1px solid #cbd5e1}
  table{width:100%;border-collapse:collapse;background:#fff;border:1px solid #cbd5e1;font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,"PingFang SC","Microsoft YaHei UI","Microsoft YaHei",monospace;font-size:12px;table-layout:fixed}
  th{background:#f1f5f9;text-align:left;padding:6px 8px;border-bottom:1px solid #cbd5e1;color:#334155}
  td{padding:2px 8px;vertical-align:top;white-space:pre-wrap;word-break:break-all;border-bottom:1px solid #f1f5f9}
  td.ln{width:46px;text-align:right;color:#94a3b8;background:#f8fafc;user-select:none;border-right:1px solid #e2e8f0}
  td.del{background:#fef2f2}td.add{background:#f0fdf4}
  mark.mdel{background:#fecaca;color:#7f1d1d;border-radius:2px;padding:0 1px}
  mark.madd{background:#bbf7d0;color:#14532d;border-radius:2px;padding:0 1px}
  tr.fold td{text-align:center;color:#64748b;background:#f8fafc;font-style:italic;padding:4px}
  tr.hdr td{background:#e0f2fe;color:#0369a1;font-weight:700;padding:4px 8px}
</style>
</head>
<body>
<div class="meta">
  <h1>NetPulse 配置变更审计报告</h1>
  <div class="stats">
    <span class="sa">+${res.added} 新增</span>
    <span class="sr">-${res.removed} 删除</span>
    <span class="sm">~${res.modified} 修改</span>
    <span class="se">${res.unchanged} 未变</span>
  </div>
  ${toc.isNotEmpty ? '<div class="toc">$toc</div>' : ''}
</div>
<table>
  <thead><tr><th class="ln">A</th><th>${_escHtml(beforeName)}</th><th class="ln">B</th><th>${_escHtml(afterName)}</th></tr></thead>
  <tbody>$bodyRows</tbody>
</table>
</body>
</html>''';
  }
}
