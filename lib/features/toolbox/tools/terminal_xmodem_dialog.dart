import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/terminal_transport.dart';
import '../../../core/services/xmodem_service.dart';
import '../../../core/theme/app_tokens.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/np_components.dart';

/// Interactive dialog for sending files over a serial console using Xmodem / Ymodem (v2.7.0).
Future<XmodemResult?> showXmodemSendDialog(
  BuildContext context, {
  required TerminalTransport transport,
  required int baudRate,
}) async {
  XmodemMode mode = XmodemMode.xmodemAuto;
  String? fileName;
  Uint8List? fileBytes;
  bool running = false;
  bool cancelled = false;
  XmodemProgress? progress;
  XmodemResult? result;

  String fmtEta(int sec) {
    if (sec < 60) return '约 $sec 秒';
    final m = sec ~/ 60;
    final s = sec % 60;
    return '约 $m 分 $s 秒';
  }

  return showDialog<XmodemResult>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final t = NetPulseTokens.of(ctx);
        final eta = fileBytes != null ? XmodemService.estimateSeconds(fileBytes!.length, baudRate) : 0;
        final slowWarn = fileBytes != null && fileBytes!.length > 2 * 1024 * 1024 && baudRate <= 19200;

        Future<void> pickFile() async {
          try {
            final f = await openFile();
            if (f == null) return;
            final data = await f.readAsBytes();
            if (data.length > 64 * 1024 * 1024) {
              if (ctx.mounted) showNotice(ctx, '文件超过 64 MB 上限，串口传输请改用 TFTP / HTTP');
              return;
            }
            if (!ctx.mounted) return;
            setDlg(() {
              fileName = f.name;
              fileBytes = data;
              result = null;
              progress = null;
            });
          } catch (e) {
            if (ctx.mounted) showNotice(ctx, '读取文件失败：$e');
          }
        }

        Future<void> startSend() async {
          if (running || fileBytes == null || fileName == null) return;
          setDlg(() {
            running = true;
            cancelled = false;
            result = null;
            progress = XmodemProgress(
              stage: '准备发送…',
              bytesSent: 0,
              totalBytes: fileBytes!.length,
              blockNumber: 0,
              totalBlocks: (fileBytes!.length + mode.maxBlockSize - 1) ~/ mode.maxBlockSize,
              retries: 0,
            );
          });
          final res = await XmodemService.send(
            bytes: fileBytes!,
            fileName: fileName!,
            mode: mode,
            write: transport.write,
            input: transport.output,
            isCancelled: () => cancelled || !transport.isConnected,
            onProgress: (p) {
              if (ctx.mounted) setDlg(() => progress = p);
            },
          );
          if (!ctx.mounted) return;
          setDlg(() {
            running = false;
            result = res;
          });
        }

        return PopScope(
          canPop: !running,
          child: AlertDialog(
            title: const Text('串口文件发送（Xmodem / Ymodem）'),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const NpBanner(
                      tone: NpTone.accent,
                      icon: Icons.info_outline_rounded,
                      message: '请先在设备 BootROM / 终端启动接收（如 loadx / loady / Download with XMODEM），再点击「开始发送」。传输期间将暂停终端回显。',
                    ),
                    const SizedBox(height: 12),
                    const Text('传输协议', style: TextStyle(fontSize: 12)),
                    const SizedBox(height: 4),
                    NpDropdown<XmodemMode>(
                      value: mode,
                      items: XmodemMode.values.map((m) => (m, m.label)).toList(),
                      onChanged: running ? (_) {} : (v) => setDlg(() => mode = v),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        NpGhostButton(
                          label: fileName == null ? '选择固件 / 文件' : '重新选择',
                          icon: Icons.upload_file_outlined,
                          height: 36,
                          onPressed: running ? null : () => unawaited(pickFile()),
                        ),
                        if (fileName != null && fileBytes != null)
                          Text(
                            '$fileName · ${formatBytes(fileBytes!.length)}',
                            style: kMonoStyle.copyWith(fontSize: 12, color: t.ink),
                          ),
                      ],
                    ),
                    if (fileBytes != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        '当前波特率 $baudRate bps · 预计耗时 ${fmtEta(eta)}',
                        style: TextStyle(fontSize: 11.5, color: t.muted),
                      ),
                    ],
                    if (slowWarn) ...[
                      const SizedBox(height: 8),
                      const NpBanner(
                        tone: NpTone.warn,
                        icon: Icons.schedule_rounded,
                        message: '当前波特率较低且文件大于 2 MB，预计耗时较长。建议在 BootROM 中将波特率切至 115200，或使用「临时 TFTP / HTTP 服务」。',
                      ),
                    ],
                    if (progress != null) ...[
                      const SizedBox(height: 14),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: LinearProgressIndicator(
                          value: running && progress!.bytesSent == 0 ? null : progress!.fraction,
                          minHeight: 8,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${progress!.stage} · ${(progress!.fraction * 100).toStringAsFixed(1)}% · ${formatBytes(progress!.bytesSent)} / ${formatBytes(progress!.totalBytes)} · 重试 ${progress!.retries}',
                        style: kMonoStyle.copyWith(fontSize: 11.5, color: t.ink2),
                      ),
                    ],
                    if (result != null) ...[
                      const SizedBox(height: 10),
                      NpBanner(
                        tone: result!.success ? NpTone.ok : (result!.cancelled ? NpTone.warn : NpTone.err),
                        icon: result!.success ? Icons.check_circle_outline_rounded : Icons.error_outline_rounded,
                        message: result!.success
                            ? '传输完成：共发送 ${formatBytes(result!.bytesSent)}（${result!.totalBlocks} 块，${result!.usedCrc ? "CRC-16" : "校验和"}，重试 ${result!.retries} 次）。'
                            : (result!.error ?? '传输未完成'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (running)
                FilledButton(
                  onPressed: () => setDlg(() => cancelled = true),
                  child: const Text('中止传输'),
                )
              else ...[
                TextButton(
                  onPressed: () => Navigator.pop(ctx, result),
                  child: const Text('关闭'),
                ),
                FilledButton(
                  onPressed: fileBytes == null ? null : () => unawaited(startSend()),
                  child: const Text('开始发送'),
                ),
              ],
            ],
          ),
        );
      },
    ),
  );
}
