import React, { useMemo, useState } from 'react';
import { NumberFlowGroup } from '@number-flow/react';
import { calcOpticalBudget, dbmToMw, mwToDbm, OPTICAL_MODULES } from '../../utils/neteng';
import { Banner, PageHeader, Pill, StatBox } from '../../components/ui';
import { AnimatedNumber } from '../../components/AnimatedNumber';

export const OpticalPage: React.FC = () => {
  const [dbm, setDbm] = useState('-3.0');
  const [mw, setMw] = useState('0.5012');

  const [tx, setTx] = useState('-5.0');
  const [rxSens, setRxSens] = useState('-14.4');
  const [rxMax, setRxMax] = useState('0.5');
  const [dist, setDist] = useState('5');
  const [conn, setConn] = useState('2');
  const [splice, setSplice] = useState('2');
  const [atten, setAtten] = useState(0.35);

  const onDbm = (v: string) => {
    setDbm(v);
    const n = Number(v.trim());
    if (v.trim() !== '' && Number.isFinite(n)) setMw(dbmToMw(n).toPrecision(4));
  };

  const onMw = (v: string) => {
    setMw(v);
    const n = Number(v.trim());
    if (v.trim() !== '' && Number.isFinite(n) && n > 0) setDbm(mwToDbm(n).toFixed(2));
  };

  const budget = useMemo(
    () =>
      calcOpticalBudget({
        txDbm: Number(tx) || 0,
        rxSensitivityDbm: Number(rxSens) || -14.4,
        rxOverloadDbm: Number(rxMax) || 0.5,
        distanceKm: Number(dist) || 0,
        attenuationDbPerKm: atten,
        connectorPairs: Number(conn) || 0,
        splices: Number(splice) || 0,
      }),
    [tx, rxSens, rxMax, dist, atten, conn, splice],
  );

  const bannerTone = budget.status === 'ok' ? 'ok' : budget.status === 'warn' ? 'warn' : 'err';

  return (
    <div className="stack">
      <PageHeader
        title="光功率换算与光衰预算"
        subtitle="dBm ↔ mW 实时互转、光纤链路光衰余量评估与常见光模块 DDM 参考值"
        back
        badge={<Pill tone="ok">纯离线</Pill>}
      />

      <div className="card">
        <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 10 }}>光功率单位互转</strong>
        <div className="grid-2">
          <div>
            <label className="label">dBm</label>
            <input className="input mono" style={{ fontSize: 15, fontWeight: 600 }} value={dbm} onChange={(e) => onDbm(e.target.value)} />
          </div>
          <div>
            <label className="label">mW（毫瓦）</label>
            <input className="input mono" style={{ fontSize: 15, fontWeight: 600 }} value={mw} onChange={(e) => onMw(e.target.value)} />
          </div>
        </div>
        <div className="row-wrap" style={{ marginTop: 10, gap: 6 }}>
          {[0, -3, -6, -10, -15, -20].map((v) => (
            <button key={v} type="button" className="chip mono" onClick={() => onDbm(String(v))}>
              {v} dBm = {dbmToMw(v).toPrecision(2)} mW
            </button>
          ))}
        </div>
      </div>

      <div className="card">
        <strong style={{ fontSize: 13.5, display: 'block', marginBottom: 10 }}>光纤链路光衰预算</strong>
        <div className="grid-3">
          <div>
            <label className="label">发光 Tx (dBm)</label>
            <input className="input mono" value={tx} onChange={(e) => setTx(e.target.value)} />
          </div>
          <div>
            <label className="label">灵敏度 (dBm)</label>
            <input className="input mono" value={rxSens} onChange={(e) => setRxSens(e.target.value)} />
          </div>
          <div>
            <label className="label">过载点 (dBm)</label>
            <input className="input mono" value={rxMax} onChange={(e) => setRxMax(e.target.value)} />
          </div>
          <div>
            <label className="label">距离 (km)</label>
            <input className="input mono" value={dist} onChange={(e) => setDist(e.target.value)} />
          </div>
          <div>
            <label className="label">法兰对数 (0.3 dB/对)</label>
            <input className="input mono" value={conn} onChange={(e) => setConn(e.target.value)} />
          </div>
          <div>
            <label className="label">熔接点 (0.1 dB/个)</label>
            <input className="input mono" value={splice} onChange={(e) => setSplice(e.target.value)} />
          </div>
        </div>
        <div style={{ marginTop: 10 }}>
          <label className="label">光纤类型与典型衰耗</label>
          <select className="select" style={{ maxWidth: 360 }} value={atten} onChange={(e) => setAtten(Number(e.target.value))}>
            <option value={0.35}>单模 SMF 1310 nm (0.35 dB/km)</option>
            <option value={0.22}>单模 SMF 1550 nm (0.22 dB/km)</option>
            <option value={3.0}>多模 MMF 850 nm (3.0 dB/km)</option>
            <option value={1.0}>多模 MMF 1300 nm (1.0 dB/km)</option>
          </select>
        </div>

        <NumberFlowGroup>
          <div className="stat-grid" style={{ marginTop: 12 }}>
            <StatBox
              label="预计收光"
              value={
                <AnimatedNumber
                  value={budget.expectedRxDbm}
                  suffix=" dBm"
                  format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }}
                />
              }
              tone={bannerTone}
            />
            <StatBox
              label="总衰耗"
              value={
                <AnimatedNumber
                  value={budget.totalLossDb}
                  suffix=" dB"
                  format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }}
                />
              }
            />
            <StatBox
              label="光纤衰耗"
              value={
                <AnimatedNumber
                  value={budget.fiberLossDb}
                  suffix=" dB"
                  format={{ minimumFractionDigits: 2, maximumFractionDigits: 2 }}
                />
              }
            />
            <StatBox
              label="富余量 (扣 3 dB)"
              value={
                <AnimatedNumber
                  value={budget.marginDb}
                  suffix=" dB"
                  format={{ minimumFractionDigits: 2, maximumFractionDigits: 2, signDisplay: 'exceptZero' }}
                />
              }
              tone={bannerTone}
            />
          </div>
        </NumberFlowGroup>

        <div style={{ marginTop: 10 }}>
          <Banner tone={bannerTone}>
            <strong>{budget.verdict}</strong>（连接器 {budget.connectorLossDb.toFixed(2)} dB + 熔接 {budget.spliceLossDb.toFixed(2)} dB）
          </Banner>
        </div>
      </div>

      <div className="card card-tight">
        <div style={{ padding: '12px 14px', fontWeight: 700, fontSize: 13.5, borderBottom: '1px solid var(--border)' }}>
          常见光模块收发光参考（{OPTICAL_MODULES.length} 款）
        </div>
        <div className="table-wrap">
          <table className="np-table">
            <thead>
              <tr>
                <th>型号</th>
                <th>光纤</th>
                <th>波长</th>
                <th>距离</th>
                <th>发光 Tx (dBm)</th>
                <th>灵敏度</th>
                <th>过载</th>
              </tr>
            </thead>
            <tbody>
              {OPTICAL_MODULES.map((m) => (
                <tr key={m.name}>
                  <td className="mono" style={{ fontWeight: 600 }}>{m.name}</td>
                  <td>{m.fiber}</td>
                  <td className="mono">{m.wave}</td>
                  <td className="mono">{m.reach}</td>
                  <td className="mono">{m.tx}</td>
                  <td className="mono" style={{ color: 'var(--ok)' }}>{m.rxSens}</td>
                  <td className="mono" style={{ color: 'var(--warn)' }}>{m.rxMax}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      </div>
    </div>
  );
};
