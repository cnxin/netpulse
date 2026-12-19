import 'package:flutter/foundation.dart';

/// Shared data models across NetPulse features.

enum StepStatus { ok, warn, fail, skipped, pending }

@immutable
class Ipv6AddressEntry {
  const Ipv6AddressEntry({
    required this.address,
    required this.scope,
  });

  final String address;
  /// `gua` (2000::/3), `ula` (fc00::/7), `linkLocal` (fe80::/10), `other`
  final String scope;

  String get scopeLabel => switch (scope) {
        'gua' => 'GUA 公网',
        'ula' => 'ULA 内网',
        'linkLocal' => '链路本地',
        _ => '其他',
      };
}

@immutable
class InterfaceInfo {
  const InterfaceInfo({
    required this.name,
    required this.displayName,
    required this.ipv4,
    required this.ipv6,
    this.ipv4Mask,
    this.mac,
    this.gateway,
    this.dns = const [],
    this.mtu,
    this.isActive = true,
    this.isPrimary = false,
    this.isTunnel = false,
    this.isLoopback = false,
  });

  final String name;
  final String displayName;
  final List<String> ipv4;
  final List<Ipv6AddressEntry> ipv6;
  final String? ipv4Mask;
  final String? mac;
  final String? gateway;
  final List<String> dns;
  final int? mtu;
  final bool isActive;
  final bool isPrimary;
  final bool isTunnel;
  final bool isLoopback;

  bool get hasGuaIpv6 => ipv6.any((e) => e.scope == 'gua');
}

@immutable
class Ipv6Step {
  const Ipv6Step({
    required this.index,
    required this.title,
    required this.detail,
    required this.status,
    required this.label,
  });

  final int index;
  final String title;
  final String detail;
  final StepStatus status;
  final String label;
}

@immutable
class Ipv6Report {
  const Ipv6Report({
    required this.verdict,
    required this.headline,
    required this.badge,
    required this.topBadge,
    required this.summary,
    required this.steps,
    this.v6RttMs,
    this.v4RttMs,
  });

  /// `full` | `local` | `nodns` | `none` | `offline`
  final String verdict;
  final String headline;
  final String badge;
  final String topBadge;
  final String summary;
  final List<Ipv6Step> steps;
  final int? v6RttMs;
  final int? v4RttMs;

  String get preferredStack {
    if (verdict == 'full') {
      if (v6RttMs != null && v4RttMs != null && v6RttMs! <= v4RttMs! + 15) {
        return 'IPv6 优先';
      }
      return '双栈可用';
    }
    if (verdict == 'nodns') return '回退 IPv4';
    return '仅 IPv4';
  }
}

@immutable
class EgressInfo {
  const EgressInfo({
    this.ipv4,
    this.ipv6,
    this.isp,
    this.asn,
    this.location,
    this.source,
    this.error,
  });

  final String? ipv4;
  final String? ipv6;
  final String? isp;
  final String? asn;
  final String? location;
  final String? source;
  final String? error;
}

@immutable
class OpenPort {
  const OpenPort({
    required this.port,
    required this.service,
    this.banner,
    this.rttMs,
  });

  final int port;
  final String service;
  final String? banner;
  final int? rttMs;
}

@immutable
class LanDevice {
  const LanDevice({
    required this.ip,
    this.hostname,
    this.mac,
    this.vendor,
    this.ipv6,
    this.rttMs,
    this.online = true,
    this.isSelf = false,
    this.isGateway = false,
    this.isNew = false,
    this.ports = const [],
    this.kind = 'unknown',
    this.lastSeen,
  });

  final String ip;
  final String? hostname;
  final String? mac;
  final String? vendor;
  final String? ipv6;
  final int? rttMs;
  final bool online;
  final bool isSelf;
  final bool isGateway;
  final bool isNew;
  final List<OpenPort> ports;
  /// `router` | `laptop` | `desktop` | `server` | `phone` | `cpu` | `printer` | `tv` | `unknown`
  final String kind;
  final DateTime? lastSeen;

  LanDevice copyWith({
    String? hostname,
    String? mac,
    String? vendor,
    String? ipv6,
    int? rttMs,
    bool? online,
    bool? isSelf,
    bool? isGateway,
    bool? isNew,
    List<OpenPort>? ports,
    String? kind,
    DateTime? lastSeen,
  }) {
    return LanDevice(
      ip: ip,
      hostname: hostname ?? this.hostname,
      mac: mac ?? this.mac,
      vendor: vendor ?? this.vendor,
      ipv6: ipv6 ?? this.ipv6,
      rttMs: rttMs ?? this.rttMs,
      online: online ?? this.online,
      isSelf: isSelf ?? this.isSelf,
      isGateway: isGateway ?? this.isGateway,
      isNew: isNew ?? this.isNew,
      ports: ports ?? this.ports,
      kind: kind ?? this.kind,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}

enum ProbeMode { ping, tcping }

enum ProbeStatus { ok, rst, timeout, unreachable, error }

@immutable
class ProbeSample {
  const ProbeSample({
    required this.seq,
    required this.timestamp,
    required this.status,
    required this.target,
    this.resolvedIp,
    this.rttMs,
    this.dnsMs,
    this.ttl,
    this.message,
  });

  final int seq;
  final DateTime timestamp;
  final ProbeStatus status;
  final String target;
  final String? resolvedIp;
  final double? rttMs;
  final double? dnsMs;
  final int? ttl;
  final String? message;
}

@immutable
class RouteEntry {
  const RouteEntry({
    required this.destination,
    required this.gateway,
    required this.interfaceName,
    required this.flags,
    required this.type,
    required this.isIpv6,
    this.isDirect = false,
    this.isNoise = false,
    this.isTunnel = false,
    this.mtu,
    this.metric,
    this.note,
  });

  final String destination;
  final String gateway;
  final String interfaceName;
  final String flags;
  final String type;
  final bool isIpv6;
  final bool isDirect;
  final bool isNoise;
  final bool isTunnel;
  final String? mtu;
  final String? metric;
  final String? note;

  String get key => '$destination|$gateway|$interfaceName';
}

@immutable
class RouteLookupResult {
  const RouteLookupResult({
    required this.query,
    this.resolvedIp,
    this.destination,
    this.gateway,
    this.interfaceName,
    this.flags,
    this.isDirect = false,
    this.error,
  });

  final String query;
  final String? resolvedIp;
  final String? destination;
  final String? gateway;
  final String? interfaceName;
  final String? flags;
  final bool isDirect;
  final String? error;
}

@immutable
class ListeningPort {
  const ListeningPort({
    required this.protocol,
    required this.localAddress,
    required this.port,
    required this.state,
    required this.pid,
    required this.processName,
  });

  final String protocol;
  final String localAddress;
  final int port;
  final String state;
  final String pid;
  final String processName;

  bool get isExposed =>
      localAddress == '0.0.0.0' ||
      localAddress == '::' ||
      localAddress == '*' ||
      localAddress == '[::]';
}

@immutable
class CheckupItem {
  const CheckupItem({
    required this.title,
    required this.detail,
    required this.status,
    this.durationMs,
  });

  final String title;
  final String detail;
  final StepStatus status;
  final int? durationMs;
}

@immutable
class WolDevice {
  const WolDevice({
    required this.id,
    required this.name,
    required this.mac,
    this.broadcast = '255.255.255.255',
    this.port = 9,
  });

  final String id;
  final String name;
  final String mac;
  final String broadcast;
  final int port;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'mac': mac,
        'broadcast': broadcast,
        'port': port,
      };

  factory WolDevice.fromJson(Map<String, dynamic> m) => WolDevice(
        id: m['id']?.toString() ?? '',
        name: m['name']?.toString() ?? '',
        mac: m['mac']?.toString() ?? '',
        broadcast: m['broadcast']?.toString() ?? '255.255.255.255',
        port: (m['port'] is int) ? m['port'] as int : int.tryParse('${m['port']}') ?? 9,
      );
}

@immutable
class IcpRecord {
  const IcpRecord({
    required this.query,
    required this.domain,
    required this.found,
    this.unitName,
    this.natureName,
    this.mainLicence,
    this.serviceLicence,
    this.serviceName,
    this.updateTime,
    this.limitAccess,
    this.error,
    required this.queriedAt,
  });

  final String query;
  final String domain;
  final bool found;
  final String? unitName;
  final String? natureName;
  final String? mainLicence;
  final String? serviceLicence;
  final String? serviceName;
  final String? updateTime;
  final String? limitAccess;
  final String? error;
  final DateTime queriedAt;

  Map<String, dynamic> toJson() => {
        'query': query,
        'domain': domain,
        'found': found,
        'unitName': unitName,
        'natureName': natureName,
        'mainLicence': mainLicence,
        'serviceLicence': serviceLicence,
        'serviceName': serviceName,
        'updateTime': updateTime,
        'limitAccess': limitAccess,
        'error': error,
        'queriedAt': queriedAt.toIso8601String(),
      };

  factory IcpRecord.fromJson(Map<String, dynamic> m) => IcpRecord(
        query: m['query']?.toString() ?? '',
        domain: m['domain']?.toString() ?? '',
        found: m['found'] == true,
        unitName: m['unitName']?.toString(),
        natureName: m['natureName']?.toString(),
        mainLicence: m['mainLicence']?.toString(),
        serviceLicence: m['serviceLicence']?.toString(),
        serviceName: m['serviceName']?.toString(),
        updateTime: m['updateTime']?.toString(),
        limitAccess: m['limitAccess']?.toString(),
        error: m['error']?.toString(),
        queriedAt: DateTime.tryParse(m['queriedAt']?.toString() ?? '') ?? DateTime.now(),
      );
}

@immutable
class DnsAnswer {
  const DnsAnswer({
    required this.name,
    required this.type,
    required this.ttl,
    required this.data,
  });

  final String name;
  final String type;
  final int ttl;
  final String data;
}

@immutable
class DnsResolverResult {
  const DnsResolverResult({
    required this.resolverName,
    required this.endpoint,
    required this.answers,
    required this.elapsedMs,
    this.error,
    this.statusCode,
    this.routeLabel,
    this.dnssecAd,
    this.hasRrsig,
    this.responseBytes,
  });

  final String resolverName;
  final String endpoint;
  final List<DnsAnswer> answers;
  final int elapsedMs;
  final String? error;
  final int? statusCode;
  final String? routeLabel;
  final bool? dnssecAd;
  final bool? hasRrsig;
  final int? responseBytes;

  Set<String> get normalizedData =>
      answers.map((a) => a.data.trim().toLowerCase().replaceAll(RegExp(r'\.$'), '')).toSet();
}

@immutable
class SslCertInfo {
  const SslCertInfo({
    required this.host,
    required this.port,
    required this.connectedIp,
    required this.subject,
    required this.issuer,
    required this.commonName,
    required this.issuerCn,
    required this.validFrom,
    required this.validTo,
    required this.daysRemaining,
    required this.isTrusted,
    required this.sha1Hex,
    required this.protocol,
    required this.elapsedMs,
    this.pem,
  });

  final String host;
  final int port;
  final String connectedIp;
  final String subject;
  final String issuer;
  final String commonName;
  final String issuerCn;
  final DateTime validFrom;
  final DateTime validTo;
  final int daysRemaining;
  final bool isTrusted;
  final String sha1Hex;
  final String protocol;
  final int elapsedMs;
  final String? pem;
}

@immutable
class WhoisResult {
  const WhoisResult({
    required this.query,
    required this.source,
    required this.raw,
    this.registrar,
    this.createdDate,
    this.updatedDate,
    this.expiryDate,
    this.nameservers = const [],
    this.statuses = const [],
    this.error,
  });

  final String query;
  final String source;
  final String raw;
  final String? registrar;
  final String? createdDate;
  final String? updatedDate;
  final String? expiryDate;
  final List<String> nameservers;
  final List<String> statuses;
  final String? error;
}

@immutable
class HttpHop {
  const HttpHop({
    required this.url,
    required this.statusCode,
    required this.statusReason,
    required this.dnsMs,
    required this.tcpMs,
    required this.tlsMs,
    required this.ttfbMs,
    required this.downloadMs,
    required this.totalMs,
    required this.bodyBytes,
    required this.headers,
    this.resolvedIp,
    this.httpVersion,
    this.location,
  });

  final String url;
  final int statusCode;
  final String statusReason;
  final int dnsMs;
  final int tcpMs;
  final int tlsMs;
  final int ttfbMs;
  final int downloadMs;
  final int totalMs;
  final int bodyBytes;
  final Map<String, String> headers;
  final String? resolvedIp;
  final String? httpVersion;
  final String? location;
}

@immutable
class HttpDiagResult {
  const HttpDiagResult({
    required this.hops,
    this.error,
  });

  final List<HttpHop> hops;
  final String? error;

  HttpHop? get finalHop => hops.isEmpty ? null : hops.last;
}

@immutable
class IpGeoResult {
  const IpGeoResult({
    required this.query,
    required this.ip,
    this.country,
    this.region,
    this.city,
    this.isp,
    this.org,
    this.asn,
    this.timezone,
    this.source,
    this.error,
  });

  final String query;
  final String ip;
  final String? country;
  final String? region;
  final String? city;
  final String? isp;
  final String? org;
  final String? asn;
  final String? timezone;
  final String? source;
  final String? error;

  String get locationText {
    final parts = [country, region, city]
        .where((e) => e != null && e.trim().isNotEmpty)
        .cast<String>()
        .toList();
    if (parts.isEmpty) return '—';
    return parts.join(' · ');
  }
}

enum ToolboxViewMode { grid, list, card }

/// Top-level route tabs and toolbox sub-tool IDs.
enum MainTab { overview, lan, probe, routes, toolbox, settings }

class ToolIds {
  static const subnet = 'subnet';
  static const converter = 'converter';
  static const reference = 'reference';
  static const wol = 'wol';
  static const icp = 'icp';
  static const dns = 'dns';
  static const ssl = 'ssl';
  static const whois = 'whois';
  static const httpDiag = 'http_diag';
  static const ipGeo = 'ip_geo';
  static const portScan = 'port_scan';
  static const proxyTest = 'proxy_test';
  static const serviceDiscovery = 'service_discovery';
  static const bandwidthCalc = 'bandwidth_calc';
  static const speedtest = 'speedtest';
  static const bench = 'bench';
  static const socketDebug = 'socket_debug';
  static const monitor = 'monitor';
  static const codec = 'codec';
  static const wifiInfo = 'wifi_info';
  static const siteCheck = 'site_check';
  static const apiDebug = 'api_debug';
  static const capture = 'capture';
  static const regex = 'regex';
  static const pmtud = 'pmtud';
  static const configDiff = 'config_diff';
  static const vendorCli = 'vendor_cli';
  static const opsCalc = 'ops_calc';
  static const optical = 'optical';
  static const snmp = 'snmp';
  static const syslog = 'syslog';
  static const ipMatrix = 'ip_matrix';
  static const twamp = 'twamp';
  static const terminal = 'terminal';
  static const fileServer = 'file_server';
  static const assets = 'assets';
  static const snapshots = 'snapshots';
  static const configLint = 'config_lint';
}
