import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/models/batch3_models.dart';
import '../../../core/models/neteng_models.dart';
import '../../../core/services/bench_service.dart';
import '../../../core/services/local_network_service.dart';
import '../../../core/services/speedtest_service.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';

class SpeedtestPage extends StatefulWidget {
  const SpeedtestPage({super.key});

  @override
  State<SpeedtestPage> createState() => _SpeedtestPageState();
}

class _SpeedtestPageState extends State<SpeedtestPage> {
  String _tab = 'bench'; // bench | iperf3 | public | history
  List<String> _localIps = const [];

  // ==================== Dual-end NetPulse v2 ====================
  String _benchRole = 'client'; // client | server
  String _benchMode = 'normal'; // normal | stepped
  final _benchHostCtrl = TextEditingController();
  final _benchPortCtrl = TextEditingController(text: '5209');
  final _benchTokenCtrl = TextEditingController();
  bool _benchIpv6 = true;
  BenchProto _benchProto = BenchProto.tcp;
  BenchDirection _benchDir = BenchDirection.up;
  int _benchStreams = 4;
  int _benchDuration = 10; // 0 = continuous
  int _benchBlockBytes = 131072;
  final _benchUdpMbpsCtrl = TextEditingController(text: '100');
  final _benchUdpPktCtrl = TextEditingController(text: '1400');
  int _benchDscp = 0;

  // Stepped scan (NDR)
  final _stepStartCtrl = TextEditingController(text: '50');
  final _stepMaxCtrl = TextEditingController(text: '1000');
  final _stepIncCtrl = TextEditingController(text: '100');
  int _stepSec = 3;
  final _stepMaxLossCtrl = TextEditingController(text: '0.5');
  bool _stepBinary = true;
  bool _stepRunning = false;
  List<BenchStepResult> _stepResults = const [];
  double? _stepNdrMbps;
  double? _stepCurrentTarget;
  String? _stepError;
  bool _stepDone = false;
  StreamSubscription<({List<BenchStepResult> steps, double? ndrMbps, double? currentTarget, bool done, String? error})>?
      _stepSub;

  BenchServer? _benchServer;
  bool _benchRunning = false;
  BenchCancelToken? _benchCancel;
  BenchSnapshot _benchSnap = const BenchSnapshot(phase: 'idle');
  StreamSubscription<BenchSnapshot>? _benchSub;
  BenchConfig? _lastBenchCfg;

  // ==================== iperf3 ====================
  String _iperfRole = 'client'; // client | server
  final _iperfPathCtrl = TextEditingController(text: 'iperf3');
  Iperf3Info? _iperfInfo;
  bool _iperfChecking = false;

  final _iperfHostCtrl = TextEditingController();
  final _iperfPortCtrl = TextEditingController(text: '5201');
  BenchProto _iperfProto = BenchProto.tcp;
  BenchDirection _iperfDir = BenchDirection.up;
  int _iperfStreams = 4;
  int _iperfDuration = 10;
  int _iperfOmit = 1;
  final _iperfBwCtrl = TextEditingController(text: '100M');
  final _iperfLenCtrl = TextEditingController();
  final _iperfWinCtrl = TextEditingController();
  int _iperfDscp = 0;
  bool _iperfIpv6 = false;
  bool _iperfShowLogs = false;

  bool _iperfRunning = false;
  BenchCancelToken? _iperfCancel;
  BenchSnapshot _iperfSnap = const BenchSnapshot(phase: 'idle');
  List<String> _iperfLogs = const [];
  StreamSubscription<({BenchSnapshot snapshot, List<String> rawLogs})>? _iperfSub;
  Iperf3Config? _lastIperfCfg;

  Process? _iperfServerProc;
  bool _iperfOneOff = false;
  final List<String> _iperfServerLogs = [];
  StreamSubscription<String>? _iperfSrvOutSub;
  StreamSubscription<String>? _iperfSrvErrSub;

  // ==================== Public speedtest ====================
  final _downUrlCtrl = TextEditingController(text: SpeedtestService.defaultDownUrl);
  final _upUrlCtrl = TextEditingController(text: SpeedtestService.defaultUpUrl);
  bool _showCustomUrls = false;
  int _publicStreams = 3;
  bool _publicRunning = false;
  bool _publicCancelled = false;
  SpeedtestProgress _publicProgress = const SpeedtestProgress(phase: 'idle', progress: 0);
  StreamSubscription<SpeedtestProgress>? _publicSub;

  // ==================== History ====================
  List<BenchHistoryItem> _history = const [];
  final List<String> _compareIds = [];
  bool _pendingConsumed = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_pendingConsumed) return;
    _pendingConsumed = true;
    final p = AppScope.of(context).consumePending();
    if (p?.benchHost != null && p!.benchHost!.isNotEmpty) {
      if (p.benchEngine == 'iperf3') {
        _tab = 'iperf3';
        _iperfRole = 'client';
        _iperfHostCtrl.text = p.benchHost!;
        if (p.benchPort != null) _iperfPortCtrl.text = '${p.benchPort}';
      } else {
        _tab = 'bench';
        _benchRole = 'client';
        _benchHostCtrl.text = p.benchHost!;
        if (p.benchPort != null) _benchPortCtrl.text = '${p.benchPort}';
        if (p.benchToken != null) _benchTokenCtrl.text = p.benchToken!;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _loadLocalIps();
    _loadHistory();
  }

  Future<void> _loadLocalIps() async {
    try {
      final ifaces = await LocalNetworkService.listInterfaces();
      final ips = ifaces
          .where((i) => i.isActive && !i.isLoopback && !i.isTunnel)
          .expand((i) => i.ipv4)
          .toList();
      if (mounted) setState(() => _localIps = ips);
    } catch (_) {}
  }

  Future<void> _loadHistory() async {
    try {
      final items = await BenchService.loadHistory();
      if (mounted) setState(() => _history = items);
    } catch (_) {}
  }

  Future<void> _appendHistory(BenchHistoryItem item) async {
    final next = [item, ..._history].take(20).toList();
    if (mounted) setState(() => _history = next);
    try {
      await BenchService.saveHistory(next);
    } catch (_) {}
  }

  @override
  void dispose() {
    _benchCancel?.cancel();
    _benchSub?.cancel();
    _stepSub?.cancel();
    _benchServer?.close();

    _iperfCancel?.cancel();
    _iperfSub?.cancel();
    _iperfSrvOutSub?.cancel();
    _iperfSrvErrSub?.cancel();
    _iperfServerProc?.kill();

    _publicCancelled = true;
    _publicSub?.cancel();

    for (final c in [
      _benchHostCtrl,
      _benchPortCtrl,
      _benchTokenCtrl,
      _benchUdpMbpsCtrl,
      _benchUdpPktCtrl,
      _stepStartCtrl,
      _stepMaxCtrl,
      _stepIncCtrl,
      _stepMaxLossCtrl,
      _iperfPathCtrl,
      _iperfHostCtrl,
      _iperfPortCtrl,
      _iperfBwCtrl,
      _iperfLenCtrl,
      _iperfWinCtrl,
      _downUrlCtrl,
      _upUrlCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  // ==================== Dual-end actions ====================

  BenchConfig _buildBenchConfig() {
    return BenchConfig(
      host: _benchHostCtrl.text.trim(),
      port: (int.tryParse(_benchPortCtrl.text.trim()) ?? 5209).clamp(1, 65535),
      token: _benchTokenCtrl.text.trim(),
      proto: _benchProto,
      direction: _benchDir,
      streams: _benchStreams,
      durationSeconds: _benchDuration,
      blockBytes: _benchBlockBytes,
      targetMbps: (double.tryParse(_benchUdpMbpsCtrl.text.trim()) ?? 100.0).clamp(0.1, 10000.0),
      packetBytes: (int.tryParse(_benchUdpPktCtrl.text.trim()) ?? 1400).clamp(64, 8972),
      dscp: _benchDscp,
    );
  }

  void _startBenchClient() {
    _stopBenchClient();
    final cfg = _buildBenchConfig();
    final token = BenchCancelToken();
    _benchCancel = token;
    _lastBenchCfg = cfg;

    if (_benchMode == 'stepped') {
      final start = (double.tryParse(_stepStartCtrl.text.trim()) ?? 50.0).clamp(0.5, 10000.0);
      final maxR = (double.tryParse(_stepMaxCtrl.text.trim()) ?? 1000.0).clamp(start, 10000.0);
      final inc = (double.tryParse(_stepIncCtrl.text.trim()) ?? 100.0).clamp(0.5, 5000.0);
      final maxLoss = (double.tryParse(_stepMaxLossCtrl.text.trim()) ?? 0.5).clamp(0.0, 100.0);
      setState(() {
        _stepRunning = true;
        _stepResults = const [];
        _stepNdrMbps = null;
        _stepCurrentTarget = start;
        _stepError = null;
        _stepDone = false;
      });
      _stepSub = BenchService.runSteppedScan(
        baseConfig: cfg,
        startMbps: start,
        maxMbps: maxR,
        stepMbps: inc,
        stepSeconds: _stepSec,
        maxLossPct: maxLoss,
        binarySearch: _stepBinary,
        cancelToken: token,
      ).listen((ev) {
        if (!mounted) return;
        setState(() {
          _stepResults = ev.steps;
          _stepNdrMbps = ev.ndrMbps;
          _stepCurrentTarget = ev.currentTarget;
          _stepError = ev.error;
          _stepDone = ev.done;
          if (ev.done) _stepRunning = false;
        });
      }, onError: (Object e) {
        if (!mounted) return;
        setState(() {
          _stepError = '$e';
          _stepRunning = false;
          _stepDone = true;
        });
      });
      return;
    }

    setState(() {
      _benchRunning = true;
      _benchSnap = const BenchSnapshot(phase: 'connecting', progress: 0.02, message: '正在连接对端服务端...');
    });
    _benchSub = BenchService.runNetPulseClient(cfg, cancelToken: token).listen((ev) {
      if (!mounted) return;
      final finished = ev.done;
      setState(() {
        _benchSnap = ev;
        if (finished) _benchRunning = false;
      });
      if (finished && ev.summary != null && ev.error == null && !token.isCancelled) {
        final s = ev.summary!;
        _appendHistory(BenchHistoryItem(
          id: '${DateTime.now().microsecondsSinceEpoch}',
          engine: 'netpulse-v2',
          target: '${cfg.host}:${cfg.port}',
          proto: cfg.proto.label,
          direction: cfg.direction.label,
          streams: cfg.proto == BenchProto.udp ? 1 : cfg.streams,
          avgUpMbps: s.avgUpMbps,
          avgDownMbps: s.avgDownMbps,
          p95Mbps: s.p95Mbps,
          totalBytes: s.totalBytes,
          durationSec: s.elapsedSeconds,
          timestampIso: DateTime.now().toIso8601String(),
          lossPercent: cfg.proto == BenchProto.udp ? s.lossPercent : null,
          jitterMs: cfg.proto == BenchProto.udp ? s.jitterMs : null,
        ));
      }
    }, onError: (Object e) {
      if (!mounted) return;
      setState(() {
        _benchSnap = BenchSnapshot(phase: 'error', error: '$e', done: true);
        _benchRunning = false;
      });
    });
  }

  void _stopBenchClient() {
    _benchCancel?.cancel();
    _benchCancel = null;
    _benchSub?.cancel();
    _benchSub = null;
    _stepSub?.cancel();
    _stepSub = null;
    if (_benchRunning || _stepRunning) {
      setState(() {
        _benchRunning = false;
        _stepRunning = false;
      });
    }
  }

  Future<void> _toggleBenchServer() async {
    if (_benchServer != null) {
      await _benchServer!.close();
      if (mounted) setState(() => _benchServer = null);
      return;
    }
    final port = (int.tryParse(_benchPortCtrl.text.trim()) ?? 5209).clamp(1, 65535);
    final tok = _benchTokenCtrl.text.trim();
    try {
      final s = await BenchServer.start(port: port, token: tok, ipv6: _benchIpv6);
      s.onChanged = () {
        if (mounted) setState(() {});
      };
      if (mounted) {
        setState(() => _benchServer = s);
      } else {
        await s.close();
      }
    } catch (e) {
      if (mounted) showNotice(context, '启动打流服务端失败：$e');
    }
  }

  // ==================== iperf3 actions ====================

  Future<void> _refreshIperf3() async {
    if (_iperfChecking) return;
    setState(() => _iperfChecking = true);
    try {
      final info = await BenchService.detectIperf3(customPath: _iperfPathCtrl.text.trim());
      if (mounted) {
        setState(() {
          _iperfInfo = info;
          _iperfChecking = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _iperfInfo = Iperf3Info(
            available: false,
            executable: _iperfPathCtrl.text.trim(),
            error: '$e',
          );
          _iperfChecking = false;
        });
      }
    }
  }

  Iperf3Config _buildIperfConfig() {
    final exe = _iperfPathCtrl.text.trim();
    final len = int.tryParse(_iperfLenCtrl.text.trim());
    final win = _iperfWinCtrl.text.trim();
    return Iperf3Config(
      host: _iperfHostCtrl.text.trim(),
      executable: exe.isEmpty ? 'iperf3' : exe,
      port: (int.tryParse(_iperfPortCtrl.text.trim()) ?? 5201).clamp(1, 65535),
      proto: _iperfProto,
      direction: _iperfDir,
      streams: _iperfStreams,
      durationSeconds: _iperfDuration,
      omitSeconds: _iperfOmit,
      targetBandwidth: _iperfBwCtrl.text.trim().isEmpty ? '100M' : _iperfBwCtrl.text.trim(),
      lengthBytes: (len != null && len > 0) ? len : null,
      windowSize: win.isEmpty ? null : win,
      dscp: _iperfDscp,
      ipv6: _iperfIpv6,
    );
  }

  void _startIperfClient() {
    _stopIperfClient();
    final cfg = _buildIperfConfig();
    final token = BenchCancelToken();
    _iperfCancel = token;
    _lastIperfCfg = cfg;
    setState(() {
      _iperfRunning = true;
      _iperfLogs = const [];
      _iperfSnap = const BenchSnapshot(phase: 'connecting', progress: 0.02, message: '正在启动 iperf3...');
    });
    _iperfSub = BenchService.runIperf3Client(cfg, cancelToken: token).listen((ev) {
      if (!mounted) return;
      final finished = ev.snapshot.done;
      setState(() {
        _iperfSnap = ev.snapshot;
        _iperfLogs = ev.rawLogs;
        if (finished) _iperfRunning = false;
      });
      if (finished && ev.snapshot.summary != null && ev.snapshot.error == null && !token.isCancelled) {
        final s = ev.snapshot.summary!;
        _appendHistory(BenchHistoryItem(
          id: '${DateTime.now().microsecondsSinceEpoch}',
          engine: 'iperf3',
          target: '${cfg.host}:${cfg.port}',
          proto: cfg.proto.label,
          direction: cfg.direction.label,
          streams: cfg.streams,
          avgUpMbps: s.avgUpMbps,
          avgDownMbps: s.avgDownMbps,
          p95Mbps: s.p95Mbps,
          totalBytes: s.totalBytes,
          durationSec: s.elapsedSeconds,
          timestampIso: DateTime.now().toIso8601String(),
          lossPercent: cfg.proto == BenchProto.udp ? s.lossPercent : null,
          jitterMs: cfg.proto == BenchProto.udp ? s.jitterMs : null,
          retransmits: s.retransmits,
        ));
      }
    }, onError: (Object e) {
      if (!mounted) return;
      setState(() {
        _iperfSnap = BenchSnapshot(phase: 'error', error: '$e', done: true);
        _iperfRunning = false;
      });
    });
  }

  void _stopIperfClient() {
    _iperfCancel?.cancel();
    _iperfCancel = null;
    _iperfSub?.cancel();
    _iperfSub = null;
    if (_iperfRunning) {
      setState(() => _iperfRunning = false);
    }
  }

  Future<void> _toggleIperfServer() async {
    if (_iperfServerProc != null) {
      _iperfSrvOutSub?.cancel();
      _iperfSrvErrSub?.cancel();
      _iperfServerProc!.kill();
      if (mounted) {
        setState(() {
          _iperfServerProc = null;
          _appendServerLog('[已停止 iperf3 服务端]');
        });
      }
      return;
    }
    final port = (int.tryParse(_iperfPortCtrl.text.trim()) ?? 5201).clamp(1, 65535);
    final exe = _iperfPathCtrl.text.trim().isEmpty ? 'iperf3' : _iperfPathCtrl.text.trim();
    try {
      final proc = await BenchService.startIperf3Server(
        executable: exe,
        port: port,
        oneOff: _iperfOneOff,
      );
      if (!mounted) {
        proc.kill();
        return;
      }
      setState(() {
        _iperfServerProc = proc;
        _appendServerLog('[已启动] $exe -s -p $port${_iperfOneOff ? " -1" : ""}');
      });
      _iperfSrvOutSub = proc.stdout.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((line) {
        if (mounted) setState(() => _appendServerLog(line));
      });
      _iperfSrvErrSub = proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).transform(const LineSplitter()).listen((line) {
        if (mounted) setState(() => _appendServerLog(line));
      });
      unawaited(proc.exitCode.then((code) {
        if (!mounted || _iperfServerProc != proc) return;
        setState(() {
          _iperfServerProc = null;
          _appendServerLog('[进程已退出，exitCode=$code]');
        });
      }));
    } catch (e) {
      if (mounted) showNotice(context, '启动 iperf3 服务端失败：$e');
    }
  }

  void _appendServerLog(String line) {
    _iperfServerLogs.add(line);
    if (_iperfServerLogs.length > 400) {
      _iperfServerLogs.removeRange(0, _iperfServerLogs.length - 400);
    }
  }

  // ==================== Public actions ====================

  void _startPublic(AppController ctrl) {
    if (ctrl.offlineMode) {
      showNotice(context, '当前处于纯离线模式，请先关闭或使用「双端打流」');
      return;
    }
    _publicCancelled = false;
    setState(() {
      _publicRunning = true;
      _publicProgress = const SpeedtestProgress(phase: 'latency', progress: 0.02);
    });
    _publicSub?.cancel();
    _publicSub = SpeedtestService.runPublic(
      downUrl: _downUrlCtrl.text,
      upUrl: _upUrlCtrl.text,
      downloadStreams: _publicStreams,
      isCancelled: () => _publicCancelled,
    ).listen((ev) {
      if (!mounted) return;
      setState(() {
        _publicProgress = ev;
        if (ev.done) _publicRunning = false;
      });
    });
  }

  void _stopPublic() {
    _publicCancelled = true;
    _publicSub?.cancel();
    if (_publicRunning) setState(() => _publicRunning = false);
  }

  // ==================== History actions ====================

  void _toggleCompare(String id) {
    setState(() {
      if (_compareIds.contains(id)) {
        _compareIds.remove(id);
      } else {
        if (_compareIds.length >= 2) _compareIds.removeAt(0);
        _compareIds.add(id);
      }
    });
  }

  Future<void> _deleteHistory(String id) async {
    final next = _history.where((e) => e.id != id).toList();
    setState(() {
      _history = next;
      _compareIds.remove(id);
    });
    await BenchService.saveHistory(next);
  }

  Future<void> _clearHistory() async {
    setState(() {
      _history = const [];
      _compareIds.clear();
    });
    await BenchService.saveHistory(const []);
  }

  // ==================== Build ====================

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);

    return LayoutBuilder(
      builder: (context, c) {
        final medium = c.maxWidth >= 560;
        return ListView(
          padding: EdgeInsets.all(medium ? 24 : 14),
          children: [
            NpPageHeader(
              title: '专业打流与测速',
              subtitle: '双端受控 TCP 多流 / UDP / 双向 / 阶梯 NDR 打流、标准 iperf3 图形封装、公网 HTTP 测速与历史对比',
              onBack: ctrl.closeActiveTool,
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _tab,
                  items: [
                    ('bench', '双端打流'),
                    ('iperf3', 'iperf3'),
                    ('public', '公网测速'),
                    ('history', _history.isEmpty ? '历史对比' : '历史对比 (${_history.length})'),
                  ],
                  onChanged: (v) {
                    setState(() => _tab = v);
                    if (v == 'iperf3' && _iperfInfo == null && !_iperfChecking && PlatformInfo.isDesktop) {
                      _refreshIperf3();
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 14),
            switch (_tab) {
              'bench' => _buildBenchTab(context, t),
              'iperf3' => _buildIperfTab(context, t),
              'public' => _buildPublicTab(context, ctrl, t),
              _ => _buildHistoryTab(context, t),
            },
          ],
        );
      },
    );
  }

  // ==================== Tab 1: Dual-end Bench ====================

  Widget _buildBenchTab(BuildContext context, NetPulseTokens t) {
    final isRunningAny = _benchRunning || _stepRunning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: NpSegmented<String>(
                      value: _benchRole,
                      items: const [('client', '客户端（发起）'), ('server', '服务端（监听）')],
                      onChanged: (v) {
                        if (isRunningAny) _stopBenchClient();
                        setState(() => _benchRole = v);
                      },
                    ),
                  ),
                  Text(
                    '仅支持双端受控打流，需先在对端显式启动服务端',
                    style: TextStyle(fontSize: 12, color: t.muted),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_benchRole == 'server')
                _buildBenchServerForm(context, t)
              else
                _buildBenchClientForm(context, t),
            ],
          ),
        ),
        if (_benchRole == 'client') ...[
          const SizedBox(height: 14),
          if (_benchMode == 'stepped')
            _buildSteppedResultCard(context, t)
          else
            _buildBenchReadoutCard(
              context: context,
              t: t,
              snap: _benchSnap,
              running: _benchRunning,
              proto: _lastBenchCfg?.proto ?? _benchProto,
              direction: _lastBenchCfg?.direction ?? _benchDir,
              indeterminate: (_lastBenchCfg?.durationSeconds ?? _benchDuration) == 0,
              onCopyCsv: _benchSnap.intervals.isEmpty
                  ? null
                  : () => copyWithToast(context, BenchService.exportCsv(_benchSnap.intervals)),
              onCopyMd: _benchSnap.summary == null
                  ? null
                  : () {
                      final cfg = _lastBenchCfg ?? _buildBenchConfig();
                      copyWithToast(
                        context,
                        BenchService.exportMarkdownReport(
                          engine: 'NetPulse Protocol v2',
                          target: '${cfg.host}:${cfg.port}',
                          proto: cfg.proto.label,
                          direction: cfg.direction.label,
                          streams: cfg.proto == BenchProto.udp ? 1 : cfg.streams,
                          summary: _benchSnap.summary!,
                          intervals: _benchSnap.intervals,
                        ),
                      );
                    },
            ),
        ],
      ],
    );
  }

  Widget _buildBenchServerForm(BuildContext context, NetPulseTokens t) {
    final running = _benchServer != null;
    final portText = _benchPortCtrl.text.trim().isEmpty ? '5209' : _benchPortCtrl.text.trim();
    final tokText = _benchTokenCtrl.text.trim();
    final tokFlag = tokText.isEmpty ? '' : ' --token $tokText';
    final pyCmd = 'python3 netpulse-bench.py --port $portText$tokFlag';
    final nodeCmd = 'node netpulse-bench.mjs --port $portText$tokFlag';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 96,
              child: TextField(
                controller: _benchPortCtrl,
                enabled: !running,
                keyboardType: TextInputType.number,
                style: monoText(context, size: 13),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: '端口', hintText: '5209'),
              ),
            ),
            SizedBox(
              width: 150,
              child: TextField(
                controller: _benchTokenCtrl,
                enabled: !running,
                style: monoText(context, size: 13),
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: '配对码（可选）', hintText: '留空免校验'),
              ),
            ),
            if (!running)
              NpGhostButton(
                label: '随机',
                icon: Icons.casino_outlined,
                height: 36,
                onPressed: () {
                  _benchTokenCtrl.text = BenchService.generatePairingCode();
                  setState(() {});
                },
              ),
            NpFilterChip(
              label: 'IPv4/IPv6 双栈',
              selected: _benchIpv6,
              onTap: running ? () {} : () => setState(() => _benchIpv6 = !_benchIpv6),
            ),
            NpCtaButton(
              label: running ? '停止服务端' : '启动服务端',
              icon: running ? Icons.stop_rounded : Icons.play_arrow_rounded,
              onPressed: _toggleBenchServer,
            ),
          ],
        ),
        if (running) ...[
          const SizedBox(height: 12),
          NpBanner(
            title: '服务端已监听 TCP/UDP :${_benchServer!.port}'
                '${_benchServer!.dualStack ? "（IPv4/IPv6 双栈）" : "（IPv4）"}',
            message: _benchServer!.token.isEmpty
                ? '当前未设置配对码，建议仅在可信内网使用；在另一台 NetPulse 客户端填入下方任一地址即可连接。'
                : '已启用配对码保护（${_benchServer!.token}），未携带正确配对码的连接将被拒绝。',
            tone: NpTone.ok,
            icon: Icons.check_circle_outline_rounded,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: _localIps.isEmpty
                ? [const NpPill('未检测到非隧道局域网 IPv4')]
                : _localIps
                    .map((ip) => InkWell(
                          onTap: () => copyWithToast(context, ip),
                          borderRadius: BorderRadius.circular(8),
                          child: NpPill('$ip:${_benchServer!.port}', mono: true, tone: NpTone.accent, rounded: false),
                        ))
                    .toList(),
          ),
          const SizedBox(height: 10),
          Text(
            '活跃会话：${_benchServer!.activeSessions}  ·  活跃数据流：${_benchServer!.activeStreams}  ·  累计吞吐：${formatBytes(_benchServer!.totalBytes)}',
            style: monoText(context, size: 12, color: t.muted),
          ),
        ],
        const SizedBox(height: 14),
        Divider(color: t.border),
        const SizedBox(height: 10),
        Text(
          'Linux / 服务器无界面伴侣脚本（仓库 tools/ 目录，零第三方依赖，协议与客户端互通）',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2),
        ),
        const SizedBox(height: 8),
        _CommandCopyBox(label: 'Python 3.8+', command: pyCmd),
        const SizedBox(height: 6),
        _CommandCopyBox(label: 'Node.js 18+', command: nodeCmd),
      ],
    );
  }

  Widget _buildBenchClientForm(BuildContext context, NetPulseTokens t) {
    final running = _benchRunning || _stepRunning;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 240,
              child: TextField(
                controller: _benchHostCtrl,
                enabled: !running,
                style: monoText(context, size: 13),
                decoration: const InputDecoration(labelText: '服务端 IP / 域名', hintText: '如 192.168.1.10'),
              ),
            ),
            SizedBox(
              width: 90,
              child: TextField(
                controller: _benchPortCtrl,
                enabled: !running,
                keyboardType: TextInputType.number,
                style: monoText(context, size: 13),
                decoration: const InputDecoration(labelText: '端口', hintText: '5209'),
              ),
            ),
            SizedBox(
              width: 120,
              child: TextField(
                controller: _benchTokenCtrl,
                enabled: !running,
                style: monoText(context, size: 13),
                decoration: const InputDecoration(labelText: '配对码', hintText: '可选'),
              ),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpSegmented<String>(
                value: _benchMode,
                items: const [('normal', '普通打流'), ('stepped', '阶梯扫描 (NDR)')],
                onChanged: (v) {
                  if (running) _stopBenchClient();
                  setState(() => _benchMode = v);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_benchMode == 'normal') ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              NpDropdown<BenchProto>(
                value: _benchProto,
                height: 36,
                items: const [(BenchProto.tcp, '协议: TCP'), (BenchProto.udp, '协议: UDP')],
                onChanged: (v) => setState(() => _benchProto = v),
              ),
              NpDropdown<BenchDirection>(
                value: _benchDir,
                height: 36,
                items: const [
                  (BenchDirection.up, '上行（发）'),
                  (BenchDirection.down, '下行（收）'),
                  (BenchDirection.bidir, '双向同时'),
                ],
                onChanged: (v) => setState(() => _benchDir = v),
              ),
              if (_benchProto == BenchProto.tcp) ...[
                NpDropdown<int>(
                  value: _benchStreams,
                  height: 36,
                  items: const [
                    (1, '1 流'),
                    (2, '2 并发流'),
                    (4, '4 并发流'),
                    (8, '8 并发流'),
                    (16, '16 并发流'),
                  ],
                  onChanged: (v) => setState(() => _benchStreams = v),
                ),
                NpDropdown<int>(
                  value: _benchBlockBytes,
                  height: 36,
                  items: const [
                    (32768, '块 32 KB'),
                    (65536, '块 64 KB'),
                    (131072, '块 128 KB'),
                    (262144, '块 256 KB'),
                    (524288, '块 512 KB'),
                    (1048576, '块 1 MB'),
                  ],
                  onChanged: (v) => setState(() => _benchBlockBytes = v),
                ),
              ],
              NpDropdown<int>(
                value: _benchDuration,
                height: 36,
                items: const [
                  (5, '5 秒'),
                  (10, '10 秒'),
                  (30, '30 秒'),
                  (60, '60 秒'),
                  (300, '5 分钟'),
                  (0, '持续（手动停）'),
                ],
                onChanged: (v) => setState(() => _benchDuration = v),
              ),
              NpDropdown<int>(
                value: _benchDscp,
                height: 36,
                items: kDscpPresets.map((d) => (d.dscp, 'DSCP ${d.name}')).toList(),
                onChanged: (v) => setState(() => _benchDscp = v),
              ),
            ],
          ),
          if (_benchProto == BenchProto.udp) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: _benchUdpMbpsCtrl,
                    enabled: !running,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(labelText: '目标速率 (Mbps)'),
                  ),
                ),
                SizedBox(
                  width: 120,
                  child: TextField(
                    controller: _benchUdpPktCtrl,
                    enabled: !running,
                    keyboardType: TextInputType.number,
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(labelText: '包长 (64–8972 B)'),
                  ),
                ),
                for (final preset in const [64, 512, 1400, 1472, 8972])
                  NpFilterChip(
                    label: '$preset B',
                    selected: _benchUdpPktCtrl.text.trim() == '$preset',
                    onTap: running
                        ? () {}
                        : () => setState(() => _benchUdpPktCtrl.text = '$preset'),
                  ),
              ],
            ),
          ],
        ] else ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 105,
                child: TextField(
                  controller: _stepStartCtrl,
                  enabled: !running,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: monoText(context, size: 13),
                  decoration: const InputDecoration(labelText: '起始 Mbps'),
                ),
              ),
              SizedBox(
                width: 105,
                child: TextField(
                  controller: _stepMaxCtrl,
                  enabled: !running,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: monoText(context, size: 13),
                  decoration: const InputDecoration(labelText: '上限 Mbps'),
                ),
              ),
              if (!_stepBinary)
                SizedBox(
                  width: 100,
                  child: TextField(
                    controller: _stepIncCtrl,
                    enabled: !running,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    style: monoText(context, size: 13),
                    decoration: const InputDecoration(labelText: '步长 Mbps'),
                  ),
                ),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: _stepMaxLossCtrl,
                  enabled: !running,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  style: monoText(context, size: 13),
                  decoration: const InputDecoration(labelText: '丢包阈值 (%)'),
                ),
              ),
              NpDropdown<int>(
                value: _stepSec,
                height: 36,
                items: const [(2, '每档 2 秒'), (3, '每档 3 秒'), (5, '每档 5 秒')],
                onChanged: (v) => setState(() => _stepSec = v),
              ),
              NpDropdown<BenchDirection>(
                value: _benchDir == BenchDirection.bidir ? BenchDirection.up : _benchDir,
                height: 36,
                items: const [(BenchDirection.up, 'UDP 上行'), (BenchDirection.down, 'UDP 下行')],
                onChanged: (v) => setState(() => _benchDir = v),
              ),
              NpFilterChip(
                label: _stepBinary ? '二分查找 NDR' : '线性步进',
                selected: _stepBinary,
                onTap: running ? () {} : () => setState(() => _stepBinary = !_stepBinary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '类 RFC 2544 简化速率探测：通过 UDP 按档位试探，找出满足丢包率阈值的最大无丢包速率（NDR）。',
            style: TextStyle(fontSize: 12, color: t.muted),
          ),
        ],
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerRight,
          child: NpCtaButton(
            label: running ? '停止' : (_benchMode == 'stepped' ? '开始阶梯扫描' : '开始打流'),
            icon: running ? Icons.stop_rounded : Icons.bolt_rounded,
            onPressed: running ? _stopBenchClient : _startBenchClient,
          ),
        ),
      ],
    );
  }

  Widget _buildSteppedResultCard(BuildContext context, NetPulseTokens t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_stepError != null) ...[
          NpBanner(message: _stepError!, tone: NpTone.err),
          const SizedBox(height: 12),
        ],
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  NpPill(
                    _stepRunning
                        ? '正在探测 ${_stepCurrentTarget?.toStringAsFixed(1) ?? "—"} Mbps...'
                        : (_stepDone ? '扫描完成' : '就绪'),
                    tone: _stepDone ? NpTone.ok : NpTone.accent,
                    dot: _stepRunning,
                  ),
                  if (_stepNdrMbps != null)
                    NpPill(
                      '最佳 NDR ≈ ${_stepNdrMbps!.toStringAsFixed(1)} Mbps',
                      tone: NpTone.ok,
                      mono: true,
                    ),
                ],
              ),
              const SizedBox(height: 12),
              if (_stepResults.isEmpty)
                NpEmptyState(
                  icon: Icons.stairs_rounded,
                  message: _stepRunning ? '正在等待首档采样完成...' : '配置起止速率后点击「开始阶梯扫描」',
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 34,
                    dataRowMinHeight: 34,
                    dataRowMaxHeight: 38,
                    columnSpacing: 20,
                    columns: const [
                      DataColumn(label: Text('#')),
                      DataColumn(label: Text('目标 (Mbps)'), numeric: true),
                      DataColumn(label: Text('实测 (Mbps)'), numeric: true),
                      DataColumn(label: Text('丢包率'), numeric: true),
                      DataColumn(label: Text('抖动 (ms)'), numeric: true),
                      DataColumn(label: Text('结果')),
                    ],
                    rows: [
                      for (var i = 0; i < _stepResults.length; i++)
                        DataRow(cells: [
                          DataCell(Text('${i + 1}', style: monoText(context, size: 12))),
                          DataCell(Text(_stepResults[i].targetMbps.toStringAsFixed(1), style: monoText(context, size: 12))),
                          DataCell(Text(_stepResults[i].achievedMbps.toStringAsFixed(1), style: monoText(context, size: 12, weight: FontWeight.w600))),
                          DataCell(Text('${_stepResults[i].lossPercent.toStringAsFixed(2)}%', style: monoText(context, size: 12))),
                          DataCell(Text(_stepResults[i].jitterMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12))),
                          DataCell(NpPill(
                            _stepResults[i].passed ? '通过' : '超阈',
                            tone: _stepResults[i].passed ? NpTone.ok : NpTone.err,
                          )),
                        ]),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ==================== Tab 2: iperf3 ====================

  Widget _buildIperfTab(BuildContext context, NetPulseTokens t) {
    final previewCfg = _buildIperfConfig();
    final previewCmd = BenchService.buildIperf3CommandPreview(
      Iperf3Config(
        host: previewCfg.host.isEmpty ? '<server>' : previewCfg.host,
        executable: previewCfg.executable,
        port: previewCfg.port,
        proto: previewCfg.proto,
        direction: previewCfg.direction,
        streams: previewCfg.streams,
        durationSeconds: previewCfg.durationSeconds,
        omitSeconds: previewCfg.omitSeconds,
        targetBandwidth: previewCfg.targetBandwidth,
        lengthBytes: previewCfg.lengthBytes,
        windowSize: previewCfg.windowSize,
        dscp: previewCfg.dscp,
        ipv6: previewCfg.ipv6,
      ),
    );
    final srvRunning = _iperfServerProc != null;
    final canExec = PlatformInfo.isDesktop || PlatformInfo.isAndroid;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!PlatformInfo.isDesktop) ...[
          const NpBanner(
            title: '移动端 / Web 端提示',
            message: '当前平台通常未预装系统 iperf3 可执行文件；建议优先使用「双端打流」（内置 Protocol v2 + Linux 伴侣脚本），或复制下方生成的等价 iperf3 命令到电脑/服务器执行。',
            tone: NpTone.warn,
            icon: Icons.info_outline_rounded,
          ),
          const SizedBox(height: 12),
        ],
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_iperfChecking)
                    const NpPill('正在检测 iperf3...', tone: NpTone.accent, dot: true)
                  else if (_iperfInfo == null)
                    const NpPill('未检测', tone: NpTone.muted)
                  else if (_iperfInfo!.available)
                    NpPill('已就绪 · ${_iperfInfo!.version ?? "iperf3"}', tone: NpTone.ok, mono: true)
                  else
                    const NpPill('未找到 iperf3', tone: NpTone.err),
                  SizedBox(
                    width: 240,
                    child: TextField(
                      controller: _iperfPathCtrl,
                      enabled: !_iperfRunning && !srvRunning,
                      style: monoText(context, size: 12.5),
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        labelText: 'iperf3 可执行路径',
                        hintText: 'iperf3',
                      ),
                    ),
                  ),
                  if (canExec)
                    NpGhostButton(
                      label: '重新检测',
                      icon: Icons.refresh_rounded,
                      height: 36,
                      onPressed: _iperfChecking ? null : _refreshIperf3,
                    ),
                ],
              ),
              if (_iperfInfo != null && !_iperfInfo!.available) ...[
                const SizedBox(height: 10),
                NpBanner(
                  message: '未检测到系统 iperf3（${_iperfInfo!.error ?? "不在 PATH 中"}）。'
                      'macOS 可执行 `brew install iperf3`，Linux 可执行 `sudo apt install iperf3`，Windows 可下载 `iperf3.exe` 后填入完整路径。',
                  tone: NpTone.warn,
                ),
              ],
              const SizedBox(height: 12),
              Divider(color: t.border),
              const SizedBox(height: 12),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: NpSegmented<String>(
                  value: _iperfRole,
                  items: const [('client', '客户端 (-c)'), ('server', '服务端 (-s)')],
                  onChanged: (v) => setState(() => _iperfRole = v),
                ),
              ),
              const SizedBox(height: 12),
              if (_iperfRole == 'server') ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 100,
                      child: TextField(
                        controller: _iperfPortCtrl,
                        enabled: !srvRunning,
                        keyboardType: TextInputType.number,
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '监听端口', hintText: '5201'),
                      ),
                    ),
                    NpFilterChip(
                      label: '单次测试后退出 (-1)',
                      selected: _iperfOneOff,
                      onTap: srvRunning ? () {} : () => setState(() => _iperfOneOff = !_iperfOneOff),
                    ),
                    NpCtaButton(
                      label: srvRunning ? '停止服务端' : '启动 iperf3 -s',
                      icon: srvRunning ? Icons.stop_rounded : Icons.play_arrow_rounded,
                      onPressed: canExec ? _toggleIperfServer : null,
                    ),
                    if (_iperfServerLogs.isNotEmpty) ...[
                      NpGhostButton(
                        label: '复制日志',
                        height: 36,
                        onPressed: () => copyWithToast(context, _iperfServerLogs.join('\n')),
                      ),
                      NpGhostButton(
                        label: '清空',
                        height: 36,
                        onPressed: () => setState(() => _iperfServerLogs.clear()),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 10),
                _LogBox(
                  lines: _iperfServerLogs,
                  placeholder: '点击「启动 iperf3 -s」后，此处将实时输出服务端日志。',
                ),
              ] else ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(
                      width: 240,
                      child: TextField(
                        controller: _iperfHostCtrl,
                        enabled: !_iperfRunning,
                        onChanged: (_) => setState(() {}),
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '服务端 IP / 域名', hintText: '如 10.0.0.10'),
                      ),
                    ),
                    SizedBox(
                      width: 90,
                      child: TextField(
                        controller: _iperfPortCtrl,
                        enabled: !_iperfRunning,
                        onChanged: (_) => setState(() {}),
                        keyboardType: TextInputType.number,
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '端口', hintText: '5201'),
                      ),
                    ),
                    NpDropdown<BenchProto>(
                      value: _iperfProto,
                      height: 36,
                      items: const [(BenchProto.tcp, 'TCP'), (BenchProto.udp, 'UDP (-u)')],
                      onChanged: (v) => setState(() => _iperfProto = v),
                    ),
                    NpDropdown<BenchDirection>(
                      value: _iperfDir,
                      height: 36,
                      items: const [
                        (BenchDirection.up, '上行'),
                        (BenchDirection.down, '下行 (-R)'),
                        (BenchDirection.bidir, '双向 (--bidir)'),
                      ],
                      onChanged: (v) => setState(() => _iperfDir = v),
                    ),
                    NpDropdown<int>(
                      value: _iperfStreams,
                      height: 36,
                      items: const [(1, '-P 1'), (2, '-P 2'), (4, '-P 4'), (8, '-P 8'), (16, '-P 16')],
                      onChanged: (v) => setState(() => _iperfStreams = v),
                    ),
                    NpDropdown<int>(
                      value: _iperfDuration,
                      height: 36,
                      items: const [(5, '-t 5s'), (10, '-t 10s'), (30, '-t 30s'), (60, '-t 60s')],
                      onChanged: (v) => setState(() => _iperfDuration = v),
                    ),
                    NpDropdown<int>(
                      value: _iperfOmit,
                      height: 36,
                      items: const [(0, '不忽略预热'), (1, '-O 1s'), (2, '-O 2s'), (3, '-O 3s'), (5, '-O 5s')],
                      onChanged: (v) => setState(() => _iperfOmit = v),
                    ),
                    NpDropdown<int>(
                      value: _iperfDscp,
                      height: 36,
                      items: kDscpPresets.map((d) => (d.dscp, 'DSCP ${d.name}')).toList(),
                      onChanged: (v) => setState(() => _iperfDscp = v),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_iperfProto == BenchProto.udp)
                      SizedBox(
                        width: 120,
                        child: TextField(
                          controller: _iperfBwCtrl,
                          enabled: !_iperfRunning,
                          onChanged: (_) => setState(() {}),
                          style: monoText(context, size: 13),
                          decoration: const InputDecoration(labelText: '目标带宽 (-b)', hintText: '100M / 0'),
                        ),
                      ),
                    SizedBox(
                      width: 115,
                      child: TextField(
                        controller: _iperfLenCtrl,
                        enabled: !_iperfRunning,
                        onChanged: (_) => setState(() {}),
                        keyboardType: TextInputType.number,
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '包/块长 (-l)', hintText: '可选字节'),
                      ),
                    ),
                    SizedBox(
                      width: 115,
                      child: TextField(
                        controller: _iperfWinCtrl,
                        enabled: !_iperfRunning,
                        onChanged: (_) => setState(() {}),
                        style: monoText(context, size: 13),
                        decoration: const InputDecoration(labelText: '窗口 (-w)', hintText: '如 4M'),
                      ),
                    ),
                    NpFilterChip(
                      label: '强制 IPv6 (-6)',
                      selected: _iperfIpv6,
                      onTap: _iperfRunning ? () {} : () => setState(() => _iperfIpv6 = !_iperfIpv6),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _CommandCopyBox(label: '等价命令', command: previewCmd),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: NpCtaButton(
                    label: _iperfRunning ? '停止 iperf3' : '运行 iperf3',
                    icon: _iperfRunning ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    onPressed: canExec ? (_iperfRunning ? _stopIperfClient : _startIperfClient) : null,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_iperfRole == 'client') ...[
          const SizedBox(height: 14),
          _buildBenchReadoutCard(
            context: context,
            t: t,
            snap: _iperfSnap,
            running: _iperfRunning,
            proto: _lastIperfCfg?.proto ?? _iperfProto,
            direction: _lastIperfCfg?.direction ?? _iperfDir,
            indeterminate: false,
            showTcpRetr: true,
            onCopyCsv: _iperfSnap.intervals.isEmpty
                ? null
                : () => copyWithToast(context, BenchService.exportCsv(_iperfSnap.intervals)),
            onCopyMd: _iperfSnap.summary == null
                ? null
                : () {
                    final cfg = _lastIperfCfg ?? _buildIperfConfig();
                    copyWithToast(
                      context,
                      BenchService.exportMarkdownReport(
                        engine: 'iperf3',
                        target: '${cfg.host}:${cfg.port}',
                        proto: cfg.proto.label,
                        direction: cfg.direction.label,
                        streams: cfg.streams,
                        summary: _iperfSnap.summary!,
                        intervals: _iperfSnap.intervals,
                      ),
                    );
                  },
          ),
          if (_iperfLogs.isNotEmpty) ...[
            const SizedBox(height: 12),
            NpCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text('原始输出（${_iperfLogs.length} 行）', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: t.ink)),
                      const Spacer(),
                      NpGhostButton(
                        label: '复制',
                        height: 30,
                        onPressed: () => copyWithToast(context, _iperfLogs.join('\n')),
                      ),
                      const SizedBox(width: 6),
                      NpGhostButton(
                        label: _iperfShowLogs ? '收起' : '展开',
                        height: 30,
                        onPressed: () => setState(() => _iperfShowLogs = !_iperfShowLogs),
                      ),
                    ],
                  ),
                  if (_iperfShowLogs) ...[
                    const SizedBox(height: 8),
                    _LogBox(lines: _iperfLogs, placeholder: ''),
                  ],
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  // ==================== Shared Bench Readout Card ====================

  Widget _buildBenchReadoutCard({
    required BuildContext context,
    required NetPulseTokens t,
    required BenchSnapshot snap,
    required bool running,
    required BenchProto proto,
    required BenchDirection direction,
    required bool indeterminate,
    bool showTcpRetr = false,
    VoidCallback? onCopyCsv,
    VoidCallback? onCopyMd,
  }) {
    final latest = snap.latest;
    final sum = snap.summary;
    final isBidir = direction == BenchDirection.bidir;
    final isUp = direction == BenchDirection.up;
    final upVal = sum != null ? sum.avgUpMbps : (latest?.upMbps ?? 0.0);
    final downVal = sum != null ? sum.avgDownMbps : (latest?.downMbps ?? 0.0);
    final primaryVal = isBidir ? (upVal + downVal) : (isUp ? upVal : downVal);

    final statusLabel = switch (snap.phase) {
      'connecting' => snap.message ?? '连接中...',
      'running' => snap.message ?? '打流中...',
      'done' => '测试完成',
      'error' => '测试中断',
      _ => '就绪',
    };
    final statusTone = switch (snap.phase) {
      'done' => NpTone.ok,
      'error' => NpTone.err,
      'running' || 'connecting' => NpTone.accent,
      _ => NpTone.muted,
    };

    final upSeries = snap.intervals.map((e) => e.upMbps).toList();
    final downSeries = snap.intervals.map((e) => e.downMbps).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (snap.error != null) ...[
          NpBanner(message: snap.error!, tone: NpTone.err),
          const SizedBox(height: 12),
        ],
        NpCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpPill(statusLabel, tone: statusTone, dot: running),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (onCopyCsv != null)
                        NpGhostButton(label: '复制 CSV', height: 30, onPressed: onCopyCsv),
                      if (onCopyMd != null)
                        NpGhostButton(label: '复制 Markdown 报告', height: 30, onPressed: onCopyMd),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (isBidir)
                Wrap(
                  spacing: 24,
                  runSpacing: 10,
                  alignment: WrapAlignment.center,
                  children: [
                    _BigRate(label: sum != null ? '平均上行' : '实时上行', mbps: upVal, color: t.chart1),
                    _BigRate(label: sum != null ? '平均下行' : '实时下行', mbps: downVal, color: t.ok),
                  ],
                )
              else
                Center(
                  child: _BigRate(
                    label: sum != null
                        ? (isUp ? '平均上行' : '平均下行')
                        : (isUp ? '实时上行' : '实时下行'),
                    mbps: primaryVal,
                    color: t.ink,
                  ),
                ),
              if (running) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(
                  value: indeterminate ? null : snap.progress.clamp(0.0, 1.0),
                  minHeight: 5,
                  borderRadius: BorderRadius.circular(999),
                ),
              ],
              if (snap.intervals.length >= 2) ...[
                const SizedBox(height: 14),
                SizedBox(
                  height: 108,
                  child: CustomPaint(
                    painter: _DualBenchChartPainter(
                      upValues: (isUp || isBidir) ? upSeries : const [],
                      downValues: (!isUp || isBidir) ? downSeries : const [],
                      t: t,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  alignment: WrapAlignment.center,
                  children: [
                    if (isUp || isBidir) _LegendDot(color: t.chart1, label: '上行 (Mbps)'),
                    if (!isUp || isBidir) _LegendDot(color: t.ok, label: '下行 (Mbps)'),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              Divider(color: t.border),
              const SizedBox(height: 12),
              Wrap(
                spacing: 18,
                runSpacing: 12,
                alignment: WrapAlignment.spaceAround,
                children: [
                  _MiniMetric('最小', sum != null ? '${sum.minMbps.toStringAsFixed(1)} Mbps' : '—'),
                  _MiniMetric('最大', sum != null ? '${sum.maxMbps.toStringAsFixed(1)} Mbps' : '—'),
                  _MiniMetric('P95', sum != null ? '${sum.p95Mbps.toStringAsFixed(1)} Mbps' : '—', color: t.accent),
                  _MiniMetric(
                    '总流量',
                    sum != null
                        ? formatBytes(sum.totalBytes)
                        : (latest != null ? formatBytes(latest.upBytes + latest.downBytes) : '—'),
                  ),
                  if (proto == BenchProto.udp) ...[
                    _MiniMetric(
                      '丢包率',
                      sum != null
                          ? '${sum.lossPercent.toStringAsFixed(2)}% (${sum.udpLost})'
                          : (latest != null ? '${latest.lossPercent.toStringAsFixed(2)}%' : '—'),
                      color: (sum?.lossPercent ?? latest?.lossPercent ?? 0) > 0.5 ? t.err : t.ok,
                    ),
                    _MiniMetric(
                      '乱序',
                      sum != null ? '${sum.udpOutOfOrder}' : (latest != null ? '${latest.udpOutOfOrder}' : '—'),
                    ),
                    _MiniMetric(
                      '抖动',
                      (sum?.jitterMs ?? latest?.jitterMs) != null
                          ? '${(sum?.jitterMs ?? latest?.jitterMs)!.toStringAsFixed(2)} ms'
                          : '—',
                    ),
                  ],
                  if (showTcpRetr && proto == BenchProto.tcp) ...[
                    _MiniMetric(
                      '重传 Retr',
                      (sum?.retransmits ?? latest?.retransmits)?.toString() ?? '—',
                      color: (sum?.retransmits ?? 0) > 0 ? t.warn : null,
                    ),
                    if (latest?.cwndText != null) _MiniMetric('Cwnd', latest!.cwndText!),
                  ],
                ],
              ),
              if (snap.intervals.isNotEmpty) ...[
                const SizedBox(height: 16),
                Divider(color: t.border),
                const SizedBox(height: 10),
                Text(
                  '每秒采样明细（共 ${snap.intervals.length} 秒${snap.intervals.length > 60 ? "，仅展示最近 60 条" : ""}）',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink2),
                ),
                const SizedBox(height: 6),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 32,
                    dataRowMinHeight: 30,
                    dataRowMaxHeight: 34,
                    columnSpacing: 18,
                    columns: [
                      const DataColumn(label: Text('秒'), numeric: true),
                      if (isUp || isBidir) const DataColumn(label: Text('上行 (Mbps)'), numeric: true),
                      if (!isUp || isBidir) const DataColumn(label: Text('下行 (Mbps)'), numeric: true),
                      if (proto == BenchProto.udp) const DataColumn(label: Text('丢包 (%)'), numeric: true),
                      if (proto == BenchProto.udp) const DataColumn(label: Text('抖动 (ms)'), numeric: true),
                      if (showTcpRetr && proto == BenchProto.tcp) const DataColumn(label: Text('Retr'), numeric: true),
                      if (showTcpRetr && proto == BenchProto.tcp) const DataColumn(label: Text('Cwnd')),
                    ],
                    rows: snap.intervals
                        .skip(math.max(0, snap.intervals.length - 60))
                        .map((e) => DataRow(cells: [
                              DataCell(Text('${e.second}', style: monoText(context, size: 12))),
                              if (isUp || isBidir)
                                DataCell(Text(e.upMbps.toStringAsFixed(1), style: monoText(context, size: 12, color: t.chart1))),
                              if (!isUp || isBidir)
                                DataCell(Text(e.downMbps.toStringAsFixed(1), style: monoText(context, size: 12, color: t.ok))),
                              if (proto == BenchProto.udp)
                                DataCell(Text(e.lossPercent.toStringAsFixed(2), style: monoText(context, size: 12))),
                              if (proto == BenchProto.udp)
                                DataCell(Text(e.jitterMs?.toStringAsFixed(2) ?? '—', style: monoText(context, size: 12))),
                              if (showTcpRetr && proto == BenchProto.tcp)
                                DataCell(Text(e.retransmits?.toString() ?? '—', style: monoText(context, size: 12))),
                              if (showTcpRetr && proto == BenchProto.tcp)
                                DataCell(Text(e.cwndText ?? '—', style: monoText(context, size: 12))),
                            ]))
                        .toList(),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  // ==================== Tab 3: Public HTTP Speedtest ====================

  Widget _buildPublicTab(BuildContext context, AppController ctrl, NetPulseTokens t) {
    final p = _publicProgress;
    final phaseLabel = switch (p.phase) {
      'latency' => '正在测延迟与抖动...',
      'download' => '正在测试下载速度...',
      'upload' => '正在测试上传速度...',
      'done' => '测速完成',
      'error' => '测速中断',
      _ => '就绪',
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      NpDropdown<int>(
                        value: _publicStreams,
                        height: 36,
                        items: const [(1, '单线程'), (3, '3 并发'), (6, '6 并发')],
                        onChanged: (v) => setState(() => _publicStreams = v),
                      ),
                      NpGhostButton(
                        label: _showCustomUrls ? '收起节点设置' : '自定义测速节点',
                        height: 36,
                        onPressed: () => setState(() => _showCustomUrls = !_showCustomUrls),
                      ),
                    ],
                  ),
                  NpCtaButton(
                    label: _publicRunning ? '停止测速' : '开始测速',
                    icon: _publicRunning ? Icons.stop_rounded : Icons.play_arrow_rounded,
                    onPressed: _publicRunning ? _stopPublic : () => _startPublic(ctrl),
                  ),
                ],
              ),
              if (_showCustomUrls) ...[
                const SizedBox(height: 12),
                Text('下载 URL（默认 Cloudflare，可换为自建 LibreSpeed garbage.php）', style: TextStyle(fontSize: 12, color: t.muted)),
                const SizedBox(height: 6),
                TextField(controller: _downUrlCtrl, style: monoText(context, size: 12)),
                const SizedBox(height: 10),
                Text('上传 POST URL（留空跳过上传测试）', style: TextStyle(fontSize: 12, color: t.muted)),
                const SizedBox(height: 6),
                TextField(controller: _upUrlCtrl, style: monoText(context, size: 12)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (p.error != null) ...[
          NpBanner(message: p.error!, tone: NpTone.err),
          const SizedBox(height: 12),
        ],
        NpCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  NpPill(
                    phaseLabel,
                    tone: p.phase == 'done'
                        ? NpTone.ok
                        : (p.phase == 'error' ? NpTone.err : NpTone.accent),
                    dot: _publicRunning,
                  ),
                  if (p.totalBytes > 0)
                    Text('已传输 ${formatBytes(p.totalBytes)}', style: monoText(context, size: 12, color: t.muted)),
                ],
              ),
              const SizedBox(height: 14),
              Center(child: _BigRate(label: '当前速率', mbps: p.currentMbps ?? 0, color: t.ink)),
              if (_publicRunning) ...[
                const SizedBox(height: 14),
                LinearProgressIndicator(value: p.progress.clamp(0.0, 1.0), minHeight: 5, borderRadius: BorderRadius.circular(999)),
              ],
              if (p.samplesMbps.length >= 2) ...[
                const SizedBox(height: 14),
                SizedBox(
                  height: 96,
                  child: CustomPaint(
                    painter: _DualBenchChartPainter(upValues: const [], downValues: p.samplesMbps, t: t),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Divider(color: t.border),
              const SizedBox(height: 12),
              Wrap(
                spacing: 16,
                runSpacing: 10,
                alignment: WrapAlignment.spaceAround,
                children: [
                  _MiniMetric('延迟', p.latencyMs != null ? '${p.latencyMs!.toStringAsFixed(1)} ms' : '—'),
                  _MiniMetric('抖动', p.jitterMs != null ? '${p.jitterMs!.toStringAsFixed(1)} ms' : '—'),
                  _MiniMetric('下载', p.downloadMbps != null ? '${p.downloadMbps!.toStringAsFixed(1)} Mbps' : '—', color: t.ok),
                  _MiniMetric('上传', p.uploadMbps != null ? '${p.uploadMbps!.toStringAsFixed(1)} Mbps' : '—', color: t.chart1),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ==================== Tab 4: History & Compare ====================

  Widget _buildHistoryTab(BuildContext context, NetPulseTokens t) {
    if (_history.isEmpty) {
      return const NpCard(
        child: NpEmptyState(
          icon: Icons.history_rounded,
          message: '暂无打流历史记录；完成一次「双端打流」或「iperf3」测试后将自动保存在此处（最多保留 20 条）',
        ),
      );
    }

    BenchHistoryItem? findById(String id) {
      for (final e in _history) {
        if (e.id == id) return e;
      }
      return null;
    }

    final itemA = _compareIds.isNotEmpty ? findById(_compareIds[0]) : null;
    final itemB = _compareIds.length >= 2 ? findById(_compareIds[1]) : null;

    String fmtDelta(double a, double b, String unit, {bool lowerBetter = false}) {
      final d = b - a;
      final sign = d >= 0 ? '+' : '';
      final pct = a.abs() > 0.001 ? ' ($sign${(d / a * 100).toStringAsFixed(1)}%)' : '';
      return '$sign${d.toStringAsFixed(2)} $unit$pct';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (itemA != null && itemB != null) ...[
          NpCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                NpSectionHeader(
                  title: '对比结果（A 基准 → B 对比）',
                  subtitle: 'A: ${itemA.target} (${itemA.proto}/${itemA.streams}流)  ·  B: ${itemB.target} (${itemB.proto}/${itemB.streams}流)',
                  trailing: NpGhostButton(
                    label: '取消对比',
                    height: 30,
                    onPressed: () => setState(() => _compareIds.clear()),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 18,
                  runSpacing: 12,
                  children: [
                    _MiniMetric(
                      '平均上行变化',
                      fmtDelta(itemA.avgUpMbps, itemB.avgUpMbps, 'Mbps'),
                      color: itemB.avgUpMbps >= itemA.avgUpMbps ? t.ok : t.err,
                    ),
                    _MiniMetric(
                      '平均下行变化',
                      fmtDelta(itemA.avgDownMbps, itemB.avgDownMbps, 'Mbps'),
                      color: itemB.avgDownMbps >= itemA.avgDownMbps ? t.ok : t.err,
                    ),
                    _MiniMetric(
                      'P95 变化',
                      fmtDelta(itemA.p95Mbps, itemB.p95Mbps, 'Mbps'),
                      color: itemB.p95Mbps >= itemA.p95Mbps ? t.ok : t.err,
                    ),
                    if (itemA.lossPercent != null && itemB.lossPercent != null)
                      _MiniMetric(
                        '丢包率变化',
                        fmtDelta(itemA.lossPercent!, itemB.lossPercent!, '%', lowerBetter: true),
                        color: itemB.lossPercent! <= itemA.lossPercent! ? t.ok : t.err,
                      ),
                    if (itemA.jitterMs != null && itemB.jitterMs != null)
                      _MiniMetric(
                        '抖动变化',
                        fmtDelta(itemA.jitterMs!, itemB.jitterMs!, 'ms', lowerBetter: true),
                        color: itemB.jitterMs! <= itemA.jitterMs! ? t.ok : t.err,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        NpCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '点击勾选任意 2 条记录进行前后对比（已选 ${_compareIds.length}/2）',
                      style: TextStyle(fontSize: 12, color: t.muted),
                    ),
                  ),
                  NpGhostButton(label: '清空全部', height: 30, onPressed: _clearHistory),
                ],
              ),
              const SizedBox(height: 10),
              for (var i = 0; i < _history.length; i++) ...[
                _buildHistoryRow(context, t, _history[i]),
                if (i < _history.length - 1) Divider(color: t.border, height: 14),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryRow(BuildContext context, NetPulseTokens t, BenchHistoryItem item) {
    final idx = _compareIds.indexOf(item.id);
    final dt = DateTime.tryParse(item.timestampIso);
    final timeStr = dt != null ? formatDateTime(dt) : item.timestampIso;
    final tag = idx == 0 ? 'A' : (idx == 1 ? 'B' : null);

    return InkWell(
      onTap: () => _toggleCompare(item.id),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Container(
              width: 24,
              height: 24,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: tag != null ? t.accent : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tag != null ? t.accent : t.borderStrong),
              ),
              child: tag != null
                  ? Text(tag, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white))
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(item.target, style: monoText(context, size: 13, weight: FontWeight.w600, color: t.ink)),
                      NpPill(item.engine == 'iperf3' ? 'iperf3' : 'v2', tone: item.engine == 'iperf3' ? NpTone.violet : NpTone.accent),
                      NpPill('${item.proto} · ${item.direction} · ${item.streams}流'),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$timeStr  ·  上行 ${item.avgUpMbps.toStringAsFixed(1)} / 下行 ${item.avgDownMbps.toStringAsFixed(1)} Mbps  ·  P95 ${item.p95Mbps.toStringAsFixed(1)} Mbps  ·  ${formatBytes(item.totalBytes)}'
                    '${item.lossPercent != null ? "  ·  丢包 ${item.lossPercent!.toStringAsFixed(2)}%" : ""}'
                    '${item.retransmits != null ? "  ·  Retr ${item.retransmits}" : ""}',
                    style: monoText(context, size: 11.5, color: t.muted),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(Icons.delete_outline_rounded, size: 18, color: t.muted),
              tooltip: '删除记录',
              onPressed: () => _deleteHistory(item.id),
            ),
          ],
        ),
      ),
    );
  }
}

class _BigRate extends StatelessWidget {
  const _BigRate({required this.label, required this.mbps, required this.color});
  final String label;
  final double mbps;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
        const SizedBox(height: 2),
        Text(
          mbps.toStringAsFixed(1),
          style: monoText(context, size: 42, weight: FontWeight.w800, color: color, height: 1.05),
        ),
        const SizedBox(height: 2),
        Text(
          'Mbps  ·  ${(mbps / 8.0).toStringAsFixed(2)} MB/s',
          style: monoText(context, size: 12.5, color: t.muted),
        ),
      ],
    );
  }
}

class _LegendDot extends StatelessWidget {
  const _LegendDot({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 11.5, color: t.muted)),
      ],
    );
  }
}

class _CommandCopyBox extends StatelessWidget {
  const _CommandCopyBox({required this.label, required this.command});
  final String label;
  final String command;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: t.surface2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: Row(
        children: [
          NpPill(label),
          const SizedBox(width: 8),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(command, style: monoText(context, size: 12, color: t.ink)),
            ),
          ),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => copyWithToast(context, command),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Icon(Icons.copy_rounded, size: 16, color: t.muted),
            ),
          ),
        ],
      ),
    );
  }
}

class _LogBox extends StatelessWidget {
  const _LogBox({required this.lines, required this.placeholder});
  final List<String> lines;
  final String placeholder;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 80, maxHeight: 240),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: t.logBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          lines.isEmpty ? placeholder : lines.join('\n'),
          style: monoText(context, size: 11.5, color: lines.isEmpty ? t.muted : t.ink, height: 1.4),
        ),
      ),
    );
  }
}

class _MiniMetric extends StatelessWidget {
  const _MiniMetric(this.label, this.value, {this.color});
  final String label;
  final String value;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    return Column(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: t.muted)),
        const SizedBox(height: 4),
        Text(value, style: monoText(context, size: 14, weight: FontWeight.w700, color: color ?? t.ink)),
      ],
    );
  }
}

class _DualBenchChartPainter extends CustomPainter {
  _DualBenchChartPainter({
    required this.upValues,
    required this.downValues,
    required this.t,
  });

  final List<double> upValues;
  final List<double> downValues;
  final NetPulseTokens t;

  @override
  void paint(Canvas canvas, Size size) {
    final all = [...upValues, ...downValues];
    if (all.isEmpty) return;
    final maxV = math.max(10.0, all.reduce(math.max) * 1.15);

    final gridPaint = Paint()
      ..color = t.chartGrid
      ..strokeWidth = 1;
    for (final frac in const [0.25, 0.5, 0.75, 1.0]) {
      final y = size.height * (1 - frac);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    void drawSeries(List<double> values, Color color) {
      if (values.length < 2) return;
      final path = Path();
      for (var i = 0; i < values.length; i++) {
        final x = (i / (values.length - 1)) * size.width;
        final y = size.height - (values[i] / maxV).clamp(0.0, 1.0) * size.height;
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
      }
      final area = Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: 0.18), color.withValues(alpha: 0.0)],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke,
      );
    }

    drawSeries(downValues, t.ok);
    drawSeries(upValues, t.chart1);
  }

  @override
  bool shouldRepaint(covariant _DualBenchChartPainter old) => true;
}
