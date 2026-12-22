part of 'terminal_page.dart';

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
