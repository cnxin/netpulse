import Cocoa
import CoreLocation
import CoreWLAN
import Darwin
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private let icmpQueue = DispatchQueue(
    label: "com.cnxin.netpulse.icmp",
    qos: .userInitiated,
    attributes: .concurrent
  )
  private let wifiQueue = DispatchQueue(
    label: "com.cnxin.netpulse.wifi",
    qos: .userInitiated
  )
  private let locationManager = CLLocationManager()
  private let serialManager = MacSerialManager()
  private var icmpChannel: FlutterMethodChannel?
  private var wifiChannel: FlutterMethodChannel?
  private var serialChannel: FlutterMethodChannel?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let channel = FlutterMethodChannel(
      name: "com.cnxin.netpulse/icmp",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    let queue = icmpQueue
    channel.setMethodCallHandler { call, result in
      guard call.method == "probeHop" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let args = call.arguments as? [String: Any],
            let ip = args["ip"] as? String, !ip.isEmpty
      else {
        result(["status": "error", "message": "empty ip"])
        return
      }
      let ttl = (args["ttl"] as? Int) ?? 64
      let seq = (args["seq"] as? Int) ?? 1
      let timeoutMs = (args["timeoutMs"] as? Int) ?? 1500
      let isIpv6 = (args["isIpv6"] as? Bool) ?? false
      let mode = (args["mode"] as? String) ?? "icmp"
      queue.async {
        let out = MacIcmpProbe.probeHop(
          ip: ip, ttl: ttl, seq: seq, timeoutMs: timeoutMs, isIpv6: isIpv6, mode: mode
        )
        DispatchQueue.main.async {
          result(out.toDict())
        }
      }
    }
    self.icmpChannel = channel

    let wChannel = FlutterMethodChannel(
      name: "com.cnxin.netpulse/wifi",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    let wQueue = wifiQueue
    let locMgr = locationManager
    wChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "getCurrentWifi":
        let authorized = MacWifiBridge.isLocationAuthorized(locMgr)
        wQueue.async {
          let payload = MacWifiBridge.getCurrentWifi(locationAuthorized: authorized)
          DispatchQueue.main.async { result(payload.toDict()) }
        }
      case "scanWifi":
        let authorized = MacWifiBridge.isLocationAuthorized(locMgr)
        wQueue.async {
          let payload = MacWifiBridge.scanWifi(locationAuthorized: authorized)
          DispatchQueue.main.async { result(payload.toDict()) }
        }
      case "requestPermission":
        DispatchQueue.main.async {
          locMgr.requestWhenInUseAuthorization()
          result(MacWifiBridge.isLocationAuthorized(locMgr))
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.wifiChannel = wChannel

    let sChannel = FlutterMethodChannel(
      name: "com.cnxin.netpulse/serial",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    let sMgr = serialManager
    sMgr.onData = { [weak sChannel] id, bytes in
      DispatchQueue.main.async {
        sChannel?.invokeMethod(
          "onData",
          arguments: ["id": id, "data": FlutterStandardTypedData(bytes: bytes)]
        )
      }
    }
    sMgr.onClosed = { [weak sChannel] id, reason in
      DispatchQueue.main.async {
        sChannel?.invokeMethod("onClosed", arguments: ["id": id, "reason": reason])
      }
    }
    sChannel.setMethodCallHandler { call, result in
      let args = (call.arguments as? [String: Any]) ?? [:]
      switch call.method {
      case "listPorts":
        result(MacSerialManager.listPorts())
      case "open":
        guard let path = args["path"] as? String, !path.isEmpty else {
          result(["ok": false, "message": "串口路径不能为空"])
          return
        }
        let baud = (args["baudRate"] as? Int) ?? 9600
        let dataBits = (args["dataBits"] as? Int) ?? 8
        let parity = (args["parity"] as? String) ?? "none"
        let stopBits = (args["stopBits"] as? String) ?? "1"
        let flow = (args["flowControl"] as? String) ?? "none"
        sMgr.open(
          path: path, baudRate: baud, dataBits: dataBits,
          parity: parity, stopBits: stopBits, flowControl: flow
        ) { payload in
          DispatchQueue.main.async { result(payload) }
        }
      case "write":
        guard let id = args["id"] as? Int,
              let typed = args["data"] as? FlutterStandardTypedData
        else {
          result(nil)
          return
        }
        sMgr.write(id: id, data: typed.data)
        result(nil)
      case "sendBreak":
        if let id = args["id"] as? Int {
          sMgr.sendBreak(id: id)
        }
        result(nil)
      case "setDtrRts":
        if let id = args["id"] as? Int {
          sMgr.setDtrRts(id: id, dtr: args["dtr"] as? Bool, rts: args["rts"] as? Bool)
        }
        result(nil)
      case "close":
        if let id = args["id"] as? Int {
          sMgr.close(id: id)
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.serialChannel = sChannel

    super.awakeFromNib()
  }

  override func close() {
    serialManager.closeAll()
    super.close()
  }
}

private struct MacIcmpProbeOutput: Sendable {
  let status: String
  let ip: String?
  let rttMs: Double?
  let code: Int?
  let message: String?

  func toDict() -> [String: Any] {
    var d: [String: Any] = ["status": status]
    if let ip = ip, !ip.isEmpty { d["ip"] = ip }
    if let rttMs = rttMs { d["rttMs"] = rttMs }
    if let code = code { d["code"] = code }
    if let message = message, !message.isEmpty { d["message"] = message }
    return d
  }
}

private enum MacIcmpProbe {
  private static func checksum(_ data: [UInt8]) -> UInt16 {
    var sum: UInt32 = 0
    var i = 0
    while i + 1 < data.count {
      sum &+= (UInt32(data[i]) << 8) | UInt32(data[i + 1])
      i += 2
    }
    if i < data.count { sum &+= UInt32(data[i]) << 8 }
    while (sum >> 16) != 0 { sum = (sum & 0xFFFF) &+ (sum >> 16) }
    return ~UInt16(truncatingIfNeeded: sum)
  }

  private static func monotonicMs() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000.0
  }

  static func probeHop(
    ip: String, ttl: Int, seq: Int, timeoutMs: Int, isIpv6: Bool, mode: String
  ) -> MacIcmpProbeOutput {
    if mode != "icmp" {
      return MacIcmpProbeOutput(status: "unsupported", ip: nil, rttMs: nil, code: nil, message: "macOS 原生引擎仅支持 ICMP")
    }
    let family = isIpv6 ? AF_INET6 : AF_INET
    let proto = isIpv6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP
    let fd = socket(family, SOCK_DGRAM, proto)
    if fd < 0 {
      let err = errno
      let st = (err == EACCES || err == EPERM || err == EPROTONOSUPPORT || err == EAFNOSUPPORT)
        ? "unsupported" : "error"
      return MacIcmpProbeOutput(status: st, ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
    }
    defer { close(fd) }

    var ttlVal = Int32(max(1, min(255, ttl)))
    let lvl = isIpv6 ? IPPROTO_IPV6 : IPPROTO_IP
    let opt = isIpv6 ? IPV6_UNICAST_HOPS : IP_TTL
    _ = setsockopt(fd, lvl, opt, &ttlVal, socklen_t(MemoryLayout<Int32>.size))

    let seq16 = UInt16(seq & 0xFFFF)
    let id16 = UInt16((seq ^ 0x4E50) & 0xFFFF)
    let payload: [UInt8] = Array("NetPulse-ICMP-Probe-Payload-203".utf8) + [0]
    var pkt: [UInt8] = [
      isIpv6 ? 128 : 8, 0, 0, 0,
      UInt8(id16 >> 8), UInt8(id16 & 0xFF),
      UInt8(seq16 >> 8), UInt8(seq16 & 0xFF),
    ] + payload
    if !isIpv6 {
      let csum = checksum(pkt)
      pkt[2] = UInt8(csum >> 8)
      pkt[3] = UInt8(csum & 0xFF)
    }

    var targetAddr4: [UInt8] = []
    var targetAddr6: [UInt8] = []
    let startMs: Double
    var sent: Int = -1
    if isIpv6 {
      var addr = sockaddr_in6()
      addr.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      addr.sin6_family = sa_family_t(AF_INET6)
      guard ip.withCString({ inet_pton(AF_INET6, $0, &addr.sin6_addr) }) == 1 else {
        return MacIcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(EINVAL), message: "invalid ipv6")
      }
      targetAddr6 = withUnsafeBytes(of: &addr.sin6_addr) { Array($0) }
      startMs = monotonicMs()
      sent = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          sendto(fd, pkt, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
      }
    } else {
      var addr = sockaddr_in()
      addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      addr.sin_family = sa_family_t(AF_INET)
      guard ip.withCString({ inet_pton(AF_INET, $0, &addr.sin_addr) }) == 1 else {
        return MacIcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(EINVAL), message: "invalid ipv4")
      }
      targetAddr4 = withUnsafeBytes(of: &addr.sin_addr) { Array($0) }
      startMs = monotonicMs()
      sent = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          sendto(fd, pkt, pkt.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
      }
    }
    if sent < 0 {
      let err = errno
      let st = (err == EACCES || err == EPERM) ? "unsupported" : "error"
      return MacIcmpProbeOutput(status: st, ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
    }

    let deadlineMs = startMs + Double(max(100, timeoutMs))
    var recvBuf = [UInt8](repeating: 0, count: 1024)
    while true {
      let remain = Int32(ceil(deadlineMs - monotonicMs()))
      if remain <= 0 {
        return MacIcmpProbeOutput(status: "timeout", ip: nil, rttMs: nil, code: nil, message: nil)
      }
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let pr = poll(&pfd, 1, remain)
      if pr < 0 {
        if errno == EINTR { continue }
        let err = errno
        return MacIcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
      }
      if pr == 0 {
        return MacIcmpProbeOutput(status: "timeout", ip: nil, rttMs: nil, code: nil, message: nil)
      }

      var fromStorage = sockaddr_storage()
      var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
      let n = withUnsafeMutablePointer(to: &fromStorage) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          recvfrom(fd, &recvBuf, recvBuf.count, MSG_DONTWAIT, sa, &fromLen)
        }
      }
      if n <= 0 { continue }
      let rttMs = max(0.05, monotonicMs() - startMs)

      var ipStrBuf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
      var senderIp = ""
      if fromStorage.ss_family == sa_family_t(AF_INET6) {
        withUnsafePointer(to: &fromStorage) { ptr in
          ptr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { s6 in
            var a = s6.pointee.sin6_addr
            if inet_ntop(AF_INET6, &a, &ipStrBuf, socklen_t(ipStrBuf.count)) != nil {
              senderIp = String(cString: ipStrBuf)
            }
          }
        }
        guard n >= 8 else { continue }
        let type = recvBuf[0]
        let code = recvBuf[1]
        if type == 129 {
          let rSeq = (UInt16(recvBuf[6]) << 8) | UInt16(recvBuf[7])
          if rSeq != seq16 { continue }
          return MacIcmpProbeOutput(status: "reply", ip: senderIp, rttMs: rttMs, code: 0, message: nil)
        } else if type == 3 || type == 1 {
          guard n >= 56,
                targetAddr6.count == 16,
                (recvBuf[8] >> 4) == 6,
                recvBuf[14] == 58,
                recvBuf[48] == 128 else { continue }
          var dstMatch = true
          for i in 0..<16 {
            if recvBuf[32 + i] != targetAddr6[i] {
              dstMatch = false
              break
            }
          }
          if !dstMatch { continue }
          let origSeq = (UInt16(recvBuf[54]) << 8) | UInt16(recvBuf[55])
          if origSeq != seq16 { continue }
          return MacIcmpProbeOutput(status: type == 3 ? "ttl_exceeded" : "dest_unreach", ip: senderIp, rttMs: rttMs, code: Int(code), message: nil)
        }
      } else if fromStorage.ss_family == sa_family_t(AF_INET) {
        withUnsafePointer(to: &fromStorage) { ptr in
          ptr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { s4 in
            var a = s4.pointee.sin_addr
            if inet_ntop(AF_INET, &a, &ipStrBuf, socklen_t(ipStrBuf.count)) != nil {
              senderIp = String(cString: ipStrBuf)
            }
          }
        }
        let ihl = (n >= 20 && (recvBuf[0] >> 4) == 4 && (recvBuf[0] & 0x0F) >= 5) ? Int(recvBuf[0] & 0x0F) * 4 : 0
        guard n >= ihl + 8 else { continue }
        let type = recvBuf[ihl]
        let code = recvBuf[ihl + 1]
        if type == 0 {
          let rSeq = (UInt16(recvBuf[ihl + 6]) << 8) | UInt16(recvBuf[ihl + 7])
          if rSeq != seq16 { continue }
          return MacIcmpProbeOutput(status: "reply", ip: senderIp, rttMs: rttMs, code: 0, message: nil)
        } else if type == 11 || type == 3 {
          let innerOff = ihl + 8
          guard n >= innerOff + 20,
                targetAddr4.count == 4,
                (recvBuf[innerOff] >> 4) == 4,
                (recvBuf[innerOff] & 0x0F) >= 5,
                recvBuf[innerOff + 9] == 1 else { continue }
          let innerIhl = Int(recvBuf[innerOff] & 0x0F) * 4
          let innerIcmp = innerOff + innerIhl
          guard n >= innerIcmp + 8,
                recvBuf[innerIcmp] == 8 else { continue }
          if recvBuf[innerOff + 16] != targetAddr4[0] ||
             recvBuf[innerOff + 17] != targetAddr4[1] ||
             recvBuf[innerOff + 18] != targetAddr4[2] ||
             recvBuf[innerOff + 19] != targetAddr4[3] {
            continue
          }
          let origSeq = (UInt16(recvBuf[innerIcmp + 6]) << 8) | UInt16(recvBuf[innerIcmp + 7])
          if origSeq != seq16 { continue }
          return MacIcmpProbeOutput(status: type == 11 ? "ttl_exceeded" : "dest_unreach", ip: senderIp, rttMs: rttMs, code: Int(code), message: nil)
        }
      }
    }
  }
}


private struct MacWifiCurrentPayload: Sendable {
  let supported: Bool
  let connected: Bool
  let ssid: String?
  let bssid: String?
  let isRedacted: Bool
  let needsLocationPermission: Bool
  let rssiDbm: Int?
  let noiseDbm: Int?
  let channelNumber: Int?
  let channelWidthMhz: Int?
  let band: String?
  let txRateMbps: Double?
  let phyMode: String?
  let security: String?
  let interfaceName: String?
  let countryCode: String?
  let errorCode: String?

  func toDict() -> [String: Any] {
    var d: [String: Any] = [
      "supported": supported,
      "connected": connected,
      "isRedacted": isRedacted,
      "needsLocationPermission": needsLocationPermission,
      "source": "CoreWLAN",
    ]
    if let ssid = ssid, !ssid.isEmpty { d["ssid"] = ssid }
    if let bssid = bssid, !bssid.isEmpty { d["bssid"] = bssid }
    if let rssiDbm = rssiDbm { d["rssiDbm"] = rssiDbm }
    if let noiseDbm = noiseDbm { d["noiseDbm"] = noiseDbm }
    if let channelNumber = channelNumber { d["channelNumber"] = channelNumber }
    if let channelWidthMhz = channelWidthMhz { d["channelWidthMhz"] = channelWidthMhz }
    if let band = band, !band.isEmpty { d["band"] = band }
    if let txRateMbps = txRateMbps, txRateMbps > 0 { d["txRateMbps"] = txRateMbps }
    if let phyMode = phyMode, !phyMode.isEmpty { d["phyMode"] = phyMode }
    if let security = security, !security.isEmpty { d["security"] = security }
    if let interfaceName = interfaceName, !interfaceName.isEmpty { d["interfaceName"] = interfaceName }
    if let countryCode = countryCode, !countryCode.isEmpty { d["countryCode"] = countryCode }
    if let errorCode = errorCode, !errorCode.isEmpty { d["errorCode"] = errorCode }
    return d
  }
}

private struct MacWifiNetworkItem: Sendable {
  let ssid: String?
  let bssid: String?
  let isRedacted: Bool
  let isCurrent: Bool
  let rssiDbm: Int
  let noiseDbm: Int
  let channelNumber: Int?
  let channelWidthMhz: Int
  let band: String?
  let phyMode: String?
  let security: String?

  func toDict() -> [String: Any] {
    var d: [String: Any] = [
      "isRedacted": isRedacted,
      "isCurrent": isCurrent,
      "rssiDbm": rssiDbm,
      "noiseDbm": noiseDbm,
      "channelWidthMhz": channelWidthMhz,
    ]
    if let ssid = ssid, !ssid.isEmpty { d["ssid"] = ssid }
    if let bssid = bssid, !bssid.isEmpty { d["bssid"] = bssid }
    if let channelNumber = channelNumber { d["channelNumber"] = channelNumber }
    if let band = band, !band.isEmpty { d["band"] = band }
    if let phyMode = phyMode, !phyMode.isEmpty { d["phyMode"] = phyMode }
    if let security = security, !security.isEmpty { d["security"] = security }
    return d
  }
}

private struct MacWifiScanPayload: Sendable {
  let supported: Bool
  let needsLocationPermission: Bool
  let currentBssid: String?
  let networks: [MacWifiNetworkItem]
  let errorCode: String?
  let note: String?

  func toDict() -> [String: Any] {
    var d: [String: Any] = [
      "supported": supported,
      "needsLocationPermission": needsLocationPermission,
      "source": "CoreWLAN",
      "networks": networks.map { $0.toDict() },
    ]
    if let currentBssid = currentBssid, !currentBssid.isEmpty { d["currentBssid"] = currentBssid }
    if let errorCode = errorCode, !errorCode.isEmpty { d["errorCode"] = errorCode }
    if let note = note, !note.isEmpty { d["note"] = note }
    return d
  }
}

private enum MacWifiBridge {
  static func isLocationAuthorized(_ mgr: CLLocationManager) -> Bool {
    if #available(macOS 11.0, *) {
      let st = mgr.authorizationStatus
      return st == .authorizedAlways || st == .authorized
    }
    return CLLocationManager.authorizationStatus() == .authorizedAlways
  }

  private static func primaryInterface() -> CWInterface? {
    let client = CWWiFiClient.shared()
    if let def = client.interface() {
      return def
    }
    return client.interfaces()?.first
  }

  private static func bandString(_ raw: Int) -> String? {
    switch raw {
    case 1: return "2.4 GHz"
    case 2: return "5 GHz"
    case 3: return "6 GHz"
    default: return nil
    }
  }

  private static func widthMhz(_ raw: Int) -> Int? {
    switch raw {
    case 1: return 20
    case 2: return 40
    case 3: return 80
    case 4: return 160
    case 5: return 320
    default: return nil
    }
  }

  private static func phyString(_ raw: Int) -> String? {
    switch raw {
    case 1: return "802.11a"
    case 2: return "802.11b"
    case 3: return "802.11g"
    case 4: return "Wi-Fi 4 (802.11n)"
    case 5: return "Wi-Fi 5 (802.11ac)"
    case 6: return "Wi-Fi 6 (802.11ax)"
    case 7: return "Wi-Fi 7 (802.11be)"
    default: return nil
    }
  }

  private static func securityString(_ raw: Int) -> String? {
    switch raw {
    case 0: return "Open"
    case 1: return "WEP"
    case 2: return "WPA-PSK"
    case 3: return "WPA/WPA2-PSK"
    case 4: return "WPA2-PSK"
    case 5: return "WPA/WPA2"
    case 6: return "Dynamic WEP"
    case 7: return "WPA-Enterprise"
    case 8: return "WPA/WPA2-Enterprise"
    case 9: return "WPA2-Enterprise"
    case 10: return "Enterprise"
    case 11: return "WPA3-SAE"
    case 12: return "WPA3-Enterprise"
    case 13: return "WPA2/WPA3-SAE"
    case 14: return "OWE"
    case 15: return "OWE-Transition"
    default: return nil
    }
  }

  private static func networkPhyString(_ net: CWNetwork) -> String? {
    for raw in [7, 6, 5, 4, 3, 1, 2] {
      if let mode = CWPHYMode(rawValue: raw), net.supportsPHYMode(mode) {
        return phyString(raw)
      }
    }
    return nil
  }

  private static func networkSecurityString(_ net: CWNetwork) -> String? {
    for raw in [13, 11, 12, 4, 9, 3, 2, 8, 7, 15, 14, 1, 6, 0] {
      if let sec = CWSecurity(rawValue: raw), net.supportsSecurity(sec) {
        return securityString(raw)
      }
    }
    return nil
  }

  static func getCurrentWifi(locationAuthorized: Bool) -> MacWifiCurrentPayload {
    guard let iface = primaryInterface() else {
      return MacWifiCurrentPayload(
        supported: true, connected: false, ssid: nil, bssid: nil, isRedacted: false,
        needsLocationPermission: false, rssiDbm: nil, noiseDbm: nil, channelNumber: nil,
        channelWidthMhz: nil, band: nil, txRateMbps: nil, phyMode: nil, security: nil,
        interfaceName: nil, countryCode: nil, errorCode: "no_interface"
      )
    }
    if !iface.powerOn() {
      return MacWifiCurrentPayload(
        supported: true, connected: false, ssid: nil, bssid: nil, isRedacted: false,
        needsLocationPermission: false, rssiDbm: nil, noiseDbm: nil, channelNumber: nil,
        channelWidthMhz: nil, band: nil, txRateMbps: nil, phyMode: nil, security: nil,
        interfaceName: iface.interfaceName, countryCode: nil, errorCode: "wifi_disabled"
      )
    }
    let ch = iface.wlanChannel()
    let rssi = iface.rssiValue()
    let noise = iface.noiseMeasurement()
    let connected = (ch != nil && ch!.channelNumber > 0) || rssi != 0
    if !connected {
      return MacWifiCurrentPayload(
        supported: true, connected: false, ssid: nil, bssid: nil, isRedacted: false,
        needsLocationPermission: false, rssiDbm: nil, noiseDbm: nil, channelNumber: nil,
        channelWidthMhz: nil, band: nil, txRateMbps: nil, phyMode: nil, security: nil,
        interfaceName: iface.interfaceName, countryCode: iface.countryCode(), errorCode: nil
      )
    }
    let ssid = iface.ssid()
    let bssid = iface.bssid()?.uppercased()
    let redacted = (ssid == nil && !locationAuthorized)
    return MacWifiCurrentPayload(
      supported: true,
      connected: true,
      ssid: ssid,
      bssid: bssid,
      isRedacted: redacted,
      needsLocationPermission: redacted,
      rssiDbm: rssi != 0 ? rssi : nil,
      noiseDbm: noise != 0 ? noise : nil,
      channelNumber: ch?.channelNumber,
      channelWidthMhz: ch != nil ? widthMhz(ch!.channelWidth.rawValue) : nil,
      band: ch != nil ? bandString(ch!.channelBand.rawValue) : nil,
      txRateMbps: iface.transmitRate(),
      phyMode: phyString(iface.activePHYMode().rawValue),
      security: securityString(iface.security().rawValue),
      interfaceName: iface.interfaceName,
      countryCode: iface.countryCode(),
      errorCode: nil
    )
  }

  static func scanWifi(locationAuthorized: Bool) -> MacWifiScanPayload {
    guard let iface = primaryInterface() else {
      return MacWifiScanPayload(
        supported: true, needsLocationPermission: false, currentBssid: nil,
        networks: [], errorCode: "no_interface", note: nil
      )
    }
    if !iface.powerOn() {
      return MacWifiScanPayload(
        supported: true, needsLocationPermission: false, currentBssid: nil,
        networks: [], errorCode: "wifi_disabled", note: nil
      )
    }
    let currentBssid = iface.bssid()?.uppercased()
    let currentCh = iface.wlanChannel()?.channelNumber
    let currentBand = iface.wlanChannel() != nil ? bandString(iface.wlanChannel()!.channelBand.rawValue) : nil
    do {
      let found = try iface.scanForNetworks(withName: nil)
      var items: [MacWifiNetworkItem] = []
      var anyRedacted = false
      for net in found {
        let ch = net.wlanChannel
        let bssid = net.bssid?.uppercased()
        let ssid = net.ssid
        let redacted = (ssid == nil && !locationAuthorized)
        if redacted { anyRedacted = true }
        let band = ch != nil ? bandString(ch!.channelBand.rawValue) : nil
        let isCur = (currentBssid != nil && bssid != nil && bssid == currentBssid)
        items.append(MacWifiNetworkItem(
          ssid: ssid,
          bssid: bssid,
          isRedacted: redacted,
          isCurrent: isCur,
          rssiDbm: net.rssiValue,
          noiseDbm: net.noiseMeasurement,
          channelNumber: ch?.channelNumber,
          channelWidthMhz: (ch != nil ? widthMhz(ch!.channelWidth.rawValue) : nil) ?? 20,
          band: band,
          phyMode: networkPhyString(net),
          security: networkSecurityString(net)
        ))
      }
      // If macOS redacted all BSSIDs, ensure the currently connected link isn't lost if scan returned empty.
      if items.isEmpty, let cCh = currentCh, cCh > 0 {
        items.append(MacWifiNetworkItem(
          ssid: iface.ssid(),
          bssid: currentBssid,
          isRedacted: !locationAuthorized && iface.ssid() == nil,
          isCurrent: true,
          rssiDbm: iface.rssiValue(),
          noiseDbm: iface.noiseMeasurement(),
          channelNumber: cCh,
          channelWidthMhz: (iface.wlanChannel() != nil ? widthMhz(iface.wlanChannel()!.channelWidth.rawValue) : nil) ?? 20,
          band: currentBand,
          phyMode: phyString(iface.activePHYMode().rawValue),
          security: securityString(iface.security().rawValue)
        ))
      }
      return MacWifiScanPayload(
        supported: true,
        needsLocationPermission: anyRedacted || (!locationAuthorized && currentBssid == nil),
        currentBssid: currentBssid,
        networks: items,
        errorCode: nil,
        note: nil
      )
    } catch {
      return MacWifiScanPayload(
        supported: true,
        needsLocationPermission: !locationAuthorized,
        currentBssid: currentBssid,
        networks: [],
        errorCode: nil,
        note: "CoreWLAN 扫描失败：\(error.localizedDescription)"
      )
    }
  }
}

private final class MacSerialManager: @unchecked Sendable {
  private final class PortEntry {
    let fd: Int32
    let source: DispatchSourceRead
    init(fd: Int32, source: DispatchSourceRead) {
      self.fd = fd
      self.source = source
    }
  }

  // Stable Darwin ioctl request codes (64-bit LP64):
  // TIOCMBIS = _IOW('t', 108, int), TIOCMBIC = _IOW('t', 107, int), IOSSIOSPEED = _IOW('T', 2, speed_t)
  private static let kTiocmbis: UInt = 0x8004_746C
  private static let kTiocmbic: UInt = 0x8004_746B
  private static let kIossiospeed: UInt = 0x8008_5402

  private let lock = NSLock()
  private let ioQueue = DispatchQueue(label: "com.cnxin.netpulse.serial", qos: .userInitiated)
  private var nextId: Int = 1
  private var ports: [Int: PortEntry] = [:]

  var onData: ((Int, Data) -> Void)?
  var onClosed: ((Int, String) -> Void)?

  static func listPorts() -> [[String: String]] {
    let fm = FileManager.default
    guard let entries = try? fm.contentsOfDirectory(atPath: "/dev") else {
      return []
    }
    var out: [[String: String]] = []
    for name in entries.sorted() {
      guard name.hasPrefix("cu.") else { continue }
      if name == "cu.debug-console" || name == "cu.wlan-debug" { continue }
      let path = "/dev/\(name)"
      let lower = name.lowercased()
      let desc: String
      if lower.contains("usbserial") || lower.contains("ftdi") {
        desc = "USB-to-Serial (FTDI / 串口线)"
      } else if lower.contains("slab_usbtouart") || lower.contains("cp210") {
        desc = "USB-to-UART (CP210x)"
      } else if lower.contains("wchusbserial") || lower.contains("ch34") {
        desc = "USB-to-Serial (CH340/CH341)"
      } else if lower.contains("usbmodem") {
        desc = "USB CDC-ACM Modem / Console"
      } else if lower.contains("pl2303") {
        desc = "USB-to-Serial (PL2303)"
      } else if lower.contains("bluetooth") {
        desc = "Bluetooth 虚拟串口"
      } else {
        desc = "macOS POSIX 串口"
      }
      out.append(["path": path, "displayName": name, "description": desc])
    }
    // Prefer USB serial adapters over Bluetooth entries.
    return out.sorted { a, b in
      let aBt = (a["displayName"] ?? "").lowercased().contains("bluetooth")
      let bBt = (b["displayName"] ?? "").lowercased().contains("bluetooth")
      if aBt != bBt { return !aBt }
      return (a["displayName"] ?? "") < (b["displayName"] ?? "")
    }
  }

  func open(
    path: String,
    baudRate: Int,
    dataBits: Int,
    parity: String,
    stopBits: String,
    flowControl: String,
    completion: @escaping @Sendable ([String: Any]) -> Void
  ) {
    ioQueue.async { [weak self] in
      guard let self = self else { return }
      let fd = path.withCString { cPath in
        Darwin.open(cPath, O_RDWR | O_NOCTTY | O_NONBLOCK)
      }
      if fd < 0 {
        let err = errno
        completion(["ok": false, "message": "打开 \(path) 失败：\(String(cString: strerror(err))) (errno=\(err))"])
        return
      }

      var tio = termios()
      if tcgetattr(fd, &tio) != 0 {
        let err = errno
        Darwin.close(fd)
        completion(["ok": false, "message": "读取串口属性失败：\(String(cString: strerror(err)))"])
        return
      }

      cfmakeraw(&tio)
      tio.c_cflag |= tcflag_t(CLOCAL) | tcflag_t(CREAD)
      tio.c_cflag &= ~tcflag_t(CSIZE)
      switch dataBits {
      case 5: tio.c_cflag |= tcflag_t(CS5)
      case 6: tio.c_cflag |= tcflag_t(CS6)
      case 7: tio.c_cflag |= tcflag_t(CS7)
      default: tio.c_cflag |= tcflag_t(CS8)
      }

      tio.c_cflag &= ~(tcflag_t(PARENB) | tcflag_t(PARODD))
      switch parity {
      case "odd":
        tio.c_cflag |= tcflag_t(PARENB) | tcflag_t(PARODD)
      case "even":
        tio.c_cflag |= tcflag_t(PARENB)
      default:
        break
      }

      if stopBits == "2" {
        tio.c_cflag |= tcflag_t(CSTOPB)
      } else {
        tio.c_cflag &= ~tcflag_t(CSTOPB)
      }

      let rtsCtsMask = tcflag_t(CCTS_OFLOW) | tcflag_t(CRTS_IFLOW)
      tio.c_cflag &= ~rtsCtsMask
      tio.c_iflag &= ~(tcflag_t(IXON) | tcflag_t(IXOFF) | tcflag_t(IXANY))
      if flowControl == "rtscts" {
        tio.c_cflag |= rtsCtsMask
      } else if flowControl == "xonxoff" {
        tio.c_iflag |= tcflag_t(IXON) | tcflag_t(IXOFF)
      }

      withUnsafeMutableBytes(of: &tio.c_cc) { raw in
        if Int(VMIN) < raw.count { raw[Int(VMIN)] = 1 }
        if Int(VTIME) < raw.count { raw[Int(VTIME)] = 0 }
      }

      let safeBaud = max(50, baudRate)
      let speedOk = cfsetspeed(&tio, speed_t(safeBaud)) == 0
      if tcsetattr(fd, TCSANOW, &tio) != 0 {
        let err = errno
        Darwin.close(fd)
        completion(["ok": false, "message": "应用串口参数失败：\(String(cString: strerror(err)))"])
        return
      }
      if !speedOk {
        var customSpeed = speed_t(safeBaud)
        _ = withUnsafeMutablePointer(to: &customSpeed) { ptr in
          ioctl(fd, Self.kIossiospeed, ptr)
        }
      }
      tcflush(fd, TCIOFLUSH)

      // Assert DTR & RTS on open (standard for console cables).
      var modemBits = Int32(TIOCM_DTR | TIOCM_RTS)
      _ = withUnsafeMutablePointer(to: &modemBits) { ptr in
        ioctl(fd, Self.kTiocmbis, ptr)
      }

      self.lock.lock()
      let id = self.nextId
      self.nextId += 1
      self.lock.unlock()

      let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.ioQueue)
      source.setEventHandler { [weak self] in
        guard let self = self else { return }
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
          let n = Darwin.read(fd, &buf, buf.count)
          if n > 0 {
            let chunk = Data(buf[0..<n])
            self.onData?(id, chunk)
          } else if n == 0 {
            self.removeAndCancel(id: id, reason: "设备已断开")
            break
          } else {
            let err = errno
            if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
              break
            }
            self.removeAndCancel(id: id, reason: String(cString: strerror(err)))
            break
          }
        }
      }
      source.setCancelHandler {
        Darwin.close(fd)
      }

      self.lock.lock()
      self.ports[id] = PortEntry(fd: fd, source: source)
      self.lock.unlock()
      source.resume()

      completion(["ok": true, "id": id])
    }
  }

  func write(id: Int, data: Data) {
    ioQueue.async { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      let fd = self.ports[id]?.fd
      self.lock.unlock()
      guard let fd = fd, !data.isEmpty else { return }
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < data.count {
          let n = Darwin.write(fd, base.advanced(by: written), data.count - written)
          if n > 0 {
            written += n
          } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
            usleep(1000)
          } else {
            break
          }
        }
      }
    }
  }

  func sendBreak(id: Int) {
    ioQueue.async { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      let fd = self.ports[id]?.fd
      self.lock.unlock()
      if let fd = fd {
        _ = tcsendbreak(fd, 0)
      }
    }
  }

  func setDtrRts(id: Int, dtr: Bool?, rts: Bool?) {
    ioQueue.async { [weak self] in
      guard let self = self else { return }
      self.lock.lock()
      let fd = self.ports[id]?.fd
      self.lock.unlock()
      guard let fd = fd else { return }
      if let dtr = dtr {
        var bit = Int32(TIOCM_DTR)
        _ = withUnsafeMutablePointer(to: &bit) { ptr in
          ioctl(fd, dtr ? Self.kTiocmbis : Self.kTiocmbic, ptr)
        }
      }
      if let rts = rts {
        var bit = Int32(TIOCM_RTS)
        _ = withUnsafeMutablePointer(to: &bit) { ptr in
          ioctl(fd, rts ? Self.kTiocmbis : Self.kTiocmbic, ptr)
        }
      }
    }
  }

  private func removeAndCancel(id: Int, reason: String) {
    lock.lock()
    let entry = ports.removeValue(forKey: id)
    lock.unlock()
    if let entry = entry {
      entry.source.cancel()
      onClosed?(id, reason)
    }
  }

  func close(id: Int) {
    lock.lock()
    let entry = ports.removeValue(forKey: id)
    lock.unlock()
    entry?.source.cancel()
  }

  func closeAll() {
    lock.lock()
    let all = Array(ports.values)
    ports.removeAll()
    lock.unlock()
    for entry in all {
      entry.source.cancel()
    }
  }
}
