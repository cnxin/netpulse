export interface AgentConfig {
  url: string;
  token: string;
  remember: boolean;
}

export interface AgentHealth {
  ok: boolean;
  version: string;
  platform: string;
  arch: string;
  capabilities: string[];
}

export interface AgentPingResponse {
  ok: boolean;
  status: 'reply' | 'timeout' | 'unreachable' | 'error';
  ip: string | null;
  rttMs: number | null;
  ttl: number | null;
  message?: string;
}

export interface AgentTcpingResponse {
  ok: boolean;
  status: 'open' | 'refused' | 'timeout' | 'error';
  ip: string | null;
  port: number;
  rttMs: number | null;
  message?: string;
}

const SESSION_KEY = 'np_web_agent_session';
const LOCAL_KEY = 'np_web_agent_local';

export const DEFAULT_AGENT_URL = 'http://127.0.0.1:17890';

export function loadAgentConfig(): AgentConfig {
  try {
    const sess = sessionStorage.getItem(SESSION_KEY);
    if (sess) return JSON.parse(sess) as AgentConfig;
    const loc = localStorage.getItem(LOCAL_KEY);
    if (loc) return JSON.parse(loc) as AgentConfig;
  } catch {
    // Ignore
  }
  return { url: DEFAULT_AGENT_URL, token: '', remember: false };
}

export function saveAgentConfig(cfg: AgentConfig): void {
  try {
    const clean: AgentConfig = {
      url: cfg.url.trim().replace(/\/+$/, '') || DEFAULT_AGENT_URL,
      token: cfg.token.trim(),
      remember: cfg.remember,
    };
    sessionStorage.setItem(SESSION_KEY, JSON.stringify(clean));
    if (clean.remember) {
      localStorage.setItem(LOCAL_KEY, JSON.stringify(clean));
    } else {
      localStorage.removeItem(LOCAL_KEY);
    }
  } catch {
    // Ignore
  }
}

export function isLoopbackAgentUrl(raw: string): boolean {
  try {
    const u = new URL(raw);
    return (u.protocol === 'http:' || u.protocol === 'https:') &&
      (u.hostname === '127.0.0.1' || u.hostname === 'localhost' || u.hostname === '[::1]');
  } catch {
    return false;
  }
}

async function agentFetch<T>(cfg: AgentConfig, path: string, body?: unknown, timeoutMs = 6000): Promise<T> {
  const base = cfg.url.trim().replace(/\/+$/, '');
  if (!isLoopbackAgentUrl(base)) {
    throw new Error('出于安全限制，伴侣地址仅允许指向本机 127.0.0.1 / localhost');
  }
  if (!cfg.token.trim()) {
    throw new Error('请先粘贴本机伴侣启动时打印的 Token');
  }
  const ctrl = new AbortController();
  const timer = window.setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    const res = await fetch(`${base}${path}`, {
      method: body === undefined ? 'GET' : 'POST',
      headers: {
        Authorization: `Bearer ${cfg.token.trim()}`,
        ...(body === undefined ? {} : { 'Content-Type': 'application/json' }),
      },
      body: body === undefined ? undefined : JSON.stringify(body),
      signal: ctrl.signal,
    });
    const text = await res.text();
    const data = text ? (JSON.parse(text) as Record<string, unknown>) : {};
    if (res.status === 401) throw new Error('Token 校验失败（401），请核对伴侣终端输出的密钥');
    if (!res.ok) throw new Error(String(data.message ?? `HTTP ${res.status}`));
    return data as T;
  } catch (err) {
    if (err instanceof DOMException && err.name === 'AbortError') {
      throw new Error('连接本机伴侣超时');
    }
    if (err instanceof TypeError) {
      throw new Error('无法连接本机伴侣（请确认脚本已启动；Safari 访问 HTTPS 网页时可能拦截 http://127.0.0.1）');
    }
    throw err;
  } finally {
    window.clearTimeout(timer);
  }
}

export function checkAgentHealth(cfg: AgentConfig): Promise<AgentHealth> {
  return agentFetch<AgentHealth>(cfg, '/api/health', undefined, 3000);
}

export function runAgentPing(cfg: AgentConfig, host: string, timeoutMs: number): Promise<AgentPingResponse> {
  return agentFetch<AgentPingResponse>(cfg, '/api/ping', { host, timeoutMs }, timeoutMs + 2500);
}

export function runAgentTcping(cfg: AgentConfig, host: string, port: number, timeoutMs: number): Promise<AgentTcpingResponse> {
  return agentFetch<AgentTcpingResponse>(cfg, '/api/tcping', { host, port, timeoutMs }, timeoutMs + 2500);
}
