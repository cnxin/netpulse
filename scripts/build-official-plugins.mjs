#!/usr/bin/env node
/**
 * Deterministically packages all official extensions under `extensions-official/*`
 * (plus the built-in sandbox demo) into verified `.nppkg` archives under `docs/extensions/`
 * and regenerates `docs/plugins-registry.json` with exact SHA-256 checksums.
 */

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  buildNppkgZipBytes,
  SAMPLE_SANDBOX_PLUGIN_HTML,
  SAMPLE_SANDBOX_PLUGIN_MANIFEST,
} from '../src/utils/pluginSdk.ts';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(__dirname, '..');
const SRC_DIR = path.join(ROOT, 'extensions-official');
const OUT_DIR = path.join(ROOT, 'docs', 'extensions');
const REGISTRY_PATH = path.join(ROOT, 'docs', 'plugins-registry.json');
const RAW_BASE = 'https://raw.githubusercontent.com/cnxin/netpulse/v3/docs/extensions';

function collectFiles(dir, prefix = '') {
  const entries = fs.readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
  const out = [];
  for (const e of entries) {
    if (e.name.startsWith('.')) continue;
    const full = path.join(dir, e.name);
    const rel = prefix ? `${prefix}/${e.name}` : e.name;
    if (e.isDirectory()) {
      out.push(...collectFiles(full, rel));
    } else if (e.isFile()) {
      out.push({ name: rel, content: fs.readFileSync(full) });
    }
  }
  return out;
}

function sha256Hex(bytes) {
  return crypto.createHash('sha256').update(bytes).digest('hex');
}

function main() {
  fs.mkdirSync(OUT_DIR, { recursive: true });
  const registryPlugins = [];

  if (fs.existsSync(SRC_DIR)) {
    const dirs = fs
      .readdirSync(SRC_DIR, { withFileTypes: true })
      .filter((d) => d.isDirectory() && !d.name.startsWith('.'))
      .sort((a, b) => a.name.localeCompare(b.name));

    for (const d of dirs) {
      const extDir = path.join(SRC_DIR, d.name);
      const manifestPath = path.join(extDir, 'manifest.json');
      if (!fs.existsSync(manifestPath)) continue;
      const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
      const files = collectFiles(extDir);
      const zipBytes = buildNppkgZipBytes(files);
      const fileName = `${manifest.id}-${manifest.version}.nppkg`;
      fs.writeFileSync(path.join(OUT_DIR, fileName), zipBytes);
      const digest = sha256Hex(zipBytes);
      registryPlugins.push({
        id: manifest.id,
        name: manifest.name,
        shortTitle: manifest.shortTitle || manifest.name,
        version: manifest.version,
        author: manifest.author || 'NetPulse 官方',
        kind: manifest.kind,
        category: manifest.category || 'ops',
        description: manifest.description || '',
        downloadUrl: `${RAW_BASE}/${fileName}`,
        sha256: digest,
        sizeBytes: zipBytes.length,
        minAppVersion: manifest.minAppVersion || '3.0.0',
        permissions: manifest.permissions || [],
        keywords: manifest.keywords || [],
      });
    }
  }

  // Also publish the official sandbox demo `.nppkg` so every registry item is 1-click installable & SHA-256 verified
  const sampleManifest = { ...SAMPLE_SANDBOX_PLUGIN_MANIFEST, minAppVersion: '3.0.0' };
  const sampleZip = buildNppkgZipBytes([
    { name: 'manifest.json', content: JSON.stringify(sampleManifest, null, 2) },
    { name: 'index.html', content: SAMPLE_SANDBOX_PLUGIN_HTML },
  ]);
  const sampleFile = `${sampleManifest.id}-${sampleManifest.version}.nppkg`;
  fs.writeFileSync(path.join(OUT_DIR, sampleFile), sampleZip);
  registryPlugins.push({
    id: sampleManifest.id,
    name: sampleManifest.name,
    shortTitle: sampleManifest.shortTitle,
    version: sampleManifest.version,
    author: sampleManifest.author,
    kind: sampleManifest.kind,
    category: sampleManifest.category,
    description: sampleManifest.description,
    downloadUrl: `${RAW_BASE}/${sampleFile}`,
    sha256: sha256Hex(sampleZip),
    sizeBytes: sampleZip.length,
    minAppVersion: '3.0.0',
    permissions: sampleManifest.permissions,
    keywords: sampleManifest.keywords,
  });

  const registry = {
    name: 'NetPulse 官方扩展目录',
    sourceUrl: 'https://raw.githubusercontent.com/cnxin/netpulse/v3/docs/plugins-registry.json',
    updatedAt: new Date().toISOString().slice(0, 10),
    plugins: registryPlugins,
  };
  fs.writeFileSync(REGISTRY_PATH, `${JSON.stringify(registry, null, 2)}\n`, 'utf8');
  console.log(`Built ${registryPlugins.length} official .nppkg extensions into docs/extensions/ and updated docs/plugins-registry.json`);
}

main();
