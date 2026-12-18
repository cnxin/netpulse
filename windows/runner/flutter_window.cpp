#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <wlanapi.h>
#include <icmpapi.h>

#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <map>
#include <optional>
#include <string>
#include <thread>

#include "flutter/generated_plugin_registrant.h"

namespace {

constexpr UINT kWmIcmpResult = WM_APP + 101;

struct IcmpAsyncResult {
  uint64_t request_id;
  flutter::EncodableMap payload;
};

flutter::EncodableMap RunWinIcmpProbe(const std::string& ip, int ttl,
                                      int timeout_ms, bool is_ipv6,
                                      const std::string& mode) {
  flutter::EncodableMap out;
  if (mode != "icmp") {
    out[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unsupported");
    out[flutter::EncodableValue("message")] =
        flutter::EncodableValue("Windows native engine supports ICMP only");
    return out;
  }

  const UCHAR safe_ttl = static_cast<UCHAR>(std::clamp(ttl, 1, 255));
  const DWORD safe_timeout =
      static_cast<DWORD>(std::clamp(timeout_ms, 100, 10000));
  char send_data[32] = "NetPulse-ICMP-Probe-Payload-203";
  IP_OPTION_INFORMATION opt = {};
  opt.Ttl = safe_ttl;

  auto classify = [&](DWORD status_code, const std::string& sender_ip,
                      double rtt_ms) {
    if (status_code == IP_SUCCESS) {
      out[flutter::EncodableValue("status")] = flutter::EncodableValue("reply");
      out[flutter::EncodableValue("ip")] = flutter::EncodableValue(sender_ip);
      out[flutter::EncodableValue("rttMs")] = flutter::EncodableValue(rtt_ms);
      out[flutter::EncodableValue("code")] = flutter::EncodableValue(0);
    } else if (status_code == IP_TTL_EXPIRED_TRANSIT ||
               status_code == IP_TTL_EXPIRED_REASSEM) {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("ttl_exceeded");
      if (!sender_ip.empty()) {
        out[flutter::EncodableValue("ip")] = flutter::EncodableValue(sender_ip);
      }
      out[flutter::EncodableValue("rttMs")] = flutter::EncodableValue(rtt_ms);
      out[flutter::EncodableValue("code")] =
          flutter::EncodableValue(static_cast<int>(status_code));
    } else if (status_code == IP_REQ_TIMED_OUT) {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("timeout");
    } else if (status_code == IP_DEST_NET_UNREACHABLE ||
               status_code == IP_DEST_HOST_UNREACHABLE ||
               status_code == IP_DEST_PROT_UNREACHABLE ||
               status_code == IP_DEST_PORT_UNREACHABLE ||
               status_code == IP_DEST_ADDR_UNREACHABLE ||
               status_code == IP_DEST_NO_ROUTE) {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("dest_unreach");
      if (!sender_ip.empty()) {
        out[flutter::EncodableValue("ip")] = flutter::EncodableValue(sender_ip);
      }
      out[flutter::EncodableValue("rttMs")] = flutter::EncodableValue(rtt_ms);
      int norm_code = 1;
      if (status_code == IP_DEST_NET_UNREACHABLE ||
          status_code == IP_DEST_NO_ROUTE) {
        norm_code = 0;
      } else if (status_code == IP_DEST_HOST_UNREACHABLE ||
                 status_code == IP_DEST_ADDR_UNREACHABLE) {
        norm_code = is_ipv6 ? 3 : 1;
      } else if (status_code == IP_DEST_PROT_UNREACHABLE) {
        norm_code = is_ipv6 ? 1 : 2;
      } else if (status_code == IP_DEST_PORT_UNREACHABLE) {
        norm_code = is_ipv6 ? 4 : 3;
      }
      out[flutter::EncodableValue("code")] = flutter::EncodableValue(norm_code);
    } else {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("timeout");
      out[flutter::EncodableValue("code")] =
          flutter::EncodableValue(static_cast<int>(status_code));
    }
  };

  alignas(8) char reply_buf[256] = {};
  char ip_buf[INET6_ADDRSTRLEN] = {};

  if (is_ipv6) {
    sockaddr_in6 dst = {};
    dst.sin6_family = AF_INET6;
    if (InetPtonA(AF_INET6, ip.c_str(), &dst.sin6_addr) != 1) {
      out[flutter::EncodableValue("status")] = flutter::EncodableValue("error");
      out[flutter::EncodableValue("message")] =
          flutter::EncodableValue("invalid ipv6");
      return out;
    }
    sockaddr_in6 src = {};
    src.sin6_family = AF_INET6;
    src.sin6_addr = in6addr_any;

    HANDLE h = Icmp6CreateFile();
    if (h == INVALID_HANDLE_VALUE) {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("unsupported");
      out[flutter::EncodableValue("code")] =
          flutter::EncodableValue(static_cast<int>(GetLastError()));
      return out;
    }
    const auto t0 = std::chrono::steady_clock::now();
    DWORD cnt = Icmp6SendEcho2(h, nullptr, nullptr, nullptr, &src, &dst,
                               send_data, static_cast<WORD>(sizeof(send_data)),
                               &opt, reply_buf,
                               static_cast<DWORD>(sizeof(reply_buf)),
                               safe_timeout);
    const DWORD last_err = GetLastError();
    const double elapsed_ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - t0)
            .count();
    IcmpCloseHandle(h);
    if (cnt == 0) {
      const auto* rep = reinterpret_cast<const ICMPV6_ECHO_REPLY*>(reply_buf);
      if (rep->Status == IP_TTL_EXPIRED_TRANSIT ||
          rep->Status == IP_TTL_EXPIRED_REASSEM ||
          last_err == IP_TTL_EXPIRED_TRANSIT ||
          last_err == IP_TTL_EXPIRED_REASSEM) {
        IN6_ADDR addr6 = {};
        std::memcpy(&addr6, rep->Address.sin6_addr, sizeof(addr6));
        std::string sender;
        if (std::memcmp(&addr6, &in6addr_any, sizeof(addr6)) != 0 &&
            InetNtopA(AF_INET6, &addr6, ip_buf, sizeof(ip_buf)) != nullptr) {
          sender = ip_buf;
        }
        const double rtt = rep->RoundTripTime > 0
                               ? static_cast<double>(rep->RoundTripTime)
                               : std::max(0.1, elapsed_ms);
        classify(IP_TTL_EXPIRED_TRANSIT, sender, rtt);
      } else {
        out[flutter::EncodableValue("status")] =
            flutter::EncodableValue("timeout");
      }
      return out;
    }
    const auto* rep = reinterpret_cast<const ICMPV6_ECHO_REPLY*>(reply_buf);
    IN6_ADDR addr6 = {};
    std::memcpy(&addr6, rep->Address.sin6_addr, sizeof(addr6));
    std::string sender;
    if (InetNtopA(AF_INET6, &addr6, ip_buf, sizeof(ip_buf)) != nullptr) {
      sender = ip_buf;
    }
    const double rtt = rep->RoundTripTime > 0
                           ? static_cast<double>(rep->RoundTripTime)
                           : std::max(0.1, elapsed_ms);
    classify(rep->Status, sender, rtt);
    return out;
  }

  IN_ADDR dst4 = {};
  if (InetPtonA(AF_INET, ip.c_str(), &dst4) != 1) {
    out[flutter::EncodableValue("status")] = flutter::EncodableValue("error");
    out[flutter::EncodableValue("message")] =
        flutter::EncodableValue("invalid ipv4");
    return out;
  }
  HANDLE h = IcmpCreateFile();
  if (h == INVALID_HANDLE_VALUE) {
    out[flutter::EncodableValue("status")] =
        flutter::EncodableValue("unsupported");
    out[flutter::EncodableValue("code")] =
        flutter::EncodableValue(static_cast<int>(GetLastError()));
    return out;
  }
  const auto t0 = std::chrono::steady_clock::now();
  DWORD cnt = IcmpSendEcho(h, dst4.S_un.S_addr, send_data,
                           static_cast<WORD>(sizeof(send_data)), &opt,
                           reply_buf, static_cast<DWORD>(sizeof(reply_buf)),
                           safe_timeout);
  const DWORD last_err = GetLastError();
  const double elapsed_ms =
      std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - t0)
          .count();
  IcmpCloseHandle(h);
  if (cnt == 0) {
    const auto* rep = reinterpret_cast<const ICMP_ECHO_REPLY*>(reply_buf);
    if (rep->Status == IP_TTL_EXPIRED_TRANSIT ||
        rep->Status == IP_TTL_EXPIRED_REASSEM ||
        last_err == IP_TTL_EXPIRED_TRANSIT) {
      IN_ADDR from4 = {};
      from4.S_un.S_addr = rep->Address;
      std::string sender;
      if (rep->Address != 0 &&
          InetNtopA(AF_INET, &from4, ip_buf, sizeof(ip_buf)) != nullptr) {
        sender = ip_buf;
      }
      const double rtt = rep->RoundTripTime > 0
                             ? static_cast<double>(rep->RoundTripTime)
                             : std::max(0.1, elapsed_ms);
      classify(IP_TTL_EXPIRED_TRANSIT, sender, rtt);
    } else {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("timeout");
    }
    return out;
  }
  const auto* rep = reinterpret_cast<const ICMP_ECHO_REPLY*>(reply_buf);
  IN_ADDR from4 = {};
  from4.S_un.S_addr = rep->Address;
  std::string sender;
  if (rep->Address != 0 &&
      InetNtopA(AF_INET, &from4, ip_buf, sizeof(ip_buf)) != nullptr) {
    sender = ip_buf;
  }
  const double rtt = rep->RoundTripTime > 0
                         ? static_cast<double>(rep->RoundTripTime)
                         : std::max(0.1, elapsed_ms);
  classify(rep->Status, sender, rtt);
  return out;
}

std::string WideToUtf8(const wchar_t* wide) {
  if (!wide || wide[0] == L'\0') return "";
  const int needed =
      WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0, nullptr, nullptr);
  if (needed <= 1) return "";
  std::string out(static_cast<size_t>(needed - 1), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide, -1, out.data(), needed, nullptr,
                      nullptr);
  return out;
}

std::string SsidToUtf8(const DOT11_SSID& ssid) {
  if (ssid.uSSIDLength == 0) return "";
  const int len = static_cast<int>(
      std::min<ULONG>(ssid.uSSIDLength, DOT11_SSID_MAX_LENGTH));
  const char* raw = reinterpret_cast<const char*>(ssid.ucSSID);
  // Check strict UTF-8 first; fall back to system ANSI code page (e.g. GBK).
  int wlen = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, raw, len,
                                 nullptr, 0);
  UINT cp = CP_UTF8;
  DWORD flags = MB_ERR_INVALID_CHARS;
  if (wlen <= 0) {
    cp = CP_ACP;
    flags = 0;
    wlen = MultiByteToWideChar(cp, flags, raw, len, nullptr, 0);
  }
  if (wlen <= 0) return "";
  std::wstring wide(static_cast<size_t>(wlen), L'\0');
  MultiByteToWideChar(cp, flags, raw, len, wide.data(), wlen);
  const int u8len = WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, nullptr,
                                        0, nullptr, nullptr);
  if (u8len <= 0) return "";
  std::string out(static_cast<size_t>(u8len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), wlen, out.data(), u8len, nullptr,
                      nullptr);
  return out;
}

std::string FormatMac(const DOT11_MAC_ADDRESS& mac) {
  char buf[24] = {};
  std::snprintf(buf, sizeof(buf), "%02X:%02X:%02X:%02X:%02X:%02X",
                static_cast<unsigned>(mac[0]), static_cast<unsigned>(mac[1]),
                static_cast<unsigned>(mac[2]), static_cast<unsigned>(mac[3]),
                static_cast<unsigned>(mac[4]), static_cast<unsigned>(mac[5]));
  return std::string(buf);
}

std::string WinPhyLabel(int phy) {
  switch (phy) {
    case 4:
      return "802.11a";
    case 5:
      return "802.11b";
    case 6:
      return "802.11g";
    case 7:
      return "Wi-Fi 4 (802.11n)";
    case 8:
      return "Wi-Fi 5 (802.11ac)";
    case 9:
      return "802.11ad";
    case 10:
      return "Wi-Fi 6 (802.11ax)";
    case 11:
      return "Wi-Fi 7 (802.11be)";
    default:
      return "";
  }
}

std::string WinAuthLabel(int auth) {
  switch (auth) {
    case 1:
      return "Open";
    case 2:
      return "WEP";
    case 3:
      return "WPA-Enterprise";
    case 4:
      return "WPA-PSK";
    case 6:
      return "WPA2-Enterprise";
    case 7:
      return "WPA2-PSK";
    case 8:
      return "WPA3-Enterprise";
    case 9:
      return "WPA3-SAE";
    case 10:
      return "OWE";
    case 11:
      return "WPA3-Enterprise";
    default:
      return "";
  }
}

int ParseChannelWidthFromIe(const uint8_t* blob, size_t blob_len) {
  int width = 20;
  size_t pos = 0;
  while (pos + 2 <= blob_len) {
    const uint8_t id = blob[pos];
    const uint8_t len = blob[pos + 1];
    pos += 2;
    if (pos + len > blob_len) break;
    if (id == 61 && len >= 2) {
      // HT Operation: secondary channel offset != 0 implies 40 MHz.
      if ((blob[pos + 1] & 0x03) != 0 && width < 40) width = 40;
    } else if (id == 192 && len >= 1) {
      // VHT Operation: 1 = 80 MHz, 2 = 160 MHz, 3 = 80+80 MHz.
      const uint8_t vht_w = blob[pos];
      if (vht_w == 1 && width < 80) width = 80;
      if ((vht_w == 2 || vht_w == 3) && width < 160) width = 160;
    } else if (id == 255 && len >= 7 && blob[pos] == 36) {
      // HE Operation (ext 36): check optional 6 GHz operation info flag (bit 17 of 24-bit params).
      const uint32_t params = static_cast<uint32_t>(blob[pos + 1]) |
                              (static_cast<uint32_t>(blob[pos + 2]) << 8) |
                              (static_cast<uint32_t>(blob[pos + 3]) << 16);
      const bool has_vht = (params & (1u << 14)) != 0;
      const bool has_cohosted = (params & (1u << 15)) != 0;
      const bool has_6g = (params & (1u << 17)) != 0;
      if (has_6g) {
        size_t off = 7 + (has_vht ? 3 : 0) + (has_cohosted ? 1 : 0);
        if (off + 2 <= len) {
          const uint8_t ctrl = blob[pos + off + 1] & 0x03;
          if (ctrl == 1 && width < 40) width = 40;
          if (ctrl == 2 && width < 80) width = 80;
          if (ctrl == 3 && width < 160) width = 160;
        }
      }
    } else if (id == 255 && len >= 7 && blob[pos] == 106) {
      // EHT Operation (ext 106): if EHT Op Info Present (bit 0), control bits 0..2 encode width.
      if ((blob[pos + 1] & 0x01) != 0) {
        const uint8_t cw = blob[pos + 6] & 0x07;
        if (cw == 4 && width < 320) width = 320;
        else if (cw == 3 && width < 160) width = 160;
        else if (cw == 2 && width < 80) width = 80;
        else if (cw == 1 && width < 40) width = 40;
      }
    }
    pos += len;
  }
  return width;
}

bool PickWlanInterface(HANDLE client, GUID* out_guid, std::string* out_name,
                       bool* out_connected) {
  PWLAN_INTERFACE_INFO_LIST if_list = nullptr;
  const DWORD rc = WlanEnumInterfaces(client, nullptr, &if_list);
  if (rc != ERROR_SUCCESS || !if_list || if_list->dwNumberOfItems == 0) {
    if (if_list) WlanFreeMemory(if_list);
    return false;
  }
  DWORD chosen = 0;
  bool found_conn = false;
  for (DWORD i = 0; i < if_list->dwNumberOfItems; ++i) {
    if (if_list->InterfaceInfo[i].isState == wlan_interface_state_connected) {
      chosen = i;
      found_conn = true;
      break;
    }
  }
  *out_guid = if_list->InterfaceInfo[chosen].InterfaceGuid;
  *out_name = WideToUtf8(if_list->InterfaceInfo[chosen].strInterfaceDescription);
  *out_connected = found_conn;
  WlanFreeMemory(if_list);
  return true;
}

flutter::EncodableMap RunWinGetCurrentWifi() {
  flutter::EncodableMap out;
  out[flutter::EncodableValue("supported")] = flutter::EncodableValue(true);
  out[flutter::EncodableValue("connected")] = flutter::EncodableValue(false);
  out[flutter::EncodableValue("source")] =
      flutter::EncodableValue("Windows WLAN API");

  DWORD negotiated = 0;
  HANDLE client = nullptr;
  const DWORD open_rc = WlanOpenHandle(2, nullptr, &negotiated, &client);
  if (open_rc != ERROR_SUCCESS || !client) {
    if (open_rc == ERROR_SERVICE_NOT_ACTIVE || open_rc == ERROR_FILE_NOT_FOUND) {
      out[flutter::EncodableValue("errorCode")] =
          flutter::EncodableValue("service_not_active");
    } else if (open_rc == ERROR_ACCESS_DENIED) {
      out[flutter::EncodableValue("needsLocationPermission")] =
          flutter::EncodableValue(true);
      out[flutter::EncodableValue("errorCode")] =
          flutter::EncodableValue("access_denied");
    } else {
      out[flutter::EncodableValue("note")] = flutter::EncodableValue(
          "WlanOpenHandle failed with code " + std::to_string(open_rc));
    }
    return out;
  }

  GUID guid = {};
  std::string if_name;
  bool connected = false;
  if (!PickWlanInterface(client, &guid, &if_name, &connected)) {
    WlanCloseHandle(client, nullptr);
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("no_interface");
    return out;
  }
  if (!if_name.empty()) {
    out[flutter::EncodableValue("interfaceName")] =
        flutter::EncodableValue(if_name);
  }
  if (!connected) {
    WlanCloseHandle(client, nullptr);
    return out;
  }

  DWORD data_size = 0;
  PVOID data_ptr = nullptr;
  WLAN_OPCODE_VALUE_TYPE opcode_type = wlan_opcode_value_type_invalid;
  const DWORD conn_rc =
      WlanQueryInterface(client, &guid, wlan_intf_opcode_current_connection,
                         nullptr, &data_size, &data_ptr, &opcode_type);
  if (conn_rc == ERROR_ACCESS_DENIED) {
    if (data_ptr) WlanFreeMemory(data_ptr);
    WlanCloseHandle(client, nullptr);
    out[flutter::EncodableValue("needsLocationPermission")] =
        flutter::EncodableValue(true);
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("access_denied");
    return out;
  }
  std::string current_bssid;
  if (conn_rc == ERROR_SUCCESS && data_ptr &&
      data_size >= sizeof(WLAN_CONNECTION_ATTRIBUTES)) {
    const auto* attrs =
        reinterpret_cast<const WLAN_CONNECTION_ATTRIBUTES*>(data_ptr);
    const auto& assoc = attrs->wlanAssociationAttributes;
    const auto& sec = attrs->wlanSecurityAttributes;
    out[flutter::EncodableValue("connected")] = flutter::EncodableValue(true);
    const std::string ssid = SsidToUtf8(assoc.dot11Ssid);
    if (!ssid.empty()) {
      out[flutter::EncodableValue("ssid")] = flutter::EncodableValue(ssid);
    }
    current_bssid = FormatMac(assoc.dot11Bssid);
    if (!current_bssid.empty()) {
      out[flutter::EncodableValue("bssid")] =
          flutter::EncodableValue(current_bssid);
    }
    out[flutter::EncodableValue("signalPercent")] =
        flutter::EncodableValue(static_cast<int>(assoc.wlanSignalQuality));
    const std::string phy = WinPhyLabel(static_cast<int>(assoc.dot11PhyType));
    if (!phy.empty()) {
      out[flutter::EncodableValue("phyMode")] = flutter::EncodableValue(phy);
    }
    if (assoc.ulRxRate > 0) {
      out[flutter::EncodableValue("rxRateMbps")] =
          flutter::EncodableValue(static_cast<double>(assoc.ulRxRate) / 1000.0);
    }
    if (assoc.ulTxRate > 0) {
      out[flutter::EncodableValue("txRateMbps")] =
          flutter::EncodableValue(static_cast<double>(assoc.ulTxRate) / 1000.0);
    }
    const std::string auth =
        sec.bSecurityEnabled
            ? WinAuthLabel(static_cast<int>(sec.dot11AuthAlgorithm))
            : "Open";
    if (!auth.empty()) {
      out[flutter::EncodableValue("security")] = flutter::EncodableValue(auth);
    }
  }
  if (data_ptr) {
    WlanFreeMemory(data_ptr);
    data_ptr = nullptr;
  }

  // Exact channel number
  data_size = 0;
  if (WlanQueryInterface(client, &guid, wlan_intf_opcode_channel_number,
                         nullptr, &data_size, &data_ptr,
                         &opcode_type) == ERROR_SUCCESS &&
      data_ptr && data_size >= sizeof(ULONG)) {
    const ULONG ch = *reinterpret_cast<const ULONG*>(data_ptr);
    if (ch > 0) {
      out[flutter::EncodableValue("channelNumber")] =
          flutter::EncodableValue(static_cast<int>(ch));
    }
  }
  if (data_ptr) {
    WlanFreeMemory(data_ptr);
    data_ptr = nullptr;
  }

  // Exact RSSI in dBm
  data_size = 0;
  if (WlanQueryInterface(client, &guid, wlan_intf_opcode_rssi, nullptr,
                         &data_size, &data_ptr,
                         &opcode_type) == ERROR_SUCCESS &&
      data_ptr && data_size >= sizeof(LONG)) {
    const LONG rssi = *reinterpret_cast<const LONG*>(data_ptr);
    out[flutter::EncodableValue("rssiDbm")] =
        flutter::EncodableValue(static_cast<int>(rssi));
  }
  if (data_ptr) {
    WlanFreeMemory(data_ptr);
    data_ptr = nullptr;
  }

  // Look up matching BSS entry for exact center frequency & channel width
  if (!current_bssid.empty()) {
    PWLAN_BSS_LIST bss_list = nullptr;
    if (WlanGetNetworkBssList(client, &guid, nullptr, dot11_BSS_type_any, FALSE,
                              nullptr, &bss_list) == ERROR_SUCCESS &&
        bss_list) {
      const auto* list_base = reinterpret_cast<const uint8_t*>(bss_list);
      for (DWORD i = 0; i < bss_list->dwNumberOfItems; ++i) {
        const auto& bss = bss_list->wlanBssEntries[i];
        if (FormatMac(bss.dot11Bssid) == current_bssid) {
          if (bss.ulChCenterFrequency > 0) {
            out[flutter::EncodableValue("frequencyMhz")] =
                flutter::EncodableValue(
                    static_cast<int>((bss.ulChCenterFrequency + 500) / 1000));
          }
          const auto* entry_base = reinterpret_cast<const uint8_t*>(&bss);
          const size_t entry_off = static_cast<size_t>(entry_base - list_base);
          if (entry_off < bss_list->dwTotalSize &&
              bss.ulIeOffset < bss_list->dwTotalSize - entry_off &&
              bss.ulIeSize <=
                  bss_list->dwTotalSize - entry_off - bss.ulIeOffset) {
            const int width = ParseChannelWidthFromIe(
                entry_base + bss.ulIeOffset, bss.ulIeSize);
            out[flutter::EncodableValue("channelWidthMhz")] =
                flutter::EncodableValue(width);
          }
          break;
        }
      }
      WlanFreeMemory(bss_list);
    }
  }

  WlanCloseHandle(client, nullptr);
  return out;
}

struct WlanScanWaitCtx {
  GUID target_guid;
  HANDLE done_event;
};

VOID WINAPI OnWlanScanNotification(PWLAN_NOTIFICATION_DATA data,
                                   PVOID context) {
  if (!data || !context) return;
  auto* ctx = reinterpret_cast<WlanScanWaitCtx*>(context);
  if (data->NotificationSource == WLAN_NOTIFICATION_SOURCE_ACM &&
      std::memcmp(&data->InterfaceGuid, &ctx->target_guid, sizeof(GUID)) == 0 &&
      (data->NotificationCode == wlan_notification_acm_scan_complete ||
       data->NotificationCode == wlan_notification_acm_scan_fail)) {
    SetEvent(ctx->done_event);
  }
}

flutter::EncodableMap RunWinScanWifi() {
  flutter::EncodableMap out;
  out[flutter::EncodableValue("supported")] = flutter::EncodableValue(true);
  out[flutter::EncodableValue("source")] =
      flutter::EncodableValue("Windows WLAN API");
  flutter::EncodableList networks;

  DWORD negotiated = 0;
  HANDLE client = nullptr;
  const DWORD open_rc = WlanOpenHandle(2, nullptr, &negotiated, &client);
  if (open_rc != ERROR_SUCCESS || !client) {
    out[flutter::EncodableValue("networks")] =
        flutter::EncodableValue(std::move(networks));
    if (open_rc == ERROR_SERVICE_NOT_ACTIVE || open_rc == ERROR_FILE_NOT_FOUND) {
      out[flutter::EncodableValue("errorCode")] =
          flutter::EncodableValue("service_not_active");
    } else if (open_rc == ERROR_ACCESS_DENIED) {
      out[flutter::EncodableValue("needsLocationPermission")] =
          flutter::EncodableValue(true);
      out[flutter::EncodableValue("errorCode")] =
          flutter::EncodableValue("access_denied");
    }
    return out;
  }

  GUID guid = {};
  std::string if_name;
  bool connected = false;
  if (!PickWlanInterface(client, &guid, &if_name, &connected)) {
    WlanCloseHandle(client, nullptr);
    out[flutter::EncodableValue("networks")] =
        flutter::EncodableValue(std::move(networks));
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("no_interface");
    return out;
  }

  // Trigger an active scan and wait up to 3 seconds for completion notification.
  HANDLE done_ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  WlanScanWaitCtx ctx{guid, done_ev};
  bool registered = false;
  if (done_ev) {
    DWORD prev_src = 0;
    registered = (WlanRegisterNotification(
                      client, WLAN_NOTIFICATION_SOURCE_ACM, TRUE,
                      OnWlanScanNotification, &ctx, nullptr,
                      &prev_src) == ERROR_SUCCESS);
  }
  const DWORD scan_rc = WlanScan(client, &guid, nullptr, nullptr, nullptr);
  if (scan_rc == ERROR_ACCESS_DENIED) {
    out[flutter::EncodableValue("needsLocationPermission")] =
        flutter::EncodableValue(true);
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("access_denied");
  } else if (registered && scan_rc == ERROR_SUCCESS && done_ev) {
    WaitForSingleObject(done_ev, 3000);
  }
  if (registered) {
    WlanRegisterNotification(client, WLAN_NOTIFICATION_SOURCE_NONE, TRUE,
                             nullptr, nullptr, nullptr, nullptr);
  }
  if (done_ev) CloseHandle(done_ev);

  // Current BSSID (best effort)
  std::string current_bssid;
  if (connected) {
    DWORD sz = 0;
    PVOID ptr = nullptr;
    if (WlanQueryInterface(client, &guid, wlan_intf_opcode_current_connection,
                           nullptr, &sz, &ptr, nullptr) == ERROR_SUCCESS &&
        ptr && sz >= sizeof(WLAN_CONNECTION_ATTRIBUTES)) {
      const auto* attrs =
          reinterpret_cast<const WLAN_CONNECTION_ATTRIBUTES*>(ptr);
      current_bssid = FormatMac(attrs->wlanAssociationAttributes.dot11Bssid);
    }
    if (ptr) WlanFreeMemory(ptr);
  }

  // Map SSID -> security from available network list (BSS entries lack parsed auth enum)
  std::map<std::string, std::string> ssid_security;
  PWLAN_AVAILABLE_NETWORK_LIST avail = nullptr;
  const DWORD avail_rc =
      WlanGetAvailableNetworkList(client, &guid, 0, nullptr, &avail);
  if (avail_rc == ERROR_ACCESS_DENIED) {
    out[flutter::EncodableValue("needsLocationPermission")] =
        flutter::EncodableValue(true);
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("access_denied");
  } else if (avail_rc == ERROR_SUCCESS && avail) {
    for (DWORD i = 0; i < avail->dwNumberOfItems; ++i) {
      const auto& net = avail->Network[i];
      const std::string ssid = SsidToUtf8(net.dot11Ssid);
      if (ssid.empty()) continue;
      const std::string auth =
          net.bSecurityEnabled
              ? WinAuthLabel(static_cast<int>(net.dot11DefaultAuthAlgorithm))
              : "Open";
      if (!auth.empty() && ssid_security.find(ssid) == ssid_security.end()) {
        ssid_security.emplace(ssid, auth);
      }
    }
  }
  if (avail) WlanFreeMemory(avail);

  // Enumerate all BSS entries (per-AP MAC, RSSI, center frequency, IE width, PHY)
  PWLAN_BSS_LIST bss_list = nullptr;
  const DWORD bss_rc = WlanGetNetworkBssList(
      client, &guid, nullptr, dot11_BSS_type_any, FALSE, nullptr, &bss_list);
  if (bss_rc == ERROR_ACCESS_DENIED) {
    out[flutter::EncodableValue("needsLocationPermission")] =
        flutter::EncodableValue(true);
    out[flutter::EncodableValue("errorCode")] =
        flutter::EncodableValue("access_denied");
  } else if (bss_rc == ERROR_SUCCESS && bss_list) {
    const auto* list_base = reinterpret_cast<const uint8_t*>(bss_list);
    for (DWORD i = 0; i < bss_list->dwNumberOfItems; ++i) {
      const auto& bss = bss_list->wlanBssEntries[i];
      flutter::EncodableMap item;
      const std::string ssid = SsidToUtf8(bss.dot11Ssid);
      if (!ssid.empty()) {
        item[flutter::EncodableValue("ssid")] = flutter::EncodableValue(ssid);
      }
      item[flutter::EncodableValue("isHidden")] =
          flutter::EncodableValue(ssid.empty());
      item[flutter::EncodableValue("isRedacted")] =
          flutter::EncodableValue(false);
      const std::string bssid = FormatMac(bss.dot11Bssid);
      item[flutter::EncodableValue("bssid")] = flutter::EncodableValue(bssid);
      item[flutter::EncodableValue("isCurrent")] =
          flutter::EncodableValue(!current_bssid.empty() && bssid == current_bssid);
      item[flutter::EncodableValue("rssiDbm")] =
          flutter::EncodableValue(static_cast<int>(bss.lRssi));
      item[flutter::EncodableValue("signalPercent")] =
          flutter::EncodableValue(static_cast<int>(bss.uLinkQuality));
      if (bss.ulChCenterFrequency > 0) {
        item[flutter::EncodableValue("frequencyMhz")] = flutter::EncodableValue(
            static_cast<int>((bss.ulChCenterFrequency + 500) / 1000));
      }
      int width = 20;
      const auto* entry_base = reinterpret_cast<const uint8_t*>(&bss);
      const size_t entry_off = static_cast<size_t>(entry_base - list_base);
      if (entry_off < bss_list->dwTotalSize &&
          bss.ulIeOffset < bss_list->dwTotalSize - entry_off &&
          bss.ulIeSize <= bss_list->dwTotalSize - entry_off - bss.ulIeOffset) {
        width = ParseChannelWidthFromIe(entry_base + bss.ulIeOffset,
                                        bss.ulIeSize);
      }
      item[flutter::EncodableValue("channelWidthMhz")] =
          flutter::EncodableValue(width);
      const std::string phy =
          WinPhyLabel(static_cast<int>(bss.dot11BssPhyType));
      if (!phy.empty()) {
        item[flutter::EncodableValue("phyMode")] = flutter::EncodableValue(phy);
      }
      auto it = ssid_security.find(ssid);
      if (it != ssid_security.end()) {
        item[flutter::EncodableValue("security")] =
            flutter::EncodableValue(it->second);
      } else if ((bss.usCapabilityInformation & 0x0010u) == 0) {
        item[flutter::EncodableValue("security")] =
            flutter::EncodableValue("Open");
      } else {
        item[flutter::EncodableValue("security")] =
            flutter::EncodableValue("WPA/WPA2");
      }
      networks.push_back(flutter::EncodableValue(std::move(item)));
    }
  }
  if (bss_list) WlanFreeMemory(bss_list);
  WlanCloseHandle(client, nullptr);

  if (!current_bssid.empty()) {
    out[flutter::EncodableValue("currentBssid")] =
        flutter::EncodableValue(current_bssid);
  }
  out[flutter::EncodableValue("networks")] =
      flutter::EncodableValue(std::move(networks));
  return out;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  WSADATA wsa = {};
  wsa_initialized_ = (WSAStartup(MAKEWORD(2, 2), &wsa) == 0);
  {
    std::lock_guard<std::mutex> lock(lifetime_->mutex);
    lifetime_->alive = true;
  }

  RECT frame = GetClientArea();

  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  RegisterIcmpChannel();
  RegisterWifiChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterIcmpChannel() {
  icmp_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.cnxin.netpulse/icmp",
          &flutter::StandardMethodCodec::GetInstance());

  HWND hwnd = GetHandle();
  auto lifetime = lifetime_;
  icmp_channel_->SetMethodCallHandler(
      [this, hwnd, lifetime](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        if (call.method_name() != "probeHop") {
          result->NotImplemented();
          return;
        }
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (!args) {
          flutter::EncodableMap err;
          err[flutter::EncodableValue("status")] =
              flutter::EncodableValue("error");
          err[flutter::EncodableValue("message")] =
              flutter::EncodableValue("invalid args");
          result->Success(flutter::EncodableValue(err));
          return;
        }

        auto get_str = [&](const char* k, const std::string& def) {
          auto it = args->find(flutter::EncodableValue(k));
          if (it != args->end()) {
            if (const auto* s = std::get_if<std::string>(&it->second)) {
              return *s;
            }
          }
          return def;
        };
        auto get_int = [&](const char* k, int def) {
          auto it = args->find(flutter::EncodableValue(k));
          if (it != args->end()) {
            if (const auto* v = std::get_if<int32_t>(&it->second)) {
              return static_cast<int>(*v);
            }
            if (const auto* v = std::get_if<int64_t>(&it->second)) {
              return static_cast<int>(*v);
            }
          }
          return def;
        };
        auto get_bool = [&](const char* k, bool def) {
          auto it = args->find(flutter::EncodableValue(k));
          if (it != args->end()) {
            if (const auto* v = std::get_if<bool>(&it->second)) {
              return *v;
            }
          }
          return def;
        };

        std::string ip = get_str("ip", "");
        int ttl = get_int("ttl", 64);
        int timeout_ms = get_int("timeoutMs", 1500);
        bool is_ipv6 = get_bool("isIpv6", false);
        std::string mode = get_str("mode", "icmp");

        const uint64_t req_id = next_icmp_req_id_++;
        pending_icmp_results_.emplace(req_id, std::move(result));
        std::thread([hwnd, lifetime, req_id, ip = std::move(ip), ttl,
                     timeout_ms, is_ipv6, mode = std::move(mode)]() {
          flutter::EncodableMap payload =
              RunWinIcmpProbe(ip, ttl, timeout_ms, is_ipv6, mode);
          std::lock_guard<std::mutex> lock(lifetime->mutex);
          if (!lifetime->alive) {
            return;
          }
          auto* msg = new IcmpAsyncResult{req_id, std::move(payload)};
          if (!PostMessage(hwnd, kWmIcmpResult, 0,
                           reinterpret_cast<LPARAM>(msg))) {
            delete msg;
          }
        }).detach();
      });
}

void FlutterWindow::RegisterWifiChannel() {
  wifi_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "com.cnxin.netpulse/wifi",
          &flutter::StandardMethodCodec::GetInstance());

  HWND hwnd = GetHandle();
  auto lifetime = lifetime_;
  wifi_channel_->SetMethodCallHandler(
      [this, hwnd, lifetime](
          const flutter::MethodCall<flutter::EncodableValue>& call,
          std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
              result) {
        const std::string method = call.method_name();
        if (method != "getCurrentWifi" && method != "scanWifi") {
          if (method == "requestPermission") {
            result->Success(flutter::EncodableValue(false));
          } else {
            result->NotImplemented();
          }
          return;
        }
        const uint64_t req_id = next_icmp_req_id_++;
        pending_icmp_results_.emplace(req_id, std::move(result));
        const bool is_scan = (method == "scanWifi");
        std::thread([hwnd, lifetime, req_id, is_scan]() {
          flutter::EncodableMap payload =
              is_scan ? RunWinScanWifi() : RunWinGetCurrentWifi();
          std::lock_guard<std::mutex> lock(lifetime->mutex);
          if (!lifetime->alive) return;
          auto* msg = new IcmpAsyncResult{req_id, std::move(payload)};
          if (!PostMessage(hwnd, kWmIcmpResult, 0,
                           reinterpret_cast<LPARAM>(msg))) {
            delete msg;
          }
        }).detach();
      });
}

void FlutterWindow::OnDestroy() {
  {
    std::lock_guard<std::mutex> lock(lifetime_->mutex);
    lifetime_->alive = false;
  }
  icmp_channel_ = nullptr;
  wifi_channel_ = nullptr;
  HWND hwnd = GetHandle();
  if (hwnd) {
    MSG msg;
    while (PeekMessage(&msg, hwnd, kWmIcmpResult, kWmIcmpResult, PM_REMOVE)) {
      delete reinterpret_cast<IcmpAsyncResult*>(msg.lParam);
    }
  }
  pending_icmp_results_.clear();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  if (wsa_initialized_) {
    WSACleanup();
    wsa_initialized_ = false;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kWmIcmpResult) {
    std::unique_ptr<IcmpAsyncResult> async_res(
        reinterpret_cast<IcmpAsyncResult*>(lparam));
    if (async_res) {
      auto it = pending_icmp_results_.find(async_res->request_id);
      if (it != pending_icmp_results_.end()) {
        auto pending = std::move(it->second);
        pending_icmp_results_.erase(it);
        if (pending) {
          pending->Success(
              flutter::EncodableValue(std::move(async_res->payload)));
        }
      }
    }
    return 0;
  }

  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
