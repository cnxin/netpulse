import React, { useMemo, useState } from 'react';
import {
  DndContext,
  KeyboardSensor,
  PointerSensor,
  closestCenter,
  useSensor,
  useSensors,
  type DragEndEvent,
} from '@dnd-kit/core';
import {
  SortableContext,
  arrayMove,
  sortableKeyboardCoordinates,
  useSortable,
  verticalListSortingStrategy,
} from '@dnd-kit/sortable';
import { restrictToVerticalAxis } from '@dnd-kit/modifiers';
import { CSS } from '@dnd-kit/utilities';
import { BellRing, GripVertical, Play, Plus, RefreshCw, Send, Square, Trash2, Volume2 } from 'lucide-react';
import { playPingCue, speakPingAnnouncement } from '../../utils/audioCue';
import { useApp, type MonitorTargetState } from '../../context/AppContext';
import { isTauriNative, nativeBridge, type MonitorTargetInput } from '../../services/nativeBridge';
import { Banner, CopyButton, PageHeader, Pill, StatBox } from '../../components/ui';

const SortableMonitorRow: React.FC<{
  target: MonitorTargetInput;
  st?: MonitorTargetState;
  onRemove: () => void;
}> = ({ target: t, st, onRemove }) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: t.id });
  return (
    <tr
      ref={setNodeRef}
      style={{
        transform: CSS.Translate.toString(transform),
        transition,
        opacity: isDragging ? 0.48 : 1,
        background: isDragging ? 'var(--accent-soft)' : undefined,
      }}
    >
      <td style={{ width: 28, paddingRight: 0 }}>
        <button
          type="button"
          className="np-drag-handle"
          style={{ width: 22, height: 24 }}
          title="按住上下拖拽调整监控优先级顺序"
          aria-label={`拖拽排序 ${t.name}`}
          {...attributes}
          {...listeners}
        >
          <GripVertical size={13} />
        </button>
      </td>
      <td style={{ fontWeight: 600 }}>{t.name}</td>
      <td><Pill sq mono>{t.kind.toUpperCase()}</Pill></td>
      <td className="mono">{t.target}{t.port ? `:${t.port}` : ''}</td>
      <td>
        {!st || st.lastOk === null ? (
          <Pill sq>待检</Pill>
        ) : st.lastOk ? (
          <Pill tone="ok" sq>{st.lastStatus}</Pill>
        ) : (
          <Pill tone="err" sq>{st.lastStatus}（连败 {st.consecutiveFails}）</Pill>
        )}
      </td>
      <td className="num mono" style={{ fontWeight: 700 }}>{st?.lastRttMs != null ? `${st.lastRttMs} ms` : '—'}</td>
      <td className="num mono">{st ? `${st.totalChecks - st.failedChecks}/${st.totalChecks}` : '0/0'}</td>
      <td className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>{st?.lastCheckedAt ?? '—'}</td>
      <td>
        <button type="button" className="icon-btn" style={{ width: 28, height: 28 }} onClick={onRemove} aria-label="删除目标">
          <Trash2 size={13} />
        </button>
      </td>
    </tr>
  );
};

export const MonitorPage: React.FC = () => {
  const native = isTauriNative();
  const {
    monitorRunning,
    monitorTargets,
    monitorStates,
    monitorAlerts,
    monitorConfig,
    setMonitorTargets,
    setMonitorConfig,
    startMonitor,
    stopMonitor,
    runMonitorOnce,
    clearMonitorAlerts,
    toast,
  } = useApp();

  const [newName, setNewName] = useState('');
  const [newKind, setNewKind] = useState<'ping' | 'tcping' | 'http'>('ping');
  const [newTarget, setNewTarget] = useState('');
  const [newPort, setNewPort] = useState('443');
  const [testingWebhook, setTestingWebhook] = useState(false);

  const rowSensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 6 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const handleTargetDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    if (!over || active.id === over.id) return;
    const oldIdx = monitorTargets.findIndex((t) => t.id === String(active.id));
    const newIdx = monitorTargets.findIndex((t) => t.id === String(over.id));
    if (oldIdx < 0 || newIdx < 0) return;
    setMonitorTargets(arrayMove(monitorTargets, oldIdx, newIdx));
  };

  const addTarget = () => {
    const clean = newTarget.trim();
    if (!clean) return;
    const item: MonitorTargetInput = {
      id: `m_${Date.now()}`,
      name: newName.trim() || `${clean}${newKind === 'tcping' ? `:${newPort}` : ''}`,
      kind: newKind,
      target: clean,
      port: newKind === 'tcping' ? Number(newPort) || 443 : undefined,
      timeoutMs: 3000,
    };
    setMonitorTargets([...monitorTargets, item]);
    setNewName('');
    setNewTarget('');
  };

  const removeTarget = (id: string) => {
    setMonitorTargets(monitorTargets.filter((t) => t.id !== id));
  };

  const testWebhook = async () => {
    if (!native || !monitorConfig.webhookUrl.trim()) return;
    setTestingWebhook(true);
    try {
      const res = await nativeBridge.sendWebhook({
        channel: monitorConfig.webhookChannel,
        url: monitorConfig.webhookUrl.trim(),
        title: 'Webhook 连通测试',
        message: `来自 NetPulse v3.0 后台监控的测试消息（${new Date().toLocaleString('zh-CN')}）`,
      });
      toast(res.ok ? `Webhook 测试成功 (HTTP ${res.status})` : `Webhook 返回 HTTP ${res.status}`);
    } catch (e) {
      toast(`推送失败：${e instanceof Error ? e.message : String(e)}`);
    } finally {
      setTestingWebhook(false);
    }
  };

  const okCount = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === true).length;
  const downCount = monitorTargets.filter((t) => monitorStates[t.id]?.lastOk === false).length;

  const alertsCsv = useMemo(() => {
    const head = '时间,目标,级别,说明,Webhook状态';
    const rows = monitorAlerts.map(
      (a) => `"${a.time}","${a.targetName}","${a.level === 'down' ? '掉线' : '恢复'}","${a.message.replace(/"/g, '""')}","${a.webhookStatus ?? ''}"`,
    );
    return [head, ...rows].join('\n');
  }, [monitorAlerts]);

  return (
    <div className="stack">
      <PageHeader
        title="全局后台掉线监控与 Webhook 告警"
        subtitle="由全局工作台持续托管，切换其他工具页期间巡检不中断；支持顶栏实时状态胶囊与飞书 / 钉钉 / 企业微信推送"
        back
        badge={<Pill tone={monitorRunning ? (downCount > 0 ? 'err' : 'ok') : 'neutral'}>{monitorRunning ? '后台运行中' : '已暂停'}</Pill>}
        actions={
          <div className="row">
            <button type="button" className="btn btn-sm" disabled={!native} onClick={() => void runMonitorOnce()}>
              <RefreshCw size={13} /> 立即巡检一次
            </button>
            <button
              type="button"
              className={`btn btn-sm${monitorRunning ? ' btn-danger' : ' btn-cta'}`}
              disabled={!native || monitorTargets.length === 0}
              onClick={monitorRunning ? stopMonitor : startMonitor}
            >
              {monitorRunning ? <Square size={13} /> : <Play size={13} />}
              {monitorRunning ? '停止后台监控' : '启动后台监控'}
            </button>
          </div>
        }
      />

      {!native && <Banner tone="warn">后台 ICMP / TCP 巡检与无 CORS Webhook 推送仅在 NetPulse v3.0 桌面端可用。</Banner>}

      <div className="grid-4">
        <StatBox label="监控状态" value={monitorRunning ? '运行中' : '已暂停'} tone={monitorRunning ? 'ok' : undefined} />
        <StatBox label="在线目标" value={`${okCount} / ${monitorTargets.length}`} tone="ok" />
        <StatBox label="异常目标" value={String(downCount)} tone={downCount > 0 ? 'err' : undefined} />
        <StatBox label="累计告警事件" value={String(monitorAlerts.length)} tone={monitorAlerts.length > 0 ? 'warn' : undefined} />
      </div>

      <div className="card">
        <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 10 }}>添加监控目标</strong>
        <div className="row-wrap">
          <select className="select" style={{ width: 118 }} value={newKind} onChange={(e) => setNewKind(e.target.value as 'ping' | 'tcping' | 'http')}>
            <option value="ping">ICMP Ping</option>
            <option value="tcping">TCP 端口</option>
            <option value="http">HTTP(S)</option>
          </select>
          <input className="input" style={{ width: 170 }} value={newName} onChange={(e) => setNewName(e.target.value)} placeholder="名称（如 核心交换机）" />
          <input
            className="input mono flex-1"
            value={newTarget}
            onChange={(e) => setNewTarget(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter') addTarget(); }}
            placeholder={newKind === 'http' ? 'https://example.com/health' : 'IP 或域名，如 192.168.1.1'}
          />
          {newKind === 'tcping' && (
            <input className="input mono" style={{ width: 84 }} value={newPort} onChange={(e) => setNewPort(e.target.value.replace(/\D/g, '').slice(0, 5))} placeholder="443" />
          )}
          <button type="button" className="btn btn-cta" onClick={addTarget}>
            <Plus size={14} /> 添加
          </button>
        </div>

        <div className="row-wrap" style={{ marginTop: 12 }}>
          <label className="row" style={{ fontSize: 12 }}>
            巡检周期
            <select className="select select-sm" value={monitorConfig.intervalSec} onChange={(e) => setMonitorConfig({ intervalSec: Number(e.target.value) })}>
              <option value={5}>每 5 秒</option>
              <option value={15}>每 15 秒</option>
              <option value={30}>每 30 秒</option>
              <option value={60}>每 60 秒</option>
            </select>
          </label>
          <label className="row" style={{ fontSize: 12 }}>
            连续失败触发告警
            <select className="select select-sm" value={monitorConfig.failThreshold} onChange={(e) => setMonitorConfig({ failThreshold: Number(e.target.value) })}>
              <option value={1}>1 次</option>
              <option value={2}>2 次</option>
              <option value={3}>3 次</option>
              <option value={5}>5 次</option>
            </select>
          </label>
          <label className="row" style={{ fontSize: 12, cursor: 'pointer', gap: 5 }}>
            <input
              type="checkbox"
              checked={monitorConfig.audioAlert}
              onChange={(e) => {
                setMonitorConfig({ audioAlert: e.target.checked });
                if (e.target.checked) playPingCue('recover');
              }}
            />
            <Volume2 size={13} />
            掉线 / 恢复声效告警
          </label>
          <label className="row" style={{ fontSize: 12, cursor: 'pointer', gap: 5 }}>
            <input
              type="checkbox"
              checked={monitorConfig.voiceAlert}
              onChange={(e) => {
                setMonitorConfig({ voiceAlert: e.target.checked });
                if (e.target.checked) speakPingAnnouncement('已开启掉线语音播报');
              }}
            />
            TTS 语音播报
          </label>
          {native && (
            <label className="row" style={{ fontSize: 12, cursor: 'pointer', gap: 5 }}>
              <input
                type="checkbox"
                checked={monitorConfig.desktopNotify}
                onChange={(e) => setMonitorConfig({ desktopNotify: e.target.checked })}
              />
              OS 系统弹窗通知 & 托盘提醒
            </label>
          )}
        </div>
      </div>

      <div className="card card-tight">
        <div className="table-wrap">
          <DndContext
            sensors={rowSensors}
            collisionDetection={closestCenter}
            modifiers={[restrictToVerticalAxis]}
            onDragEnd={handleTargetDragEnd}
          >
            <SortableContext items={monitorTargets.map((t) => t.id)} strategy={verticalListSortingStrategy}>
              <table className="np-table">
                <thead>
                  <tr>
                    <th style={{ width: 28 }} />
                    <th>监控项</th>
                    <th>类型</th>
                    <th>目标</th>
                    <th>状态</th>
                    <th className="num">延迟</th>
                    <th className="num">成功/总次</th>
                    <th>最近检测</th>
                    <th />
                  </tr>
                </thead>
                <tbody>
                  {monitorTargets.map((t) => (
                    <SortableMonitorRow
                      key={t.id}
                      target={t}
                      st={monitorStates[t.id]}
                      onRemove={() => removeTarget(t.id)}
                    />
                  ))}
                </tbody>
              </table>
            </SortableContext>
          </DndContext>
        </div>
      </div>

      <div className="card">
        <div className="row-wrap" style={{ justifyContent: 'space-between', marginBottom: 10 }}>
          <div className="row" style={{ gap: 6, fontWeight: 700, fontSize: 14 }}>
            <BellRing size={15} />
            多通道 Webhook 告警推送
          </div>
          <label className="row" style={{ fontSize: 12.5, cursor: 'pointer' }}>
            <input
              type="checkbox"
              checked={monitorConfig.webhookEnabled}
              onChange={(e) => setMonitorConfig({ webhookEnabled: e.target.checked })}
            />
            启用掉线与恢复自动推送
          </label>
        </div>
        <div className="row-wrap">
          <select
            className="select"
            style={{ width: 145 }}
            value={monitorConfig.webhookChannel}
            onChange={(e) => setMonitorConfig({ webhookChannel: e.target.value as 'feishu' | 'dingtalk' | 'wecom' | 'generic' })}
          >
            <option value="feishu">飞书机器人</option>
            <option value="dingtalk">钉钉机器人</option>
            <option value="wecom">企业微信机器人</option>
            <option value="generic">通用 JSON Webhook</option>
          </select>
          <input
            className="input mono flex-1"
            value={monitorConfig.webhookUrl}
            onChange={(e) => setMonitorConfig({ webhookUrl: e.target.value })}
            placeholder="https://open.feishu.cn/open-apis/bot/v2/hook/..."
          />
          <button
            type="button"
            className="btn"
            disabled={!native || testingWebhook || !monitorConfig.webhookUrl.trim()}
            onClick={() => void testWebhook()}
          >
            {testingWebhook ? <RefreshCw size={14} className="spin" /> : <Send size={14} />}
            发送测试告警
          </button>
        </div>
      </div>

      {monitorAlerts.length > 0 && (
        <div className="card card-tight">
          <div className="row-wrap" style={{ justifyContent: 'space-between', padding: '10px 14px', borderBottom: '1px solid var(--border)' }}>
            <strong style={{ fontSize: 13.5 }}>告警事件日志（{monitorAlerts.length}）</strong>
            <div className="row">
              <CopyButton text={alertsCsv} label="复制 CSV" toastMsg="已复制告警日志 CSV" />
              <button type="button" className="btn btn-sm btn-sq" onClick={clearMonitorAlerts}>
                <Trash2 size={13} /> 清空
              </button>
            </div>
          </div>
          <div className="table-wrap">
            <table className="np-table">
              <thead>
                <tr>
                  <th>时间</th>
                  <th>级别</th>
                  <th>目标</th>
                  <th>详情</th>
                  <th>推送状态</th>
                </tr>
              </thead>
              <tbody>
                {monitorAlerts.map((a) => (
                  <tr key={a.id}>
                    <td className="mono" style={{ color: 'var(--muted)' }}>{a.time}</td>
                    <td><Pill tone={a.level === 'down' ? 'err' : 'ok'} sq>{a.level === 'down' ? '掉线' : '恢复'}</Pill></td>
                    <td style={{ fontWeight: 600 }}>{a.targetName}</td>
                    <td style={{ fontSize: 12 }}>{a.message}</td>
                    <td className="mono" style={{ fontSize: 11.5, color: 'var(--muted)' }}>{a.webhookStatus ?? '仅本地记录'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </div>
      )}
    </div>
  );
};
