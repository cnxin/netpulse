import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

String maskIpv4(String value, bool enabled) {
  if (!enabled) return value;
  final parts = value.split('.');
  if (parts.length != 4) return '***';
  return '${parts[0]}.${parts[1]}.***.${parts[3]}';
}

String maskIpv6(String value, bool enabled) {
  if (!enabled) return value;
  if (value.length <= 10) return '****';
  return '${value.substring(0, 9)}****${value.substring(value.length - 4)}';
}

String maskMac(String value, bool enabled) {
  if (!enabled) return value;
  if (value.length < 9) return '**:**:**';
  return '${value.substring(0, 9)}**:**:**';
}

final RegExp _ipv4LiteralRe = RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}$');
final RegExp _ipv4InlineRe = RegExp(r'\b(?:\d{1,3}\.){3}\d{1,3}\b');

/// Masks IPv4 or IPv6 literals when [enabled] is true; preserves hostnames untouched.
String maskIp(String value, bool enabled) {
  if (!enabled) return value;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return value;
  if (_ipv4LiteralRe.hasMatch(trimmed)) return maskIpv4(trimmed, true);
  if (trimmed.contains(':')) return maskIpv6(trimmed, true);
  return value;
}

/// Masks IPv4 literals embedded anywhere inside arbitrary text (e.g. `10.0.0.1:443`).
String maskIpInText(String text, bool enabled) {
  if (!enabled || text.isEmpty) return text;
  return text.replaceAllMapped(_ipv4InlineRe, (m) => maskIpv4(m.group(0)!, true));
}

String formatTimeHms(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}';
}

String formatDateTime(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  final local = dt.toLocal();
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
}

String formatDate(DateTime dt) {
  String two(int n) => n.toString().padLeft(2, '0');
  final local = dt.toLocal();
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String formatInt(int value) {
  final s = value.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0 && s[i - 1] != '-') {
      buf.write(',');
    }
    buf.write(s[i]);
  }
  return buf.toString();
}

String formatBigInt(BigInt value) {
  final s = value.toString();
  if (s.length <= 15) {
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }
  final exp = s.length - 1;
  return '${s[0]}.${s.substring(1, 3)} × 10^$exp';
}

String csvEscape(String? value) {
  final v = value ?? '';
  if (v.contains(',') || v.contains('"') || v.contains('\n')) {
    return '"${v.replaceAll('"', '""')}"';
  }
  return v;
}

Future<void> copyWithToast(
  BuildContext context,
  String text, {
  String? label,
}) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(label ?? '已复制 $text', maxLines: 1, overflow: TextOverflow.ellipsis),
        duration: const Duration(milliseconds: 1600),
      ),
    );
}

void showNotice(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message, maxLines: 2, overflow: TextOverflow.ellipsis),
        duration: const Duration(milliseconds: 2200),
      ),
    );
}
