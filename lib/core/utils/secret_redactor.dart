import 'dart:convert';

import '../models/v2_models.dart';
import 'formatters.dart';

/// Unified secret redaction & safe URL validation helpers (v2.8.0).
///
/// Used consistently across:
/// - `ApiRequestItem.redacted()` (local persistence & config export)
/// - `AppController.exportConfigJson(includeSecrets: false)`
/// - `HarService.exportHarJson(redactSecrets: true)`
/// - `ConfigSnapshotStore` when `CredentialVault` is locked
class SecretRedactor {
  static const String marker = '<REDACTED>';

  static final RegExp _placeholderOnlyRe = RegExp(r'^\s*(?:\{\{[^{}]+\}\}|\{[a-zA-Z0-9_]+\})\s*$');

  static final RegExp _sensitiveKeyRe = RegExp(
    r'(?:pass(?:word|wd|phrase)?|pwd|secret|token|api[-_.]?key|auth(?:orization)?|cookie|session|jwt|bearer|credential|private[-_.]?key|client[-_.]?secret|app[-_.]?code|app[-_.]?secret|signature|access[-_.]?key|secret[-_.]?key|community|x[-_.]?key|csrf|xsrf|(?:^|[_\-.])(?:key|sig|tok|ak|sk|sid)$)',
    caseSensitive: false,
  );

  static final RegExp _safeKeyRe = RegExp(
    r'^(?:primary[-_.]?key|foreign[-_.]?key|sort[-_.]?key|hotkey|shortcut[-_.]?key|public[-_.]?key|key[-_.]?name|key[-_.]?type|key[-_.]?id|keyboard|monkey|token[-_.]?type|auth[-_.]?type)$',
    caseSensitive: false,
  );

  static final RegExp _inlineAuthValueRe = RegExp(
    r'\b(?:Bearer|Basic|APPCODE|Digest|Token)\s+[A-Za-z0-9\-._~+/=]{6,}',
    caseSensitive: false,
  );

  static final RegExp _jwtValueRe = RegExp(
    r'\beyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\b',
  );

  static final RegExp _pemPrivateKeyRe = RegExp(
    r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z0-9 ]*PRIVATE KEY-----',
  );

  static final RegExp _inlineKvSecretRe = RegExp(
    r'(["\x27]?(?:password|passwd|pwd|passphrase|secret|token|access_token|refresh_token|api_key|apikey|client_secret|authorization|cookie|private_key)["\x27]?\s*[:=]\s*)(?:"[^"\r\n]*"|\x27[^\x27\r\n]*\x27|[^\s,&;\r\n]+)',
    caseSensitive: false,
  );

  /// Returns true when [value] is purely a template placeholder (`{{var}}` or `{key}`).
  static bool isTemplatePlaceholder(String value) => _placeholderOnlyRe.hasMatch(value);

  /// Returns true when a parameter, header, JSON key, or env var name likely holds a secret.
  static bool isSensitiveKeyName(String key) {
    final trimmed = key.trim();
    if (trimmed.isEmpty) return false;
    if (_safeKeyRe.hasMatch(trimmed)) return false;
    return _sensitiveKeyRe.hasMatch(trimmed);
  }

  /// Returns true when an HTTP header name is sensitive.
  static bool isSensitiveHeaderName(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (lower == 'authorization' ||
        lower == 'proxy-authorization' ||
        lower == 'cookie' ||
        lower == 'set-cookie' ||
        lower == 'x-api-key' ||
        lower == 'x-auth-token' ||
        lower == 'x-access-token' ||
        lower == 'x-csrf-token' ||
        lower == 'x-xsrf-token' ||
        lower == 'x-session-id' ||
        lower == 'x-session-token' ||
        lower == 'x-amz-security-token') {
      return true;
    }
    return isSensitiveKeyName(lower);
  }

  /// Validates that [raw] is a syntactically valid `http://` or `https://` URL with a non-empty host.
  static bool isValidHttpUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return false;
    // Allow template placeholders like {domain} or {key} in query/path for URL templates.
    final probe = trimmed.replaceAll(RegExp(r'\{[a-zA-Z0-9_]+\}'), 'placeholder');
    final uri = Uri.tryParse(probe);
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.trim().isNotEmpty;
  }

  static String _redactInlineSecrets(String value) {
    if (value.isEmpty || isTemplatePlaceholder(value)) return value;
    var out = value.replaceAll(_pemPrivateKeyRe, marker);
    out = out.replaceAllMapped(_inlineAuthValueRe, (m) {
      final full = m.group(0)!;
      final spaceIdx = full.indexOf(' ');
      if (spaceIdx <= 0) return marker;
      return '${full.substring(0, spaceIdx)} $marker';
    });
    out = out.replaceAll(_jwtValueRe, marker);
    return out;
  }

  /// Redacts userinfo (`user:pass@`) and sensitive query parameter values in [rawUrl].
  ///
  /// When [preservePlaceholders] is true, `{key}` / `{{token}}` template placeholders
  /// are preserved untouched while literal credential values are redacted.
  static String redactUrl(String rawUrl, {bool preservePlaceholders = true}) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return trimmed;

    var out = trimmed;
    // 1. Strip scheme://userinfo@host
    out = out.replaceFirstMapped(
      RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*://)([^/@\s]+)@'),
      (m) => '${m.group(1)}$marker@',
    );

    // 2. Redact sensitive query parameters while preserving fragment and non-secret params
    final hashIdx = out.indexOf('#');
    final fragment = hashIdx >= 0 ? out.substring(hashIdx) : '';
    final beforeHash = hashIdx >= 0 ? out.substring(0, hashIdx) : out;
    final qIdx = beforeHash.indexOf('?');
    if (qIdx < 0) {
      return _redactInlineSecrets(out);
    }

    final base = beforeHash.substring(0, qIdx);
    final query = beforeHash.substring(qIdx + 1);
    if (query.isEmpty) return out;

    final pairs = query.split('&');
    final rewritten = <String>[];
    for (final pair in pairs) {
      if (pair.isEmpty) {
        rewritten.add(pair);
        continue;
      }
      final eq = pair.indexOf('=');
      if (eq < 0) {
        rewritten.add(_redactInlineSecrets(pair));
        continue;
      }
      final k = pair.substring(0, eq);
      final v = pair.substring(eq + 1);
      final decodedKey = _safeDecodeComponent(k);
      final decodedVal = _safeDecodeComponent(v);
      if (preservePlaceholders && isTemplatePlaceholder(decodedVal)) {
        rewritten.add(pair);
      } else if (isSensitiveKeyName(decodedKey)) {
        rewritten.add('$k=$marker');
      } else {
        final cleanedVal = _redactInlineSecrets(decodedVal);
        rewritten.add(cleanedVal == decodedVal ? pair : '$k=$cleanedVal');
      }
    }

    return '$base?${rewritten.join('&')}$fragment';
  }

  static String _safeDecodeComponent(String s) {
    try {
      return Uri.decodeQueryComponent(s);
    } catch (_) {
      return s;
    }
  }

  /// Redacts sensitive entries in a query params list.
  static List<ApiKeyValue> redactQueryParams(List<ApiKeyValue> params) {
    return params.map((p) {
      if (isTemplatePlaceholder(p.value)) return p;
      if (isSensitiveKeyName(p.key)) {
        return p.copyWith(value: p.value.isEmpty ? '' : marker);
      }
      final cleaned = _redactInlineSecrets(p.value);
      return cleaned == p.value ? p : p.copyWith(value: cleaned);
    }).toList();
  }

  /// Redacts sensitive entries in a headers list.
  static List<ApiKeyValue> redactHeaders(List<ApiKeyValue> headers) {
    return headers.map((h) {
      if (isTemplatePlaceholder(h.value)) return h;
      if (isSensitiveHeaderName(h.key)) {
        return h.copyWith(value: h.value.isEmpty ? '' : marker);
      }
      final cleaned = _redactInlineSecrets(h.value);
      return cleaned == h.value ? h : h.copyWith(value: cleaned);
    }).toList();
  }

  /// Redacts sensitive entries in a raw `Map<String, String>` header map (e.g. HAR export).
  static Map<String, String> redactHeaderMap(Map<String, String> headers) {
    final out = <String, String>{};
    for (final e in headers.entries) {
      if (isSensitiveHeaderName(e.key)) {
        out[e.key] = e.value.isEmpty ? '' : marker;
      } else {
        out[e.key] = _redactInlineSecrets(e.value);
      }
    }
    return out;
  }

  /// Deeply redacts secrets in JSON, form-urlencoded, or plain-text request/response bodies.
  static String redactBody(String body, {String bodyType = 'auto'}) {
    if (body.trim().isEmpty) return body;
    final trimmed = body.trim();

    // 1. JSON body (explicit or auto-detected)
    final looksJson = bodyType == 'json' ||
        (bodyType == 'auto' &&
            ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
                (trimmed.startsWith('[') && trimmed.endsWith(']'))));
    if (looksJson) {
      try {
        final decoded = jsonDecode(body);
        final sanitized = _redactJsonValue(decoded);
        final isPretty = body.contains('\n');
        return isPretty
            ? const JsonEncoder.withIndent('  ').convert(sanitized)
            : jsonEncode(sanitized);
      } catch (_) {
        // Fall through to regex redaction for malformed/templated JSON
      }
    }

    // 2. Form-urlencoded body (`k=v&k2=v2`)
    if (bodyType == 'form' ||
        (bodyType == 'auto' &&
            !trimmed.contains('\n') &&
            trimmed.contains('=') &&
            trimmed.contains('&') &&
            !trimmed.startsWith('<'))) {
      final pairs = trimmed.split('&');
      final out = <String>[];
      for (final p in pairs) {
        final eq = p.indexOf('=');
        if (eq < 0) {
          out.add(_redactInlineSecrets(p));
          continue;
        }
        final k = p.substring(0, eq);
        final v = p.substring(eq + 1);
        final dk = _safeDecodeComponent(k);
        final dv = _safeDecodeComponent(v);
        if (isTemplatePlaceholder(dv)) {
          out.add(p);
        } else if (isSensitiveKeyName(dk)) {
          out.add('$k=$marker');
        } else {
          final cleaned = _redactInlineSecrets(dv);
          out.add(cleaned == dv ? p : '$k=$cleaned');
        }
      }
      return out.join('&');
    }

    // 3. Fallback plain-text / malformed JSON / XML / headers
    var out = _redactInlineSecrets(body);
    out = out.replaceAllMapped(_inlineKvSecretRe, (m) {
      final prefix = m.group(1)!;
      final full = m.group(0)!;
      final valPart = full.substring(prefix.length);
      final unquoted = valPart.replaceAll(RegExp(r'^["\x27]|["\x27]$'), '');
      if (isTemplatePlaceholder(unquoted)) return full;
      if (valPart.startsWith('"') && valPart.endsWith('"')) {
        return '$prefix"$marker"';
      }
      if (valPart.startsWith("'") && valPart.endsWith("'")) {
        return "$prefix'$marker'";
      }
      return '$prefix$marker';
    });
    return out;
  }

  /// Returns true when [rawUrl] contains inline credentials (userinfo or sensitive query params).
  static bool urlContainsSecrets(String rawUrl, {bool preservePlaceholders = true}) {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return false;
    return redactUrl(trimmed, preservePlaceholders: preservePlaceholders) != trimmed;
  }

  static final RegExp _ipv4TextRe = RegExp(
    r'(?<![0-9.])((?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?:\.(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)){3})(?![0-9.])',
  );

  // Matches bracketed or standalone IPv6 addresses containing `::` or >= 3 colons (excludes HH:MM:SS).
  static final RegExp _ipv6TextRe = RegExp(
    r'(?<![0-9A-Fa-f:])((?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}|(?:[0-9A-Fa-f]{1,4}:){1,7}:|:(?::[0-9A-Fa-f]{1,4}){1,7}|(?:[0-9A-Fa-f]{1,4}:){1,6}:[0-9A-Fa-f]{1,4}|(?:[0-9A-Fa-f]{1,4}:){1,5}(?::[0-9A-Fa-f]{1,4}){1,2}|(?:[0-9A-Fa-f]{1,4}:){1,4}(?::[0-9A-Fa-f]{1,4}){1,3}|(?:[0-9A-Fa-f]{1,4}:){1,3}(?::[0-9A-Fa-f]{1,4}){1,4}|(?:[0-9A-Fa-f]{1,4}:){1,2}(?::[0-9A-Fa-f]{1,4}){1,5}|[0-9A-Fa-f]{1,4}:(?::[0-9A-Fa-f]{1,4}){1,6}|::)(?![0-9A-Fa-f:])',
  );

  /// Masks IPv4 and IPv6 literals embedded inside arbitrary text (URLs, HTTP headers, bodies).
  static String redactIpsInText(String text) {
    if (text.isEmpty) return text;
    var out = text.replaceAllMapped(_ipv4TextRe, (m) => maskIpv4(m.group(1)!, true));
    out = out.replaceAllMapped(_ipv6TextRe, (m) {
      final candidate = m.group(1)!;
      // Skip bare "::" unless it is inside brackets or standalone loopback "::1"
      if (candidate == '::') return candidate;
      return maskIpv6(candidate, true);
    });
    return out;
  }

  static dynamic _redactJsonValue(dynamic value, {bool forceRedact = false}) {
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final e in value.entries) {
        final k = e.key.toString();
        final v = e.value;
        final sensitive = forceRedact || isSensitiveKeyName(k);
        if (sensitive) {
          if (v == null) {
            out[k] = null;
          } else if (v is String) {
            out[k] = (v.isEmpty || isTemplatePlaceholder(v)) ? v : marker;
          } else if (v is Map || v is List) {
            out[k] = _redactJsonValue(v, forceRedact: true);
          } else {
            out[k] = marker;
          }
        } else {
          out[k] = _redactJsonValue(v);
        }
      }
      return out;
    }
    if (value is List) {
      return value.map((item) => _redactJsonValue(item, forceRedact: forceRedact)).toList();
    }
    if (value is String) {
      if (forceRedact) {
        return (value.isEmpty || isTemplatePlaceholder(value)) ? value : marker;
      }
      return _redactInlineSecrets(value);
    }
    if (forceRedact && value != null) {
      return marker;
    }
    return value;
  }

  /// Redacts sensitive network device configuration lines (used when saving snapshots
  /// while `CredentialVault` is locked).
  static String redactConfigContent(String config) {
    if (config.isEmpty) return config;
    var text = config.replaceAll(_pemPrivateKeyRe, '-----BEGIN PRIVATE KEY-----\n$marker\n-----END PRIVATE KEY-----');
    final lines = text.split('\n');
    final out = <String>[];
    for (final line in lines) {
      out.add(redactConfigLine(line));
    }
    return out.join('\n');
  }

  static final RegExp _cfgPwdRe = RegExp(
    r'\b(password|passphrase|secret|pre-shared-key|key-string|authentication-key|plain-text-password|encrypted-password|key|cipher|hash)\s+(?:(simple|cipher|irreversible-cipher|hash|md5|sha256|0|4|5|7|8|9)\s+)?(\S+)',
    caseSensitive: false,
  );
  static final RegExp _cfgSnmpAgentRe = RegExp(
    r'\b(snmp-agent\s+community\s+(?:read|write)\s+(?:(?:cipher|simple)\s+)?)(\S+)',
    caseSensitive: false,
  );
  static final RegExp _cfgSnmpServerRe = RegExp(
    r'\b(snmp-server\s+community\s+)(\S+)',
    caseSensitive: false,
  );
  static final RegExp _cfgSnmpUserRe = RegExp(
    r'\b(authentication-mode\s+(?:md5|sha|sha2-256|sha2-512)\s+|privacy-mode\s+(?:des56|aes128|aes192|aes256)\s+)(\S+)',
    caseSensitive: false,
  );
  static final RegExp _cfgSafeWordRe = RegExp(
    r'^(?:encryption|type|control|policy|aging|expire|min-length|lifetime|history|level)$',
    caseSensitive: false,
  );

  /// Redacts credentials inside a single network configuration line while preserving indentation.
  static String redactConfigLine(String line) {
    if (line.trim().isEmpty) return line;
    var out = line.replaceAllMapped(_cfgPwdRe, (m) {
      final kw = m.group(1)!;
      final mode = m.group(2);
      final val = m.group(3)!;
      if (_cfgSafeWordRe.hasMatch(val)) return m.group(0)!;
      return mode != null ? '$kw $mode $marker' : '$kw $marker';
    });
    out = out.replaceAllMapped(_cfgSnmpAgentRe, (m) => '${m.group(1)}$marker');
    out = out.replaceAllMapped(_cfgSnmpServerRe, (m) => '${m.group(1)}$marker');
    out = out.replaceAllMapped(_cfgSnmpUserRe, (m) => '${m.group(1)}$marker');
    return out;
  }

  /// Splits environment variables into non-secret entries (safe to persist in plaintext)
  /// and sensitive entries (memory-only or encrypted vault).
  static ({Map<String, String> safe, Map<String, String> sensitive}) splitEnvVars(
    Map<String, String> vars,
  ) {
    final safe = <String, String>{};
    final sensitive = <String, String>{};
    for (final e in vars.entries) {
      final hasInlineSecret = _inlineAuthValueRe.hasMatch(e.value) ||
          _jwtValueRe.hasMatch(e.value) ||
          _pemPrivateKeyRe.hasMatch(e.value);
      if (isSensitiveKeyName(e.key) || hasInlineSecret) {
        sensitive[e.key] = e.value;
      } else {
        safe[e.key] = e.value;
      }
    }
    return (safe: safe, sensitive: sensitive);
  }
}
