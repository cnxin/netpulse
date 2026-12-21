/// Curated offline IEEE OUI prefix table (uppercase `XX:XX:XX` -> vendor).
const Map<String, String> kOuiVendors = {
  // Apple
  '00:03:93': 'Apple', '00:0A:95': 'Apple', '00:11:24': 'Apple',
  '00:14:51': 'Apple', '00:17:F2': 'Apple', '00:1B:63': 'Apple',
  '00:1E:C2': 'Apple', '00:21:E9': 'Apple', '00:23:12': 'Apple',
  '00:25:00': 'Apple', '00:26:BB': 'Apple', '04:0C:CE': 'Apple',
  '14:10:9F': 'Apple', '18:AF:61': 'Apple', '20:C9:D0': 'Apple',
  '28:CF:E9': 'Apple', '34:36:3B': 'Apple', '3C:07:54': 'Apple',
  '40:6C:8F': 'Apple', '48:60:BC': 'Apple', '54:26:96': 'Apple',
  '5C:F9:38': 'Apple', '60:03:08': 'Apple', '68:5B:35': 'Apple',
  '70:56:81': 'Apple', '70:F0:87': 'Apple', '78:31:C1': 'Apple',
  '7C:D1:C3': 'Apple', '80:E6:50': 'Apple', '88:66:A5': 'Apple',
  '8C:85:90': 'Apple', '90:72:40': 'Apple', '98:01:A7': 'Apple',
  '9C:20:7B': 'Apple', 'A4:5E:60': 'Apple', 'A4:83:E7': 'Apple',
  'AC:BC:32': 'Apple', 'B0:34:95': 'Apple', 'B8:E8:56': 'Apple',
  'BC:52:B7': 'Apple', 'C8:2A:14': 'Apple', 'C8:69:CD': 'Apple',
  'D0:03:4B': 'Apple', 'D4:61:9D': 'Apple', 'DC:2B:2A': 'Apple',
  'E0:AC:CB': 'Apple', 'E4:CE:8F': 'Apple', 'F0:18:98': 'Apple',
  'F0:DB:F8': 'Apple', 'F4:5C:89': 'Apple', 'FC:25:3F': 'Apple',

  // Xiaomi / Redmi / Mijia
  '00:9E:C8': 'Xiaomi', '04:CF:8C': 'Xiaomi', '0C:1D:AF': 'Xiaomi',
  '10:2A:B3': 'Xiaomi', '14:F6:5A': 'Xiaomi', '18:59:36': 'Xiaomi',
  '28:6C:07': 'Xiaomi', '28:E3:1F': 'Xiaomi', '34:80:B3': 'Xiaomi',
  '38:A4:ED': 'Xiaomi', '44:23:7C': 'Xiaomi', '50:64:2B': 'Xiaomi',
  '58:44:98': 'Xiaomi', '5C:E5:0C': 'Xiaomi', '64:09:80': 'Xiaomi',
  '64:B4:73': 'Xiaomi', '64:CC:2E': 'Xiaomi', '74:23:44': 'Xiaomi',
  '78:02:F8': 'Xiaomi', '78:11:DC': 'Xiaomi', '7C:1D:D9': 'Xiaomi',
  '80:AD:16': 'Xiaomi', '88:C3:97': 'Xiaomi', '8C:BE:BE': 'Xiaomi',
  '98:FA:E3': 'Xiaomi', '9C:99:A0': 'Xiaomi', 'A4:77:33': 'Google',
  'AC:C1:EE': 'Xiaomi', 'B0:E2:35': 'Xiaomi', 'C4:0B:CB': 'Xiaomi',
  'D4:97:0B': 'Xiaomi', 'E4:46:DA': 'Xiaomi', 'F0:B4:29': 'Xiaomi',
  'F4:8B:32': 'Xiaomi', 'F8:A4:5F': 'Xiaomi', 'FC:64:BA': 'Xiaomi',

  // Huawei / Honor
  '00:18:82': 'Huawei', '00:25:9E': 'Huawei', '00:46:4B': 'Huawei',
  '00:E0:FC': 'Huawei', '04:BD:70': 'Huawei', '08:19:A6': 'Huawei',
  '10:47:80': 'Huawei', '14:B9:68': 'Huawei', '20:08:ED': 'Huawei',
  '24:09:95': 'Huawei', '28:31:52': 'Huawei', '30:D1:7E': 'Huawei',
  '34:CD:BE': 'Huawei', '48:46:FB': 'Huawei', '50:01:D9': 'Huawei',
  '54:25:EA': 'Huawei', '60:DE:44': 'Huawei', '70:72:3C': 'Huawei',
  '80:FB:06': 'Huawei', '88:CE:FA': 'Huawei', '9C:28:EF': 'Huawei',
  'AC:E2:15': 'Huawei', 'B4:30:52': 'Huawei', 'C8:D1:5E': 'Huawei',
  'D4:6A:A8': 'Huawei', 'E0:24:7F': 'Huawei', 'F4:E3:FB': 'Huawei',

  // TP-Link / Mercury / FAST
  '00:1D:0F': 'TP-Link', '00:27:19': 'TP-Link', '10:FE:ED': 'TP-Link',
  '14:CC:20': 'TP-Link', '1C:3B:F3': 'TP-Link', '30:B5:C2': 'TP-Link',
  '50:C7:BF': 'TP-Link', '54:A0:50': 'ASUS', '60:E3:27': 'TP-Link',
  '64:66:B3': 'TP-Link', '6C:B0:CE': 'Netgear', '74:DA:38': 'Edimax',
  '80:8F:1D': 'TP-Link', '84:16:F9': 'TP-Link', '90:F6:52': 'TP-Link',
  '98:DA:C4': 'TP-Link',
  'A4:2B:B0': 'TP-Link', 'B0:4E:26': 'TP-Link', 'B0:95:75': 'TP-Link',
  'C0:25:E9': 'TP-Link', 'C4:E9:84': 'TP-Link', 'D8:07:B6': 'TP-Link',
  'E4:D3:32': 'TP-Link', 'E8:94:F6': 'TP-Link', 'EC:08:6B': 'TP-Link',
  'F4:F2:6D': 'TP-Link', 'F8:1A:67': 'TP-Link',

  // NAS & Servers
  '00:11:32': 'Synology', '90:09:D0': 'Synology',
  '00:08:9B': 'QNAP', '24:5E:BE': 'QNAP',
  '00:24:A5': 'Buffalo', '00:90:A9': 'Western Digital',
  '20:10:7A': 'UGREEN / Motorola', 'E4:5F:01': 'Raspberry Pi',
  '28:CD:C1': 'Raspberry Pi', '2C:CF:67': 'Raspberry Pi',
  'B8:27:EB': 'Raspberry Pi', 'D8:3A:DD': 'Raspberry Pi',
  'DC:A6:32': 'Raspberry Pi',

  // Networking gear
  '00:15:6D': 'Ubiquiti', '04:18:D6': 'Ubiquiti', '18:E8:29': 'Ubiquiti',
  '24:5A:4C': 'Ubiquiti', '44:D9:E7': 'Ubiquiti', '68:72:51': 'Ubiquiti',
  '74:83:C2': 'Ubiquiti', '78:8A:20': 'Ubiquiti', '80:2A:A8': 'Ubiquiti',
  'B4:FB:E4': 'Ubiquiti', 'DC:9F:DB': 'Ubiquiti', 'F0:9F:C2': 'Ubiquiti',
  '00:0C:42': 'MikroTik', '4C:5E:0C': 'MikroTik', '64:D1:54': 'MikroTik',
  '74:4D:28': 'MikroTik', 'B8:69:F4': 'MikroTik', 'CC:2D:E0': 'MikroTik',
  'D4:CA:6D': 'MikroTik', 'E4:8D:8C': 'MikroTik',
  '00:1B:54': 'Cisco', '00:0F:23': 'Cisco', '00:26:0B': 'Cisco',
  '00:09:5B': 'Netgear', '00:14:6C': 'Netgear', '20:4E:7F': 'Netgear',
  'A0:40:A0': 'Netgear', 'C0:3F:0E': 'Netgear', 'E0:46:9A': 'Netgear',
  '00:0C:6E': 'ASUS', '04:D4:C4': 'ASUS', '08:60:6E': 'ASUS',
  '10:C3:7B': 'ASUS', '1C:87:2C': 'ASUS', '2C:56:DC': 'ASUS',
  '38:D5:47': 'ASUS', '50:46:5D': 'ASUS', '70:8B:CD': 'ASUS',
  'AC:9E:17': 'ASUS', 'B0:6E:BF': 'ASUS', 'D8:5E:D3': 'Giga-Byte',
  // H3C (New H3C Technologies)
  '00:0F:E2': 'H3C', '00:23:89': 'H3C', '04:A9:59': 'H3C',
  '1C:AB:34': 'H3C', '38:22:D6': 'H3C', '3C:E5:A6': 'H3C',
  '5C:DD:70': 'H3C', '5C:F7:96': 'H3C', '74:EA:CB': 'H3C',
  '94:A7:48': 'H3C', 'C4:CA:D9': 'H3C',
  // Ruijie Networks
  '00:1A:A9': 'Ruijie', '00:D0:F8': 'Ruijie', '1C:12:B6': 'Ruijie',
  '78:EC:B5': 'Ruijie', 'CC:D6:F5': 'Ruijie',
  // Aruba / HPE
  '00:0B:86': 'Aruba / HPE', '00:1A:1E': 'Aruba / HPE', '00:24:6C': 'Aruba / HPE',
  '24:DE:C6': 'Aruba / HPE', '6C:3B:E5': 'Aruba / HPE', 'D0:7E:28': 'HP / H3C',
  // ZTE & FiberHome (ISP ONT / AP)
  '00:19:C6': 'ZTE', '00:22:93': 'ZTE', '24:7E:51': 'ZTE',
  '38:94:ED': 'ZTE', '7C:39:53': 'ZTE', 'F0:1B:24': 'ZTE',
  '2C:95:70': 'FiberHome', '44:94:6F': 'FiberHome', '78:46:5F': 'FiberHome',
  'F4:57:3E': 'FiberHome',

  // PC / NIC / Chipset / VM
  '00:02:B3': 'Intel', '00:15:17': 'Intel', '00:1B:21': 'Intel',
  '00:1E:64': 'Intel', '00:21:6A': 'Intel', '00:24:D7': 'Intel',
  '18:3D:A2': 'Intel', '3C:A9:F4': 'Intel', '48:51:B7': 'Intel',
  '5C:C5:D4': 'Intel', '68:05:CA': 'Intel', '7C:B2:7D': 'Intel',
  '80:86:F2': 'Intel', '8C:8D:28': 'Intel', 'A0:36:9F': 'Intel',
  'A4:C4:94': 'Intel', 'B4:96:91': 'Intel', 'D4:3B:04': 'Intel',
  'E4:A4:71': 'Intel', 'F4:8C:50': 'Intel',
  '00:E0:4C': 'Realtek', '00:0A:EB': 'TP-Link', '52:54:00': 'QEMU / KVM',
  '00:05:69': 'VMware', '00:0C:29': 'VMware', '00:50:56': 'VMware',
  '00:15:5D': 'Microsoft Hyper-V', '08:00:27': 'VirtualBox',
  '00:16:3E': 'Xen / Proxmox', 'BC:24:11': 'Proxmox',
  '00:14:22': 'Dell', '00:21:70': 'Dell', '18:03:73': 'Dell',
  'B8:AC:6F': 'Dell', 'D4:BE:D9': 'Dell', 'F0:1F:AF': 'Dell',
  '00:09:2D': 'HTC', '00:21:86': 'Lenovo', '28:D2:44': 'Lenovo',
  '50:7B:9D': 'Lenovo', '60:D9:C7': 'Apple', '98:FA:9B': 'Lenovo',
  '00:17:A4': 'HP', '10:E7:C6': 'HP', '3C:D9:2B': 'HP',
  '70:5A:0F': 'HP', '94:57:A5': 'HP', 'B4:99:BA': 'HP',

  // Phones & IoT
  '00:12:47': 'Samsung', '00:21:19': 'Samsung', '10:1D:C0': 'Samsung',
  '30:96:FB': 'Samsung', '50:01:BB': 'Samsung', '60:A1:0A': 'Samsung',
  '84:25:DB': 'Samsung', 'A0:82:1F': 'Samsung', 'BC:14:EF': 'Samsung',
  'CC:07:AB': 'Samsung', 'E4:12:1D': 'Samsung', 'F0:25:B7': 'Samsung',
  '00:1A:11': 'Google', '3C:28:6D': 'Google', '54:60:09': 'Google',
  '94:EB:2C': 'Google', 'F4:F5:D8': 'Google',
  '18:FE:34': 'Espressif (ESP)', '24:0A:C4': 'Espressif (ESP)',
  '30:AE:A4': 'Espressif (ESP)', '48:3F:DA': 'Espressif (ESP)',
  '5C:CF:7F': 'Espressif (ESP)', '60:01:94': 'Espressif (ESP)',
  '84:F3:EB': 'Espressif (ESP)', 'A4:CF:12': 'Espressif (ESP)',
  'B4:E6:2D': 'Espressif (ESP)', 'C8:2B:96': 'Espressif (ESP)',
  'CC:50:E3': 'Espressif (ESP)', 'DC:4F:22': 'Espressif (ESP)',
  'EC:FA:BC': 'Espressif (ESP)',
  '54:EF:44': 'Aqara / Lumi', '78:0F:77': 'BroadLink',
  '00:17:88': 'Philips Hue', '00:0E:58': 'Sonos',
  '00:04:4B': 'NVIDIA', '48:B0:2D': 'NVIDIA',
  '00:1D:BC': 'Nintendo', '98:B6:E9': 'Nintendo', '00:09:BF': 'Nintendo',
  '00:04:1F': 'Sony', '00:13:A9': 'Sony', 'F8:D0:AC': 'Sony',
  '00:00:48': 'Epson', '00:1B:A9': 'Brother', '00:00:85': 'Canon',
  '00:26:73': 'Ricoh', '44:19:B6': 'Hikvision', 'BC:AD:28': 'Hikvision',
  'C0:56:E3': 'Hikvision', '3C:EF:8C': 'Dahua', 'E0:50:8B': 'Dahua',
  '04:5C:06': 'OPPO', '1C:77:F6': 'OPPO', '2C:5B:B8': 'OPPO',
  '0C:19:F8': 'vivo', '24:41:FE': 'vivo', 'A0:D7:F3': 'vivo',
  '64:A2:F9': 'OnePlus', '94:65:2D': 'OnePlus', 'AC:37:43': 'OnePlus',
  'B0:5A:DA': 'HP', '00:1E:06': 'WIBRAIN', '00:0D:B9': 'PC Engines',
};

String? lookupOuiVendor(String? mac) {
  if (mac == null) return null;
  final hex = mac.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toUpperCase();
  if (hex.length < 6) return null;
  final prefix = '${hex.substring(0, 2)}:${hex.substring(2, 4)}:${hex.substring(4, 6)}';
  final direct = kOuiVendors[prefix];
  if (direct != null) return direct;
  // Check U/L (locally administered / randomized MAC) bit
  final firstByte = int.tryParse(hex.substring(0, 2), radix: 16);
  if (firstByte != null && (firstByte & 0x02) != 0) {
    return '随机 / 本地 MAC';
  }
  return null;
}

bool isLocallyAdministeredMac(String? mac) {
  if (mac == null) return false;
  final hex = mac.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
  if (hex.length < 2) return false;
  final firstByte = int.tryParse(hex.substring(0, 2), radix: 16);
  return firstByte != null && (firstByte & 0x02) != 0;
}
