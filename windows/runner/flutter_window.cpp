#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <icmpapi.h>

#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <chrono>
#include <cstring>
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
  char send_data[8] = {'N', 'P', '2', '0', '1', 'I', 'C', 'M'};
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
      out[flutter::EncodableValue("code")] =
          flutter::EncodableValue(static_cast<int>(status_code));
    } else {
      out[flutter::EncodableValue("status")] =
          flutter::EncodableValue("timeout");
      out[flutter::EncodableValue("code")] =
          flutter::EncodableValue(static_cast<int>(status_code));
    }
  };

  const auto t0 = std::chrono::steady_clock::now();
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
    DWORD cnt = Icmp6SendEcho2(h, nullptr, nullptr, nullptr, &src, &dst,
                               send_data, static_cast<WORD>(sizeof(send_data)),
                               &opt, reply_buf,
                               static_cast<DWORD>(sizeof(reply_buf)),
                               safe_timeout);
    const DWORD last_err = GetLastError();
    IcmpCloseHandle(h);
    const double elapsed_ms =
        std::chrono::duration<double, std::milli>(
            std::chrono::steady_clock::now() - t0)
            .count();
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
        classify(IP_TTL_EXPIRED_TRANSIT, sender, std::max(0.1, elapsed_ms));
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
  DWORD cnt = IcmpSendEcho(h, dst4.S_un.S_addr, send_data,
                           static_cast<WORD>(sizeof(send_data)), &opt,
                           reply_buf, static_cast<DWORD>(sizeof(reply_buf)),
                           safe_timeout);
  const DWORD last_err = GetLastError();
  IcmpCloseHandle(h);
  const double elapsed_ms =
      std::chrono::duration<double, std::milli>(
          std::chrono::steady_clock::now() - t0)
          .count();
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
      classify(IP_TTL_EXPIRED_TRANSIT, sender, std::max(0.1, elapsed_ms));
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

void FlutterWindow::OnDestroy() {
  {
    std::lock_guard<std::mutex> lock(lifetime_->mutex);
    lifetime_->alive = false;
  }
  icmp_channel_ = nullptr;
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
