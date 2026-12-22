import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:netpulse/core/services/update_service.dart';

void main() {
  group('v2.11.2 Android & China-network updater resilience', () {
    test('parseApiDigestSha256 and parseReleaseJson extract official GitHub Releases API sha256 digest', () {
      const validHex = 'ed896fe4304611b83c63ec04222dfa5908f1d06825a831061815deaf78fc6bc7';
      expect(UpdateService.parseApiDigestSha256('sha256:${validHex.toUpperCase()}'), validHex);
      expect(UpdateService.parseApiDigestSha256('md5:$validHex'), isNull);
      expect(UpdateService.parseApiDigestSha256('sha256:short'), isNull);
      expect(UpdateService.parseApiDigestSha256(null), isNull);

      final relJson = jsonEncode({
        'tag_name': 'v2.11.2',
        'html_url': 'https://github.com/cnxin/netpulse/releases/tag/v2.11.2',
        'body': '### 修复\n- 优化安卓更新校验链路',
        'assets': [
          {
            'name': 'NetPulse-v2.11.2-android.apk',
            'browser_download_url':
                'https://github.com/cnxin/netpulse/releases/download/v2.11.2/NetPulse-v2.11.2-android.apk',
            'size': 78169686,
            'digest': 'sha256:$validHex',
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url':
                'https://github.com/cnxin/netpulse/releases/download/v2.11.2/SHA256SUMS.txt',
            'size': 393,
          },
        ],
      });

      final parsed = UpdateService.parseReleaseJson(
        relJson,
        currentVersion: '2.10.1',
        platformOverride: 'android',
      );
      expect(parsed.hasUpdate, isTrue);
      expect(parsed.asset?.name, 'NetPulse-v2.11.2-android.apk');
      expect(parsed.asset?.sha256Digest, validHex);
      expect(parsed.checksumsAsset?.name, 'SHA256SUMS.txt');
    });

    test('formatDownloadError turns GitHub CDN DNS errno=7, timeout, and TLS errors into actionable Chinese guidance', () {
      const dnsErr = SocketException(
        "Failed host lookup: 'release-assets.githubusercontent.com'",
        osError: OSError('No address associated with hostname', 7),
      );
      final directMsg = UpdateService.formatDownloadError(dnsErr, usingMirror: false, routeLabel: '直连');
      expect(directMsg, contains('release-assets.githubusercontent.com'));
      expect(directMsg, contains('下载代理与加速镜像设置'));
      expect(directMsg, contains('在浏览器打开 Release'));

      final mirrorDnsMsg = UpdateService.formatDownloadError(dnsErr, usingMirror: true, routeLabel: '加速镜像 · 直连');
      expect(mirrorDnsMsg, contains('release-assets.githubusercontent.com'));
      expect(mirrorDnsMsg, contains('加速镜像'));

      final timeoutMsg = UpdateService.formatDownloadError(
        TimeoutException('timed out'),
        usingMirror: false,
        routeLabel: '直连',
      );
      expect(timeoutMsg, contains('超时'));
      expect(timeoutMsg, contains('HTTPS 加速镜像'));

      final tlsMsg = UpdateService.formatDownloadError(
        const HandshakeException('Connection terminated during handshake'),
        usingMirror: true,
        routeLabel: '加速镜像 · 直连',
      );
      expect(tlsMsg, contains('TLS 握手'));

      expect(UpdateService.formatDownloadError(StateError('已取消下载')), '已取消下载');
    });
  });
}
