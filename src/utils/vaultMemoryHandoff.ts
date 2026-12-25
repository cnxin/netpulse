/**
 * Pure RAM-only one-shot handoff between the Encrypted Vault and TerminalPage.
 * Never persists plaintext passwords or SSH private keys to localStorage / sessionStorage / disk.
 */
export interface VaultTerminalConnectHandoff {
  title: string;
  protocol: 'ssh' | 'telnet';
  host: string;
  port: number;
  username: string;
  secret: string;
  privateKeyPem?: string;
}

let pendingConnect: VaultTerminalConnectHandoff | null = null;

export function stageVaultTerminalConnect(payload: VaultTerminalConnectHandoff): void {
  pendingConnect = payload;
}

export function consumeVaultTerminalConnect(): VaultTerminalConnectHandoff | null {
  const cur = pendingConnect;
  pendingConnect = null;
  return cur;
}
