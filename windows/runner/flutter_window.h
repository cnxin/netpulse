#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <mutex>
#include <thread>
#include <unordered_map>

#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  struct LifetimeState {
    std::mutex mutex;
    bool alive = false;
  };

  struct SerialPortEntry {
    HANDLE handle = INVALID_HANDLE_VALUE;
    HANDLE stop_event = nullptr;
    HANDLE write_event = nullptr;
    std::atomic<bool> stop{false};
    std::mutex write_mutex;
    std::thread reader;
  };

  void RegisterIcmpChannel();
  void RegisterWifiChannel();
  void RegisterSerialChannel();
  void RegisterUpdaterChannel();
  void CloseSerialPort(int id);
  void CloseAllSerialPorts();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Native unprivileged ICMP channel for traceroute / MTR.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> icmp_channel_;

  // Native Win32 WLAN API channel for current Wi-Fi link & nearby scan.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> wifi_channel_;

  // Native Win32 overlapped serial port channel for Console / UART.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> serial_channel_;
  // Native Win32 self-updater launcher channel (zero PowerShell/script dependency).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> updater_channel_;
  std::mutex serial_mutex_;
  int next_serial_id_ = 1;
  std::unordered_map<int, std::shared_ptr<SerialPortEntry>> serial_ports_;

  // Lifetime guard shared with detached ICMP probe worker threads.
  std::shared_ptr<LifetimeState> lifetime_ = std::make_shared<LifetimeState>();

  // Pending channel replies owned strictly on the UI thread.
  uint64_t next_icmp_req_id_ = 1;
  std::unordered_map<
      uint64_t,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>>
      pending_icmp_results_;

  bool wsa_initialized_ = false;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
