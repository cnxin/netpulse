<p align="center">
  <img src="src-tauri/icons/128x128@2x.png" width="88" height="88" alt="NetPulse Logo" />
</p>

<h1 align="center">NetPulse v3.0</h1>

<p align="center">
  <strong>Cross-Platform Network Diagnostics, NetOps Workbench &amp; Modular Extension Platform</strong>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <strong>English</strong>
</p>

<p align="center">
  <a href="https://github.com/cnxin/netpulse/releases/latest"><img src="https://img.shields.io/badge/release-v3.9.1-2563eb?style=flat-square" alt="Release v3.9.1" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-10b981?style=flat-square" alt="MIT License" /></a>
  <img src="https://img.shields.io/badge/engine-Rust%20%2B%20Tauri%20v2-f97316?style=flat-square" alt="Rust + Tauri v2" />
  <img src="https://img.shields.io/badge/platforms-Win%20%7C%20macOS%20%7C%20Linux%20%7C%20Android%20%7C%20iOS%20%7C%20CLI-6366f1?style=flat-square" alt="Cross-Platform" />
</p>

<p align="center">
  Built with <strong>Rust (Tokio) + Tauri v2 + Unified React 18 / TypeScript</strong> from a single codebase, delivering <strong>5 native GUI platforms + Static Web + Headless CLI / 9-Tab Interactive TUI</strong>.<br />
  Ships with <strong>49 built-in network &amp; NetOps tools</strong>, a <strong>sandboxed plugin platform</strong>, an <strong>official CodeMirror 6 Text &amp; Config Editor</strong>, interactive <strong>LLDP/CDP/SNMP Topology Discovery</strong>, bilingual UI (<code>简体中文 / English</code>) &amp; Compact NOC density mode — 100% local execution, zero telemetry.
</p>

<p align="center">
  <a href="https://github.com/cnxin/netpulse/releases/latest"><strong>Download Latest Release</strong></a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#core-capabilities">Capabilities</a> ·
  <a href="#extension-platform--official-editor">Extensions</a> ·
  <a href="docs/plugin-development.md">Plugin Dev Guide</a> ·
  <a href="PRIVACY.md">Privacy</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

> **Branch note**: `v3` is the active **NetPulse v3 (Rust + Tauri v2)** release branch; the legacy Flutter `v2.x` line is archived on [`main`](https://github.com/cnxin/netpulse/tree/main).

---

## Screenshots

<p align="center">
  <img src="docs/screenshots/overview.png" width="100%" alt="NetPulse Overview (Light Theme with Global Privacy Masking)" />
  <br />
  <sub><strong>Workbench Overview</strong> — Minimal Light theme, IPv4 / IPv6 detection, one-click Privacy Masking &amp; customizable quick tools</sub>
</p>

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/text-editor.png" width="100%" alt="Official Text & Config Editor" /><br />
      <sub><strong>Text &amp; Config Editor (Official Extension)</strong><br />Multi-tab editing, dual-pane split, inline live diff merge, Alt+Drag column select, folding &amp; atomic GBK/UTF-8 save</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/extensions.png" width="100%" alt="Extensions Center & Sandboxed Plugins" /><br />
      <sub><strong>Extensions Center (Plugin Platform)</strong><br />Official modules, zero-code compliance rule packs, private registries, offline <code>.nppkg</code> &amp; one-click updates</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/shark-dark.png" width="100%" alt="NetPulse Shark Packet Analyzer (Dark Theme)" /><br />
      <sub><strong>NetPulse Shark (NOC Dark Theme)</strong><br />Local Npcap/libpcap, SSH remote tcpdump, offline PCAP dissection, traffic health audit &amp; packet replay</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/log-workbench.png" width="100%" alt="Config & Large Log Workbench" /><br />
      <sub><strong>Config &amp; Large Log Workbench</strong><br />Streaming multi-GB log viewer, multi-vendor syntax highlight, batch config generator &amp; one-click handoffs</sub>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/screenshots/cutover-clock.png" width="84%" alt="Cutover Clock & World Time" /><br />
      <sub><strong>Cutover Clock &amp; World Time</strong> — NTP-calibrated master clock, cutover countdown, milestone stopwatch &amp; aligned world clocks</sub>
    </td>
  </tr>
</table>

---

## Downloads & Platform Matrix

Download signed releases from [GitHub Releases](https://github.com/cnxin/netpulse/releases/latest) (or via the [Web Download Hub](https://cnxin.github.io/netpulse-web/#/desktop) with official & accelerated mirror links) — every release ships with `SHA256SUMS.txt`, an Ed25519-signed `releases-manifest.json`, and GitHub SLSA Build Provenance attestations:

| Platform | Artifacts | Highlights |
| :--- | :--- | :--- |
| **Windows x64** | `NetPulse-v3.9.1-windows-x64.exe` (single-file portable)<br />`NetPulse-v3.9.1-windows-x64-setup.exe` (NSIS installer) | Uses system WebView2 (~10 MB single EXE); smart multi-route atomic self-updater with rollback, tray monitoring, Npcap live capture &amp; L2 injection |
| **macOS Apple Silicon** | `NetPulse-v3.9.1-macos-arm64.zip` | Native `.app` bundle (ad-hoc signed, not Apple-notarized) with full diagnostics, capture, terminal, tray alerts &amp; large-file drag-and-drop |
| **Linux x86_64** | `NetPulse-v3.9.1-linux-amd64.deb`<br />`NetPulse-v3.9.1-linux-x86_64.tar.gz` | Built for Ubuntu / Debian &amp; modern Linux desktops with libpcap capture and native file I/O |
| **Android arm64** | `NetPulse-v3.9.1-android.apk` (signed) | Mobile-optimized UI; native gateway/DNS/Wi-Fi bridge, SSH touch virtual keybar, multi-route verified in-app APK install &amp; adaptive status bar |
| **iOS arm64** | `NetPulse-v3.9.1-ios-unsigned.ipa` | Unsigned IPA ready for sideloading or enterprise re-signing |
| **Headless CLI / TUI / MCP** | `netpulse-cli-v3.9.1-{linux-x86_64-musl,linux-aarch64-musl,windows-x64,macos-arm64}` | Zero-dependency static binaries with `--json` / `--jsonl` / `--csv`, read-only `netpulse mcp`, `--rules-file` CI linting &amp; 9-tab `netpulse tui` |

> **macOS First-Launch Note (Ad-hoc Signed / Unnotarized)**: Because this open-source project does not currently pay for an Apple Developer ID certificate, the macOS `.app` bundle is ad-hoc signed and verified in CI (`codesign --verify --deep --strict`) without Apple Notarization. When downloaded via a browser, macOS Gatekeeper attaches `com.apple.quarantine` and may report *"NetPulse.app is damaged and can't be opened"*. After verifying the archive against `SHA256SUMS.txt` and dragging `NetPulse.app` into `/Applications`, run once in Terminal:
> ```bash
> xattr -dr com.apple.quarantine /Applications/NetPulse.app
> ```
> Once installed, subsequent updates can be verified and applied automatically via in-app **Settings & Updates**.

---

## Core Capabilities

- **Connectivity & Performance**: Real ICMP Ping (custom payload size &amp; TTL), TCPing, Multi-Ping status wall with live overlaid RTT chart &amp; audio/TTS alerts, streaming concurrent MTR, 10-second full-link checkup, dual-end TCP/UDP &amp; iperf3 bench, RFC 5357 TWAMP-Light, Path MTU discovery and HTTP waterfall timing.
- **Packet Capture & Protocol Debug (NetPulse Shark)**: Local Npcap/libpcap capture, remote SSH `tcpdump` streaming, offline PCAP/PCAPNG analysis, 3-pane packet table / protocol tree / Hex dump, traffic health scoring, TCP timing ladder diagram, offline HTML report export, raw L2 frame builder &amp; `pcap_sendpacket` / PCAP replay, plus local HTTP proxy, HAR viewer, raw Socket &amp; REST/WS debuggers.
- **NetOps, Security & Cutover**: Pure-Rust multi-protocol terminal (SSH with full RFC 4254 PTY modes, SFTP, local/SOCKS5 tunnels, Telnet with BINARY negotiation & protocol-aware `BS/DEL` keys, Serial, local PTY, Linux live monitor, smart LLDP/CDP neighbor checkboxes with PC/endpoint filtering, session recording &amp; batch send), adaptive wide-screen layout &amp; 3-state collapsible sidebar (`Ctrl/⌘+B`), local `Argon2id + AES-256-GCM` encrypted credential vault (`.npv`), streaming GB-scale log workbench, multi-vendor Config Diff &amp; 20+ security baseline Lint checks, SNMP v1/v2c/v3 (USM `authPriv`), device asset inventory, Cutover Clock &amp; global background outage monitor with desktop tray &amp; Webhooks.
- **Discovery, DNS & Calculators**: LAN ARP/NDP scanner, concurrent TCP port scanner, 16×16 IP matrix heatmap, host NIC/routes/listening ports/IP profiles, Wi-Fi channel analyzer, mDNS/SSDP/Rogue DHCP discovery, multi-resolver DoH DNS diff, SSL/TLS chain inspector, CIDR/VLSM/overlap &amp; batch ACL tools, IP/MAC converter, optical budget calculator, multi-step codec pipeline and 10-vendor CLI lookup.

---

## Extension Platform & Official Editor

Managed in **Extensions Center** (`#/extensions`):

- **Official Built-in Editor (`com.netpulse.text-editor`)**: CodeMirror 6 with full-width canvas, multi-tab drafts, **dual-pane split editing**, **symmetric Left/Right document pickers &amp; word-level live diff highlighting (changes-only toggle, prev/next diff jump, per-line merge)**, `Alt+Drag` column selection, `Ctrl+D` multi-cursor, code/config block folding, bookmarks (`F2`), plain/wildcard/regex (`$1`) find &amp; replace, multi-vendor syntax highlighting, and atomic UTF-8 / GBK / UTF-16 file save (up to 32 MB; seamless handoff to Large Log Workbench above 32 MB).
- **Official Built-in Rule Pack (`com.netpulse.rules.enterprise-baseline`)**: Zero-code declarative compliance rules shared across GUI Config Lint, Batch Config Generator, and headless `netpulse lint --rules-file`.
- **7 Official `.nppkg` Registry Extensions (SHA-256 Verified, Pre-Install Permission Review, Runtime Permission Toggles &amp; Auto Update Detection)**:
  - **Multi-Vendor ACL Converter** (`com.netpulse.ext.acl-converter` — Cisco IOS ↔ Huawei VRP ↔ H3C Comware)
  - **IPAM VLSM Subnet Planner** (`com.netpulse.ext.ipam-planner` — Markdown / CSV / Vlanif generator)
  - **Rack &amp; Fiber Cable Label Generator** (`com.netpulse.ext.cutover-label` — Excel paste → printable SVG labels &amp; cutover checklist)
  - **Port Exposure &amp; Compliance Auditor** (`com.netpulse.ext.port-audit` — baseline port risk auditing)
  - **Routing Table Diff &amp; Convergence Checker** (`com.netpulse.ext.route-diff` — pre/post-cutover routing table diff)
  - **CMDB → Topology Bridge** (`com.netpulse.ext.cmdb-topo-bridge` — SDK v3 `handoff:topology` asset-to-graph renderer)
  - **Quick Multi-Node Probe Demo** (`com.netpulse.sample.quick-probe` — SDK v3 starter template)
- **Built-in Module Trimming &amp; Strict Sandbox Isolation (SDK v3)**: Hide unused built-in tools via 4 role presets or per-tool toggles in **Extensions Center → Built-in Modules**; third-party UI plugins run in `<iframe sandbox="allow-scripts">` with zero access to Tauri IPC or the encrypted credential vault, communicating solely through permission-gated `window.netpulse` SDK v3 (`storage:plugin`, `clipboard`, `fs:pick`, `net:ping`, `net:tcping`, `net:tls`, `net:http`, `net:snmp`, `handoff:*`).

---

## Standalone CLI & Full-Screen TUI

```bash
# Launch 9-tab interactive terminal workbench
netpulse
netpulse tui --clock

# Scriptable diagnostics & CI compliance gating
netpulse ping 1.1.1.1 -c 4 -s 1400 --json
netpulse tcping github.com:443 -c 5
netpulse trace 1.1.1.1 --max-hops 20
netpulse tls github.com --json
netpulse lint switch-core.cfg --rules-file ./team-rules.json --fail-below 80
netpulse log filter core.log --pattern "BGP|OSPF" --context 2
netpulse shark inspect capture.pcapng --json

# Read-only MCP server (stdio JSON-RPC 2.0 for Claude Code / Cursor / Antigravity)
netpulse mcp
```

> See **[PRIVACY.md](PRIVACY.md)** for full details on zero telemetry, credential isolation, the read-only MCP boundary, and optional outbound connections.

---

## Local Development

```bash
npm install
npm run dev              # Static Web dev server
npm run tauri dev        # Native desktop dev mode (Vite + Rust)

# Quality & regression gates
npm test                 # Frontend & core utility unit tests
npm run build            # TypeScript + Vite production bundle
npm run test:layout      # Headless Chrome 360x800 mobile + 1280x820 desktop layout guard
npm run build:plugins    # Deterministically rebuild official .nppkg packages & SHA-256 registry
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
```

---

## License

Released under the [MIT License](LICENSE).
