import 'dart:async';

import 'package:flutter/services.dart';
import 'package:usb_serial/usb_serial.dart';

import '../models/terminal_models.dart';
import '../utils/platform_info.dart';
import 'terminal_transport.dart';

/// Unified Serial Console transport:
/// - macOS / Windows: native `MethodChannel('com.cnxin.netpulse/serial')`
/// - Android: `usb_serial` USB-OTG (CP210x / CH340 / FTDI / PL2303 / CDC-ACM)
/// - iOS / Web / unsupported Linux: honest `UnsupportedError`
class SerialTransport {
  static const MethodChannel _channel = MethodChannel('com.cnxin.netpulse/serial');
  static bool _handlerRegistered = false;
  static final Map<int, _DesktopSerialTransport> _desktopPorts = {};

  static void _ensureDesktopHandler() {
    if (_handlerRegistered) return;
    _handlerRegistered = true;
    _channel.setMethodCallHandler((call) async {
      final args = call.arguments;
      if (args is! Map) return;
      final id = (args['id'] as num?)?.toInt();
      if (id == null) return;
      final port = _desktopPorts[id];
      if (port == null) return;
      if (call.method == 'onData') {
        final data = args['data'];
        if (data is Uint8List && data.isNotEmpty) {
          port._onData(data);
        }
      } else if (call.method == 'onClosed') {
        final reason = args['reason']?.toString() ?? '';
        port._onNativeClosed(reason);
      }
    });
  }

  static bool get isSupportedPlatform =>
      PlatformInfo.isMacOS || PlatformInfo.isWindows || PlatformInfo.isAndroid;

  static String get unsupportedReason {
    if (PlatformInfo.isIOS) {
      return 'iOS 系统沙盒禁止普通/无签名应用直接读写第三方 USB 串口芯片（仅限 MFi 认证配件）；请改用 SSH 或 Telnet。';
    }
    if (PlatformInfo.isWeb) {
      return 'Web 端暂不支持串口 Console，请使用桌面端或 Android 客户端。';
    }
    return '当前平台暂未提供原生串口通道，请使用 SSH 或 Telnet。';
  }

  static Future<List<SerialPortInfo>> listPorts() async {
    if (PlatformInfo.isWeb || PlatformInfo.isIOS) return const [];
    if (PlatformInfo.isAndroid) {
      final devices = await UsbSerial.listDevices();
      return devices.map((d) {
        final prod = (d.productName ?? '').trim();
        final mfr = (d.manufacturerName ?? '').trim();
        final vidPid = (d.vid != null && d.pid != null)
            ? '${d.vid!.toRadixString(16).padLeft(4, '0').toUpperCase()}:'
                '${d.pid!.toRadixString(16).padLeft(4, '0').toUpperCase()}'
            : '';
        final desc = [if (mfr.isNotEmpty) mfr, if (prod.isNotEmpty) prod, if (vidPid.isNotEmpty) vidPid].join(' · ');
        return SerialPortInfo(
          path: d.deviceName,
          displayName: prod.isNotEmpty ? prod : d.deviceName,
          description: desc,
          deviceId: d.deviceId,
        );
      }).toList();
    }
    if (PlatformInfo.isMacOS || PlatformInfo.isWindows || PlatformInfo.isLinux) {
      try {
        final raw = await _channel.invokeListMethod<dynamic>('listPorts');
        if (raw == null) return const [];
        final out = <SerialPortInfo>[];
        for (final item in raw) {
          if (item is! Map) continue;
          final path = item['path']?.toString() ?? '';
          if (path.isEmpty) continue;
          final name = item['displayName']?.toString() ?? path;
          final desc = item['description']?.toString() ?? '';
          out.add(SerialPortInfo(path: path, displayName: name, description: desc));
        }
        return out;
      } on MissingPluginException {
        return const [];
      }
    }
    return const [];
  }

  static Future<TerminalTransport> connect({
    required String path,
    int? deviceId,
    int baudRate = 9600,
    int dataBits = 8,
    String parity = 'none',
    String stopBits = '1',
    String flowControl = 'none',
  }) async {
    if (PlatformInfo.isIOS || PlatformInfo.isWeb) {
      throw UnsupportedError(unsupportedReason);
    }
    final cleanPath = path.trim();
    if (cleanPath.isEmpty && deviceId == null) {
      throw const FormatException('请先选择串口设备');
    }

    if (PlatformInfo.isAndroid) {
      return _AndroidUsbSerialTransport.connect(
        path: cleanPath,
        deviceId: deviceId,
        baudRate: baudRate,
        dataBits: dataBits,
        parity: parity,
        stopBits: stopBits,
        flowControl: flowControl,
      );
    }

    if (PlatformInfo.isMacOS || PlatformInfo.isWindows || PlatformInfo.isLinux) {
      _ensureDesktopHandler();
      try {
        final res = await _channel.invokeMapMethod<String, dynamic>('open', {
          'path': cleanPath,
          'baudRate': baudRate,
          'dataBits': dataBits,
          'parity': parity,
          'stopBits': stopBits,
          'flowControl': flowControl,
        });
        if (res == null || res['ok'] != true) {
          final msg = res?['message']?.toString() ?? '无法打开串口 $cleanPath';
          throw StateError(msg);
        }
        final id = (res['id'] as num?)?.toInt();
        if (id == null) throw StateError('原生串口通道未返回句柄 ID');
        final transport = _DesktopSerialTransport(id);
        _desktopPorts[id] = transport;
        return transport;
      } on MissingPluginException {
        throw UnsupportedError(unsupportedReason);
      }
    }

    throw UnsupportedError(unsupportedReason);
  }
}

class _DesktopSerialTransport extends TerminalTransport {
  _DesktopSerialTransport(this._id);

  final int _id;
  final _outCtrl = StreamController<Uint8List>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _done = Completer<void>();
  bool _closed = false;

  @override
  TerminalProtocol get protocol => TerminalProtocol.serial;

  @override
  TerminalCapabilities get capabilities => const TerminalCapabilities(
        supportsResize: false,
        supportsBreak: true,
        supportsSftp: false,
        supportsLinuxMonitor: false,
        supportsDtrRts: true,
        isPlaintext: true,
        supportsKeepAlive: false,
      );

  @override
  Stream<Uint8List> get output => _outCtrl.stream;

  @override
  Stream<String> get statusEvents => _statusCtrl.stream;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isConnected => !_closed;

  void _onData(Uint8List data) {
    if (!_closed && !_outCtrl.isClosed) {
      _outCtrl.add(data);
    }
  }

  void _onNativeClosed(String reason) {
    if (_closed) return;
    if (reason.isNotEmpty && !_statusCtrl.isClosed) {
      _statusCtrl.add('串口已断开：$reason');
    }
    unawaited(close(notifyNative: true));
  }

  @override
  void write(Uint8List data) {
    if (_closed || data.isEmpty) return;
    unawaited(
      SerialTransport._channel
          .invokeMethod<void>('write', {'id': _id, 'data': data})
          .catchError((Object e) {
        if (!_closed && !_statusCtrl.isClosed) {
          _statusCtrl.add('串口写入失败：$e');
        }
      }),
    );
  }

  @override
  Future<void> sendBreak() async {
    if (_closed) return;
    try {
      await SerialTransport._channel.invokeMethod<void>('sendBreak', {'id': _id});
    } catch (_) {}
  }

  @override
  Future<void> setDtrRts({bool? dtr, bool? rts}) async {
    if (_closed) return;
    try {
      await SerialTransport._channel.invokeMethod<void>('setDtrRts', {
        'id': _id,
        'dtr': ?dtr,
        'rts': ?rts,
      });
    } catch (_) {}
  }

  @override
  Future<void> close({bool notifyNative = true}) async {
    if (_closed) return;
    _closed = true;
    SerialTransport._desktopPorts.remove(_id);
    if (notifyNative) {
      try {
        await SerialTransport._channel.invokeMethod<void>('close', {'id': _id});
      } catch (_) {}
    }
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}

class _AndroidUsbSerialTransport extends TerminalTransport {
  _AndroidUsbSerialTransport._(this._port) {
    _sub = _port.inputStream?.listen(
      (data) {
        if (!_closed && data.isNotEmpty && !_outCtrl.isClosed) {
          _outCtrl.add(data);
        }
      },
      onError: (Object e) {
        if (!_closed && !_statusCtrl.isClosed) {
          _statusCtrl.add('USB 串口读取异常：$e');
        }
        unawaited(close());
      },
      onDone: () => unawaited(close()),
    );
  }

  final UsbPort _port;
  StreamSubscription<Uint8List>? _sub;
  final _outCtrl = StreamController<Uint8List>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _done = Completer<void>();
  bool _closed = false;

  static Future<_AndroidUsbSerialTransport> connect({
    required String path,
    int? deviceId,
    required int baudRate,
    required int dataBits,
    required String parity,
    required String stopBits,
    required String flowControl,
  }) async {
    int? targetId = deviceId;
    if (targetId == null) {
      final devices = await UsbSerial.listDevices();
      for (final d in devices) {
        if (d.deviceName == path) {
          targetId = d.deviceId;
          break;
        }
      }
    }
    if (targetId == null) {
      throw StateError('未找到匹配的 USB 串口设备，请拔插 OTG 线后刷新');
    }
    final port = await UsbSerial.createFromDeviceId(targetId);
    if (port == null) {
      throw StateError('无法创建 USB 串口（未授予 USB 权限或芯片不受支持）');
    }
    final opened = await port.open();
    if (!opened) {
      throw StateError('打开 USB 串口失败（可能未授予权限或被其他应用占用）');
    }
    try {
      final db = switch (dataBits) {
        5 => UsbPort.DATABITS_5,
        6 => UsbPort.DATABITS_6,
        7 => UsbPort.DATABITS_7,
        _ => UsbPort.DATABITS_8,
      };
      final sb = switch (stopBits) {
        '1.5' => UsbPort.STOPBITS_1_5,
        '2' => UsbPort.STOPBITS_2,
        _ => UsbPort.STOPBITS_1,
      };
      final par = switch (parity) {
        'odd' => UsbPort.PARITY_ODD,
        'even' => UsbPort.PARITY_EVEN,
        'mark' => UsbPort.PARITY_MARK,
        'space' => UsbPort.PARITY_SPACE,
        _ => UsbPort.PARITY_NONE,
      };
      final fc = switch (flowControl) {
        'rtscts' => UsbPort.FLOW_CONTROL_RTS_CTS,
        'xonxoff' => UsbPort.FLOW_CONTROL_XON_XOFF,
        _ => UsbPort.FLOW_CONTROL_OFF,
      };
      await port.setDTR(true);
      await port.setRTS(true);
      await port.setPortParameters(baudRate, db, sb, par);
      await port.setFlowControl(fc);
      return _AndroidUsbSerialTransport._(port);
    } catch (e) {
      try {
        await port.close();
      } catch (_) {}
      rethrow;
    }
  }

  @override
  TerminalProtocol get protocol => TerminalProtocol.serial;

  @override
  TerminalCapabilities get capabilities => const TerminalCapabilities(
        supportsResize: false,
        supportsBreak: false, // usb_serial 0.6.0 does not expose sendBreak
        supportsSftp: false,
        supportsLinuxMonitor: false,
        supportsDtrRts: true,
        isPlaintext: true,
        supportsKeepAlive: false,
      );

  @override
  Stream<Uint8List> get output => _outCtrl.stream;

  @override
  Stream<String> get statusEvents => _statusCtrl.stream;

  @override
  Future<void> get done => _done.future;

  @override
  bool get isConnected => !_closed;

  @override
  void write(Uint8List data) {
    if (_closed || data.isEmpty) return;
    unawaited(
      _port.write(data).catchError((Object e) {
        if (!_closed && !_statusCtrl.isClosed) {
          _statusCtrl.add('USB 串口写入失败：$e');
        }
      }),
    );
  }

  @override
  Future<void> setDtrRts({bool? dtr, bool? rts}) async {
    if (_closed) return;
    try {
      if (dtr != null) await _port.setDTR(dtr);
      if (rts != null) await _port.setRTS(rts);
    } catch (_) {}
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _sub?.cancel();
    _sub = null;
    try {
      await _port.close();
    } catch (_) {}
    if (!_outCtrl.isClosed) await _outCtrl.close();
    if (!_statusCtrl.isClosed) await _statusCtrl.close();
    if (!_done.isCompleted) _done.complete();
  }
}
