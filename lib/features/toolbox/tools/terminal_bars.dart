part of 'terminal_page.dart';

extension _TerminalBarsUi on _TerminalPageState {
  Widget _buildDesktopTopBar(NetPulseTokens t, AppController ctrl, double availWidth) {
    if (ctrl.terminalZenMode) {
      return SizedBox(
        height: 32,
        child: Row(
          children: [
            _miniIconToggle(
              t,
              key: const Key('terminal_exit_zen_btn'),
              icon: Icons.fullscreen_exit_rounded,
              label: '退出专注 (F11)',
              active: true,
              tooltip: '退出专注全屏模式 (F11)',
              onTap: () => ctrl.setTerminalZenMode(false),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: _buildTabItems(t)),
              ),
            ),
            const SizedBox(width: 8),
            _miniToggle(t, '单屏', _splitMode == 'single', () => _setSplitMode('single')),
            const SizedBox(width: 3),
            _miniToggle(t, '左右', _splitMode == 'h', () => _setSplitMode('h')),
            const SizedBox(width: 3),
            _miniToggle(t, '上下', _splitMode == 'v', () => _setSplitMode('v')),
          ],
        ),
      );
    }

    final rightMaxW = math.max(320.0, availWidth * 0.64);
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          InkWell(
            onTap: ctrl.closeActiveTool,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.border),
              ),
              child: Icon(Icons.arrow_back_rounded, size: 15, color: t.ink),
            ),
          ),
          const SizedBox(width: 8),
          Text('全协议终端', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: t.ink)),
          Container(
            width: 1,
            height: 16,
            margin: const EdgeInsets.symmetric(horizontal: 8),
            color: t.border,
          ),
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: _buildTabItems(t)),
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: rightMaxW),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _miniToggle(t, '单屏', _splitMode == 'single', () => _setSplitMode('single')),
                  const SizedBox(width: 3),
                  _miniToggle(t, '左右', _splitMode == 'h', () => _setSplitMode('h')),
                  const SizedBox(width: 3),
                  _miniToggle(t, '上下', _splitMode == 'v', () => _setSplitMode('v')),
                  const SizedBox(width: 6),
                  _miniIconToggle(
                    t,
                    icon: Icons.playlist_play_rounded,
                    label: '巡检',
                    active: false,
                    tooltip: '批量巡检多台主机',
                    onTap: _openBatchExec,
                  ),
                  const SizedBox(width: 4),
                  _miniIconToggle(
                    t,
                    icon: Icons.campaign_outlined,
                    label: '广播',
                    active: _showBroadcast,
                    tooltip: '打开/关闭多终端命令广播条',
                    onTap: () => _setUiState(() => _showBroadcast = !_showBroadcast),
                  ),
                  if (PlatformInfo.isWindows) ...[
                    const SizedBox(width: 4),
                    _miniIconToggle(
                      t,
                      icon: Icons.desktop_windows_outlined,
                      label: 'RDP',
                      active: false,
                      tooltip: '呼起 Windows 远程桌面 (mstsc)',
                      onTap: () => unawaited(showMstscDialog(context, initialHost: _tab.hostCtrl.text.trim())),
                    ),
                  ],
                  Container(
                    width: 1,
                    height: 16,
                    margin: const EdgeInsets.symmetric(horizontal: 6),
                    color: t.border,
                  ),
                  _miniIconToggle(
                    t,
                    key: const Key('terminal_toggle_connect'),
                    icon: Icons.cable_rounded,
                    label: '连接栏',
                    active: _showConnectBar,
                    tooltip: '展开/收起顶部快速连接栏（连接成功后自动收起）',
                    onTap: () => _setUiState(() => _showConnectBar = !_showConnectBar),
                  ),
                  const SizedBox(width: 4),
                  _miniIconToggle(
                    t,
                    key: const Key('terminal_toggle_outer_sidebar'),
                    icon: Icons.dock_rounded,
                    label: '导航',
                    active: !ctrl.desktopSidebarCollapsed,
                    tooltip: '折叠/展开应用最左侧主导航栏',
                    onTap: ctrl.toggleDesktopSidebar,
                  ),
                  const SizedBox(width: 4),
                  _miniIconToggle(
                    t,
                    key: const Key('terminal_toggle_left'),
                    icon: Icons.view_sidebar_outlined,
                    label: '会话',
                    active: _showLeft,
                    tooltip: '折叠/展开左侧会话与监控栏（支持拖动调宽）',
                    onTap: () {
                      _setUiState(() => _showLeft = !_showLeft);
                      unawaited(_saveUiPrefs());
                    },
                  ),
                  const SizedBox(width: 4),
                  _miniIconToggle(
                    t,
                    key: const Key('terminal_toggle_bottom'),
                    icon: Icons.horizontal_split_rounded,
                    label: '底栏',
                    active: _showBottom,
                    tooltip: '折叠/展开底部命令行与快捷按钮栏（支持拖动调高）',
                    onTap: () {
                      _setUiState(() => _showBottom = !_showBottom);
                      unawaited(_saveUiPrefs());
                    },
                  ),
                  const SizedBox(width: 4),
                  _miniIconToggle(
                    t,
                    key: const Key('terminal_toggle_zen'),
                    icon: Icons.fullscreen_rounded,
                    label: '专注',
                    active: ctrl.terminalZenMode,
                    tooltip: '专注全屏模式 (F11)：一键收起外围工具栏，最大化终端视野',
                    onTap: ctrl.toggleTerminalZenMode,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTabBar(NetPulseTokens t) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: _buildTabItems(t),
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
                _setUiState(() {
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
                onChanged: (v) => _setUiState(() => tab.profile = tab.profile.copyWith(serialPath: v)),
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
                  _setUiState(() {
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
              onTap: () => _setUiState(() => tab.profile = tab.profile.copyWith(baudRate: 9600, dataBits: 8, parity: 'none', stopBits: '1')),
            ),
            NpFilterChip(
              label: '115200',
              mono: true,
              selected: tab.profile.baudRate == 115200 && tab.profile.dataBits == 8 && tab.profile.parity == 'none',
              onTap: () => _setUiState(() => tab.profile = tab.profile.copyWith(baudRate: 115200, dataBits: 8, parity: 'none', stopBits: '1')),
            ),
            NpGhostButton(
              label: '参数',
              icon: Icons.tune_rounded,
              height: 34,
              onPressed: () async {
                final updated = await showSerialConfigDialog(context, tab.profile);
                if (updated != null && mounted) {
                  _setUiState(() {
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

  Widget _buildDesktopBody(NetPulseTokens t, _TermTab tab, AppController ctrl) {
    final isZen = ctrl.terminalZenMode;
    final showLeftPane = !isZen && _showLeft;
    final showBottomPane = !isZen && _showBottom;

    return LayoutBuilder(
      builder: (context, bc) {
        final maxLeftW = math.max(160.0, math.min(360.0, bc.maxWidth * 0.4));
        final leftW = _leftWidth.clamp(160.0, maxLeftW).toDouble();
        final maxBottomH = math.max(144.0, math.min(360.0, bc.maxHeight * 0.56));
        final bottomH = _bottomHeight.clamp(144.0, maxBottomH).toDouble();

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showLeftPane) ...[
              SizedBox(
                width: leftW,
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: NpSegmented<String>(
                              value: _leftPane,
                              items: const [('sessions', '会话'), ('monitor', '监控')],
                              onChanged: (v) => _setUiState(() => _leftPane = v),
                            ),
                          ),
                        ),
                        _iconBtn(t, Icons.chevron_left_rounded, '收起左侧栏', () {
                          _setUiState(() => _showLeft = false);
                          unawaited(_saveUiPrefs());
                        }),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Expanded(
                      child: _leftPane == 'monitor' ? _buildMonitorPane(t, tab) : _buildSessionsPane(t),
                    ),
                  ],
                ),
              ),
              Tooltip(
                message: '左右拖动调整宽度 · 双击重置默认',
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (d) {
                      _setUiState(() {
                        _leftWidth = (_leftWidth + d.delta.dx).clamp(160.0, maxLeftW).toDouble();
                      });
                    },
                    onHorizontalDragEnd: (_) => unawaited(_saveUiPrefs()),
                    onDoubleTap: () {
                      _setUiState(() => _leftWidth = 220.0);
                      unawaited(_saveUiPrefs());
                    },
                    child: SizedBox(
                      width: 8,
                      child: Center(
                        child: Container(
                          width: 3,
                          height: 36,
                          decoration: BoxDecoration(
                            color: t.border,
                            borderRadius: BorderRadius.circular(999),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: _buildTerminalArea(t, tab)),
                  if (showBottomPane) ...[
                    Tooltip(
                      message: '上下拖动调整高度 · 双击重置默认',
                      child: MouseRegion(
                        cursor: SystemMouseCursors.resizeRow,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onVerticalDragUpdate: (d) {
                            _setUiState(() {
                              _bottomHeight = (_bottomHeight - d.delta.dy).clamp(144.0, maxBottomH).toDouble();
                            });
                          },
                          onVerticalDragEnd: (_) => unawaited(_saveUiPrefs()),
                          onDoubleTap: () {
                            _setUiState(() => _bottomHeight = 204.0);
                            unawaited(_saveUiPrefs());
                          },
                          child: SizedBox(
                            height: 8,
                            child: Center(
                              child: Container(
                                width: 44,
                                height: 3,
                                decoration: BoxDecoration(
                                  color: t.border,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    SizedBox(
                      height: bottomH,
                      child: _buildBottomDock(t, tab),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildBottomDock(NetPulseTokens t, _TermTab tab) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            NpSegmented<String>(
              value: _bottomPane,
              items: const [('buttons', '命令行 & 快捷'), ('sftp', 'SFTP 文件')],
              onChanged: (v) {
                _setUiState(() => _bottomPane = v);
                if (v == 'sftp' && tab.isConnected && tab.sftp != null && tab.sftpEntries.isEmpty) {
                  unawaited(_loadSftp(tab, resolveHome: true));
                }
              },
            ),
            const SizedBox(width: 8),
            if (_bottomPane == 'buttons')
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Tooltip(
                          message: '切换命令发送范围（广播全部前会弹出二次确认）',
                          child: InkWell(
                            key: const Key('cmd_target_toggle'),
                            onTap: () => _setUiState(() => _cmdTargetAll = !_cmdTargetAll),
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                              decoration: BoxDecoration(
                                color: _cmdTargetAll ? t.errSoft : t.surface2,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: _cmdTargetAll ? t.err : t.border),
                              ),
                              child: Text(
                                _cmdTargetAll ? '发送至：全部已连接' : '发送至：当前标签',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: _cmdTargetAll ? FontWeight.w600 : FontWeight.w500,
                                  color: _cmdTargetAll ? t.err : t.ink2,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        _miniToggle(
                          t,
                          _cmdMultiline ? '多行脚本' : '单行',
                          _cmdMultiline,
                          () {
                            _setUiState(() => _cmdMultiline = !_cmdMultiline);
                            unawaited(_saveUiPrefs());
                          },
                          key: const Key('cmd_multiline_toggle'),
                        ),
                        const SizedBox(width: 4),
                        Tooltip(
                          message: '默认点击快捷按钮先填入命令行以便修改参数；开启「快捷直发」后点击安全命令直接发送（高危命令始终先填入）',
                          child: _miniToggle(
                            t,
                            _quickBtnDirectSend ? '快捷直发' : '快捷先填入',
                            _quickBtnDirectSend,
                            () {
                              _setUiState(() => _quickBtnDirectSend = !_quickBtnDirectSend);
                              unawaited(_saveUiPrefs());
                            },
                            key: const Key('quick_btn_mode_toggle'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              const Spacer(),
            const SizedBox(width: 4),
            _iconBtn(t, Icons.keyboard_arrow_down_rounded, '收起底栏', () {
              _setUiState(() => _showBottom = false);
              unawaited(_saveUiPrefs());
            }),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: _bottomPane == 'sftp' ? _buildSftpPane(t, tab) : _buildButtonsPane(t, tab, isDesktopDock: true),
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
        onTapDown: (_) => _setUiState(() {}),
        child: _buildTerminalColumn(t, primaryTab, isMobile: false, focused: true),
      ),
    );
    final second = Expanded(
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTapDown: (_) {
          _setUiState(() {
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
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: t.border))),
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        Tooltip(
                          message: isMobile ? tab.statusMessage : '点击展开/收起顶部连接栏',
                          child: InkWell(
                            onTap: isMobile ? null : () => _setUiState(() => _showConnectBar = !_showConnectBar),
                            borderRadius: BorderRadius.circular(999),
                            child: NpPill(tab.statusMessage, tone: tone, dot: true),
                          ),
                        ),
                        if (tab.status == 'error' || tab.status == 'disconnected') ...[
                          const SizedBox(width: 4),
                          _miniToggle(t, '重试', true, () => unawaited(_connect(tab))),
                        ],
                        if (tab.profile.protocol == TerminalProtocol.telnet) ...[
                          const SizedBox(width: 4),
                          const Tooltip(
                            message: 'Telnet 为明文协议 · 仅限内网/带外管理（账号与命令不加密传输）',
                            child: NpPill('明文', tone: NpTone.warn),
                          ),
                        ],
                        if (tab.profile.protocol == TerminalProtocol.local && PlatformInfo.isWindows) ...[
                          const SizedBox(width: 4),
                          const Tooltip(
                            message: 'Windows 本地 Shell 为轻量 stdio 管道模式，适合常规命令与脚本，不支持 vim/top 等全屏交互程序',
                            child: NpPill('管道', tone: NpTone.muted),
                          ),
                        ],
                        const SizedBox(width: 6),
                        NpDropdown<TerminalCharset>(
                          value: tab.codec.charset,
                          height: 26,
                          mono: true,
                          items: [for (final c in TerminalCharset.values) (c, c.label)],
                          onChanged: (c) => _setUiState(() {
                            tab.codec.charset = c;
                            tab.profile = tab.profile.copyWith(charset: c);
                          }),
                        ),
                        if (tab.logRecorder != null) ...[
                          const SizedBox(width: 4),
                          _miniToggle(t, '● 停止录制', true, () => unawaited(_toggleLogging(tab))),
                        ],
                        if (isMobile) ...[
                          const SizedBox(width: 4),
                          _miniToggle(t, '巡检', false, _openBatchExec),
                          const SizedBox(width: 4),
                          _miniToggle(t, '广播', _showBroadcast, () => _setUiState(() => _showBroadcast = !_showBroadcast)),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: t.surface2,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: t.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Tooltip(
                            message: '缩小字号 (Ctrl+- / Ctrl+滚轮)',
                            child: InkWell(
                              key: const Key('terminal_zoom_out'),
                              onTap: _zoomOut,
                              borderRadius: const BorderRadius.horizontal(left: Radius.circular(5)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                                child: Text('A-', style: monoText(context, size: 10.5, color: t.ink2)),
                              ),
                            ),
                          ),
                          Tooltip(
                            message: '当前字号 ${_fmtFontSize(_fontSize)}px · 点击重置为 13.5px (Ctrl+0)',
                            child: InkWell(
                              key: const Key('terminal_zoom_reset'),
                              onTap: _zoomReset,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                                decoration: BoxDecoration(
                                  border: Border.symmetric(vertical: BorderSide(color: t.border)),
                                ),
                                child: Text('${_fmtFontSize(_fontSize)}px', style: monoText(context, size: 10.5, color: t.ink)),
                              ),
                            ),
                          ),
                          Tooltip(
                            message: '放大字号 (Ctrl++ / Ctrl+滚轮)',
                            child: InkWell(
                              key: const Key('terminal_zoom_in'),
                              onTap: _zoomIn,
                              borderRadius: const BorderRadius.horizontal(right: Radius.circular(5)),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                                child: Text('A+', style: monoText(context, size: 10.5, color: t.ink2)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!isMobile && _splitMode == 'single') ...[
                      const SizedBox(width: 6),
                      Tooltip(
                        message: '当前终端行列数 (列×行)',
                        child: Text(
                          '${tab.terminal.viewWidth}×${tab.terminal.viewHeight}',
                          style: monoText(context, size: 10.5, color: t.muted),
                        ),
                      ),
                    ],
                    const SizedBox(width: 5),
                    _miniToggle(t, '复制', false, () => _copyTerminalSelection(tab, fallbackBuffer: true)),
                    const SizedBox(width: 4),
                    _miniToggle(t, '粘贴', false, () => unawaited(_handleSmartPaste(tab))),
                    const SizedBox(width: 4),
                    PopupMenuButton<String>(
                      key: const Key('terminal_more_menu'),
                      tooltip: '更多终端工具与选项',
                      onSelected: (act) async {
                        switch (act) {
                          case 'highlight':
                            _setUiState(() => tab.highlightEnabled = !tab.highlightEnabled);
                          case 'rules':
                            await _editHighlightRules();
                          case 'timestamps':
                            _setUiState(() => tab.timestampsEnabled = !tab.timestampsEnabled);
                          case 'history':
                            _setUiState(() => tab.showHistoryBar = !tab.showHistoryBar);
                          case 'search':
                            _setUiState(() {
                              _showSearch = !_showSearch;
                              if (!_showSearch) tab.clearSearchHighlights();
                            });
                          case 'slow_paste':
                            await _startSlowPaste(tab);
                          case 'log':
                            await _toggleLogging(tab);
                          case 'snapshot':
                            await _captureSnapshot(tab);
                          case 'diff_a':
                            final sel = tab.controller.selection;
                            final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
                            ctrl.sendToConfigDiff(asBefore: true, text: text);
                          case 'diff_b':
                            final sel = tab.controller.selection;
                            final text = sel != null ? tab.terminal.buffer.getText(sel) : tab.terminal.buffer.getText();
                            ctrl.sendToConfigDiff(asBefore: false, text: text);
                          case 'rc_mode':
                            _setUiState(() => _rightClickDirectPaste = !_rightClickDirectPaste);
                            unawaited(_saveUiPrefs());
                            showNotice(
                              context,
                              _rightClickDirectPaste
                                  ? '已开启网工极速模式：选中自动复制，右键直接粘贴（Shift+右键仍开菜单）'
                                  : '已切回默认右键菜单模式',
                            );
                          case 'bs_del':
                            _setUiState(() => tab.profile = tab.profile.copyWith(backspaceAsBs: !tab.profile.backspaceAsBs));
                          case 'hex':
                            _setUiState(() => tab.hexMode = !tab.hexMode);
                          case 'xmodem':
                            await _openXmodem(tab);
                          case 'break':
                            await tab.transport?.sendBreak();
                          case 'dtr':
                            _setUiState(() => tab.dtr = !tab.dtr);
                            await tab.transport?.setDtrRts(dtr: tab.dtr);
                          case 'rts':
                            _setUiState(() => tab.rts = !tab.rts);
                            await tab.transport?.setDtrRts(rts: tab.rts);
                          case 'tunnels':
                            if (sshTr != null) {
                              await showSshTunnelsDialog(context, transport: sshTr);
                              if (mounted) _setUiState(() {});
                            }
                          case 'bench':
                            if (sshTr != null) {
                              await showRemoteBenchDialog(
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
                              );
                            }
                          case 'bottom':
                            if (tab.scrollController.hasClients) {
                              tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
                            }
                          case 'clear':
                            tab.terminal.buffer.clear();
                            tab.terminal.buffer.setCursor(0, 0);
                        }
                      },
                      itemBuilder: (_) => <PopupMenuEntry<String>>[
                        PopupMenuItem(value: 'search', child: Text('${_showSearch ? '✓ ' : ''}缓冲搜索', style: const TextStyle(fontSize: 12.5))),
                        const PopupMenuItem(value: 'slow_paste', child: Text('安全慢粘贴…', style: TextStyle(fontSize: 12.5))),
                        PopupMenuItem(
                          value: 'log',
                          child: Text(tab.logRecorder != null ? '● 停止录制日志' : '录制会话日志…', style: const TextStyle(fontSize: 12.5)),
                        ),
                        const PopupMenuItem(value: 'snapshot', child: Text('抓取配置快照…', style: TextStyle(fontSize: 12.5))),
                        const PopupMenuDivider(),
                        PopupMenuItem(value: 'highlight', child: Text('${tab.highlightEnabled ? '✓ ' : ''}关键字高亮', style: const TextStyle(fontSize: 12.5))),
                        const PopupMenuItem(value: 'rules', child: Text('自定义高亮规则…', style: TextStyle(fontSize: 12.5))),
                        PopupMenuItem(value: 'timestamps', child: Text('${tab.timestampsEnabled ? '✓ ' : ''}行时间戳', style: const TextStyle(fontSize: 12.5))),
                        PopupMenuItem(
                          value: 'history',
                          child: Text('${tab.showHistoryBar ? '✓ ' : ''}命令历史条 (${tab.commandHistory.length})', style: const TextStyle(fontSize: 12.5)),
                        ),
                        const PopupMenuDivider(),
                        const PopupMenuItem(value: 'diff_a', child: Text('送入配置 Diff (A 变更前)', style: TextStyle(fontSize: 12.5))),
                        const PopupMenuItem(value: 'diff_b', child: Text('送入配置 Diff (B 变更后)', style: TextStyle(fontSize: 12.5))),
                        PopupMenuItem(
                          value: 'rc_mode',
                          child: Text(
                            _rightClickDirectPaste ? '✓ 右键：网工极速模式（切回右键菜单）' : '右键：菜单模式（切换网工极速）',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                        PopupMenuItem(
                          value: 'bs_del',
                          child: Text('退格键：${tab.profile.backspaceAsBs ? 'BS (0x08)' : 'DEL (0x7F)'}', style: const TextStyle(fontSize: 12.5)),
                        ),
                        if (tab.profile.protocol == TerminalProtocol.serial) ...[
                          const PopupMenuDivider(),
                          PopupMenuItem(value: 'hex', child: Text('${tab.hexMode ? '✓ ' : ''}Hex 十六进制诊断', style: const TextStyle(fontSize: 12.5))),
                          if (tab.isConnected && tab.transport != null)
                            const PopupMenuItem(value: 'xmodem', child: Text('X/Ymodem 发送固件…', style: TextStyle(fontSize: 12.5))),
                        ],
                        if (tab.caps.supportsBreak)
                          const PopupMenuItem(value: 'break', child: Text('发送 BREAK 信号', style: TextStyle(fontSize: 12.5))),
                        if (tab.caps.supportsDtrRts) ...[
                          PopupMenuItem(value: 'dtr', child: Text('${tab.dtr ? '✓ ' : ''}DTR 流控信号', style: const TextStyle(fontSize: 12.5))),
                          PopupMenuItem(value: 'rts', child: Text('${tab.rts ? '✓ ' : ''}RTS 流控信号', style: const TextStyle(fontSize: 12.5))),
                        ],
                        if (sshTr != null && tab.isConnected) ...[
                          const PopupMenuDivider(),
                          PopupMenuItem(
                            value: 'tunnels',
                            child: Text('SSH 端口转发隧道 (${sshTr.tunnels.length})', style: const TextStyle(fontSize: 12.5)),
                          ),
                          const PopupMenuItem(value: 'bench', child: Text('远端打流协同…', style: TextStyle(fontSize: 12.5))),
                        ],
                        const PopupMenuDivider(),
                        const PopupMenuItem(value: 'bottom', child: Text('滚动到底部', style: TextStyle(fontSize: 12.5))),
                        const PopupMenuItem(value: 'clear', child: Text('清空终端屏幕', style: TextStyle(fontSize: 12.5))),
                      ],
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: t.surface2,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: t.border),
                        ),
                        child: Icon(Icons.more_horiz_rounded, size: 15, color: t.ink2),
                      ),
                    ),
                  ],
                ),
              ],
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
                            _setUiState(() {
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
                            _setUiState(() {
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
                    onPressed: () => _setUiState(() => tab.slowPasteCancel = true),
                    child: Text('中止', style: TextStyle(color: t.err, fontSize: 12)),
                  ),
                ],
              ),
            ),
          Expanded(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                if ((e.buttons & kSecondaryMouseButton) == 0) {
                  tab.inputKey.currentState?.requestKeyboard();
                }
              },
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
                      final style = buildTerminalStyle(fontSize: _fontSize);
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
                              smartCtrlC: true,
                              onSwitchTab: (idx) {
                                if (idx >= 0 && idx < _tabs.length && idx != _activeIdx) {
                                  _setUiState(() => _activeIdx = idx);
                                  _tabs[idx].focusNode.requestFocus();
                                }
                              },
                              onScrollToBottom: () {
                                if (tab.scrollController.hasClients) {
                                  tab.scrollController.jumpTo(tab.scrollController.position.maxScrollExtent);
                                }
                              },
                              onZoomIn: _zoomIn,
                              onZoomOut: _zoomOut,
                              onZoomReset: _zoomReset,
                              onToggleZen: isMobile ? null : ctrl.toggleTerminalZenMode,
                              onCopySelection: () => _copyTerminalSelection(tab),
                              onPasteRequest: () => _handleSmartPaste(tab),
                              onPasteText: (text) => _handleSmartPaste(tab, overrideText: text),
                              onRightClick: (pos, {required shiftPressed}) =>
                                  unawaited(_handleTerminalRightClick(tab, pos, shiftPressed: shiftPressed)),
                              onSelectionPointerUp: () => _handleSelectionPointerUp(tab),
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
              onTap: () => _setUiState(() => tab.commandHistory.clear()),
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
                _setUiState(() => _broadcastAll = !_broadcastAll);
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
                          () => _setUiState(() {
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
            k('CTRL', active: tab.ctrlMod, onTap: () => _setUiState(() => tab.ctrlMod = !tab.ctrlMod)),
            k('ALT', active: tab.altMod, onTap: () => _setUiState(() => tab.altMod = !tab.altMod)),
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
}
