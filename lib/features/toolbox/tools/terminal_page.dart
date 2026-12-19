import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../../../core/models/network_models.dart';
import '../../../core/models/terminal_models.dart';
import '../../../core/services/credential_vault.dart';
import '../../../core/services/linux_monitor_service.dart';
import '../../../core/services/local_shell_transport.dart';
import '../../../core/services/serial_transport.dart';
import '../../../core/services/sftp_service.dart';
import '../../../core/services/ssh_transport.dart';
import '../../../core/services/telnet_transport.dart';
import '../../../core/services/terminal_transport.dart';
import '../../../core/state/app_controller.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/platform_info.dart';
import '../../../core/widgets/np_components.dart';
import 'terminal_advanced_dialogs.dart';
import 'terminal_dialogs.dart';
import 'terminal_input.dart';
import 'terminal_v26_dialogs.dart';
import 'terminal_xmodem_dialog.dart';

/// Unified Terminal Workbench (v2.3.0):
/// SSH + Telnet + Serial Console, FinalShell-style Linux monitor & SFTP,
/// SecureCRT-style keyword highlighting, quick button bar, slow paste & log recording.
class TerminalPage extends StatefulWidget {
  const TerminalPage({super.key});

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TermTab {
  _TermTab({required this.id, required this.profile})
      : terminal = Terminal(maxLines: 10000),
        controller = TerminalController(),
        scrollController = ScrollController(),
        focusNode = FocusNode(),
        codec = TerminalStreamCodec(profile.charset),
        highlighter = TerminalHighlighter()..setRules(kDefaultHighlightRules),
        hostCtrl = TextEditingController(text: profile.host),
        portCtrl = TextEditingController(text: '${profile.port == 0 ? profile.protocol.defaultPort : profile.port}'),
        userCtrl = TextEditingController(text: profile.username),
        sftpPathCtrl = TextEditingController(text: '/');

  final String id;
  TerminalSessionProfile profile;
  final Terminal terminal;
  final TerminalController controller;
  final ScrollController scrollController;
  final FocusNode focusNode;
  final GlobalKey<TerminalViewState> viewKey = GlobalKey<TerminalViewState>();
  final GlobalKey<NpTerminalInputState> inputKey = GlobalKey<NpTerminalInputState>();
  final TerminalStreamCodec codec;
  final TerminalHighlighter highlighter;
  final TerminalLineTimestamper timestamper = TerminalLineTimestamper();
  final TextEditingController hostCtrl;
  final TextEditingController portCtrl;
  final TextEditingController userCtrl;
  final TextEditingController sftpPathCtrl;

  TerminalTransport? transport;
  SftpService? sftp;
  TerminalLogRecorder? logRecorder;
  StreamSubscription<Uint8List>? outSub;
  StreamSubscription<String>? statusSub;
  Timer? antiIdleTimer;
  Timer? monitorTimer;
  bool monitorBusy = false;
  bool monitorPaused = false;
  bool monitorUnsupported = false;
  LinuxMonitorSnapshot? snapshot;

  String sftpPath = '/';
  List<SftpEntry> sftpEntries = const [];
  List<SftpTransferTask> transfers = [];
  final Set<String> cancelledTransfers = {};
  bool sftpLoading = false;
  bool showHidden = false;
  String? sftpError;

  bool hexMode = false;
  bool highlightEnabled = true;
  bool timestampsEnabled = false;
  bool showHistoryBar = false;
  final List<String> commandHistory = [];
  String inputDraft = '';
  String recentPlainTail = '';
  bool awaitingSecretPrompt = false;
  bool dtr = true;
  bool rts = true;
  bool ctrlMod = false;
  bool altMod = false;

  bool slowPasting = false;
  bool slowPasteCancel = false;
  String slowPasteProgress = '';
  bool fileTransferActive = false;

  String status = 'idle'; // idle | connecting | connected | disconnected | error
  String statusMessage = '未连接';
  int? selectedSerialDeviceId;

  final List<TerminalHighlight> searchHighlights = [];
  final List<int> searchMatchLines = [];
  int searchIndex = -1;

  bool get isConnected => status == 'connected' && (transport?.isConnected ?? false);
  bool get isConnecting => status == 'connecting';
  TerminalCapabilities get caps =>
      transport?.capabilities ??
      switch (profile.protocol) {
        TerminalProtocol.ssh => const TerminalCapabilities(
            supportsResize: true,
            supportsSftp: true,
            supportsLinuxMonitor: true,
            supportsKeepAlive: true,
          ),
        TerminalProtocol.telnet => const TerminalCapabilities(
            supportsResize: true,
            supportsBreak: true,
            isPlaintext: true,
            supportsKeepAlive: true,
          ),
        TerminalProtocol.serial => const TerminalCapabilities(
            supportsBreak: true,
            supportsDtrRts: true,
            isPlaintext: true,
          ),
        TerminalProtocol.local => TerminalCapabilities(
            supportsResize: !LocalShellTransport.isPipeModeDefault,
          ),
      };

  String get title {
    if (profile.name.isNotEmpty && profile.name != '新会话') return profile.name;
    if (profile.protocol == TerminalProtocol.serial) {
      final p = profile.serialPath;
      return p.isEmpty ? 'Serial' : p.split('/').last;
    }
    if (profile.protocol == TerminalProtocol.local) {
      final p = profile.serialPath;
      return p.isEmpty ? '本地 Shell' : p.split(RegExp(r'[/\\]')).last;
    }
    final h = hostCtrl.text.trim();
    return h.isEmpty ? profile.protocol.name.toUpperCase() : h;
  }

  void clearSearchHighlights() {
    for (final h in searchHighlights) {
      h.dispose();
    }
    searchHighlights.clear();
    searchMatchLines.clear();
    searchIndex = -1;
  }

  Future<void> disconnectResources() async {
    slowPasteCancel = true;
    antiIdleTimer?.cancel();
    antiIdleTimer = null;
    monitorTimer?.cancel();
    monitorTimer = null;
    await outSub?.cancel();
    outSub = null;
    await statusSub?.cancel();
    statusSub = null;
    final s = sftp;
    sftp = null;
    if (s != null) await s.close();
    final tr = transport;
    transport = null;
    if (tr != null) await tr.close();
    final rec = logRecorder;
    logRecorder = null;
    if (rec != null) await rec.close();
  }

  void disposeAll() {
    clearSearchHighlights();
    unawaited(disconnectResources());
    controller.dispose();
    scrollController.dispose();
    focusNode.dispose();
    hostCtrl.dispose();
    portCtrl.dispose();
    userCtrl.dispose();
    sftpPathCtrl.dispose();
  }
}

class _TerminalPageState extends State<TerminalPage> {
  final List<_TermTab> _tabs = [];
  int _activeIdx = 0;
  int _tabSeq = 1;

  List<TerminalSessionProfile> _savedProfiles = const [];
  Map<String, KnownHostEntry> _knownHosts = {};
  List<QuickButton> _quickButtons = List<QuickButton>.from(kDefaultQuickButtons);
  List<HighlightRule> _highlightRules = List<HighlightRule>.from(kDefaultHighlightRules);
  List<SerialPortInfo> _serialPorts = const [];
  bool _hasVault = false;
  bool _serialLoading = false;
  bool _persistedLoaded = false;
  PendingNavigation? _pendingTarget;

  // Layout toggles
  bool _showLeft = true;
  bool _showBottom = true;
  String _leftPane = 'sessions'; // sessions | monitor
  String _bottomPane = 'buttons'; // buttons | sftp
  String _mobilePane = 'term'; // term | sessions | sftp | monitor | buttons
  String _buttonGroup = '全部';
  bool _showSearch = false;
  String _splitMode = 'single'; // single | h | v
  int _secondaryIdx = 0;
  bool _showBroadcast = false;
  bool _broadcastAll = false;
  final Set<String> _broadcastTabIds = {};
  final _broadcastCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();
  final _sessionFilterCtrl = TextEditingController();

  _TermTab get _tab => _tabs[_activeIdx.clamp(0, _tabs.length - 1)];

  @override
  void initState() {
    super.initState();
    _addTab();
    unawaited(_loadPersisted());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctrl = AppScope.of(context);
    final pending = ctrl.pending;
    if (ctrl.activeToolId == ToolIds.terminal &&
        pending != null &&
        (pending.terminalProfileId != null || pending.terminalHost != null)) {
      _pendingTarget = ctrl.consumePending();
      if (_persistedLoaded) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _applyPendingTarget());
      }
    }
  }

  void _applyPendingTarget() {
    final p = _pendingTarget;
    if (p == null || !mounted) return;
    _pendingTarget = null;
    TerminalSessionProfile? target;
    if (p.terminalProfileId != null && p.terminalProfileId!.isNotEmpty) {
      target = _savedProfiles.where((e) => e.id == p.terminalProfileId).firstOrNull;
    }
    if (target == null) {
      final proto = TerminalProtocol.fromWire(p.terminalProtocol);
      final host = (p.terminalHost ?? '').trim();
      final port = (p.terminalPort ?? proto.defaultPort).clamp(0, 65535);
      target = TerminalSessionProfile(
        id: 'tmp_nav_${DateTime.now().microsecondsSinceEpoch}',
        name: host.isEmpty ? '新会话' : host,
        protocol: proto,
        host: host,
        port: port == 0 ? proto.defaultPort : port,
      );
    }
    final canReuse = _tabs.length == 1 &&
        _tabs.first.status == 'idle' &&
        _tabs.first.profile.id.startsWith('tmp_') &&
        _tabs.first.profile.host.isEmpty;
    if (canReuse) {
      final tab = _tabs.first;
      setState(() {
        tab.profile = target!;
        tab.hostCtrl.text = target.host;
        tab.portCtrl.text = '${target.port == 0 ? target.protocol.defaultPort : target.port}';
        tab.userCtrl.text = target.username;
        tab.codec.charset = target.charset;
      });
    } else {
      _addTab(profile: target);
    }
    if (p.terminalOpenSftp && target.protocol == TerminalProtocol.ssh) {
      setState(() {
        _bottomPane = 'sftp';
        _showBottom = true;
        _mobilePane = 'sftp';
      });
    }
    showNotice(context, '已载入 ${target.endpointLabel}，点击「连接」即可建立会话');
  }

  @override
  void dispose() {
    _broadcastCtrl.dispose();
    _searchCtrl.dispose();
    _sessionFilterCtrl.dispose();
    for (final tab in _tabs) {
      tab.disposeAll();
    }
    super.dispose();
  }

  Future<void> _loadPersisted() async {
    final results = await Future.wait([
      TerminalStore.loadProfiles(),
      TerminalStore.loadKnownHosts(),
      TerminalStore.loadQuickButtons(),
      CredentialVault.instance.hasVault(),
      TerminalStore.loadHighlightRules(),
    ]);
    if (!mounted) return;
    final loadedRules = results[4] as List<HighlightRule>;
    setState(() {
      _savedProfiles = results[0] as List<TerminalSessionProfile>;
      _knownHosts = results[1] as Map<String, KnownHostEntry>;
      _quickButtons = results[2] as List<QuickButton>;
      _hasVault = results[3] as bool;
      _highlightRules = loadedRules;
      _persistedLoaded = true;
      for (final tab in _tabs) {
        tab.highlighter.setRules(loadedRules);
      }
    });
    _applyPendingTarget();
  }

  _TermTab _addTab({TerminalSessionProfile? profile}) {
    final seq = _tabSeq++;
    final prof = profile ?? TerminalSessionProfile(id: 'tmp_$seq', name: '新会话');
    final tab = _TermTab(id: 'tab_$seq', profile: prof);
    tab.highlighter.setRules(_highlightRules);
    _bindTerminalCallbacks(tab);
    _writeWelcome(tab);
    setState(() {
      _tabs.add(tab);
      _activeIdx = _tabs.length - 1;
    });
    return tab;
  }

  void _writeWelcome(_TermTab tab) {
    final protos = PlatformInfo.isDesktop
        ? 'SSH · Telnet · Serial Console · 本地 Shell'
        : 'SSH · Telnet · Serial Console';
    tab.terminal.write(
      '\x1B[1;36mNetPulse 全协议终端工作台\x1B[0m  \x1B[90m($protos)\x1B[0m\r\n'
      '\x1B[90m• 在上方选择协议并填写主机/串口后点击「连接」；支持多标签（Alt+1..9 切换）、自定义高亮规则、行时间戳与配置快照抓取。\r\n'
      '• 默认凭据仅保存在当前会话内存；如需持久化保存，请在「会话」面板解锁/创建本地加密凭据库。\x1B[0m\r\n\r\n',
    );
  }

  void _bindTerminalCallbacks(_TermTab tab) {
    tab.terminal.onOutput = (String text) {
      final tr = tab.transport;
      if (tr == null || !tr.isConnected || tab.fileTransferActive) return;
      var out = text;
      if (out == '\x7f' && tab.profile.backspaceAsBs) {
        out = '\x08';
      }
      if (tab.ctrlMod && out.length == 1) {
        final code = out.codeUnitAt(0);
        if ((code >= 65 && code <= 90) || (code >= 97 && code <= 122)) {
          out = String.fromCharCode(code & 0x1F);
        }
        if (mounted) setState(() => tab.ctrlMod = false);
      } else if (tab.altMod && out.isNotEmpty) {
        out = '\x1B$out';
        if (mounted) setState(() => tab.altMod = false);
      }
      if (out == '\r' &&
          tab.profile.protocol != TerminalProtocol.ssh &&
          tab.profile.protocol != TerminalProtocol.local) {
        out = switch (tab.profile.lineEnding) {
          'lf' => '\n',
          'crlf' => '\r\n',
          _ => '\r',
        };
      }
      _trackInputHistory(tab, text);
      if (tab.profile.localEcho) {
        tab.terminal.write(text == '\r' ? '\r\n' : text);
      }
      tr.write(tab.codec.encode(out));
    };
    tab.terminal.onResize = (int w, int h, int pw, int ph) {
      tab.transport?.resize(w, h);
    };
  }

  static final RegExp _secretPromptRe = RegExp(
    r'(password|passphrase|passcode|pin|口令|密码|verification code|otp)\s*[:：]\s*$',
    caseSensitive: false,
  );

  void _updateSecretPromptState(_TermTab tab, String decoded) {
    final plain = AnsiUtils.stripAnsi(decoded);
    if (plain.isEmpty) return;
    final combined = '${tab.recentPlainTail}$plain';
    tab.recentPlainTail = combined.length > 160 ? combined.substring(combined.length - 160) : combined;
    final lastLine = tab.recentPlainTail.split(RegExp(r'[\r\n]+')).last;
    if (_secretPromptRe.hasMatch(lastLine)) {
      tab.awaitingSecretPrompt = true;
    } else if (plain.contains('\n')) {
      tab.awaitingSecretPrompt = false;
    }
  }

  void _trackInputHistory(_TermTab tab, String text) {
    if (tab.ctrlMod || tab.altMod || tab.highlighter.inAltScreen) return;
    if (text == '\r' || text == '\n') {
      final raw = tab.inputDraft;
      tab.inputDraft = '';
      if (tab.awaitingSecretPrompt) return;
      final cmd = raw.trim();
      if (cmd.isEmpty || cmd.length > 240 || raw.startsWith(' ')) return;
      tab.commandHistory.remove(cmd);
      tab.commandHistory.insert(0, cmd);
      if (tab.commandHistory.length > 50) {
        tab.commandHistory.removeRange(50, tab.commandHistory.length);
      }
      if (mounted && (tab.showHistoryBar || tab.commandHistory.length <= 2)) {
        setState(() {});
      }
    } else if (text == '\x7f' || text == '\x08') {
      if (tab.inputDraft.isNotEmpty) {
        final runes = tab.inputDraft.runes.toList();
        runes.removeLast();
        tab.inputDraft = String.fromCharCodes(runes);
      }
    } else if (text == '\x03' || text == '\x15' || text == '\x04') {
      tab.inputDraft = '';
    } else if (!text.startsWith('\x1B') && text.runes.every((r) => r >= 0x20 && r != 0x7F)) {
      if (tab.inputDraft.length + text.length <= 512) {
        tab.inputDraft += text;
      }
    }
  }

  Future<void> _editHighlightRules() async {
    final updated = await showHighlightRulesDialog(context, _highlightRules);
    if (updated == null || !mounted) return;
    setState(() {
      _highlightRules = updated;
      for (final tab in _tabs) {
        tab.highlighter.setRules(updated);
      }
    });
    await TerminalStore.saveHighlightRules(updated);
    if (mounted) showNotice(context, '已保存 ${updated.length} 条高亮规则');
  }

  Future<void> _openXmodem(_TermTab tab) async {
    final tr = tab.transport;
    if (tr == null || !tab.isConnected) return;
    setState(() => tab.fileTransferActive = true);
    try {
      final res = await showXmodemSendDialog(
        context,
        transport: tr,
        baudRate: tab.profile.baudRate,
      );
      if (res != null && mounted) {
        tab.terminal.write(
          res.success
              ? '\r\n\x1B[32m[NetPulse] X/Ymodem 发送完成：${formatBytes(res.bytesSent)}（${res.totalBlocks} 块）。\x1B[0m\r\n'
              : '\r\n\x1B[33m[NetPulse] X/Ymodem 未完成：${res.error ?? "已中止"}\x1B[0m\r\n',
        );
      }
    } finally {
      if (mounted) {
        setState(() => tab.fileTransferActive = false);
      } else {
        tab.fileTransferActive = false;
      }
    }
  }

  Future<void> _captureSnapshot(_TermTab tab) async {
    final sshTr = tab.transport is SshTransport && tab.isConnected ? tab.transport as SshTransport : null;
    final res = await showCaptureSnapshotDialog(
      context,
      deviceName: tab.title,
      host: tab.profile.protocol == TerminalProtocol.local ? '' : tab.profile.host,
      bufferText: tab.terminal.buffer.getText(),
      sshClient: sshTr?.client,
    );
    if (res == null || !mounted) return;
    if (res.deduplicated) {
      showNotice(context, '与该设备最新快照 SHA-256 相同，已跳过重复保存');
    } else {
      final evict = res.evictedCount > 0 ? '（已清理 ${res.evictedCount} 份旧快照）' : '';
      showNotice(context, '已保存配置快照到「配置快照库」$evict');
    }
  }

  void _syncProfileFromInputs(_TermTab tab) {
    final port = int.tryParse(tab.portCtrl.text.trim()) ?? tab.profile.protocol.defaultPort;
    final noPort = tab.profile.protocol == TerminalProtocol.serial ||
        tab.profile.protocol == TerminalProtocol.local;
    tab.profile = tab.profile.copyWith(
      host: tab.hostCtrl.text.trim(),
      port: noPort ? 0 : port.clamp(1, 65535),
      username: tab.userCtrl.text.trim().isEmpty ? 'root' : tab.userCtrl.text.trim(),
    );
  }

  Future<void> _closeTab(int index) async {
    if (_tabs.length <= 1) {
      final tab = _tabs.first;
      await _disconnect(tab);
      tab.terminal.buffer.clear();
      tab.terminal.buffer.setCursor(0, 0);
      _writeWelcome(tab);
      return;
    }
    final removed = _tabs[index];
    setState(() {
      _tabs.removeAt(index);
      _broadcastTabIds.remove(removed.id);
      if (_activeIdx >= _tabs.length) _activeIdx = _tabs.length - 1;
      if (_secondaryIdx >= _tabs.length) _secondaryIdx = _tabs.length - 1;
      if (_tabs.length < 2) _splitMode = 'single';
    });
    removed.disposeAll();
  }

  Future<void> _refreshSerialPorts() async {
    if (_serialLoading || !SerialTransport.isSupportedPlatform) return;
    setState(() => _serialLoading = true);
    try {
      final list = await SerialTransport.listPorts();
      if (!mounted) return;
      setState(() {
        _serialPorts = list;
        if (_tab.profile.protocol == TerminalProtocol.serial &&
            _tab.profile.serialPath.isEmpty &&
            list.isNotEmpty) {
          _tab.profile = _tab.profile.copyWith(serialPath: list.first.path);
          _tab.selectedSerialDeviceId = list.first.deviceId;
        }
      });
    } catch (e) {
      if (mounted) showNotice(context, '扫描串口失败：$e');
    } finally {
      if (mounted) setState(() => _serialLoading = false);
    }
  }

  Future<void> _connect(_TermTab tab) async {
    if (tab.isConnecting) return;
    await _disconnect(tab, quiet: true);
    if (!mounted) return;
    _syncProfileFromInputs(tab);
    final prof = tab.profile;

    if (prof.protocol != TerminalProtocol.serial &&
        prof.protocol != TerminalProtocol.local &&
        prof.host.isEmpty) {
      showNotice(context, '请输入目标主机 IP 或域名');
      return;
    }
    if (prof.protocol == TerminalProtocol.local && !LocalShellTransport.isSupportedPlatform) {
      showNotice(context, LocalShellTransport.unsupportedReason);
      return;
    }
    if (prof.protocol == TerminalProtocol.serial && !SerialTransport.isSupportedPlatform) {
      showNotice(context, SerialTransport.unsupportedReason);
      return;
    }
    if (prof.protocol == TerminalProtocol.serial && prof.serialPath.isEmpty && tab.selectedSerialDeviceId == null) {
      showNotice(context, '请先选择串口设备');
      return;
    }

    TerminalSecret secret = const TerminalSecret();
    var authType = prof.authType;
    final jumpChain = <SshHopConfig>[];
    if (prof.protocol == TerminalProtocol.ssh) {
      // Resolve 1-2 ProxyJump bastion hops first (each gets its own vault/prompt credentials).
      final seenIds = <String>{prof.id};
      for (final jid in prof.jumpProfileIds.take(2)) {
        if (!seenIds.add(jid)) continue;
        final jp = _savedProfiles.where((p) => p.id == jid && p.protocol == TerminalProtocol.ssh).firstOrNull;
        if (jp == null) {
          showNotice(context, '未找到已保存的跳板机会话 ($jid)，请重新编辑会话设置');
          return;
        }
        final hopCred = await _resolveSshCredential(jp, isSaved: true, labelOverride: '跳板机 ${jp.name} (${jp.endpointLabel})');
        if (hopCred == null || !mounted) return;
        jumpChain.add(SshHopConfig(
          host: jp.host,
          port: jp.port,
          username: jp.username,
          authType: hopCred.authType,
          secret: hopCred.secret,
          label: jp.name,
        ));
      }

      final isSaved = _savedProfiles.any((p) => p.id == prof.id);
      final targetCred = await _resolveSshCredential(prof, isSaved: isSaved);
      if (targetCred == null || !mounted) return;
      secret = targetCred.secret;
      authType = targetCred.authType;
      if (targetCred.updatedProfile != null) {
        tab.profile = targetCred.updatedProfile!;
      }
    }

    setState(() {
      tab.status = 'connecting';
      tab.statusMessage = '正在连接 ${tab.profile.endpointLabel}…';
      tab.monitorUnsupported = false;
      tab.snapshot = null;
      tab.sftpError = null;
      tab.sftpEntries = const [];
    });
    tab.terminal.write('\x1B[90m[NetPulse] 正在连接 ${tab.profile.endpointLabel}…\x1B[0m\r\n');

    try {
      final cols = tab.terminal.viewWidth.clamp(40, 400);
      final rows = tab.terminal.viewHeight.clamp(12, 160);
      TerminalTransport tr;
      switch (tab.profile.protocol) {
        case TerminalProtocol.ssh:
          tr = await SshTransport.connect(
            host: tab.profile.host,
            port: tab.profile.port,
            username: tab.profile.username,
            secret: secret,
            authType: authType,
            jumpChain: jumpChain,
            cols: cols,
            rows: rows,
            keepAliveSec: tab.profile.antiIdleSec > 0 ? tab.profile.antiIdleSec : 0,
            onProgress: (step) => tab.terminal.write('\x1B[90m[NetPulse] $step\x1B[0m\r\n'),
            onVerifyHostKey: ({required hostKeyId, required keyType, required sha256Fingerprint}) async {
              final existing = _knownHosts[hostKeyId];
              if (existing != null && existing.sha256Fingerprint == sha256Fingerprint) {
                return true;
              }
              if (!mounted) return false;
              final ok = await showHostKeyVerifyDialog(
                context,
                hostKeyId: hostKeyId,
                keyType: keyType,
                fingerprint: sha256Fingerprint,
                existing: existing,
              );
              if (ok) {
                final entry = KnownHostEntry(
                  hostKeyId: hostKeyId,
                  keyType: keyType,
                  sha256Fingerprint: sha256Fingerprint,
                  addedAtIso: DateTime.now().toIso8601String(),
                );
                await TerminalStore.saveKnownHost(entry);
                _knownHosts[hostKeyId] = entry;
              }
              return ok;
            },
          );
        case TerminalProtocol.telnet:
          tr = await TelnetTransport.connect(
            host: tab.profile.host,
            port: tab.profile.port,
            cols: cols,
            rows: rows,
          );
        case TerminalProtocol.serial:
          tr = await SerialTransport.connect(
            path: tab.profile.serialPath,
            deviceId: tab.selectedSerialDeviceId,
            baudRate: tab.profile.baudRate,
            dataBits: tab.profile.dataBits,
            parity: tab.profile.parity,
            stopBits: tab.profile.stopBits,
            flowControl: tab.profile.flowControl,
          );
        case TerminalProtocol.local:
          final shells = LocalShellTransport.availableShells();
          final shellPath = tab.profile.serialPath.isEmpty && shells.isNotEmpty
              ? shells.first.$1
              : tab.profile.serialPath;
          tab.profile = tab.profile.copyWith(serialPath: shellPath);
          tr = await LocalShellTransport.connect(
            shell: shellPath,
            cols: cols,
            rows: rows,
          );
      }

      if (!mounted || !_tabs.contains(tab)) {
        await tr.close();
        return;
      }

      tab.transport = tr;
      tab.codec.charset = tab.profile.charset;
      tab.timestamper.reset();
      tab.inputDraft = '';
      tab.recentPlainTail = '';
      tab.awaitingSecretPrompt = false;
      tab.outSub = tr.output.listen((bytes) {
        if (bytes.isEmpty || tab.fileTransferActive) return;
        if (tab.hexMode) {
          final hex = '${AnsiUtils.formatHexDump(bytes)} ';
          tab.terminal.write(hex);
          tab.logRecorder?.write(hex);
        } else {
          final decoded = tab.codec.decode(bytes);
          if (decoded.isEmpty) return;
          tab.logRecorder?.write(decoded);
          _updateSecretPromptState(tab, decoded);
          var shown = decoded;
          if (tab.highlightEnabled) {
            shown = tab.highlighter.apply(shown);
          } else {
            tab.highlighter.observe(shown);
          }
          if (tab.timestampsEnabled) {
            shown = tab.timestamper.apply(shown, skip: tab.highlighter.inAltScreen);
          }
          tab.terminal.write(shown);
        }
      });
      tab.statusSub = tr.statusEvents.listen((msg) {
        tab.terminal.write('\r\n\x1B[33m[NetPulse] $msg\x1B[0m\r\n');
      });
      unawaited(tr.done.then((_) {
        if (!mounted || tab.transport != tr) return;
        tab.antiIdleTimer?.cancel();
        tab.monitorTimer?.cancel();
        tab.transport = null;
        final s = tab.sftp;
        tab.sftp = null;
        if (s != null) unawaited(s.close());
        setState(() {
          tab.status = 'disconnected';
          tab.statusMessage = '连接已断开';
        });
        tab.terminal.write('\r\n\x1B[90m[NetPulse] 会话已断开。\x1B[0m\r\n');
      }));

      if (tab.profile.antiIdleSec > 0 && tr.capabilities.supportsKeepAlive && tr is! SshTransport) {
        tab.antiIdleTimer = Timer.periodic(
          Duration(seconds: tab.profile.antiIdleSec),
          (_) => unawaited(tr.sendKeepAlive()),
        );
      }

      if (tr is SshTransport) {
        tab.sftp = SftpService.attach(tr.client);
        if (tab.profile.autoMonitor) {
          _startMonitor(tab, tr);
        }
        if (_bottomPane == 'sftp' || _mobilePane == 'sftp') {
          unawaited(_loadSftp(tab, resolveHome: true));
        }
      }

      setState(() {
        tab.status = 'connected';
        tab.statusMessage = '已连接 · ${tab.profile.endpointLabel}';
        tab.dtr = true;
        tab.rts = true;
      });
      tab.terminal.write('\x1B[32m[NetPulse] 已连接。\x1B[0m\r\n');
      tab.inputKey.currentState?.requestKeyboard();
      if (!tab.focusNode.hasFocus) tab.focusNode.requestFocus();
    } catch (e) {
      if (!mounted || !_tabs.contains(tab)) return;
      final msg = '$e'.replaceFirst(RegExp(r'^(StateError|Bad state|FormatException|UnsupportedError):\s*'), '');
      setState(() {
        tab.status = 'error';
        tab.statusMessage = '连接失败';
      });
      tab.terminal.write('\x1B[1;31m[NetPulse] 连接失败：$msg\x1B[0m\r\n');
    }
  }

  Future<void> _disconnect(_TermTab tab, {bool quiet = false}) async {
    await tab.disconnectResources();
    if (!mounted) return;
    setState(() {
      tab.status = quiet ? 'idle' : 'disconnected';
      tab.statusMessage = quiet ? '未连接' : '已断开';
      tab.slowPasting = false;
      tab.slowPasteProgress = '';
    });
    if (!quiet) {
      tab.terminal.write('\r\n\x1B[90m[NetPulse] 已主动断开连接。\x1B[0m\r\n');
    }
  }

  void _startMonitor(_TermTab tab, SshTransport tr) {
    tab.monitorTimer?.cancel();
    Future<void> tick() async {
      if (!mounted || !tab.isConnected || tab.monitorPaused || tab.monitorUnsupported || tab.monitorBusy) return;
      tab.monitorBusy = true;
      try {
        final snap = await LinuxMonitorService.poll(tr.client, previous: tab.snapshot);
        if (!mounted || tab.transport != tr) return;
        if (snap == null) {
          tab.monitorUnsupported = true;
          tab.monitorTimer?.cancel();
          tab.monitorTimer = null;
        } else {
          tab.snapshot = snap;
        }
        setState(() {});
      } catch (_) {
        // Non-fatal on busy/non-Linux targets.
      } finally {
        tab.monitorBusy = false;
      }
    }

    unawaited(tick());
    tab.monitorTimer = Timer.periodic(const Duration(seconds: 3), (_) => unawaited(tick()));
  }

  Future<void> _loadSftp(_TermTab tab, {String? path, bool resolveHome = false}) async {
    final sftp = tab.sftp;
    if (sftp == null || !tab.isConnected) return;
    setState(() {
      tab.sftpLoading = true;
      tab.sftpError = null;
    });
    try {
      var target = path ?? tab.sftpPath;
      if (resolveHome && target == '/') {
        target = await sftp.resolveHome();
      }
      final list = await sftp.listDir(target, showHidden: tab.showHidden);
      if (!mounted) return;
      setState(() {
        tab.sftpPath = target;
        tab.sftpPathCtrl.text = target;
        tab.sftpEntries = list;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => tab.sftpError = 'SFTP 读取失败：$e');
    } finally {
      if (mounted) setState(() => tab.sftpLoading = false);
    }
  }

  Future<void> _sftpUpload(_TermTab tab) async {
    final sftp = tab.sftp;
    if (sftp == null || !tab.isConnected) return;
    List<XFile> pickedList;
    try {
      pickedList = await openFiles();
    } catch (e) {
      if (mounted) showNotice(context, '无法打开文件选择器：$e');
      return;
    }
    final validFiles = pickedList.where((f) => f.path.isNotEmpty).toList();
    if (validFiles.isEmpty) return;
    var okCount = 0;
    var seq = 0;
    for (final picked in validFiles) {
      if (!tab.isConnected || tab.sftp != sftp) break;
      final file = File(picked.path);
      final total = await file.length();
      final name = picked.name.isEmpty ? picked.path.split(Platform.pathSeparator).last : picked.name;
      final remotePath = SftpService.joinPath(tab.sftpPath, name);
      final taskId = 'up_${DateTime.now().microsecondsSinceEpoch}_${seq++}';
      _updateTransfer(
        tab,
        SftpTransferTask(
          id: taskId,
          direction: 'upload',
          fileName: name,
          remotePath: remotePath,
          transferred: 0,
          total: total,
          status: 'running',
        ),
      );
      try {
        await sftp.uploadFile(
          localPath: picked.path,
          remotePath: remotePath,
          onProgress: (n) => _updateTransfer(
            tab,
            SftpTransferTask(
              id: taskId,
              direction: 'upload',
              fileName: name,
              remotePath: remotePath,
              transferred: n,
              total: total,
              status: 'running',
            ),
          ),
          isCancelled: () => tab.cancelledTransfers.contains(taskId),
        );
        _updateTransfer(
          tab,
          SftpTransferTask(
            id: taskId,
            direction: 'upload',
            fileName: name,
            remotePath: remotePath,
            transferred: total,
            total: total,
            status: 'done',
          ),
        );
        okCount++;
      } catch (e) {
        _updateTransfer(
          tab,
          SftpTransferTask(
            id: taskId,
            direction: 'upload',
            fileName: name,
            remotePath: remotePath,
            transferred: 0,
            total: total,
            status: 'error',
            error: '$e',
          ),
        );
      }
    }
    if (mounted && okCount > 0) {
      showNotice(
        context,
        validFiles.length == 1
            ? '已上传 ${validFiles.first.name}'
            : '批量上传完成：成功 $okCount/${validFiles.length} 个文件',
      );
      unawaited(_loadSftp(tab));
    }
  }

  Future<void> _sftpDownload(_TermTab tab, SftpEntry entry) async {
    final sftp = tab.sftp;
    if (sftp == null || !tab.isConnected || entry.isDirectory) return;
    FileSaveLocation? loc;
    try {
      loc = await getSaveLocation(suggestedName: entry.name);
    } catch (e) {
      if (mounted) showNotice(context, '无法选择保存位置：$e');
      return;
    }
    if (loc == null || loc.path.isEmpty) return;
    final taskId = 'dn_${DateTime.now().microsecondsSinceEpoch}';
    _updateTransfer(
      tab,
      SftpTransferTask(
        id: taskId,
        direction: 'download',
        fileName: entry.name,
        remotePath: entry.fullPath,
        transferred: 0,
        total: entry.size,
        status: 'running',
      ),
    );
    try {
      await sftp.downloadFile(
        remotePath: entry.fullPath,
        localPath: loc.path,
        onProgress: (n) => _updateTransfer(
          tab,
          SftpTransferTask(
            id: taskId,
            direction: 'download',
            fileName: entry.name,
            remotePath: entry.fullPath,
            transferred: n,
            total: entry.size,
            status: 'running',
          ),
        ),
        isCancelled: () => tab.cancelledTransfers.contains(taskId),
      );
      _updateTransfer(
        tab,
        SftpTransferTask(
          id: taskId,
          direction: 'download',
          fileName: entry.name,
          remotePath: entry.fullPath,
          transferred: entry.size,
          total: entry.size,
          status: 'done',
        ),
      );
      if (mounted) showNotice(context, '已下载 ${entry.name}');
    } catch (e) {
      _updateTransfer(
        tab,
        SftpTransferTask(
          id: taskId,
          direction: 'download',
          fileName: entry.name,
          remotePath: entry.fullPath,
          transferred: 0,
          total: entry.size,
          status: 'error',
          error: '$e',
        ),
      );
    }
  }

  void _updateTransfer(_TermTab tab, SftpTransferTask task) {
    if (!mounted) return;
    setState(() {
      final idx = tab.transfers.indexWhere((x) => x.id == task.id);
      if (idx >= 0) {
        tab.transfers[idx] = task;
      } else {
        tab.transfers.insert(0, task);
        if (tab.transfers.length > 6) tab.transfers.removeLast();
      }
    });
  }

  Future<void> _upsertSavedProfile(TerminalSessionProfile profile) async {
    final next = List<TerminalSessionProfile>.from(_savedProfiles);
    final idx = next.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      next[idx] = profile;
    } else {
      next.add(profile);
    }
    await TerminalStore.saveProfiles(next);
    if (mounted) setState(() => _savedProfiles = next);
  }

  Future<({TerminalSecret secret, String authType, TerminalSessionProfile? updatedProfile})?> _resolveSshCredential(
    TerminalSessionProfile prof, {
    required bool isSaved,
    String? labelOverride,
  }) async {
    final vault = CredentialVault.instance;
    if (prof.hasSavedSecret && _hasVault && !vault.isUnlocked) {
      await showVaultDialog(context, hasVault: _hasVault);
      if (!mounted) return null;
      _hasVault = await vault.hasVault();
      setState(() {});
    }
    final cached = (!prof.id.startsWith('tmp_')) ? vault.getSecret(prof.id) : null;
    if (cached != null && !cached.isEmpty) {
      return (secret: cached, authType: cached.privateKeyPem.isNotEmpty ? 'key' : prof.authType, updatedProfile: null);
    }
    if (!mounted) return null;
    final res = await showSshAuthDialog(
      context,
      endpoint: labelOverride ?? prof.endpointLabel,
      initialAuthType: prof.authType,
      canOfferSave: isSaved,
      vaultUnlocked: vault.isUnlocked,
    );
    if (res == null || !mounted) return null;
    TerminalSessionProfile? updated;
    if (res.saveToVault && isSaved) {
      if (!vault.isUnlocked) {
        await showVaultDialog(context, hasVault: _hasVault);
        if (!mounted) return null;
        _hasVault = await vault.hasVault();
      }
      if (vault.isUnlocked) {
        await vault.putSecret(prof.id, res.secret);
        updated = prof.copyWith(authType: res.authType, hasSavedSecret: true);
        await _upsertSavedProfile(updated);
      }
    }
    return (secret: res.secret, authType: res.authType, updatedProfile: updated);
  }

  Future<void> _saveCurrentProfile(_TermTab tab) async {
    _syncProfileFromInputs(tab);
    final saved = await showSaveSessionDialog(
      context,
      tab.profile,
      savedSshProfiles: _savedProfiles.where((p) => p.protocol == TerminalProtocol.ssh).toList(),
    );
    if (saved == null) return;
    tab.profile = saved;
    await _upsertSavedProfile(saved);
    if (mounted) showNotice(context, '已保存会话「${saved.name}」');
  }

  void _runSearch(_TermTab tab, String query) {
    tab.clearSearchHighlights();
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      setState(() {});
      return;
    }
    final buf = tab.terminal.buffer;
    for (var y = 0; y < buf.height; y++) {
      final text = buf.lines[y].getText().toLowerCase();
      var start = 0;
      while (true) {
        final idx = text.indexOf(q, start);
        if (idx < 0) break;
        final end = (idx + q.length).clamp(0, buf.lines[y].length);
        try {
          final h = tab.controller.highlight(
            p1: buf.createAnchor(idx, y),
            p2: buf.createAnchor(end, y),
            color: const Color(0x88F59E0B),
          );
          tab.searchHighlights.add(h);
          tab.searchMatchLines.add(y);
        } catch (_) {}
        if (tab.searchHighlights.length >= 200) break;
        start = idx + q.length;
      }
      if (tab.searchHighlights.length >= 200) break;
    }
    if (tab.searchMatchLines.isNotEmpty) {
      tab.searchIndex = tab.searchMatchLines.length - 1;
      _jumpSearch(tab);
    }
    setState(() {});
  }

  void _jumpSearch(_TermTab tab) {
    if (tab.searchMatchLines.isEmpty || !tab.scrollController.hasClients) return;
    final line = tab.searchMatchLines[tab.searchIndex.clamp(0, tab.searchMatchLines.length - 1)];
    final maxExt = tab.scrollController.position.maxScrollExtent;
    final total = tab.terminal.buffer.height.clamp(1, 100000);
    final ratio = (line / total).clamp(0.0, 1.0);
    tab.scrollController.jumpTo(maxExt * ratio);
  }

  Future<void> _startSlowPaste(_TermTab tab) async {
    if (!tab.isConnected) {
      showNotice(context, '请先连接会话');
      return;
    }
    final cfg = await showSlowPasteDialog(
      context,
      defaultLineDelayMs: tab.profile.protocol == TerminalProtocol.serial ? 150 : 60,
    );
    if (cfg == null || !mounted || !tab.isConnected) return;
    setState(() {
      tab.slowPasting = true;
      tab.slowPasteCancel = false;
      tab.slowPasteProgress = '准备发送…';
    });
    await sendSlowPaste(
      text: cfg.text,
      lineEnding: (tab.profile.protocol == TerminalProtocol.ssh || tab.profile.protocol == TerminalProtocol.local)
          ? 'cr'
          : tab.profile.lineEnding,
      lineDelayMs: cfg.lineDelayMs,
      charDelayMs: cfg.charDelayMs,
      writeText: (s) => tab.transport?.write(tab.codec.encode(s)),
      isCancelled: () => tab.slowPasteCancel || !tab.isConnected,
      onProgress: (sent, total) {
        if (!mounted) return;
        setState(() => tab.slowPasteProgress = '已发送 $sent / $total 行');
      },
    );
    if (!mounted) return;
    setState(() {
      tab.slowPasting = false;
      tab.slowPasteProgress = '';
    });
  }

  Future<void> _toggleLogging(_TermTab tab) async {
    if (tab.logRecorder != null) {
      final path = tab.logRecorder!.filePath;
      await tab.logRecorder!.close();
      tab.logRecorder = null;
      if (mounted) {
        setState(() {});
        showNotice(context, '已停止日志录制：${path.split(Platform.pathSeparator).last}');
      }
      return;
    }
    final cfg = await showLogStartDialog(context, hostLabel: tab.title);
    if (cfg == null || !mounted) return;
    try {
      tab.logRecorder = await TerminalLogRecorder.open(
        cfg.path,
        stripAnsi: cfg.stripAnsi,
        timestampLines: cfg.timestampLines,
      );
      if (mounted) {
        setState(() {});
        showNotice(context, '已开始录制会话日志');
      }
    } catch (e) {
      if (mounted) showNotice(context, '创建日志文件失败：$e');
    }
  }

  void _sendQuickButton(_TermTab tab, QuickButton btn) {
    if (!tab.isConnected) {
      showNotice(context, '请先连接会话');
      return;
    }
    unawaited(runQuickButtonCommand(
      template: btn.command,
      lineEnding: (tab.profile.protocol == TerminalProtocol.ssh || tab.profile.protocol == TerminalProtocol.local)
          ? 'cr'
          : tab.profile.lineEnding,
      writeText: (s) => tab.transport?.write(tab.codec.encode(s)),
      isCancelled: () => !tab.isConnected,
    ));
    tab.focusNode.requestFocus();
  }

  Color _protoColor(NetPulseTokens t, TerminalProtocol p) => switch (p) {
        TerminalProtocol.ssh => t.accent,
        TerminalProtocol.telnet => t.warn,
        TerminalProtocol.serial => t.violet,
        TerminalProtocol.local => t.ok,
      };

  @override
  Widget build(BuildContext context) {
    final t = NetPulseTokens.of(context);
    final ctrl = AppScope.of(context);
    final tab = _tab;

    return LayoutBuilder(
      builder: (context, c) {
        final isDesktop = c.maxWidth >= 900;
        final isMobile = c.maxWidth < 600;
        final pad = isMobile ? 8.0 : 12.0;

        return Padding(
          padding: EdgeInsets.fromLTRB(pad, isDesktop ? 10 : 6, pad, pad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isDesktop) ...[
                _buildDesktopHeader(t, ctrl),
                const SizedBox(height: 8),
              ],
              _buildTabBar(t),
              const SizedBox(height: 6),
              _buildQuickConnectBar(t, tab, isMobile),
              if (tab.profile.protocol == TerminalProtocol.telnet) ...[
                const SizedBox(height: 6),
                const NpBanner(
                  tone: NpTone.warn,
                  icon: Icons.lock_open_rounded,
                  message: 'Telnet 为明文协议 · 仅限内网/带外管理（账号与命令不加密传输）。',
                ),
              ],
              if (tab.profile.protocol == TerminalProtocol.serial && !SerialTransport.isSupportedPlatform) ...[
                const SizedBox(height: 6),
                NpBanner(
                  tone: NpTone.warn,
                  icon: Icons.usb_off_rounded,
                  message: SerialTransport.unsupportedReason,
                ),
              ],
              if (tab.profile.protocol == TerminalProtocol.local && PlatformInfo.isWindows) ...[
                const SizedBox(height: 6),
                const NpBanner(
                  tone: NpTone.muted,
                  icon: Icons.terminal_rounded,
                  message: 'Windows 本地 Shell 为轻量 stdio 管道模式（未内置 ConPTY），适合常规命令与脚本，不支持 vim/top 等全屏交互程序。',
                ),
              ],
              const SizedBox(height: 8),
              if (isDesktop)
                Expanded(child: _buildDesktopBody(t, tab))
              else ...[
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: NpSegmented<String>(
                    value: _mobilePane,
                    items: const [
                      ('term', '终端'),
                      ('sessions', '会话'),
                      ('sftp', '文件'),
                      ('monitor', '状态'),
                      ('buttons', '按钮'),
                    ],
                    onChanged: (v) {
                      setState(() => _mobilePane = v);
                      if (v == 'sftp' && tab.isConnected && tab.sftp != null && tab.sftpEntries.isEmpty) {
                        unawaited(_loadSftp(tab, resolveHome: true));
                      }
                    },
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: switch (_mobilePane) {
                    'sessions' => _buildSessionsPane(t),
                    'sftp' => _buildSftpPane(t, tab),
                    'monitor' => _buildMonitorPane(t, tab),
                    'buttons' => _buildButtonsPane(t, tab),
                    _ => _buildTerminalColumn(t, tab, isMobile: true),
                  },
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  void _setSplitMode(String mode) {
    setState(() {
      if (mode != 'single' && _tabs.length < 2) {
        final prevActive = _activeIdx;
        final seq = _tabSeq++;
        final newTab = _TermTab(id: 'tab_$seq', profile: TerminalSessionProfile(id: 'tmp_$seq', name: '新会话'));
        _bindTerminalCallbacks(newTab);
        _writeWelcome(newTab);
        _tabs.add(newTab);
        _activeIdx = prevActive;
        _secondaryIdx = _tabs.length - 1;
      } else if (mode != 'single' && _secondaryIdx == _activeIdx) {
        _secondaryIdx = (_activeIdx + 1) % _tabs.length;
      }
      _splitMode = mode;
    });
  }

  void _openBatchExec() {
    unawaited(showBatchExecDialog(
      context,
      tabs: _tabs
          .map((e) => (
                id: e.id,
                label: e.title,
                ssh: (e.isConnected && e.transport is SshTransport) ? (e.transport as SshTransport).client : null,
                protocol: e.profile.protocol,
              ))
          .toList(),
    ));
  }

  Future<void> _sendBroadcastCommand(_TermTab focusedTab) async {
    final raw = _broadcastCtrl.text;
    if (raw.isEmpty) return;
    final targets = _broadcastAll
        ? _tabs.where((e) => e.isConnected && (_broadcastTabIds.isEmpty || _broadcastTabIds.contains(e.id))).toList()
        : (focusedTab.isConnected ? [focusedTab] : <_TermTab>[]);
    if (targets.isEmpty) {
      showNotice(context, '没有可发送的已连接标签');
      return;
    }
    if (_broadcastAll) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final t = NetPulseTokens.of(ctx);
          return AlertDialog(
            backgroundColor: t.surface,
            title: Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: t.err, size: 20),
                const SizedBox(width: 6),
                Text('确认广播命令', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.err)),
              ],
            ),
            content: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('即将向 ${targets.length} 个已连接终端同时发送：', style: TextStyle(fontSize: 12.5, color: t.ink2)),
                  const SizedBox(height: 6),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: t.errSoft, borderRadius: BorderRadius.circular(8)),
                    child: Text(raw, style: monoText(ctx, size: 12, color: t.err)),
                  ),
                  const SizedBox(height: 8),
                  Text('目标：${targets.map((e) => e.title).join('、')}', style: TextStyle(fontSize: 11.5, color: t.muted)),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
              NpCtaButton(label: '确认广播', height: 34, onPressed: () => Navigator.of(ctx).pop(true)),
            ],
          );
        },
      );
      if (ok != true || !mounted) return;
    }
    for (final target in targets) {
      final eol = (target.profile.protocol == TerminalProtocol.ssh ||
              target.profile.protocol == TerminalProtocol.local)
          ? '\r'
          : switch (target.profile.lineEnding) {
              'lf' => '\n',
              'crlf' => '\r\n',
              _ => '\r',
            };
      target.transport?.write(target.codec.encode('$raw$eol'));
    }
    _broadcastCtrl.clear();
  }

  Widget _buildDesktopHeader(NetPulseTokens t, AppController ctrl) {
    return Row(
      children: [
        InkWell(
          onTap: ctrl.closeActiveTool,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: t.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: t.border),
            ),
            child: Icon(Icons.arrow_back_rounded, size: 17, color: t.ink),
          ),
        ),
        const SizedBox(width: 10),
        Text('全协议终端', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: t.ink)),
        const SizedBox(width: 8),
        Text('SSH · Telnet · Serial', style: TextStyle(fontSize: 12.5, color: t.muted)),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _miniToggle(t, '单屏', _splitMode == 'single', () => _setSplitMode('single')),
                  const SizedBox(width: 4),
                  _miniToggle(t, '左右', _splitMode == 'h', () => _setSplitMode('h')),
                  const SizedBox(width: 4),
                  _miniToggle(t, '上下', _splitMode == 'v', () => _setSplitMode('v')),
                  const SizedBox(width: 8),
                  NpGhostButton(label: '巡检', icon: Icons.playlist_play_rounded, height: 30, onPressed: _openBatchExec),
                  const SizedBox(width: 6),
                  NpGhostButton(
                    label: '广播',
                    icon: Icons.campaign_outlined,
                    height: 30,
                    active: _showBroadcast,
                    onPressed: () => setState(() => _showBroadcast = !_showBroadcast),
                  ),
                  if (PlatformInfo.isWindows) ...[
                    const SizedBox(width: 6),
                    NpGhostButton(
                      label: 'RDP',
                      icon: Icons.desktop_windows_outlined,
                      height: 30,
                      onPressed: () => unawaited(showMstscDialog(context, initialHost: _tab.hostCtrl.text.trim())),
                    ),
                  ],
                  const SizedBox(width: 6),
                  NpGhostButton(
                    label: _showLeft ? '隐藏侧栏' : '侧栏',
                    icon: Icons.view_sidebar_outlined,
                    height: 30,
                    active: _showLeft,
                    onPressed: () => setState(() => _showLeft = !_showLeft),
                  ),
                  const SizedBox(width: 6),
                  NpGhostButton(
                    label: _showBottom ? '隐藏底栏' : '底栏',
                    icon: Icons.horizontal_split_rounded,
                    height: 30,
                    active: _showBottom,
                    onPressed: () => setState(() => _showBottom = !_showBottom),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildTabBar(NetPulseTokens t) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var i = 0; i < _tabs.length; i++) ...[
            Builder(builder: (_) {
              final item = _tabs[i];
              final active = i == _activeIdx;
              final dotColor = item.isConnected
                  ? t.ok
                  : (item.isConnecting ? t.warn : (item.status == 'error' ? t.err : _protoColor(t, item.profile.protocol)));
              return GestureDetector(
                onTap: () => setState(() => _activeIdx = i),
                child: Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: active ? t.surface : t.surface2,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: active ? t.accentBorder : t.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(width: 7, height: 7, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 130),
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                            color: active ? t.ink : t.muted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: () => unawaited(_closeTab(i)),
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.all(2),
                          child: Icon(Icons.close_rounded, size: 13, color: t.muted),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
          _iconBtn(t, Icons.add_rounded, '新建标签', () => _addTab()),
          const SizedBox(width: 4),
          _iconBtn(t, Icons.copy_all_rounded, '克隆当前标签', () {
            _syncProfileFromInputs(_tab);
            _addTab(profile: _tab.profile);
          }),
        ],
      ),
    );
  }

  Widget _buildQuickConnectBar(NetPulseTokens t, _TermTab tab, bool isMobile) {
    final proto = tab.profile.protocol;
    final portItems = <(String, String)>[
      for (final p in _serialPorts) (p.path, p.displayName),
      if (tab.profile.serialPath.isNotEmpty && !_serialPorts.any((p) => p.path == tab.profile.serialPath))
        (tab.profile.serialPath, tab.profile.serialPath),
      if (_serialPorts.isEmpty && tab.profile.serialPath.isEmpty) ('', '未检测到串口'),
    ];
    final currentPort = portItems.any((e) => e.$1 == tab.profile.serialPath) ? tab.profile.serialPath : portItems.first.$1;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: NpSegmented<TerminalProtocol>(
              value: proto,
              items: [
                const (TerminalProtocol.ssh, 'SSH'),
                const (TerminalProtocol.telnet, 'Telnet'),
                const (TerminalProtocol.serial, 'Serial'),
                if (PlatformInfo.isDesktop) const (TerminalProtocol.local, '本地'),
              ],
              onChanged: (next) {
                if (next == proto) return;
                setState(() {
                  var nextSerial = tab.profile.serialPath;
                  if (next == TerminalProtocol.local) {
                    final shells = LocalShellTransport.availableShells();
                    if (!LocalShellTransport.isAllowedShell(nextSerial) && shells.isNotEmpty) {
                      nextSerial = shells.first.$1;
                    }
                  } else if (proto == TerminalProtocol.local) {
                    nextSerial = '';
                  }
                  tab.profile = tab.profile.copyWith(
                    protocol: next,
                    port: next.defaultPort,
                    serialPath: nextSerial,
                  );
                  if (next != TerminalProtocol.serial && next != TerminalProtocol.local) {
                    tab.portCtrl.text = '${next.defaultPort}';
                  }
                });
                if (next == TerminalProtocol.serial && _serialPorts.isEmpty) {
                  unawaited(_refreshSerialPorts());
                }
              },
            ),
          ),
          if (proto == TerminalProtocol.local) ...[
            Builder(builder: (_) {
              final shells = LocalShellTransport.availableShells();
              final currentShell = shells.any((e) => e.$1 == tab.profile.serialPath)
                  ? tab.profile.serialPath
                  : (shells.isNotEmpty ? shells.first.$1 : '');
              return NpDropdown<String>(
                value: currentShell,
                height: 36,
                mono: true,
                items: shells.isEmpty ? const [('', '当前平台不支持')] : shells,
                onChanged: (v) => setState(() => tab.profile = tab.profile.copyWith(serialPath: v)),
              );
            }),
          ] else if (proto != TerminalProtocol.serial) ...[
            SizedBox(
              width: isMobile ? 160 : 190,
              height: 36,
              child: TextField(
                controller: tab.hostCtrl,
                style: monoText(context, size: 12.5),
                decoration: const InputDecoration(
                  hintText: '主机 / IP (10.0.0.1)',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                ),
                onSubmitted: (_) => unawaited(_connect(tab)),
              ),
            ),
            SizedBox(
              width: 68,
              height: 36,
              child: TextField(
                controller: tab.portCtrl,
                keyboardType: TextInputType.number,
                style: monoText(context, size: 12.5),
                decoration: const InputDecoration(
                  hintText: '端口',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                ),
              ),
            ),
            if (proto == TerminalProtocol.ssh)
              SizedBox(
                width: 98,
                height: 36,
                child: TextField(
                  controller: tab.userCtrl,
                  style: monoText(context, size: 12.5),
                  decoration: const InputDecoration(
                    hintText: '用户名',
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 9),
                  ),
                ),
              ),
          ] else ...[
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: NpDropdown<String>(
                value: currentPort,
                height: 36,
                mono: true,
                items: portItems,
                onChanged: (v) {
                  SerialPortInfo? info;
                  for (final p in _serialPorts) {
                    if (p.path == v) info = p;
                  }
                  setState(() {
                    tab.profile = tab.profile.copyWith(serialPath: v);
                    tab.selectedSerialDeviceId = info?.deviceId;
                  });
                },
              ),
            ),
            _iconBtn(t, Icons.refresh_rounded, '刷新串口', _serialLoading ? null : () => unawaited(_refreshSerialPorts())),
            NpFilterChip(
              label: '9600',
              mono: true,
              selected: tab.profile.baudRate == 9600 && tab.profile.dataBits == 8 && tab.profile.parity == 'none',
              onTap: () => setState(() => tab.profile = tab.profile.copyWith(baudRate: 9600, dataBits: 8, parity: 'none', stopBits: '1')),
            ),
            NpFilterChip(
              label: '115200',
              mono: true,
              selected: tab.profile.baudRate == 115200 && tab.profile.dataBits == 8 && tab.profile.parity == 'none',
              onTap: () => setState(() => tab.profile = tab.profile.copyWith(baudRate: 115200, dataBits: 8, parity: 'none', stopBits: '1')),
            ),
            NpGhostButton(
              label: '参数',
              icon: Icons.tune_rounded,
              height: 34,
              onPressed: () async {
                final updated = await showSerialConfigDialog(context, tab.profile);
                if (updated != null && mounted) {
                  setState(() {
                    tab.profile = updated;
                    tab.codec.charset = updated.charset;
                  });
                }
              },
            ),
          ],
          if (tab.isConnected)
            NpGhostButton(
              label: (proto == TerminalProtocol.serial || proto == TerminalProtocol.local) ? '关闭' : '断开',
              icon: Icons.link_off_rounded,
              height: 34,
              onPressed: () => unawaited(_disconnect(tab)),
            )
          else
            NpCtaButton(
              label: proto == TerminalProtocol.serial
                  ? '打开'
                  : (proto == TerminalProtocol.local ? '启动' : '连接'),
              icon: Icons.play_arrow_rounded,
              height: 34,
              loading: tab.isConnecting,
              onPressed: () => unawaited(_connect(tab)),
            ),
          NpGhostButton(
            label: '保存',
            icon: Icons.bookmark_add_outlined,
            height: 34,
            onPressed: () => unawaited(_saveCurrentProfile(tab)),
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopBody(NetPulseTokens t, _TermTab tab) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_showLeft) ...[
          SizedBox(
            width: 248,
            child: Column(
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: NpSegmented<String>(
                    value: _leftPane,
                    items: const [('sessions', '会话'), ('monitor', '监控')],
                    onChanged: (v) => setState(() => _leftPane = v),
                  ),
                ),
                const SizedBox(height: 6),
                Expanded(
                  child: _leftPane == 'monitor' ? _buildMonitorPane(t, tab) : _buildSessionsPane(t),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: _buildTerminalArea(t, tab)),
              if (_showBottom) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 204,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: NpSegmented<String>(
                          value: _bottomPane,
                          items: const [('buttons', '快捷按钮'), ('sftp', 'SFTP 文件')],
                          onChanged: (v) {
                            setState(() => _bottomPane = v);
                            if (v == 'sftp' && tab.isConnected && tab.sftp != null && tab.sftpEntries.isEmpty) {
                              unawaited(_loadSftp(tab, resolveHome: true));
                            }
                          },
                        ),
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: _bottomPane == 'sftp' ? _buildSftpPane(t, tab) : _buildButtonsPane(t, tab),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTerminalArea(NetPulseTokens t, _TermTab primaryTab) {
    if (_splitMode == 'single' || _tabs.length < 2) {
      return _buildTerminalColumn(t, primaryTab, isMobile: false);
    }
    var secIdx = _secondaryIdx.clamp(0, _tabs.length - 1);
    if (secIdx == _activeIdx) secIdx = (_activeIdx + 1) % _tabs.length;
    final secTab = _tabs[secIdx];
    final first = Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) => setState(() {}),
        child: _buildTerminalColumn(t, primaryTab, isMobile: false, focused: true),
      ),
    );
    final second = Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) {
          setState(() {
            final old = _activeIdx;
            _activeIdx = secIdx;
            _secondaryIdx = old;
          });
        },
        child: _buildTerminalColumn(t, secTab, isMobile: false, focused: false),
      ),
    );
    if (_splitMode == 'v') {
      return Column(children: [first, const SizedBox(height: 6), second]);
    }
    return Row(children: [first, const SizedBox(width: 6), second]);
  }

  Widget _buildTerminalColumn(NetPulseTokens t, _TermTab tab, {required bool isMobile, bool focused = true}) {
    final ctrl = AppScope.of(context);
    final sshTr = tab.transport is SshTransport ? tab.transport as SshTransport : null;
    final tone = tab.isConnected
        ? NpTone.ok
        : (tab.isConnecting ? NpTone.warn : (tab.status == 'error' ? NpTone.err : NpTone.muted));
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: (!isMobile && _splitMode != 'single' && focused) ? t.accentBorder : t.border,
          width: (!isMobile && _splitMode != 'single' && focused) ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  NpPill(tab.statusMessage, tone: tone, dot: true),
                  if (tab.status == 'error' || tab.status == 'disconnected') ...[
                    const SizedBox(width: 4),
                    _miniToggle(t, '重试', true, () => unawaited(_connect(tab))),
                  ],
                  const SizedBox(width: 8),
                  NpDropdown<TerminalCharset>(
                    value: tab.codec.charset,
                    height: 28,
                    mono: true,
                    items: [for (final c in TerminalCharset.values) (c, c.label)],
                    onChanged: (c) => setState(() {
                      tab.codec.charset = c;
                      tab.profile = tab.profile.copyWith(charset: c);
                    }),
                  ),
                  const SizedBox(width: 6),
                  _miniToggle(t, '高亮', tab.highlightEnabled, () => setState(() => tab.highlightEnabled = !tab.highlightEnabled)),
                  const SizedBox(width: 2),
                  _miniToggle(t, '规则', false, () => unawaited(_editHighlightRules())),
                  const SizedBox(width: 4),
                  _miniToggle(t, '时间戳', tab.timestampsEnabled, () => setState(() => tab.timestampsEnabled = !tab.timestampsEnabled)),
                  const SizedBox(width: 4),
                  _miniToggle(
                    t,
                    tab.commandHistory.isEmpty ? '历史' : '历史(${tab.commandHistory.length})',
                    tab.showHistoryBar,
                    () => setState(() => tab.showHistoryBar = !tab.showHistoryBar),
                  ),
                  const SizedBox(width: 4),
                  _miniToggle(t, '搜索', _showSearch, () {
                    setState(() => _showSearch = !_showSearch);
                    if (!_showSearch) tab.clearSearchHighlights();
                  }),
                  const SizedBox(width: 4),
                  _miniToggle(t, '慢粘贴', tab.slowPasting, () => unawaited(_startSlowPaste(tab))),
                  const SizedBox(width: 4),
                  _miniToggle(t, tab.logRecorder != null ? '停止录制' : '日志', tab.logRecorder != null, () => unawaited(_toggleLogging(tab))),
                  const SizedBox(width: 4),
                  _miniToggle(t, tab.profile.backspaceAsBs ? 'BS' : 'DEL', tab.profile.backspaceAsBs, () {
                    setState(() => tab.profile = tab.profile.copyWith(backspaceAsBs: !tab.profile.backspaceAsBs));
                  }),
                  if (tab.profile.protocol == TerminalProtocol.serial) ...[
                    const SizedBox(width: 4),
                    _miniToggle(t, 'Hex', tab.hexMode, () => setState(() => tab.hexMode = !tab.hexMode)),
                    if (tab.isConnected && tab.transport != null) ...[
                      const SizedBox(width: 4),
                      _miniToggle(t, 'X/Ymodem', tab.fileTransferActive, () => unawaited(_openXmodem(tab))),
                    ],
                  ],
                  if (tab.caps.supportsBreak) ...[
                    const SizedBox(width: 4),
                    _miniToggle(t, 'BREAK', false, () => unawaited(tab.transport?.sendBreak())),
                  ],
                  if (tab.caps.supportsDtrRts) ...[
                    const SizedBox(width: 4),
                    _miniToggle(t, 'DTR', tab.dtr, () {
                      setState(() => tab.dtr = !tab.dtr);
                      unawaited(tab.transport?.setDtrRts(dtr: tab.dtr));
                    }),
                    const SizedBox(width: 4),
                    _miniToggle(t, 'RTS', tab.rts, () {
                      setState(() => tab.rts = !tab.rts);
                      unawaited(tab.transport?.setDtrRts(rts: tab.rts));
                    }),
                  ],
                  const SizedBox(width: 4),
                  _miniToggle(t, '复制', false, () {
                    final sel = tab.controller.selection;
                    final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
                    unawaited(copyWithToast(context, text, label: sel != null ? '已复制选中文本' : '已复制终端缓冲'));
                  }),
                  const SizedBox(width: 4),
                  PopupMenuButton<bool>(
                    tooltip: '送入配置 Diff',
                    onSelected: (asBefore) {
                      final sel = tab.controller.selection;
                      final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
                      ctrl.sendToConfigDiff(asBefore: asBefore, text: text);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: true, child: Text('送入 Diff (A 变更前)', style: TextStyle(fontSize: 12.5))),
                      PopupMenuItem(value: false, child: Text('送入 Diff (B 变更后)', style: TextStyle(fontSize: 12.5))),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: t.surface2,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: t.border),
                      ),
                      child: Text('送Diff', style: TextStyle(fontSize: 11.5, color: t.ink2)),
                    ),
                  ),
                  if (sshTr != null && tab.isConnected) ...[
                    const SizedBox(width: 4),
                    _miniToggle(
                      t,
                      sshTr.tunnels.isEmpty ? '隧道' : '隧道(${sshTr.tunnels.length})',
                      sshTr.tunnels.isNotEmpty,
                      () async {
                        await showSshTunnelsDialog(context, transport: sshTr);
                        if (mounted) setState(() {});
                      },
                    ),
                    const SizedBox(width: 4),
                    _miniToggle(t, '打流', false, () {
                      unawaited(showRemoteBenchDialog(
                        context,
                        transport: sshTr,
                        host: tab.profile.host,
                        existing: ctrl.activeRemoteBench?.host == tab.profile.host ? ctrl.activeRemoteBench : null,
                        onChanged: (info) => ctrl.activeRemoteBench = info,
                        onOpenSpeedtest: (info) => ctrl.openBenchTarget(
                          engine: info.engine,
                          host: info.host,
                          port: info.port,
                          token: info.token,
                        ),
                      ));
                    }),
                  ],
                  if (isMobile) ...[
                    const SizedBox(width: 4),
                    _miniToggle(t, '巡检', false, _openBatchExec),
                    const SizedBox(width: 4),
                    _miniToggle(t, '广播', _showBroadcast, () => setState(() => _showBroadcast = !_showBroadcast)),
                  ],
                  const SizedBox(width: 4),
                  _miniToggle(t, '快照', false, () => unawaited(_captureSnapshot(tab))),
                  const SizedBox(width: 4),
                  _miniToggle(t, '到底', false, () {
                    if (tab.scrollController.hasClients) {
                      tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
                    }
                  }),
                  const SizedBox(width: 4),
                  _miniToggle(t, '清屏', false, () {
                    tab.terminal.buffer.clear();
                    tab.terminal.buffer.setCursor(0, 0);
                  }),
                ],
              ),
            ),
          ),
          if (_showSearch)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              color: t.surface2,
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 30,
                      child: TextField(
                        controller: _searchCtrl,
                        style: monoText(context, size: 12),
                        decoration: const InputDecoration(
                          hintText: '搜索终端缓冲…',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                        ),
                        onSubmitted: (v) => _runSearch(tab, v),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    tab.searchMatchLines.isEmpty ? '0 处' : '${tab.searchIndex + 1}/${tab.searchMatchLines.length}',
                    style: monoText(context, size: 11.5, color: t.muted),
                  ),
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: tab.searchMatchLines.isEmpty
                        ? null
                        : () {
                            setState(() {
                              tab.searchIndex = (tab.searchIndex - 1 + tab.searchMatchLines.length) % tab.searchMatchLines.length;
                            });
                            _jumpSearch(tab);
                          },
                  ),
                  IconButton(
                    icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 18),
                    visualDensity: VisualDensity.compact,
                    onPressed: tab.searchMatchLines.isEmpty
                        ? null
                        : () {
                            setState(() {
                              tab.searchIndex = (tab.searchIndex + 1) % tab.searchMatchLines.length;
                            });
                            _jumpSearch(tab);
                          },
                  ),
                  IconButton(
                    icon: const Icon(Icons.search_rounded, size: 17),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _runSearch(tab, _searchCtrl.text),
                  ),
                ],
              ),
            ),
          if (tab.slowPasting)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              color: t.warnSoft,
              child: Row(
                children: [
                  Icon(Icons.schedule_send_rounded, size: 14, color: t.warn),
                  const SizedBox(width: 6),
                  Expanded(child: Text('慢粘贴进行中：${tab.slowPasteProgress}', style: TextStyle(fontSize: 12, color: t.ink))),
                  TextButton(
                    onPressed: () => setState(() => tab.slowPasteCancel = true),
                    child: Text('中止', style: TextStyle(color: t.err, fontSize: 12)),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => tab.inputKey.currentState?.requestKeyboard(),
              child: Container(
                color: kNetPulseTerminalTheme.background,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: MediaQuery.removePadding(
                  context: context,
                  removeTop: true,
                  removeBottom: true,
                  removeLeft: true,
                  removeRight: true,
                  child: LayoutBuilder(
                    builder: (context, tc) {
                      final style = buildTerminalStyle();
                      final cellH = measureTerminalCellHeight(context, style);
                      final maxH = tc.maxHeight.isFinite ? tc.maxHeight : 200.0;
                      final rows = cellH > 0 ? math.max(1, maxH ~/ cellH) : 1;
                      final snappedH = cellH > 0 ? math.min(maxH, rows * cellH + 0.25) : maxH;
                      return Align(
                        alignment: Alignment.topLeft,
                        child: SizedBox(
                          width: tc.maxWidth,
                          height: snappedH,
                          child: ClipRect(
                            child: NpTerminalInput(
                              key: tab.inputKey,
                              terminal: tab.terminal,
                              controller: tab.controller,
                              focusNode: tab.focusNode,
                              terminalViewKey: tab.viewKey,
                              isConnected: tab.isConnected,
                              onSwitchTab: (idx) {
                                if (idx >= 0 && idx < _tabs.length && idx != _activeIdx) {
                                  setState(() => _activeIdx = idx);
                                  _tabs[idx].focusNode.requestFocus();
                                }
                              },
                              onScrollToBottom: () {
                                if (tab.scrollController.hasClients) {
                                  tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
                                }
                              },
                              child: TerminalView(
                                tab.terminal,
                                key: tab.viewKey,
                                controller: tab.controller,
                                scrollController: tab.scrollController,
                                focusNode: tab.focusNode,
                                theme: kNetPulseTerminalTheme,
                                textStyle: style,
                                padding: EdgeInsets.zero,
                                hardwareKeyboardOnly: true,
                                readOnly: true,
                                autofocus: false,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          if (tab.showHistoryBar && focused) _buildHistoryBar(t, tab),
          if (_showBroadcast && focused) _buildBroadcastBar(t, tab),
          if (isMobile) _buildMobileKeyBar(t, tab),
        ],
      ),
    );
  }

  Widget _buildHistoryBar(NetPulseTokens t, _TermTab tab) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: t.surface2,
        border: Border(top: BorderSide(color: t.border)),
      ),
      child: Row(
        children: [
          Icon(Icons.history_rounded, size: 14, color: t.muted),
          const SizedBox(width: 6),
          if (tab.commandHistory.isEmpty)
            Expanded(
              child: Text(
                '暂无命令历史（仅当前标签内存保存，自动跳过密码提示输入）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: t.muted),
              ),
            )
          else
            Expanded(
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: tab.commandHistory.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final cmd = tab.commandHistory[i];
                  return Tooltip(
                    message: '点击填入命令行（不自动回车）：$cmd',
                    child: InkWell(
                      onTap: () {
                        if (!tab.isConnected) return;
                        tab.terminal.textInput(cmd);
                        tab.focusNode.requestFocus();
                      },
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: t.border),
                        ),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 220),
                          child: Text(
                            cmd,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: kMonoStyle.copyWith(fontSize: 11, color: t.ink2),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          if (tab.commandHistory.isNotEmpty)
            InkWell(
              onTap: () => setState(() => tab.commandHistory.clear()),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                child: Text('清空', style: TextStyle(fontSize: 11, color: t.muted)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBroadcastBar(NetPulseTokens t, _TermTab tab) {
    final connected = _tabs.where((e) => e.isConnected).toList();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: _broadcastAll ? t.errSoft : t.surface2,
        border: Border.all(color: _broadcastAll ? t.err : t.border, width: _broadcastAll ? 1.5 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _miniToggle(t, _broadcastAll ? '广播全部已选' : '仅当前', _broadcastAll, () {
                setState(() => _broadcastAll = !_broadcastAll);
              }),
              const SizedBox(width: 6),
              Expanded(
                child: SizedBox(
                  height: 30,
                  child: TextField(
                    controller: _broadcastCtrl,
                    style: monoText(context, size: 12),
                    decoration: InputDecoration(
                      hintText: _broadcastAll ? '危险：广播至多台终端（发送前将二次确认）' : '输入命令回车发送至当前标签…',
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    onSubmitted: (_) => unawaited(_sendBroadcastCommand(tab)),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              NpGhostButton(
                label: '发送',
                height: 30,
                onPressed: () => unawaited(_sendBroadcastCommand(tab)),
              ),
            ],
          ),
          if (_broadcastAll && connected.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final item in connected)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: _miniToggle(
                          t,
                          item.title,
                          _broadcastTabIds.isEmpty || _broadcastTabIds.contains(item.id),
                          () => setState(() {
                            if (_broadcastTabIds.isEmpty) {
                              _broadcastTabIds.addAll(connected.map((e) => e.id));
                            }
                            if (!_broadcastTabIds.remove(item.id)) {
                              _broadcastTabIds.add(item.id);
                            }
                          }),
                        ),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMobileKeyBar(NetPulseTokens t, _TermTab tab) {
    Widget k(String label, {bool active = false, required VoidCallback onTap}) => Padding(
          padding: const EdgeInsets.only(right: 5),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: active ? t.accentSoft : t.surface2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: active ? t.accentBorder : t.border),
              ),
              child: Text(label, style: monoText(context, size: 11.5, color: active ? t.accent : t.ink)),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
      decoration: BoxDecoration(color: t.surface, border: Border(top: BorderSide(color: t.border))),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            k('ESC', onTap: () => tab.terminal.keyInput(TerminalKey.escape)),
            k('TAB', onTap: () => tab.terminal.keyInput(TerminalKey.tab)),
            k('CTRL', active: tab.ctrlMod, onTap: () => setState(() => tab.ctrlMod = !tab.ctrlMod)),
            k('ALT', active: tab.altMod, onTap: () => setState(() => tab.altMod = !tab.altMod)),
            k('^C', onTap: () => tab.transport?.write(Uint8List.fromList([0x03]))),
            k('↑', onTap: () => tab.terminal.keyInput(TerminalKey.arrowUp)),
            k('↓', onTap: () => tab.terminal.keyInput(TerminalKey.arrowDown)),
            k('←', onTap: () => tab.terminal.keyInput(TerminalKey.arrowLeft)),
            k('→', onTap: () => tab.terminal.keyInput(TerminalKey.arrowRight)),
            k('|', onTap: () => tab.terminal.textInput('|')),
            k('/', onTap: () => tab.terminal.textInput('/')),
            k('~', onTap: () => tab.terminal.textInput('~')),
            if (tab.caps.supportsBreak) k('BRK', onTap: () => unawaited(tab.transport?.sendBreak())),
          ],
        ),
      ),
    );
  }

  Widget _buildSessionsPane(NetPulseTokens t) {
    final unlocked = CredentialVault.instance.isUnlocked;
    final q = _sessionFilterCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _savedProfiles
        : _savedProfiles.where((p) => '${p.name} ${p.group} ${p.endpointLabel}'.toLowerCase().contains(q)).toList();
    final grouped = <String, List<TerminalSessionProfile>>{};
    for (final p in filtered) {
      grouped.putIfAbsent(p.group, () => []).add(p);
    }

    return NpCard(
      padding: const EdgeInsets.all(10),
      radius: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () async {
                    final changed = await showVaultDialog(context, hasVault: _hasVault);
                    if (changed && mounted) {
                      _hasVault = await CredentialVault.instance.hasVault();
                      setState(() {});
                    }
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: unlocked ? t.okSoft : t.surface2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: unlocked ? t.okBorder : t.border),
                    ),
                    child: Row(
                      children: [
                        Icon(unlocked ? Icons.lock_open_rounded : Icons.lock_outline_rounded,
                            size: 14, color: unlocked ? t.ok : t.muted),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            unlocked ? '凭据库已解锁' : (_hasVault ? '解锁凭据库' : '创建凭据库'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: unlocked ? t.ok : t.ink2),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              _iconBtn(t, Icons.file_download_outlined, '导出会话 JSON（不含密钥）', () {
                final json = TerminalStore.exportProfilesJson(_savedProfiles);
                unawaited(copyWithToast(context, json, label: '已复制会话 JSON（已剔除所有密码/私钥）'));
              }),
              _iconBtn(t, Icons.file_upload_outlined, '导入会话 JSON', () async {
                final list = await showImportSessionsDialog(context);
                if (list == null || list.isEmpty) return;
                final next = List<TerminalSessionProfile>.from(_savedProfiles);
                for (final p in list) {
                  final id = p.id.isEmpty ? 'imp_${DateTime.now().microsecondsSinceEpoch}' : p.id;
                  final idx = next.indexWhere((x) => x.id == id);
                  final clean = p.copyWith(id: id, hasSavedSecret: false);
                  if (idx >= 0) {
                    next[idx] = clean;
                  } else {
                    next.add(clean);
                  }
                }
                await TerminalStore.saveProfiles(next);
                if (mounted) {
                  setState(() => _savedProfiles = next);
                  showNotice(context, '已导入 ${list.length} 个会话');
                }
              }),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 32,
            child: TextField(
              controller: _sessionFilterCtrl,
              onChanged: (_) => setState(() {}),
              style: TextStyle(fontSize: 12, color: t.ink),
              decoration: const InputDecoration(
                hintText: '筛选已保存会话…',
                prefixIcon: Icon(Icons.search_rounded, size: 15),
                isDense: true,
                contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      '暂无已保存会话\n填写主机后点「保存」即可归档',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: t.muted, height: 1.5),
                    ),
                  )
                : ListView(
                    children: [
                      for (final entry in grouped.entries) ...[
                        Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 4),
                          child: Text(entry.key, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.muted)),
                        ),
                        for (final p in entry.value)
                          InkWell(
                            onTap: () {
                              final tNew = _addTab(profile: p);
                              setState(() => _mobilePane = 'term');
                              if (p.protocol == TerminalProtocol.serial && _serialPorts.isEmpty) {
                                unawaited(_refreshSerialPorts());
                              }
                              unawaited(_connect(tNew));
                            },
                            borderRadius: BorderRadius.circular(8),
                            child: Container(
                              margin: const EdgeInsets.only(bottom: 4),
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              decoration: BoxDecoration(
                                color: t.surface2,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(color: _protoColor(t, p.protocol), shape: BoxShape.circle),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: t.ink)),
                                        Text(p.endpointLabel, maxLines: 1, overflow: TextOverflow.ellipsis,
                                            style: monoText(context, size: 10.5, color: t.muted)),
                                      ],
                                    ),
                                  ),
                                  InkWell(
                                    onTap: () async {
                                      final next = _savedProfiles.where((x) => x.id != p.id).toList();
                                      await TerminalStore.saveProfiles(next);
                                      if (CredentialVault.instance.isUnlocked) {
                                        await CredentialVault.instance.removeSecret(p.id);
                                      }
                                      if (mounted) setState(() => _savedProfiles = next);
                                    },
                                    child: Icon(Icons.delete_outline_rounded, size: 15, color: t.muted),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildMonitorPane(NetPulseTokens t, _TermTab tab) {
    Widget body;
    if (tab.profile.protocol != TerminalProtocol.ssh) {
      body = Center(child: Text('仅 SSH 会话支持 Linux 实时监控', style: TextStyle(fontSize: 12, color: t.muted)));
    } else if (!tab.isConnected) {
      body = Center(child: Text('连接 SSH 后自动探测 Linux 指标', style: TextStyle(fontSize: 12, color: t.muted)));
    } else if (tab.monitorUnsupported) {
      body = Center(
        child: Text(
          '当前远端非 Linux 主机（如交换机/路由器）或未开放 /proc，已自动静默停用监控。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: t.muted, height: 1.45),
        ),
      );
    } else if (tab.snapshot == null) {
      body = const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)));
    } else {
      final s = tab.snapshot!;
      body = ListView(
        children: [
          Row(
            children: [
              Expanded(child: Text(s.osName, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.ink))),
              _iconBtn(
                t,
                tab.monitorPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                tab.monitorPaused ? '继续刷新' : '暂停刷新',
                () => setState(() => tab.monitorPaused = !tab.monitorPaused),
              ),
            ],
          ),
          if (s.kernel.isNotEmpty) Text(s.kernel, style: monoText(context, size: 10.5, color: t.muted)),
          const SizedBox(height: 6),
          _kvMini(t, '运行', s.uptimeText),
          _kvMini(t, '负载', s.loadAvg),
          const SizedBox(height: 8),
          _meterBar(t, 'CPU', s.cpuPct == null ? '采样中…' : '${s.cpuPct!.toStringAsFixed(1)}%', (s.cpuPct ?? 0) / 100.0, t.accent),
          const SizedBox(height: 6),
          _meterBar(
            t,
            '内存',
            '${(s.memUsedKb / 1024).round()}/${(s.memTotalKb / 1024).round()} MB',
            s.memPct / 100.0,
            s.memPct > 85 ? t.err : t.ok,
          ),
          if (s.swapTotalKb > 0) ...[
            const SizedBox(height: 6),
            _meterBar(t, 'Swap', '${s.swapPct.toStringAsFixed(0)}%', s.swapPct / 100.0, t.violet),
          ],
          if (s.disks.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('磁盘', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.muted)),
            const SizedBox(height: 4),
            for (final d in s.disks)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: _meterBar(t, d.mount, '${d.usedPct.toStringAsFixed(0)}%', d.usedPct / 100.0, d.usedPct > 85 ? t.err : t.warn),
              ),
          ],
          if (s.nics.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('网卡速率', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.muted)),
            const SizedBox(height: 4),
            for (final n in s.nics)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  children: [
                    Expanded(child: Text(n.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 11))),
                    Text(
                      n.rxMbps == null
                          ? '—'
                          : '↓${n.rxMbps!.toStringAsFixed(1)} ↑${(n.txMbps ?? 0).toStringAsFixed(1)}M',
                      style: monoText(context, size: 10.5, color: t.muted),
                    ),
                  ],
                ),
              ),
          ],
          if (s.topProcs.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Top 进程', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.muted)),
            const SizedBox(height: 4),
            for (final p in s.topProcs)
              Row(
                children: [
                  Expanded(child: Text(p.command, maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 10.5))),
                  Text('${p.cpuPct}%', style: monoText(context, size: 10.5, color: t.accent)),
                ],
              ),
          ],
          if (s.containers.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Docker 容器', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: t.muted)),
            const SizedBox(height: 4),
            for (final d in s.containers)
              Row(
                children: [
                  Expanded(child: Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: monoText(context, size: 10.5))),
                  Flexible(child: Text(d.status, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, color: t.muted))),
                ],
              ),
          ],
        ],
      );
    }
    return NpCard(padding: const EdgeInsets.all(10), radius: 12, child: body);
  }

  Widget _buildButtonsPane(NetPulseTokens t, _TermTab tab) {
    final groups = <String>{'全部', for (final b in _quickButtons) b.group}.toList();
    if (!groups.contains(_buttonGroup)) _buttonGroup = '全部';
    final visible = _buttonGroup == '全部'
        ? _quickButtons
        : _quickButtons.where((b) => b.group == _buttonGroup).toList();

    return NpCard(
      padding: const EdgeInsets.all(10),
      radius: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final g in groups)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: NpFilterChip(
                            label: g,
                            selected: g == _buttonGroup,
                            onTap: () => setState(() => _buttonGroup = g),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 6),
              NpGhostButton(
                label: '新增',
                icon: Icons.add_rounded,
                height: 30,
                onPressed: () async {
                  final btn = await showAddQuickButtonDialog(context);
                  if (btn == null) return;
                  final next = [..._quickButtons, btn];
                  await TerminalStore.saveQuickButtons(next);
                  if (mounted) setState(() => _quickButtons = next);
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final b in visible)
                    Tooltip(
                      message: '${b.group} · ${b.command}',
                      child: InkWell(
                        onTap: () => _sendQuickButton(tab, b),
                        onLongPress: b.id.startsWith('qb_')
                            ? () async {
                                final next = _quickButtons.where((x) => x.id != b.id).toList();
                                await TerminalStore.saveQuickButtons(next);
                                if (mounted) {
                                  setState(() => _quickButtons = next);
                                  showNotice(context, '已删除按钮「${b.label}」');
                                }
                              }
                            : null,
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          decoration: BoxDecoration(
                            color: t.surface2,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(b.label, style: TextStyle(fontSize: 12, color: t.ink)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSftpPane(NetPulseTokens t, _TermTab tab) {
    if (tab.profile.protocol != TerminalProtocol.ssh) {
      return NpCard(
        padding: const EdgeInsets.all(12),
        radius: 12,
        child: Center(child: Text('仅 SSH 会话支持 SFTP 文件管理', style: TextStyle(fontSize: 12.5, color: t.muted))),
      );
    }
    if (!tab.isConnected || tab.sftp == null) {
      return NpCard(
        padding: const EdgeInsets.all(12),
        radius: 12,
        child: Center(child: Text('连接 SSH 后即可浏览、上传与下载远端文件', style: TextStyle(fontSize: 12.5, color: t.muted))),
      );
    }
    return NpCard(
      padding: const EdgeInsets.all(8),
      radius: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _iconBtn(t, Icons.home_outlined, '主目录', () => unawaited(_loadSftp(tab, path: '/', resolveHome: true))),
              _iconBtn(t, Icons.arrow_upward_rounded, '上级目录', () => unawaited(_loadSftp(tab, path: SftpService.parentPath(tab.sftpPath)))),
              const SizedBox(width: 4),
              Expanded(
                child: SizedBox(
                  height: 30,
                  child: TextField(
                    controller: tab.sftpPathCtrl,
                    style: monoText(context, size: 11.5),
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    ),
                    onSubmitted: (v) => unawaited(_loadSftp(tab, path: v)),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              _iconBtn(t, Icons.refresh_rounded, '刷新', () => unawaited(_loadSftp(tab))),
              _iconBtn(t, tab.showHidden ? Icons.visibility_rounded : Icons.visibility_off_outlined, '显示/隐藏点文件', () {
                setState(() => tab.showHidden = !tab.showHidden);
                unawaited(_loadSftp(tab));
              }),
              _iconBtn(t, Icons.create_new_folder_outlined, '新建目录', () async {
                final name = await showTextPromptDialog(context, title: '新建目录', label: '目录名');
                if (name == null || name.isEmpty) return;
                try {
                  await tab.sftp!.mkdir(SftpService.joinPath(tab.sftpPath, name));
                  unawaited(_loadSftp(tab));
                } catch (e) {
                  if (mounted) showNotice(context, '创建失败：$e');
                }
              }),
              _iconBtn(t, Icons.upload_rounded, '上传文件（支持多选）', () => unawaited(_sftpUpload(tab))),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              '支持一次多选批量上传（为保持零额外原生插件，暂不含系统拖放上传）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: t.muted),
            ),
          ),
          if (tab.transfers.isNotEmpty)
            SizedBox(
              height: 26,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.only(top: 4),
                children: [
                  for (final tr in tab.transfers.take(3))
                    Container(
                      margin: const EdgeInsets.only(right: 6),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: tr.status == 'error' ? t.errSoft : (tr.status == 'done' ? t.okSoft : t.accentSoft),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${tr.direction == 'upload' ? '↑' : '↓'} ${tr.fileName} '
                            '${tr.status == 'running' ? '${(tr.progress * 100).round()}%' : (tr.status == 'done' ? '完成' : '失败')}',
                            style: TextStyle(fontSize: 10.5, color: t.ink),
                          ),
                          if (tr.status == 'running') ...[
                            const SizedBox(width: 4),
                            InkWell(
                              onTap: () => tab.cancelledTransfers.add(tr.id),
                              child: Icon(Icons.close_rounded, size: 12, color: t.err),
                            ),
                          ],
                        ],
                      ),
                    ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Expanded(
            child: tab.sftpLoading
                ? const Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)))
                : tab.sftpError != null
                    ? Center(child: Text(tab.sftpError!, style: TextStyle(fontSize: 12, color: t.err)))
                    : ListView.builder(
                        itemCount: tab.sftpEntries.length,
                        itemBuilder: (_, i) {
                          final e = tab.sftpEntries[i];
                          return InkWell(
                            onTap: e.isDirectory ? () => unawaited(_loadSftp(tab, path: e.fullPath)) : null,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                              child: Row(
                                children: [
                                  Icon(
                                    e.isDirectory
                                        ? Icons.folder_rounded
                                        : (e.isSymlink ? Icons.shortcut_rounded : Icons.description_outlined),
                                    size: 15,
                                    color: e.isDirectory ? t.warn : t.muted,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                                        style: monoText(context, size: 11.5)),
                                  ),
                                  if (e.modeOctal != null) ...[
                                    Text(e.modeOctal!, style: monoText(context, size: 10.5, color: t.muted)),
                                    const SizedBox(width: 8),
                                  ],
                                  SizedBox(
                                    width: 62,
                                    child: Text(
                                      e.isDirectory ? '目录' : formatBytes(e.size),
                                      textAlign: TextAlign.right,
                                      style: monoText(context, size: 10.5, color: t.muted),
                                    ),
                                  ),
                                  if (!e.isDirectory) ...[
                                    _iconBtn(t, Icons.edit_outlined, '在线编辑 (≤ 2 MB)', () async {
                                      try {
                                        final text = await tab.sftp!.readTextFile(e.fullPath);
                                        if (!mounted) return;
                                        final appCtrl = AppScope.of(context);
                                        final changed = await showSftpTextEditorDialog(
                                          context,
                                          sftp: tab.sftp!,
                                          remotePath: e.fullPath,
                                          initialText: text,
                                          onSendToDiff: (asBefore, content) =>
                                              appCtrl.sendToConfigDiff(asBefore: asBefore, text: content),
                                        );
                                        if (changed && mounted) unawaited(_loadSftp(tab));
                                      } catch (err) {
                                        if (mounted) {
                                          showNotice(context, '$err'.replaceFirst('FormatException: ', ''));
                                        }
                                      }
                                    }),
                                    _iconBtn(t, Icons.download_rounded, '下载', () => unawaited(_sftpDownload(tab, e))),
                                  ],
                                  PopupMenuButton<String>(
                                    icon: Icon(Icons.more_vert_rounded, size: 15, color: t.muted),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(minWidth: 110),
                                    onSelected: (act) async {
                                      try {
                                        if (act == 'copy_path') {
                                          await copyWithToast(context, e.fullPath, label: '已复制路径');
                                        } else if (act == 'rename') {
                                          final next = await showTextPromptDialog(context, title: '重命名', label: '新名称', initialValue: e.name);
                                          if (next == null || next.isEmpty || next == e.name) return;
                                          await tab.sftp!.rename(e.fullPath, SftpService.joinPath(tab.sftpPath, next));
                                          unawaited(_loadSftp(tab));
                                        } else if (act == 'chmod') {
                                          final modeStr = await showTextPromptDialog(
                                            context,
                                            title: '修改权限 (chmod)',
                                            label: '八进制权限',
                                            initialValue: e.modeOctal ?? '644',
                                            hint: '如 644 / 755',
                                          );
                                          if (modeStr == null || !RegExp(r'^[0-7]{3,4}$').hasMatch(modeStr)) return;
                                          await tab.sftp!.chmod(e.fullPath, int.parse(modeStr, radix: 8));
                                          unawaited(_loadSftp(tab));
                                        } else if (act == 'delete') {
                                          await tab.sftp!.delete(e);
                                          unawaited(_loadSftp(tab));
                                        }
                                      } catch (err) {
                                        if (mounted) showNotice(context, '操作失败：$err');
                                      }
                                    },
                                    itemBuilder: (_) => const [
                                      PopupMenuItem(value: 'copy_path', child: Text('复制路径', style: TextStyle(fontSize: 12.5))),
                                      PopupMenuItem(value: 'rename', child: Text('重命名', style: TextStyle(fontSize: 12.5))),
                                      PopupMenuItem(value: 'chmod', child: Text('修改权限', style: TextStyle(fontSize: 12.5))),
                                      PopupMenuItem(value: 'delete', child: Text('删除', style: TextStyle(fontSize: 12.5))),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _kvMini(NetPulseTokens t, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Row(
          children: [
            Text(label, style: TextStyle(fontSize: 11, color: t.muted)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(value, textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: monoText(context, size: 11, color: t.ink)),
            ),
          ],
        ),
      );

  Widget _meterBar(NetPulseTokens t, String label, String value, double ratio, Color color) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: t.ink2))),
              Text(value, style: monoText(context, size: 10.5, color: t.muted)),
            ],
          ),
          const SizedBox(height: 3),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio.clamp(0.0, 1.0),
              minHeight: 5,
              backgroundColor: t.surface2,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ],
      );

  Widget _miniToggle(NetPulseTokens t, String label, bool active, VoidCallback onTap) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: active ? t.accentSoft : t.surface2,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: active ? t.accentBorder : t.border),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 11.5, fontWeight: active ? FontWeight.w600 : FontWeight.w500, color: active ? t.accent : t.ink2),
          ),
        ),
      );

  Widget _iconBtn(NetPulseTokens t, IconData icon, String tooltip, VoidCallback? onTap) => Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Icon(icon, size: 16, color: onTap == null ? t.muted.withValues(alpha: 0.4) : t.ink2),
          ),
        ),
      );
}
