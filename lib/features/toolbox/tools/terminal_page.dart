import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

part 'terminal_tab_state.dart';
part 'terminal_bars.dart';
part 'terminal_panes.dart';

/// Unified Terminal Workbench (v2.3.0):
/// SSH + Telnet + Serial Console, FinalShell-style Linux monitor & SFTP,
/// SecureCRT-style keyword highlighting, quick button bar, slow paste & log recording.
class TerminalPage extends StatefulWidget {
  const TerminalPage({super.key});

  @override
  State<TerminalPage> createState() => _TerminalPageState();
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

  // Persisted terminal UI preferences (v2.9.0)
  static const _kUiShowLeft = 'np_term_ui_show_left';
  static const _kUiShowBottom = 'np_term_ui_show_bottom';
  static const _kUiLeftWidth = 'np_term_ui_left_width';
  static const _kUiBottomHeight = 'np_term_ui_bottom_height_v2';
  static const _kUiFontSize = 'np_term_ui_font_size';
  static const _kUiRightClickDirect = 'np_term_ui_rc_direct';
  static const _kUiQuickBtnDirect = 'np_term_ui_qb_direct';
  static const _kUiCmdMultiline = 'np_term_ui_cmd_multiline';

  static final RegExp _dangerousCmdRe = RegExp(
    r'\b(reload|reboot|reset|format|erase|shutdown|poweroff|halt|mkfs|delete\s+/unreserved)\b|rm\s+-rf|write\s+erase',
    caseSensitive: false,
  );

  // Layout toggles & resizable dimensions
  bool _showLeft = false;
  bool _showConnectBar = true;
  bool _showBottom = true;
  double _leftWidth = 220.0;
  double _bottomHeight = 204.0;
  double _fontSize = 13.5;
  bool _rightClickDirectPaste = false; // A1: false = context menu; true = 网工极速模式
  bool _quickBtnDirectSend = false; // A3: false = fill bottom command editor; true = direct send (except high-risk)
  bool _cmdMultiline = false;
  bool _cmdTargetAll = false;
  int _cmdHistoryIdx = -1;
  String _cmdDraftBackup = '';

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
  final _cmdCtrl = TextEditingController();
  late final FocusNode _cmdFocusNode = FocusNode(onKeyEvent: _onCmdKeyEvent);
  final _searchCtrl = TextEditingController();
  final _sessionFilterCtrl = TextEditingController();
  int _lastGridW = 0;
  int _lastGridH = 0;
  String? _flashedQuickBtnId;
  Timer? _quickFlashTimer;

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
    _quickFlashTimer?.cancel();
    _broadcastCtrl.dispose();
    _cmdCtrl.dispose();
    _cmdFocusNode.dispose();
    _searchCtrl.dispose();
    _sessionFilterCtrl.dispose();
    for (final tab in _tabs) {
      tab.disposeAll();
    }
    super.dispose();
  }

  Future<void> _saveUiPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kUiShowLeft, _showLeft);
      await prefs.setBool(_kUiShowBottom, _showBottom);
      await prefs.setDouble(_kUiLeftWidth, _leftWidth);
      await prefs.setDouble(_kUiBottomHeight, _bottomHeight);
      await prefs.setDouble(_kUiFontSize, _fontSize);
      await prefs.setBool(_kUiRightClickDirect, _rightClickDirectPaste);
      await prefs.setBool(_kUiQuickBtnDirect, _quickBtnDirectSend);
      await prefs.setBool(_kUiCmdMultiline, _cmdMultiline);
    } catch (_) {}
  }

  String _fmtFontSize(double v) => v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(1);

  void _setFontSize(double next) {
    final v = (((next * 2).round() / 2.0).clamp(10.0, 24.0)).toDouble();
    if ((v - _fontSize).abs() < 0.01) return;
    setState(() => _fontSize = v);
    unawaited(_saveUiPrefs());
  }

  void _zoomIn() => _setFontSize(_fontSize + 1.0);
  void _zoomOut() => _setFontSize(_fontSize - 1.0);
  void _zoomReset() => _setFontSize(13.5);

  Future<void> _loadPersisted() async {
    final results = await Future.wait([
      TerminalStore.loadProfiles(),
      TerminalStore.loadKnownHosts(),
      TerminalStore.loadQuickButtons(),
      CredentialVault.instance.hasVault(),
      TerminalStore.loadHighlightRules(),
      SharedPreferences.getInstance(),
    ]);
    if (!mounted) return;
    final loadedProfiles = results[0] as List<TerminalSessionProfile>;
    final loadedRules = results[4] as List<HighlightRule>;
    final prefs = results[5] as SharedPreferences;
    final savedShowLeft = prefs.getBool(_kUiShowLeft);
    setState(() {
      _savedProfiles = loadedProfiles;
      _knownHosts = results[1] as Map<String, KnownHostEntry>;
      _quickButtons = results[2] as List<QuickButton>;
      _hasVault = results[3] as bool;
      _highlightRules = loadedRules;
      _showLeft = savedShowLeft ?? loadedProfiles.isNotEmpty;
      _showBottom = prefs.getBool(_kUiShowBottom) ?? true;
      _leftWidth = (prefs.getDouble(_kUiLeftWidth) ?? 220.0).clamp(160.0, 360.0).toDouble();
      _bottomHeight = (prefs.getDouble(_kUiBottomHeight) ?? 204.0).clamp(144.0, 360.0).toDouble();
      _fontSize = (prefs.getDouble(_kUiFontSize) ?? 13.5).clamp(10.0, 24.0).toDouble();
      _rightClickDirectPaste = prefs.getBool(_kUiRightClickDirect) ?? false;
      _quickBtnDirectSend = prefs.getBool(_kUiQuickBtnDirect) ?? false;
      _cmdMultiline = prefs.getBool(_kUiCmdMultiline) ?? false;
      _persistedLoaded = true;
      for (final tab in _tabs) {
        tab.highlighter.setRules(loadedRules);
      }
    });
    _applyPendingTarget();
  }

  _TermTab _addTab({TerminalSessionProfile? profile, bool expandConnectBar = false}) {
    final seq = _tabSeq++;
    final prof = profile ?? TerminalSessionProfile(id: 'tmp_$seq', name: '新会话');
    final tab = _TermTab(id: 'tab_$seq', profile: prof);
    tab.highlighter.setRules(_highlightRules);
    _bindTerminalCallbacks(tab);
    _writeWelcome(tab);
    setState(() {
      _tabs.add(tab);
      _activeIdx = _tabs.length - 1;
      if (expandConnectBar) _showConnectBar = true;
    });
    return tab;
  }

  void _writeWelcome(_TermTab tab) {
    final protos = PlatformInfo.isDesktop
        ? 'SSH · Telnet · Serial Console · 本地 Shell'
        : 'SSH · Telnet · Serial Console';
    tab.terminal.write(
      '\x1B[1;36mNetPulse 全协议终端工作台\x1B[0m  \x1B[90m($protos)\x1B[0m\r\n'
      '\x1B[90m• 连接成功后自动收起连接栏；支持 Ctrl+滚轮/A± 缩放、F11 专注全屏、右键复制粘贴与底部命令行编辑。\r\n'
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
      if (tab == _tab && (w != _lastGridW || h != _lastGridH)) {
        _lastGridW = w;
        _lastGridH = h;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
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
        _showConnectBar = false;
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

  String _protocolEol(_TermTab tab) =>
      (tab.profile.protocol == TerminalProtocol.ssh || tab.profile.protocol == TerminalProtocol.local)
          ? '\r'
          : switch (tab.profile.lineEnding) {
              'lf' => '\n',
              'crlf' => '\r\n',
              _ => '\r',
            };

  String _protocolLineEndingName(_TermTab tab) =>
      (tab.profile.protocol == TerminalProtocol.ssh || tab.profile.protocol == TerminalProtocol.local)
          ? 'cr'
          : tab.profile.lineEnding;

  Future<void> _runSlowPasteText(
    _TermTab tab,
    String text, {
    int? lineDelayMs,
    int charDelayMs = 0,
  }) async {
    if (!tab.isConnected) {
      showNotice(context, '请先连接会话');
      return;
    }
    setState(() {
      tab.slowPasting = true;
      tab.slowPasteCancel = false;
      tab.slowPasteProgress = '准备发送…';
    });
    await sendSlowPaste(
      text: text,
      lineEnding: _protocolLineEndingName(tab),
      lineDelayMs: lineDelayMs ?? (tab.profile.protocol == TerminalProtocol.serial ? 150 : 60),
      charDelayMs: charDelayMs,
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
    await _runSlowPasteText(
      tab,
      cfg.text,
      lineDelayMs: cfg.lineDelayMs,
      charDelayMs: cfg.charDelayMs,
    );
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

  void _copyTerminalSelection(_TermTab tab, {bool fallbackBuffer = false}) {
    final sel = tab.controller.selection;
    if (sel != null) {
      final text = TerminalPasteSanitizer.cleanSelection(tab.terminal.buffer.getText(sel));
      if (text.isNotEmpty) {
        unawaited(copyWithToast(context, text, label: '已复制选中文本'));
      }
      tab.controller.clearSelection();
      setState(() {});
      return;
    }
    if (fallbackBuffer) {
      final text = tab.terminal.buffer.getText();
      unawaited(copyWithToast(context, text, label: '已复制终端缓冲'));
    }
  }

  void _selectAllTerminalBuffer(_TermTab tab) {
    final buf = tab.terminal.buffer;
    if (buf.height <= 0) return;
    final lastY = buf.height - 1;
    final lastLen = buf.lines[lastY].length;
    tab.controller.setSelection(
      buf.createAnchor(0, 0),
      buf.createAnchor(lastLen, lastY),
    );
    setState(() {});
  }

  void _handleSelectionPointerUp(_TermTab tab) {
    if (!_rightClickDirectPaste) return;
    final sel = tab.controller.selection;
    if (sel == null) return;
    final text = TerminalPasteSanitizer.cleanSelection(tab.terminal.buffer.getText(sel));
    if (text.isEmpty) return;
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    showNotice(context, '已自动复制选中文本（极速模式）');
  }

  void _putIntoCommandEditor(String text, {bool? forceMultiline, bool focus = true}) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final needsMultiline = forceMultiline ?? normalized.contains('\n');
    setState(() {
      _showBottom = true;
      _bottomPane = 'buttons';
      if (needsMultiline) _cmdMultiline = true;
      _cmdHistoryIdx = -1;
      _cmdCtrl.text = normalized;
      _cmdCtrl.selection = TextSelection.collapsed(offset: normalized.length);
    });
    if (needsMultiline) unawaited(_saveUiPrefs());
    if (focus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _cmdFocusNode.requestFocus();
      });
    }
  }

  Future<void> _handleSmartPaste(_TermTab tab, {String? overrideText}) async {
    String? raw = overrideText;
    if (raw == null) {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      raw = data?.text;
    }
    if (!mounted) return;
    if (raw == null || raw.isEmpty) {
      showNotice(context, '剪贴板为空');
      return;
    }
    final plan = TerminalPasteSanitizer.analyze(raw);
    if (plan.isOnlyBlankNewlines) {
      showNotice(context, '剪贴板仅包含空白换行，已拦截以防误发送回车');
      return;
    }
    if (!tab.isConnected) {
      _putIntoCommandEditor(plan.trimmedEnd);
      showNotice(context, '当前未连接，已将剪贴板内容放入底部命令行编辑区');
      return;
    }
    if (!plan.isMultiLine) {
      // Single-line paste: always strip accidental trailing CR/LF (e.g. copied from Excel, Notepad, or terminal lines)
      // so the pasted command/IP sits at the prompt instead of executing immediately.
      tab.terminal.paste(plan.trimmedEnd);
      if (tab.scrollController.hasClients) {
        tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
      }
      tab.inputKey.currentState?.requestKeyboard();
      if (plan.hadTrailingNewline) {
        showNotice(context, '已粘贴（已自动去除末尾回车，核对后请手动按 Enter）');
      }
      return;
    }

    final previewAll = plan.trimmedEnd.split('\n');
    final previewLines = previewAll.take(8).join('\n');
    final moreSuffix = previewAll.length > 8 ? '\n…（共 ${plan.lineCount} 行）' : '';
    var stripTrailingEnter = true;
    final choice = await showDialog<({String action, bool stripTrailingEnter})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final t = NetPulseTokens.of(ctx);
          return AlertDialog(
            backgroundColor: t.surface,
            title: Row(
              children: [
                Icon(Icons.content_paste_go_rounded, size: 20, color: t.warn),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '多行粘贴安全确认（${plan.lineCount} 行）',
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: t.ink),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: 440,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '检测到剪贴板包含多行内容，直接粘贴到交换机/服务器会逐行执行。请选择处理方式：',
                    style: TextStyle(fontSize: 12.5, color: t.ink2, height: 1.4),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    width: double.infinity,
                    constraints: const BoxConstraints(maxHeight: 170),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: t.surface2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: t.border),
                    ),
                    child: SingleChildScrollView(
                      child: Text('$previewLines$moreSuffix', style: monoText(ctx, size: 11.5, color: t.ink)),
                    ),
                  ),
                  if (plan.hadTrailingNewline) ...[
                    const SizedBox(height: 6),
                    CheckboxListTile(
                      key: const Key('paste_strip_trailing_enter'),
                      value: stripTrailingEnter,
                      onChanged: (v) => setDialogState(() => stripTrailingEnter = v ?? true),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      title: Text(
                        '去除末尾回车（防止最后一行自动执行）',
                        style: TextStyle(fontSize: 12, color: t.ink),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('取消')),
              NpGhostButton(
                label: '放入底部命令行编辑',
                height: 34,
                onPressed: () => Navigator.of(ctx).pop((action: 'editor', stripTrailingEnter: stripTrailingEnter)),
              ),
              NpGhostButton(
                label: '安全慢粘贴',
                height: 34,
                onPressed: () => Navigator.of(ctx).pop((action: 'slow', stripTrailingEnter: stripTrailingEnter)),
              ),
              NpCtaButton(
                label: '直接粘贴',
                height: 34,
                onPressed: () => Navigator.of(ctx).pop((action: 'direct', stripTrailingEnter: stripTrailingEnter)),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || choice == null) return;
    if (choice.action == 'editor') {
      _putIntoCommandEditor(plan.trimmedEnd, forceMultiline: true);
    } else if (choice.action == 'slow') {
      final slowPayload = (!choice.stripTrailingEnter && plan.hadTrailingNewline)
          ? '${plan.trimmedEnd}\n'
          : plan.trimmedEnd;
      await _runSlowPasteText(tab, slowPayload);
    } else if (choice.action == 'direct') {
      final payload = TerminalPasteSanitizer.formatForDirectPaste(
        plan,
        eol: _protocolEol(tab),
        stripTrailingEnter: choice.stripTrailingEnter,
      );
      if (payload.isNotEmpty) {
        tab.terminal.paste(payload);
        if (tab.scrollController.hasClients) {
          tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
        }
        tab.inputKey.currentState?.requestKeyboard();
      }
    }
  }

  Future<void> _handleTerminalRightClick(
    _TermTab tab,
    Offset globalPos, {
    required bool shiftPressed,
  }) async {
    if (_rightClickDirectPaste && !shiftPressed) {
      if (tab.controller.selection != null) {
        _copyTerminalSelection(tab);
      } else {
        await _handleSmartPaste(tab);
      }
      return;
    }

    final ctrl = AppScope.of(context);
    final hasSel = tab.controller.selection != null;
    final overlay = Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    final overlaySize = overlay?.size ?? MediaQuery.sizeOf(context);
    final position = RelativeRect.fromRect(
      Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
      Offset.zero & overlaySize,
    );

    final action = await showMenu<String>(
      context: context,
      position: position,
      items: <PopupMenuEntry<String>>[
        PopupMenuItem(
          value: 'copy',
          child: Text(hasSel ? '复制选中内容 (Ctrl+C / Ctrl+Shift+C)' : '复制终端全部缓冲', style: const TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'paste',
          child: Text('粘贴到终端 (Ctrl+V / Shift+Insert)', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'paste_cmd',
          child: Text('粘贴到底部命令行编辑', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'slow_paste',
          child: Text('安全慢粘贴…', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'select_all',
          child: Text('全选终端缓冲', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem(
          value: 'diff_a',
          child: Text('送入配置 Diff (A 变更前)', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'diff_b',
          child: Text('送入配置 Diff (B 变更后)', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'clear',
          child: Text('清空终端屏幕', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'zoom_in',
          child: Text('放大字号（当前 ${_fmtFontSize(_fontSize)}px）', style: const TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'zoom_out',
          child: Text('缩小字号', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuItem(
          value: 'zoom_reset',
          child: Text('重置默认字号 (13.5px)', style: TextStyle(fontSize: 12.5)),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'toggle_rc',
          child: Text(
            _rightClickDirectPaste ? '✓ 当前：网工极速模式（切回默认右键菜单）' : '切换为「网工极速模式」（选中复制 / 右键粘贴）',
            style: const TextStyle(fontSize: 12.5),
          ),
        ),
      ],
    );

    if (!mounted || action == null) return;
    switch (action) {
      case 'copy':
        _copyTerminalSelection(tab, fallbackBuffer: true);
      case 'paste':
        await _handleSmartPaste(tab);
      case 'paste_cmd':
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        if (!mounted) return;
        final text = data?.text ?? '';
        final plan = TerminalPasteSanitizer.analyze(text);
        if (plan.isOnlyBlankNewlines) {
          showNotice(context, '剪贴板为空');
        } else {
          _putIntoCommandEditor(plan.trimmedEnd);
        }
      case 'slow_paste':
        await _startSlowPaste(tab);
      case 'select_all':
        _selectAllTerminalBuffer(tab);
      case 'diff_a':
        final sel = tab.controller.selection;
        final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
        ctrl.sendToConfigDiff(asBefore: true, text: text);
      case 'diff_b':
        final sel = tab.controller.selection;
        final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
        ctrl.sendToConfigDiff(asBefore: false, text: text);
      case 'clear':
        tab.terminal.buffer.clear();
        tab.terminal.buffer.setCursor(0, 0);
      case 'zoom_in':
        _zoomIn();
      case 'zoom_out':
        _zoomOut();
      case 'zoom_reset':
        _zoomReset();
      case 'toggle_rc':
        setState(() => _rightClickDirectPaste = !_rightClickDirectPaste);
        unawaited(_saveUiPrefs());
        showNotice(
          context,
          _rightClickDirectPaste
              ? '已开启网工极速模式：选中自动复制，右键直接粘贴（Shift+右键仍可打开菜单）'
              : '已切回默认右键菜单模式',
        );
    }
  }

  String _formatQuickCommandForEditor(String template) {
    final buf = StringBuffer();
    var i = 0;
    while (i < template.length) {
      if (template[i] == r'\' && i + 1 < template.length) {
        final nxt = template[i + 1];
        if (nxt == 'r' || nxt == 'n') {
          buf.write('\n');
          i += 2;
          continue;
        }
        if (nxt == 'p') {
          i += 2;
          continue;
        }
        if (nxt == r'\') {
          buf.write(r'\');
          i += 2;
          continue;
        }
      }
      buf.write(template[i]);
      i++;
    }
    var out = buf.toString();
    while (out.endsWith('\n')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }

  void _triggerQuickBtnFlash(String id) {
    _quickFlashTimer?.cancel();
    setState(() => _flashedQuickBtnId = id);
    _quickFlashTimer = Timer(const Duration(milliseconds: 460), () {
      if (mounted && _flashedQuickBtnId == id) {
        setState(() => _flashedQuickBtnId = null);
      }
    });
  }

  void _onQuickButtonTap(_TermTab tab, QuickButton btn) {
    final isDangerous = _dangerousCmdRe.hasMatch(btn.command);
    if (!_quickBtnDirectSend || isDangerous) {
      final formatted = _formatQuickCommandForEditor(btn.command);
      _putIntoCommandEditor(formatted);
      _triggerQuickBtnFlash(btn.id);
      if (isDangerous && _quickBtnDirectSend) {
        showNotice(context, '高危命令「${btn.label}」已填入命令行，请核对后手动发送');
      }
      return;
    }
    _triggerQuickBtnFlash(btn.id);
    _sendQuickButton(tab, btn);
  }

  KeyEventResult _onCmdKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final val = _cmdCtrl.value;
    if (val.composing.isValid && !val.composing.isCollapsed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final meta = HardwareKeyboard.instance.isMetaPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (!_cmdMultiline) {
        if (shift) {
          final sel = _cmdCtrl.selection;
          final idx = sel.isValid ? sel.start : _cmdCtrl.text.length;
          final end = sel.isValid ? sel.end : _cmdCtrl.text.length;
          final next = '${_cmdCtrl.text.substring(0, idx)}\n${_cmdCtrl.text.substring(end)}';
          setState(() {
            _cmdMultiline = true;
            _cmdCtrl.value = TextEditingValue(
              text: next,
              selection: TextSelection.collapsed(offset: idx + 1),
            );
          });
          unawaited(_saveUiPrefs());
          return KeyEventResult.handled;
        }
        unawaited(_sendCommandEditor(_tab, slow: false));
        return KeyEventResult.handled;
      } else if (ctrl || meta) {
        unawaited(_sendCommandEditor(_tab, slow: false));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    if (!_cmdMultiline && key == LogicalKeyboardKey.arrowUp) {
      final history = _tab.commandHistory;
      if (history.isEmpty) return KeyEventResult.ignored;
      if (_cmdHistoryIdx == -1) _cmdDraftBackup = _cmdCtrl.text;
      final nextIdx = (_cmdHistoryIdx + 1).clamp(0, history.length - 1);
      setState(() {
        _cmdHistoryIdx = nextIdx;
        final text = history[nextIdx];
        _cmdCtrl.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      });
      return KeyEventResult.handled;
    }

    if (!_cmdMultiline && key == LogicalKeyboardKey.arrowDown && _cmdHistoryIdx >= 0) {
      setState(() {
        _cmdHistoryIdx--;
        final text = _cmdHistoryIdx < 0 ? _cmdDraftBackup : _tab.commandHistory[_cmdHistoryIdx];
        _cmdCtrl.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      });
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  Future<void> _sendCommandEditor(_TermTab focusedTab, {required bool slow}) async {
    final raw = _cmdCtrl.text;
    if (raw.isEmpty) return;
    final targets = _cmdTargetAll
        ? _tabs.where((e) => e.isConnected).toList()
        : (focusedTab.isConnected ? [focusedTab] : <_TermTab>[]);
    if (targets.isEmpty) {
      showNotice(context, '请先连接会话后再发送命令');
      return;
    }
    if (_cmdTargetAll) {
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
                Text('确认广播命令至全部标签', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: t.err)),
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
                    constraints: const BoxConstraints(maxHeight: 160),
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(color: t.errSoft, borderRadius: BorderRadius.circular(8)),
                    child: SingleChildScrollView(
                      child: Text(raw, style: monoText(ctx, size: 12, color: t.err)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('目标：${targets.map((e) => e.title).join('、')}', style: TextStyle(fontSize: 11.5, color: t.muted)),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
              NpCtaButton(label: '确认发送', height: 34, onPressed: () => Navigator.of(ctx).pop(true)),
            ],
          );
        },
      );
      if (ok != true || !mounted) return;
    }

    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final trimmedSingle = normalized.trim();
    if (!normalized.contains('\n') &&
        trimmedSingle.isNotEmpty &&
        trimmedSingle.length <= 240 &&
        !focusedTab.awaitingSecretPrompt) {
      focusedTab.commandHistory.remove(trimmedSingle);
      focusedTab.commandHistory.insert(0, trimmedSingle);
      if (focusedTab.commandHistory.length > 50) {
        focusedTab.commandHistory.removeRange(50, focusedTab.commandHistory.length);
      }
    }

    setState(() {
      _cmdCtrl.clear();
      _cmdHistoryIdx = -1;
      _cmdDraftBackup = '';
    });

    if (slow) {
      final payload = normalized.endsWith('\n') ? normalized : '$normalized\n';
      for (final target in targets) {
        unawaited(_runSlowPasteText(target, payload));
      }
      return;
    }

    final lines = normalized.split('\n');
    for (final target in targets) {
      final eol = _protocolEol(target);
      final payload = '${lines.join(eol)}$eol';
      target.transport?.write(target.codec.encode(payload));
    }
  }

  void _sendQuickButton(_TermTab tab, QuickButton btn) {
    if (!tab.isConnected) {
      showNotice(context, '请先连接会话');
      return;
    }
    unawaited(runQuickButtonCommand(
      template: btn.command,
      lineEnding: _protocolLineEndingName(tab),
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
        final isZen = isDesktop && ctrl.terminalZenMode;
        final pad = isZen ? 6.0 : (isMobile ? 8.0 : 10.0);

        return Padding(
          padding: EdgeInsets.fromLTRB(pad, isZen ? 4 : (isDesktop ? 8 : 6), pad, pad),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (isDesktop) ...[
                _buildDesktopTopBar(t, ctrl, c.maxWidth - pad * 2),
                const SizedBox(height: 6),
              ] else ...[
                _buildTabBar(t),
                const SizedBox(height: 6),
              ],
              if (!isZen && _showConnectBar) ...[
                _buildQuickConnectBar(t, tab, isMobile),
                if (tab.profile.protocol == TerminalProtocol.serial && !SerialTransport.isSupportedPlatform) ...[
                  const SizedBox(height: 6),
                  NpBanner(
                    tone: NpTone.warn,
                    icon: Icons.usb_off_rounded,
                    message: SerialTransport.unsupportedReason,
                  ),
                ],
                const SizedBox(height: 6),
              ],
              if (isDesktop)
                Expanded(child: _buildDesktopBody(t, tab, ctrl))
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
                const SizedBox(height: 6),
                Expanded(
                  child: switch (_mobilePane) {
                    'sessions' => _buildSessionsPane(t),
                    'sftp' => _buildSftpPane(t, tab),
                    'monitor' => _buildMonitorPane(t, tab),
                    'buttons' => _buildButtonsPane(t, tab, isDesktopDock: false),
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

  List<Widget> _buildTabItems(NetPulseTokens t) {
    return [
      for (var i = 0; i < _tabs.length; i++)
        Builder(builder: (_) {
          final item = _tabs[i];
          final active = i == _activeIdx;
          final dotColor = item.isConnected
              ? t.ok
              : (item.isConnecting ? t.warn : (item.status == 'error' ? t.err : _protoColor(t, item.profile.protocol)));
          return GestureDetector(
            onTap: () {
              setState(() {
                _activeIdx = i;
                if (item.status == 'idle' && !item.isConnected) {
                  _showConnectBar = true;
                }
              });
            },
            child: Container(
              margin: const EdgeInsets.only(right: 5),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: active ? t.surface : t.surface2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: active ? t.accentBorder : t.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 6, height: 6, decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle)),
                  const SizedBox(width: 5),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: active ? t.ink : t.muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 3),
                  InkWell(
                    onTap: () => unawaited(_closeTab(i)),
                    borderRadius: BorderRadius.circular(5),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(Icons.close_rounded, size: 12, color: t.muted),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      _iconBtn(t, Icons.add_rounded, '新建标签', () => _addTab(expandConnectBar: true)),
      const SizedBox(width: 2),
      _iconBtn(t, Icons.copy_all_rounded, '克隆当前标签', () {
        _syncProfileFromInputs(_tab);
        _addTab(profile: _tab.profile, expandConnectBar: true);
      }),
    ];
  }


  void _setUiState(VoidCallback fn) => setState(fn);
}
