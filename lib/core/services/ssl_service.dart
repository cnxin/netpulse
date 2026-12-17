import 'dart:io';

import '../models/network_models.dart';
import '../utils/address_converter.dart';

class SslService {
  static Future<SslCertInfo> inspect({
    required String rawHost,
    int? portOverride,
    String? connectIpOverride,
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final parsed = AddressConverter.parseHostPort(rawHost);
    final host = parsed.host.trim();
    final port = portOverride ?? parsed.port ?? 443;
    if (host.isEmpty || port < 1 || port > 65535) {
      throw const FormatException('请输入有效的域名与端口（如 github.com:443）');
    }

    final sw = Stopwatch()..start();
    final target = (connectIpOverride != null && connectIpOverride.trim().isNotEmpty)
        ? connectIpOverride.trim()
        : host;

    final rawSocket = await Socket.connect(target, port, timeout: timeout);
    final connectedIp = rawSocket.remoteAddress.address;
    var trusted = true;
    SecureSocket? secure;
    try {
      secure = await SecureSocket.secure(
        rawSocket,
        host: host,
        onBadCertificate: (_) {
          trusted = false;
          return true;
        },
      ).timeout(timeout);
      sw.stop();
      final cert = secure.peerCertificate;
      if (cert == null) {
        throw StateError('服务端未返回 X.509 证书');
      }
      final now = DateTime.now();
      final days = cert.endValidity.difference(now).inDays;
      final sha1 = cert.sha1
          .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(':');
      return SslCertInfo(
        host: host,
        port: port,
        connectedIp: connectedIp,
        subject: cert.subject,
        issuer: cert.issuer,
        commonName: _extractCn(cert.subject) ?? host,
        issuerCn: _extractCn(cert.issuer) ?? cert.issuer,
        validFrom: cert.startValidity,
        validTo: cert.endValidity,
        daysRemaining: days,
        isTrusted: trusted,
        sha1Hex: sha1,
        protocol: secure.selectedProtocol?.isNotEmpty == true
            ? 'TLS (${secure.selectedProtocol})'
            : 'TLS',
        elapsedMs: sw.elapsedMilliseconds,
        pem: cert.pem,
      );
    } finally {
      secure?.destroy();
      rawSocket.destroy();
    }
  }

  static String? _extractCn(String dn) {
    final m = RegExp(r'(?:^|/|,\s*)CN=([^/,]+)').firstMatch(dn);
    return m?.group(1)?.trim();
  }
}
