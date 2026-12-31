#!/usr/bin/env node
/**
 * Build, Ed25519-sign, and verify NetPulse static release manifests (`releases-manifest.json`).
 *
 * Zero external dependencies — uses Node's built-in `node:crypto` Ed25519 primitives,
 * producing an atomic signed envelope verified by `ring::signature::ED25519` inside
 * `crates/netpulse-core/src/updater.rs`.
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

export const PRODUCTION_PUBLIC_KEY_HEX =
  '820257e51cfb939dae1ab5ad2541584593afc8478c3c5ba11963800bf9cdfe99';

const ED25519_SPKI_PREFIX = Buffer.from('302a300506032b6570032100', 'hex');

export function publicKeyFromRawHex(hexStr) {
  const raw = Buffer.from(hexStr.trim(), 'hex');
  if (raw.length !== 32) {
    throw new Error(`Invalid Ed25519 raw public key length: expected 32 bytes, got ${raw.length}`);
  }
  const spki = Buffer.concat([ED25519_SPKI_PREFIX, raw]);
  return crypto.createPublicKey({ key: spki, format: 'der', type: 'spki' });
}

export function extractRawPublicKeyHex(keyObject) {
  const pub = keyObject.type === 'private' ? crypto.createPublicKey(keyObject) : keyObject;
  const spki = pub.export({ type: 'spki', format: 'der' });
  if (spki.length !== 44 || !spki.subarray(0, 12).equals(ED25519_SPKI_PREFIX)) {
    throw new Error('Unsupported Ed25519 SPKI DER encoding');
  }
  return spki.subarray(12).toString('hex');
}

export function loadPrivateKeyFromEnv(rawSecret) {
  const s = String(rawSecret || '').trim();
  if (!s) {
    throw new Error('NETPULSE_RELEASE_SIGNING_KEY environment variable is empty');
  }
  const pem = s.includes('BEGIN PRIVATE KEY')
    ? s
    : Buffer.from(s, 'base64').toString('utf8');
  return crypto.createPrivateKey({ key: pem, format: 'pem', type: 'pkcs8' });
}

export function parseSha256Sums(content) {
  const map = new Map();
  for (const line of String(content || '').split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const m = trimmed.match(/^([0-9a-fA-F]{64})\s+\*?(.+)$/);
    if (m) {
      map.set(m[2].trim(), m[1].toLowerCase());
    }
  }
  return map;
}

export function extractChangelogNotes(changelogPath, version) {
  if (!changelogPath || !fs.existsSync(changelogPath)) return '';
  const text = fs.readFileSync(changelogPath, 'utf8');
  const escaped = version.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const re = new RegExp(`^##\\s+\\[?v?${escaped}\\]?[^\\n]*\\n([\\s\\S]*?)(?=^##\\s+|$)`, 'm');
  const m = text.match(re);
  if (!m) return '';
  return m[1].trim().slice(0, 8192);
}

export function signManifestPayload(payload, privateKey) {
  const payloadBytes = Buffer.from(JSON.stringify(payload), 'utf8');
  const sigBytes = crypto.sign(null, payloadBytes, privateKey);
  if (sigBytes.length !== 64) {
    throw new Error(`Unexpected Ed25519 signature length: ${sigBytes.length}`);
  }
  return {
    schemaVersion: 1,
    algorithm: 'ed25519',
    keyId: 'netpulse-release-v1',
    publicKeyHex: extractRawPublicKeyHex(privateKey),
    payloadBase64: payloadBytes.toString('base64'),
    signatureBase64: sigBytes.toString('base64'),
    preview: payload,
  };
}

export function verifyManifestEnvelope(envelope, expectedPubKeyHex = PRODUCTION_PUBLIC_KEY_HEX) {
  if (!envelope || typeof envelope !== 'object') {
    throw new Error('Manifest envelope is not a JSON object');
  }
  if (envelope.schemaVersion !== 1 || envelope.algorithm !== 'ed25519') {
    throw new Error(`Unsupported manifest envelope schema/algorithm: ${envelope.schemaVersion}/${envelope.algorithm}`);
  }
  if (typeof envelope.payloadBase64 !== 'string' || typeof envelope.signatureBase64 !== 'string') {
    throw new Error('Manifest envelope missing payloadBase64 or signatureBase64');
  }
  const payloadBytes = Buffer.from(envelope.payloadBase64, 'base64');
  const sigBytes = Buffer.from(envelope.signatureBase64, 'base64');
  if (sigBytes.length !== 64) {
    throw new Error(`Invalid signature length: expected 64 bytes, got ${sigBytes.length}`);
  }
  const pubKey = publicKeyFromRawHex(expectedPubKeyHex);
  const valid = crypto.verify(null, payloadBytes, pubKey, sigBytes);
  if (!valid) {
    throw new Error('Ed25519 signature verification FAILED');
  }
  const payload = JSON.parse(payloadBytes.toString('utf8'));
  if (!payload || payload.schemaVersion !== 1 || !Array.isArray(payload.releases) || payload.releases.length === 0) {
    throw new Error('Verified manifest payload has invalid schema or empty releases');
  }
  return payload;
}

function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i++) {
    const tok = argv[i];
    if (tok.startsWith('--')) {
      const key = tok.slice(2);
      const next = argv[i + 1];
      if (!next || next.startsWith('--')) {
        args[key] = true;
      } else {
        args[key] = next;
        i++;
      }
    }
  }
  return args;
}

function runCli() {
  const args = parseArgs(process.argv.slice(2));

  if (args.verify) {
    const filePath = String(args.verify);
    const pubKeyHex = typeof args.pubkey === 'string' ? args.pubkey : PRODUCTION_PUBLIC_KEY_HEX;
    const raw = JSON.parse(fs.readFileSync(filePath, 'utf8'));
    const payload = verifyManifestEnvelope(raw, pubKeyHex);
    const latest = payload.releases[0];
    console.log(
      `VERIFIED_OK: ${latest.tagName} (${latest.assets.length} assets, pubkey ${pubKeyHex.slice(0, 12)}…)`,
    );
    return;
  }

  const assetsDir = String(args.dir || '');
  const version = String(args.version || '').replace(/^[vV]/, '');
  const tag = String(args.tag || (version ? `v${version}` : ''));
  const repo = String(args.repo || 'cnxin/netpulse');
  const isPrerelease = String(args.prerelease || 'false') === 'true';
  const outPath = String(args.out || path.join(assetsDir, 'releases-manifest.json'));
  const changelogPath = typeof args.changelog === 'string' ? args.changelog : '';

  if (!assetsDir || !version || !tag) {
    console.error(
      'Usage: node scripts/sign-release-manifest.mjs --dir <dir> --version <ver> --tag <tag> [--prerelease false] [--repo cnxin/netpulse] [--changelog CHANGELOG.md] [--out <path>]',
    );
    process.exit(1);
  }

  const shaFile = path.join(assetsDir, 'SHA256SUMS.txt');
  const shaMap = fs.existsSync(shaFile)
    ? parseSha256Sums(fs.readFileSync(shaFile, 'utf8'))
    : new Map();

  const entries = fs.readdirSync(assetsDir).sort();
  const assets = [];
  for (const name of entries) {
    if (!(name.startsWith('NetPulse-') || name.startsWith('netpulse-cli-'))) continue;
    const full = path.join(assetsDir, name);
    const st = fs.statSync(full);
    if (!st.isFile()) continue;
    let digest = shaMap.get(name);
    if (!digest) {
      digest = crypto.createHash('sha256').update(fs.readFileSync(full)).digest('hex');
    }
    assets.push({
      name,
      downloadUrl: `https://github.com/${repo}/releases/download/${encodeURIComponent(tag)}/${encodeURIComponent(name)}`,
      sizeBytes: st.size,
      sha256Digest: digest,
    });
  }

  if (assets.length === 0) {
    throw new Error(`No NetPulse-* or netpulse-cli-* assets found in ${assetsDir}`);
  }

  const nowIso = new Date().toISOString();
  const releaseNotes = extractChangelogNotes(changelogPath, version);
  const currentRelease = {
    version,
    tagName: tag,
    isPrerelease,
    publishedAt: nowIso,
    htmlUrl: `https://github.com/${repo}/releases/tag/${encodeURIComponent(tag)}`,
    releaseNotes,
    checksumsUrl: fs.existsSync(shaFile)
      ? `https://github.com/${repo}/releases/download/${encodeURIComponent(tag)}/SHA256SUMS.txt`
      : null,
    assets,
  };

  // Optional: carry over up to 4 prior releases from an existing verified manifest so
  // platform-specific fallback (e.g. if iOS IPA was built on a prior release) stays intact.
  const priorReleases = [];
  if (typeof args.previous === 'string' && fs.existsSync(args.previous)) {
    try {
      const prevEnv = JSON.parse(fs.readFileSync(args.previous, 'utf8'));
      const prevPayload = verifyManifestEnvelope(prevEnv, PRODUCTION_PUBLIC_KEY_HEX);
      for (const rel of prevPayload.releases) {
        if (rel && rel.tagName && rel.tagName !== tag) {
          priorReleases.push(rel);
          if (priorReleases.length >= 4) break;
        }
      }
    } catch (err) {
      console.warn(`Warning: ignoring previous manifest (${err instanceof Error ? err.message : String(err)})`);
    }
  }

  const payload = {
    schemaVersion: 1,
    generatedAt: nowIso,
    repo,
    releases: [currentRelease, ...priorReleases],
  };

  const privateKey = loadPrivateKeyFromEnv(process.env.NETPULSE_RELEASE_SIGNING_KEY);
  const envelope = signManifestPayload(payload, privateKey);

  if (!args['allow-any-key'] && envelope.publicKeyHex !== PRODUCTION_PUBLIC_KEY_HEX) {
    throw new Error(
      `Signing key mismatch: secret derives pubkey ${envelope.publicKeyHex}, expected ${PRODUCTION_PUBLIC_KEY_HEX}`,
    );
  }

  // Self-verify before writing
  verifyManifestEnvelope(envelope, envelope.publicKeyHex);
  fs.writeFileSync(outPath, `${JSON.stringify(envelope, null, 2)}\n`, 'utf8');
  console.log(
    `SIGNED_OK: ${outPath} (${tag}, ${assets.length} assets, ${priorReleases.length} prior releases, pubkey ${envelope.publicKeyHex.slice(0, 12)}…)`,
  );
}

const isMain =
  process.argv[1] && path.resolve(process.argv[1]) === path.resolve(new URL(import.meta.url).pathname);
if (isMain) {
  runCli();
}
