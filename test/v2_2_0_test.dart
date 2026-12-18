import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:netpulse/core/models/network_models.dart';
import 'package:netpulse/core/models/ops_models.dart';
import 'package:netpulse/core/services/ip_matrix_service.dart';
import 'package:netpulse/core/services/snmp_service.dart';
import 'package:netpulse/core/services/ssl_service.dart';
import 'package:netpulse/core/services/syslog_service.dart';
import 'package:netpulse/core/services/twamp_service.dart';
import 'package:netpulse/core/state/app_controller.dart';
import 'package:netpulse/core/theme/app_theme.dart';
import 'package:netpulse/features/toolbox/tools/ip_matrix_page.dart';
import 'package:netpulse/features/toolbox/tools/snmp_page.dart';
import 'package:netpulse/features/toolbox/tools/ssl_page.dart';
import 'package:netpulse/features/toolbox/tools/syslog_page.dart';
import 'package:netpulse/features/toolbox/tools/twamp_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal loopback UDP SNMP mock agent for testing GET/GETNEXT/GETBULK/WALK/pollDevice.
class _MockSnmpAgent {
  _MockSnmpAgent(this.socket, this.community, this.mib) {
    socket.listen(_onEvent);
  }

  final RawDatagramSocket socket;
  final String community;
  final Map<String, SnmpVarBind> mib;
  bool forceLoop = false;

  int get port => socket.port;

  static Future<_MockSnmpAgent> start(String community, Map<String, SnmpVarBind> mib) async {
    final sock = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _MockSnmpAgent(sock, community, mib);
  }

  List<String> get _sortedKeys => mib.keys.toList()..sort(SnmpCodec.compareOid);

  SnmpVarBind _nextAfter(String oid) {
    for (final k in _sortedKeys) {
      if (SnmpCodec.compareOid(k, oid) > 0) return mib[k]!;
    }
    return SnmpVarBind(oid: oid, type: SnmpValueType.endOfMibView, displayValue: 'endOfMibView');
  }

  void _onEvent(RawSocketEvent ev) {
    if (ev != RawSocketEvent.read) return;
    while (true) {
      final dg = socket.receive();
      if (dg == null) break;
      final req = SnmpCodec.decodeMessage(dg.data);
      if (req.community != community) continue;
      final ver = req.version == 0 ? SnmpVersion.v1 : SnmpVersion.v2c;
      final out = <SnmpVarBind>[];
      var errStatus = 0;

      if (req.pduTag == SnmpCodec.pduGetRequest) {
        for (final vb in req.varBinds) {
          final hit = mib[vb.oid];
          if (hit != null) {
            out.add(hit);
          } else if (ver == SnmpVersion.v1) {
            errStatus = 2; // noSuchName
            break;
          } else {
            out.add(SnmpVarBind(oid: vb.oid, type: SnmpValueType.noSuchInstance, displayValue: 'noSuchInstance'));
          }
        }
      } else if (req.pduTag == SnmpCodec.pduGetNextRequest) {
        final cur = req.varBinds.first.oid;
        if (forceLoop) {
          out.add(SnmpVarBind(oid: cur, type: SnmpValueType.integer, intValue: 1, displayValue: '1'));
        } else {
          final nxt = _nextAfter(cur);
          if (nxt.type == SnmpValueType.endOfMibView && ver == SnmpVersion.v1) {
            errStatus = 2;
          } else {
            out.add(nxt);
          }
        }
      } else if (req.pduTag == SnmpCodec.pduGetBulkRequest) {
        final maxRep = req.errorIndex.clamp(1, 50);
        var cur = req.varBinds.first.oid;
        for (var i = 0; i < maxRep; i++) {
          if (forceLoop) {
            out.add(SnmpVarBind(oid: cur, type: SnmpValueType.integer, intValue: 1, displayValue: '1'));
            break;
          }
          final nxt = _nextAfter(cur);
          out.add(nxt);
          if (nxt.type == SnmpValueType.endOfMibView) break;
          cur = nxt.oid;
        }
      }

      final resp = SnmpCodec.encodeResponse(
        version: ver,
        community: community,
        requestId: req.requestId,
        varBinds: errStatus == 0 ? out : req.varBinds,
        errorStatus: errStatus,
      );
      socket.send(resp, dg.address, dg.port);
    }
  }

  void close() => socket.close();
}

void main() {
  group('SnmpCodec ASN.1/BER & SnmpService', () {
    test('encodes/decodes OIDs, integers, Counter64 > 2^63, MAC octet strings, and TimeTicks', () {
      const oid = '1.3.6.1.4.1.25506.2.6.1.1.1.1.6';
      final enc = SnmpCodec.encodeOid(oid);
      final tlv = SnmpCodec.readTlv(enc, 0);
      expect(SnmpCodec.decodeOid(tlv.value), oid);

      expect(SnmpCodec.decodeSignedInt(SnmpCodec.readTlv(SnmpCodec.encodeInteger(-129), 0).value), -129);
      expect(SnmpCodec.decodeSignedInt(SnmpCodec.readTlv(SnmpCodec.encodeInteger(128), 0).value), 128);
      expect(SnmpCodec.formatTimeTicks(9006100), '1d 1h 1m 1s');
      expect(SnmpCodec.formatOctetString(Uint8List.fromList([0x00, 0x1A, 0x2B, 0x03, 0x04, 0xFF])), '00:1A:2B:03:04:FF');

      final huge = (BigInt.one << 63) + BigInt.from(42);
      final resp = SnmpCodec.encodeResponse(
        version: SnmpVersion.v2c,
        community: 'ro_test',
        requestId: 77,
        varBinds: [
          SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.6.1', type: SnmpValueType.counter64, bigIntValue: huge, displayValue: huge.toString()),
        ],
      );
      final dec = SnmpCodec.decodeMessage(resp);
      expect(dec.requestId, 77);
      expect(dec.varBinds.first.bigIntValue, huge);
    });

    test('GET, GETBULK WALK, loop guard, and pollDevice with 64-bit counter wraparound', () async {
      final nearWrap = (BigInt.one << 64) - BigInt.from(1000000);
      final mib = <String, SnmpVarBind>{
        '1.3.6.1.2.1.1.1.0': const SnmpVarBind(oid: '1.3.6.1.2.1.1.1.0', type: SnmpValueType.octetString, displayValue: 'NetPulse MockSwitch OS 1.0'),
        '1.3.6.1.2.1.1.3.0': const SnmpVarBind(oid: '1.3.6.1.2.1.1.3.0', type: SnmpValueType.timeTicks, intValue: 360000, displayValue: '1h'),
        '1.3.6.1.2.1.1.5.0': const SnmpVarBind(oid: '1.3.6.1.2.1.1.5.0', type: SnmpValueType.octetString, displayValue: 'CORE-SW-01'),
        '1.3.6.1.2.1.2.2.1.2.1': const SnmpVarBind(oid: '1.3.6.1.2.1.2.2.1.2.1', type: SnmpValueType.octetString, displayValue: 'GigabitEthernet0/1'),
        '1.3.6.1.2.1.2.2.1.4.1': const SnmpVarBind(oid: '1.3.6.1.2.1.2.2.1.4.1', type: SnmpValueType.integer, intValue: 1500, displayValue: '1500'),
        '1.3.6.1.2.1.2.2.1.7.1': const SnmpVarBind(oid: '1.3.6.1.2.1.2.2.1.7.1', type: SnmpValueType.integer, intValue: 1, displayValue: '1'),
        '1.3.6.1.2.1.2.2.1.8.1': const SnmpVarBind(oid: '1.3.6.1.2.1.2.2.1.8.1', type: SnmpValueType.integer, intValue: 1, displayValue: '1'),
        '1.3.6.1.2.1.2.2.1.14.1': const SnmpVarBind(oid: '1.3.6.1.2.1.2.2.1.14.1', type: SnmpValueType.counter32, intValue: 2, displayValue: '2'),
        '1.3.6.1.2.1.31.1.1.1.1.1': const SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.1.1', type: SnmpValueType.octetString, displayValue: 'Gi0/1'),
        '1.3.6.1.2.1.31.1.1.1.6.1': SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.6.1', type: SnmpValueType.counter64, bigIntValue: nearWrap, displayValue: nearWrap.toString()),
        '1.3.6.1.2.1.31.1.1.1.10.1': SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.10.1', type: SnmpValueType.counter64, bigIntValue: BigInt.from(500000), displayValue: '500000'),
        '1.3.6.1.2.1.31.1.1.1.15.1': const SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.15.1', type: SnmpValueType.gauge32, intValue: 1000, displayValue: '1000'),
        '1.3.6.1.2.1.31.1.1.1.18.1': const SnmpVarBind(oid: '1.3.6.1.2.1.31.1.1.1.18.1', type: SnmpValueType.octetString, displayValue: 'Uplink-Spine'),
      };
      final agent = await _MockSnmpAgent.start('ro_unit', mib);
      try {
        final got = await SnmpService.get(
          host: '127.0.0.1',
          port: agent.port,
          community: 'ro_unit',
          oids: ['1.3.6.1.2.1.1.5.0'],
        );
        expect(got.single.displayValue, 'CORE-SW-01');

        final walked = await SnmpService.walk(
          host: '127.0.0.1',
          port: agent.port,
          community: 'ro_unit',
          rootOid: '1.3.6.1.2.1.1',
        );
        expect(walked.length, 3);

        // SNMPv1 walk should also work via GetNext
        final walkedV1 = await SnmpService.walk(
          host: '127.0.0.1',
          port: agent.port,
          community: 'ro_unit',
          rootOid: '1.3.6.1.2.1.1',
          version: SnmpVersion.v1,
        );
        expect(walkedV1.length, 3);

        final p1 = await SnmpService.pollDevice(host: '127.0.0.1', port: agent.port, community: 'ro_unit');
        expect(p1.system.name, 'CORE-SW-01');
        expect(p1.used64Bit, isTrue);
        expect(p1.interfaces.single.displayName, 'Gi0/1');
        expect(p1.interfaces.single.rxMbps, isNull);

        // Advance counters past 2^64 wrap (+2,000,000 bytes in) & +1 error
        await Future<void>.delayed(const Duration(milliseconds: 250));
        mib['1.3.6.1.2.1.31.1.1.1.6.1'] = SnmpVarBind(
          oid: '1.3.6.1.2.1.31.1.1.1.6.1',
          type: SnmpValueType.counter64,
          bigIntValue: BigInt.from(1000000),
          displayValue: '1000000',
        );
        mib['1.3.6.1.2.1.2.2.1.14.1'] = const SnmpVarBind(
          oid: '1.3.6.1.2.1.2.2.1.14.1',
          type: SnmpValueType.counter32,
          intValue: 3,
          displayValue: '3',
        );
        final p2 = await SnmpService.pollDevice(host: '127.0.0.1', port: agent.port, community: 'ro_unit', previous: p1);
        expect(p2.interfaces.single.rxMbps, isNotNull);
        expect(p2.interfaces.single.rxMbps!, greaterThan(10));
        expect(p2.interfaces.single.deltaErrors, 1);

        // OID loop guard terminates immediately with 0 rows
        agent.forceLoop = true;
        final looped = await SnmpService.walk(host: '127.0.0.1', port: agent.port, community: 'ro_unit', rootOid: '1.3.6.1.2.1.1');
        expect(looped, isEmpty);
      } finally {
        agent.close();
      }
    });
  });

  group('SyslogParser & SyslogServer', () {
    test('parses RFC 5424, RFC 3164, Cisco sequence, and raw messages', () {
      final e5424 = SyslogParser.parse(
        raw: '<165>1 2026-12-18T12:00:00Z core-r1 bgpd 1234 ID47 [meta asn="65001"] peer up',
        sourceIp: '10.0.0.1',
        sourcePort: 50000,
        transport: 'TCP',
      );
      expect(e5424.format, 'RFC5424');
      expect(e5424.facility, 20); // local4
      expect(e5424.severity, 5); // notice
      expect(e5424.hostname, 'core-r1');
      expect(e5424.appName, 'bgpd');
      expect(e5424.structuredData, '[meta asn="65001"]');
      expect(e5424.message, 'peer up');

      final e3164 = SyslogParser.parse(
        raw: '<131>Dec 18 12:01:02 sw01 sshd[44]: Failed password',
        sourceIp: '10.0.0.2',
        sourcePort: 514,
        transport: 'UDP',
      );
      expect(e3164.format, 'RFC3164');
      expect(e3164.severity, 3);
      expect(e3164.hostname, 'sw01');
      expect(e3164.appName, 'sshd');
      expect(e3164.procId, '44');
      expect(e3164.message, 'Failed password');

      final cisco = SyslogParser.parse(
        raw: '<189>42: *Dec 18 12:02:00.123: %LINK-3-UPDOWN: Interface Gi0/1, changed state to down',
        sourceIp: '10.0.0.3',
        sourcePort: 514,
        transport: 'UDP',
      );
      expect(cisco.format, 'RFC3164');
      expect(cisco.appName, '%LINK-3-UPDOWN');
      expect(cisco.message, contains('Gi0/1'));

      final raw = SyslogParser.parse(raw: '<12>plain vendor text', sourceIp: '10.0.0.4', sourcePort: 514, transport: 'UDP');
      expect(raw.format, 'RAW');
      expect(raw.severity, 4);
      expect(raw.message, 'plain vendor text');
    });

    test('receives UDP, TCP newline-framed, and TCP RFC 6587 octet-counted messages', () async {
      final srv = await SyslogServer.start(port: 0, loopbackOnly: true, ipv6: false);
      final received = <SyslogEntry>[];
      final sub = srv.onEntry.listen(received.add);
      try {
        // UDP
        final udp = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
        udp.send(utf8.encode('<134>Dec 18 10:00:00 host1 app: hello udp'), InternetAddress.loopbackIPv4, srv.udpPort!);
        udp.close();

        // TCP (newline + RFC 6587 octet-counting)
        final tcp = await Socket.connect(InternetAddress.loopbackIPv4, srv.tcpPort!);
        tcp.write('<131>1 2026-12-18T10:00:00Z h2 a - - - tcp line\n');
        const framed = '<132>1 2026-12-18T10:00:01Z h3 b - - - octet framed';
        tcp.write('${utf8.encode(framed).length} $framed');
        await tcp.flush();
        await tcp.close();

        for (var i = 0; i < 40 && received.length < 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(received.length, 3);
        expect(received.map((e) => e.message), containsAll(['hello udp', 'tcp line', 'octet framed']));
      } finally {
        await sub.cancel();
        await srv.close();
      }
    });
  });

  group('IpMatrixService', () {
    test('parses CIDR /24, range, and CSV with headers/comments', () {
      final c24 = IpMatrixService.parseTargets('192.168.10.0/24');
      expect(c24.error, isNull);
      expect(c24.targets.length, 254);
      expect(c24.cidr24Prefix, '192.168.10');

      final rng = IpMatrixService.parseTargets('10.0.0.10-15');
      expect(rng.targets.length, 6);
      expect(rng.targets.last.ip, '10.0.0.15');

      final csv = IpMatrixService.parseTargets('# comment\nip,name,group\n10.0.0.1,CoreSW,Core\n10.0.0.2,FW,Edge\n');
      expect(csv.targets.length, 2);
      expect(csv.targets.first.label, 'CoreSW');
      expect(csv.targets.last.group, 'Edge');
    });

    test('scans concurrently with mocked probe and computes snapshot diff', () async {
      final targets = IpMatrixService.parseTargets('10.0.0.1-3').targets;
      final events = await IpMatrixService.scan(
        targets: targets,
        ports: const [22, 443],
        probeFn: (ip, ports, ping, timeout) async => switch (ip) {
          '10.0.0.1' => (pingOk: true, openPorts: [22, 443], rttMs: 2.5),
          '10.0.0.2' => (pingOk: false, openPorts: [443], rttMs: 12.0),
          _ => (pingOk: false, openPorts: <int>[], rttMs: null),
        },
      ).toList();
      final current = events.last.entries;
      expect(current.where((e) => e.isOnline).length, 2);

      const baseline = [
        IpMatrixEntry(ip: '10.0.0.1', status: 'online', openPorts: [22]),
        IpMatrixEntry(ip: '10.0.0.3', status: 'online', openPorts: [22]),
      ];
      final diff = IpMatrixService.diffSnapshots(baseline, current);
      expect(diff.added, 1); // 10.0.0.2
      expect(diff.removed, 1); // 10.0.0.3
      expect(diff.portsChanged, 1); // 10.0.0.1 +443
      expect(IpMatrixService.exportDiffCsv(diff.rows), contains('PORTS_CHANGED'));
    });
  });

  group('SslService batch inspection', () {
    test('parses batch targets with ports, @connectIp, and labels', () {
      final targets = SslService.parseBatchTargets('''
# comment
example.com
https://api.example.com:8443/v1,API
origin.example.com:443@203.0.113.10,Origin
example.com
''');
      expect(targets.length, 3);
      expect(targets[0].displayTarget, 'example.com');
      expect(targets[1].port, 8443);
      expect(targets[1].label, 'API');
      expect(targets[2].connectIp, '203.0.113.10');
    });

    test('classifies ok/warn/crit/error and exports Markdown report', () async {
      final now = DateTime.now();
      SslCertInfo makeCert(String h, int days, {bool trusted = true}) => SslCertInfo(
            host: h,
            port: 443,
            connectedIp: '203.0.113.1',
            subject: 'CN=$h',
            issuer: 'CN=TestCA',
            commonName: h,
            issuerCn: 'TestCA',
            validFrom: now.subtract(const Duration(days: 30)),
            validTo: now.add(Duration(days: days)),
            daysRemaining: days,
            isTrusted: trusted,
            sha1Hex: 'AA:BB',
            protocol: 'TLS',
            elapsedMs: 15,
          );

      final targets = SslService.parseBatchTargets('ok.test\nwarn.test\ncrit.test\nbad.test');
      final events = await SslService.inspectBatch(
        targets: targets,
        inspectFn: ({required rawHost, portOverride, connectIpOverride, timeout = const Duration(seconds: 6)}) async {
          return switch (rawHost) {
            'ok.test' => makeCert(rawHost, 60),
            'warn.test' => makeCert(rawHost, 15),
            'crit.test' => makeCert(rawHost, 3),
            _ => throw const SocketException('refused'),
          };
        },
      ).toList();
      final items = events.last.items;
      expect(items.map((e) => e.status).toList(), ['ok', 'warn', 'crit', 'error']);
      expect(SslService.exportBatchMarkdown(items), contains('# NetPulse SSL 证书批量巡检报告'));
      expect(SslService.exportBatchCsv(items), contains('ok.test'));
    });
  });

  group('TwampService loopback', () {
    test('measures RTT and zero loss against local TwampReflector', () async {
      final ref = await TwampReflector.start(port: 0, ipv6: false);
      try {
        final events = await TwampService.runProbe(
          rawHost: '127.0.0.1',
          port: ref.port,
          count: 3,
          interval: const Duration(milliseconds: 20),
          timeout: const Duration(seconds: 1),
        ).toList();
        final last = events.last;
        expect(last.done, isTrue);
        expect(last.error, isNull);
        expect(last.summary.sent, 3);
        expect(last.summary.received, 3);
        expect(last.summary.lossPercent, 0);
        expect(last.summary.avgRttMs, isNotNull);
        expect(ref.reflectedCount, 3);
      } finally {
        ref.close();
      }
    });
  });

  group('v2.2.0 widget tabs (390x844)', () {
    Future<void> pumpMobile(WidgetTester tester, Widget child) async {
      SharedPreferences.setMockInitialValues({'np_offline': true});
      final ctrl = AppController();
      await ctrl.load();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        AppScope(
          controller: ctrl,
          child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: child)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }

    testWidgets('switches tabs on SNMP, Syslog, IP Matrix, TWAMP, and SSL without overflow', (tester) async {
      Future<void> tapText(String label) async {
        final f = find.text(label);
        await tester.ensureVisible(f);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.tap(f);
        await tester.pump(const Duration(milliseconds: 30));
      }

      await pumpMobile(tester, const SnmpPage());
      await tapText('自定义 OID (GET/WALK)');
      expect(find.text('GET'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpMobile(tester, const SyslogPage());
      expect(find.text('开始监听'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpMobile(tester, const IpMatrixPage());
      await tapText('快照对比 (0)');
      expect(find.text('保存当前为快照'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpMobile(tester, const TwampPage());
      await tapText('反射端 (Reflector)');
      expect(find.text('启动反射端'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await pumpMobile(tester, const SslPage());
      await tapText('批量巡检');
      expect(find.text('开始批量巡检'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
