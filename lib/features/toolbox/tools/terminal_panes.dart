part of 'terminal_page.dart';

extension _TerminalPanesUi on _TerminalPageState {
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
                      _setUiState(() {});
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
                  _setUiState(() => _savedProfiles = next);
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
              onChanged: (_) => _setUiState(() {}),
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
                              _setUiState(() => _mobilePane = 'term');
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
                                      if (mounted) _setUiState(() => _savedProfiles = next);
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
                () => _setUiState(() => tab.monitorPaused = !tab.monitorPaused),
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

  Widget _buildCommandEditorBox(NetPulseTokens t, _TermTab tab) {
    final hint = _cmdMultiline
        ? '多行命令/配置草稿（Enter 换行，Ctrl/Cmd+Enter 发送，或点「慢发」逐行安全下发）…'
        : '在此编辑命令后按 Enter 发送（↑/↓ 翻历史，Shift+Enter 切多行，点下方快捷按钮默认先填入）…';
    final editorRow = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: _cmdTargetAll ? t.errSoft.withValues(alpha: 0.45) : t.surface2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _cmdTargetAll ? t.err : t.border),
      ),
      child: Row(
        crossAxisAlignment: _cmdMultiline ? CrossAxisAlignment.stretch : CrossAxisAlignment.center,
        children: [
          Padding(
            padding: EdgeInsets.only(top: _cmdMultiline ? 4 : 0, right: 6),
            child: Text(
              _cmdTargetAll ? 'ALL>' : '>_',
              style: monoText(context, size: 11.5, color: _cmdTargetAll ? t.err : t.accent),
            ),
          ),
          Expanded(
            child: TextField(
              key: const Key('terminal_cmd_input'),
              controller: _cmdCtrl,
              focusNode: _cmdFocusNode,
              maxLines: _cmdMultiline ? null : 1,
              expands: _cmdMultiline,
              textAlignVertical: _cmdMultiline ? TextAlignVertical.top : TextAlignVertical.center,
              style: monoText(context, size: 12, color: t.ink),
              onChanged: (_) => _setUiState(() {}),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(fontSize: 11.5, color: t.muted),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                isDense: true,
                contentPadding: EdgeInsets.symmetric(vertical: _cmdMultiline ? 4 : 6),
              ),
            ),
          ),
          if (_cmdCtrl.text.isNotEmpty)
            _iconBtn(t, Icons.close_rounded, '清空编辑区', () {
              _setUiState(() {
                _cmdCtrl.clear();
                _cmdHistoryIdx = -1;
              });
            }),
          const SizedBox(width: 4),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message: _cmdMultiline ? '立即发送全部行 (Ctrl/Cmd+Enter)' : '发送到终端 (Enter)',
                    child: NpInteractive(
                      pressScale: 0.95,
                      hoverLiftY: -0.75,
                      builder: (_, hovered, pressed) {
                        final baseColor = _cmdTargetAll ? t.err : t.accent;
                        final bg = pressed
                            ? Color.lerp(baseColor, Colors.black, 0.16)!
                            : (hovered ? Color.lerp(baseColor, Colors.white, 0.12)! : baseColor);
                        return InkWell(
                          key: const Key('terminal_cmd_send'),
                          onTap: () => unawaited(_sendCommandEditor(tab, slow: false)),
                          borderRadius: BorderRadius.circular(6),
                          hoverColor: Colors.transparent,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            curve: NpInteractive.springCurve,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: bg,
                              borderRadius: BorderRadius.circular(6),
                              boxShadow: hovered && !pressed
                                  ? [
                                      BoxShadow(
                                        color: baseColor.withValues(alpha: 0.30),
                                        blurRadius: 10,
                                        offset: const Offset(0, 3),
                                      ),
                                    ]
                                  : null,
                            ),
                            child: const Text(
                              '发送',
                              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: Colors.white),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 4),
                  Tooltip(
                    message: '按行延时安全慢发（适合串口 / 老旧交换机防丢字符）',
                    child: _miniToggle(
                      t,
                      '慢发',
                      false,
                      () => unawaited(_sendCommandEditor(tab, slow: true)),
                      key: const Key('terminal_cmd_slow_send'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
    return _cmdMultiline ? Expanded(child: editorRow) : SizedBox(height: 36, child: editorRow);
  }

  Widget _buildQuickButtonChip(NetPulseTokens t, _TermTab tab, QuickButton b) {
    final isDanger = _TerminalPageState._dangerousCmdRe.hasMatch(b.command);
    final flashed = _flashedQuickBtnId == b.id;
    final modeHint = (!_quickBtnDirectSend || isDanger) ? '点击填入命令行' : '点击直接发送';
    return Tooltip(
      message: '${b.group} · $modeHint\n${b.command}',
      child: NpInteractive(
        pressScale: 0.95,
        hoverLiftY: -0.75,
        builder: (_, hovered, pressed) {
          final Color bg;
          final Color bd;
          final Color fg;
          if (flashed) {
            bg = t.okSoft;
            bd = t.okBorder;
            fg = t.ok;
          } else if (isDanger) {
            bg = hovered || pressed ? t.warnSoft : t.warnSoft.withValues(alpha: 0.45);
            bd = hovered ? t.warn : t.warn.withValues(alpha: 0.45);
            fg = t.warn;
          } else {
            bg = pressed
                ? Color.lerp(t.accentSoft, t.accent, 0.16)!
                : (hovered ? t.accentSoft : t.surface2);
            bd = hovered ? t.accentBorder : t.border;
            fg = hovered ? t.accent : t.ink;
          }
          return InkWell(
            onTap: () => _onQuickButtonTap(tab, b),
            onLongPress: b.id.startsWith('qb_')
                ? () async {
                    final next = _quickButtons.where((x) => x.id != b.id).toList();
                    await TerminalStore.saveQuickButtons(next);
                    if (mounted) {
                      _setUiState(() => _quickButtons = next);
                      showNotice(context, '已删除按钮「${b.label}」');
                    }
                  }
                : null,
            borderRadius: BorderRadius.circular(7),
            hoverColor: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: NpInteractive.springCurve,
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: bd),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (flashed) ...[
                    Icon(Icons.check_rounded, size: 12.5, color: fg),
                    const SizedBox(width: 3),
                  ],
                  Text(
                    flashed ? '已填入' : b.label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: flashed ? FontWeight.w600 : FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openAddQuickButton() async {
    final btn = await showAddQuickButtonDialog(context);
    if (btn == null) return;
    final next = [..._quickButtons, btn];
    await TerminalStore.saveQuickButtons(next);
    if (mounted) _setUiState(() => _quickButtons = next);
  }

  Widget _buildCompactQuickButtonsRow(
    NetPulseTokens t,
    _TermTab tab,
    List<String> groups,
    List<QuickButton> visible,
  ) {
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          PopupMenuButton<String>(
            tooltip: '切换快捷按钮分组',
            onSelected: (g) => _setUiState(() => _buttonGroup = g),
            itemBuilder: (_) => [
              for (final g in groups)
                PopupMenuItem(
                  value: g,
                  child: Text('${g == _buttonGroup ? '✓ ' : ''}$g', style: const TextStyle(fontSize: 12.5)),
                ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: t.accentSoft,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: t.accentBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_buttonGroup, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: t.accent)),
                  Icon(Icons.arrow_drop_down_rounded, size: 15, color: t.accent),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: visible.length,
              separatorBuilder: (_, _) => const SizedBox(width: 5),
              itemBuilder: (_, i) => Center(child: _buildQuickButtonChip(t, tab, visible[i])),
            ),
          ),
          const SizedBox(width: 4),
          _iconBtn(t, Icons.add_rounded, '新增自定义快捷按钮', () => unawaited(_openAddQuickButton())),
        ],
      ),
    );
  }

  Widget _buildButtonsPane(NetPulseTokens t, _TermTab tab, {bool isDesktopDock = true}) {
    final groups = <String>{'全部', for (final b in _quickButtons) b.group}.toList();
    if (!groups.contains(_buttonGroup)) _buttonGroup = '全部';
    final visible = _buttonGroup == '全部'
        ? _quickButtons
        : _quickButtons.where((b) => b.group == _buttonGroup).toList();

    return NpCard(
      padding: EdgeInsets.all(isDesktopDock ? 7 : 10),
      radius: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isDesktopDock) ...[
            Row(
              children: [
                Text('命令行编辑区', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: t.ink)),
                const Spacer(),
                _miniToggle(
                  t,
                  _cmdMultiline ? '多行' : '单行',
                  _cmdMultiline,
                  () {
                    _setUiState(() => _cmdMultiline = !_cmdMultiline);
                    unawaited(_saveUiPrefs());
                  },
                ),
                const SizedBox(width: 4),
                _miniToggle(
                  t,
                  _quickBtnDirectSend ? '快捷直发' : '快捷先填入',
                  _quickBtnDirectSend,
                  () {
                    _setUiState(() => _quickBtnDirectSend = !_quickBtnDirectSend);
                    unawaited(_saveUiPrefs());
                  },
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          _buildCommandEditorBox(t, tab),
          const SizedBox(height: 6),
          if (_cmdMultiline)
            _buildCompactQuickButtonsRow(t, tab, groups, visible)
          else
            Expanded(
              child: LayoutBuilder(
                builder: (context, qc) {
                  if (qc.maxHeight < 68) {
                    return Align(
                      alignment: Alignment.centerLeft,
                      child: _buildCompactQuickButtonsRow(t, tab, groups, visible),
                    );
                  }
                  return Column(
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
                                      padding: const EdgeInsets.only(right: 5),
                                      child: _miniToggle(
                                        t,
                                        g,
                                        g == _buttonGroup,
                                        () => _setUiState(() => _buttonGroup = g),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          _miniIconToggle(
                            t,
                            icon: Icons.add_rounded,
                            label: '新增',
                            active: false,
                            tooltip: '新增自定义快捷按钮',
                            onTap: () => unawaited(_openAddQuickButton()),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Expanded(
                        child: SingleChildScrollView(
                          child: Wrap(
                            spacing: 5,
                            runSpacing: 5,
                            children: [
                              for (final b in visible) _buildQuickButtonChip(t, tab, b),
                            ],
                          ),
                        ),
                      ),
                    ],
                  );
                },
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
                _setUiState(() => tab.showHidden = !tab.showHidden);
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
                                        final decoded = await tab.sftp!.readTextFileWithEncoding(e.fullPath);
                                        if (!mounted) return;
                                        final appCtrl = AppScope.of(context);
                                        final changed = await showSftpTextEditorDialog(
                                          context,
                                          sftp: tab.sftp!,
                                          remotePath: e.fullPath,
                                          initialText: decoded.text,
                                          charset: decoded.charset,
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

  Widget _miniToggle(NetPulseTokens t, String label, bool active, VoidCallback onTap, {Key? key}) => NpInteractive(
        pressScale: 0.95,
        hoverLiftY: -0.5,
        builder: (_, hovered, pressed) {
          final bg = active
              ? (hovered ? Color.lerp(t.accentSoft, t.accent, 0.14)! : t.accentSoft)
              : (pressed ? t.surfaceHover : (hovered ? t.surfaceHover : t.surface2));
          final bd = active
              ? (hovered ? t.accent : t.accentBorder)
              : (hovered ? t.borderStrong : t.border);
          return InkWell(
            key: key,
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            hoverColor: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: NpInteractive.springCurve,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: bd),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? t.accent : (hovered ? t.ink : t.ink2),
                ),
              ),
            ),
          );
        },
      );

  Widget _miniIconToggle(
    NetPulseTokens t, {
    Key? key,
    required IconData icon,
    required String label,
    required bool active,
    required String tooltip,
    required VoidCallback onTap,
  }) =>
      Tooltip(
        message: tooltip,
        child: NpInteractive(
          pressScale: 0.95,
          hoverLiftY: -0.5,
          builder: (_, hovered, pressed) {
            final bg = active
                ? (hovered ? Color.lerp(t.accentSoft, t.accent, 0.14)! : t.accentSoft)
                : (pressed ? t.surfaceHover : (hovered ? t.surfaceHover : t.surface2));
            final bd = active
                ? (hovered ? t.accent : t.accentBorder)
                : (hovered ? t.borderStrong : t.border);
            final fg = active ? t.accent : (hovered ? t.ink : t.ink2);
            return InkWell(
              key: key,
              onTap: onTap,
              borderRadius: BorderRadius.circular(6),
              hoverColor: Colors.transparent,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 140),
                curve: NpInteractive.springCurve,
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: bd),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 13, color: fg),
                    const SizedBox(width: 3),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        color: fg,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );

  Widget _iconBtn(NetPulseTokens t, IconData icon, String tooltip, VoidCallback? onTap) => Tooltip(
        message: tooltip,
        child: NpInteractive(
          enabled: onTap != null,
          pressScale: 0.90,
          hoverLiftY: 0,
          hoverScale: 1.04,
          builder: (_, hovered, pressed) => InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            hoverColor: Colors.transparent,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: NpInteractive.springCurve,
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: onTap == null
                    ? Colors.transparent
                    : (pressed ? t.surfaceHover : (hovered ? t.surface2 : Colors.transparent)),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: onTap != null && hovered ? t.border : Colors.transparent,
                ),
              ),
              child: Icon(
                icon,
                size: 16,
                color: onTap == null ? t.muted.withValues(alpha: 0.4) : (hovered ? t.ink : t.ink2),
              ),
            ),
          ),
        ),
      );
}
