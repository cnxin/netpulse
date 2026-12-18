import Darwin
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let icmpQueue = DispatchQueue(
    label: "com.cnxin.netpulse.icmp",
    qos: .userInitiated,
    attributes: .concurrent
  )
  private var icmpChannel: FlutterMethodChannel?
  private var wifiChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "com.cnxin.netpulse/icmp",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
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
        let out = IcmpProbe.probeHop(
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
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    wChannel.setMethodCallHandler { call, result in
      switch call.method {
      case "getCurrentWifi":
        result(["supported": false, "connected": false, "errorCode": "ios_sandbox"])
      case "scanWifi":
        result(["supported": false, "networks": [], "errorCode": "ios_sandbox"])
      case "requestPermission":
        result(false)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.wifiChannel = wChannel
  }
}

private struct IcmpProbeOutput: Sendable {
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

private enum IcmpProbe {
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
  ) -> IcmpProbeOutput {
    if mode != "icmp" {
      return IcmpProbeOutput(status: "unsupported", ip: nil, rttMs: nil, code: nil, message: "iOS 仅支持原生 ICMP 探针")
    }
    let family = isIpv6 ? AF_INET6 : AF_INET
    let proto = isIpv6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP
    let fd = socket(family, SOCK_DGRAM, proto)
    if fd < 0 {
      let err = errno
      let st = (err == EACCES || err == EPERM || err == EPROTONOSUPPORT || err == EAFNOSUPPORT)
        ? "unsupported" : "error"
      return IcmpProbeOutput(status: st, ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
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
        return IcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(EINVAL), message: "invalid ipv6")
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
        return IcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(EINVAL), message: "invalid ipv4")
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
      return IcmpProbeOutput(status: st, ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
    }

    let deadlineMs = startMs + Double(max(100, timeoutMs))
    var recvBuf = [UInt8](repeating: 0, count: 1024)
    while true {
      let remain = Int32(ceil(deadlineMs - monotonicMs()))
      if remain <= 0 {
        return IcmpProbeOutput(status: "timeout", ip: nil, rttMs: nil, code: nil, message: nil)
      }
      var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
      let pr = poll(&pfd, 1, remain)
      if pr < 0 {
        if errno == EINTR { continue }
        let err = errno
        return IcmpProbeOutput(status: "error", ip: nil, rttMs: nil, code: Int(err), message: String(cString: strerror(err)))
      }
      if pr == 0 {
        return IcmpProbeOutput(status: "timeout", ip: nil, rttMs: nil, code: nil, message: nil)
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
          return IcmpProbeOutput(status: "reply", ip: senderIp, rttMs: rttMs, code: 0, message: nil)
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
          return IcmpProbeOutput(status: type == 3 ? "ttl_exceeded" : "dest_unreach", ip: senderIp, rttMs: rttMs, code: Int(code), message: nil)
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
          return IcmpProbeOutput(status: "reply", ip: senderIp, rttMs: rttMs, code: 0, message: nil)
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
          return IcmpProbeOutput(status: type == 11 ? "ttl_exceeded" : "dest_unreach", ip: senderIp, rttMs: rttMs, code: Int(code), message: nil)
        }
      }
    }
  }
}
