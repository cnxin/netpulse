import React, { useMemo, useState } from 'react';
import type { ColumnDef } from '@tanstack/react-table';
import { COMMON_PORTS, HTTP_STATUSES, RESERVED_CIDRS } from '../../data/reference';
import { PageHeader, Pill } from '../../components/ui';
import { NpDataTable } from '../../components/NpDataTable';

type PortRow = (typeof COMMON_PORTS)[number];
type HttpRow = (typeof HTTP_STATUSES)[number];
type CidrRow = (typeof RESERVED_CIDRS)[number];

export const ReferencePage: React.FC = () => {
  const [tab, setTab] = useState<'ports' | 'http' | 'cidr'>('ports');
  const [q, setQ] = useState('');
  const low = q.trim().toLowerCase();

  const ports = useMemo(
    () => COMMON_PORTS.filter((p) => !low || `${p.port} ${p.proto} ${p.service} ${p.desc}`.toLowerCase().includes(low)),
    [low],
  );
  const statuses = useMemo(
    () => HTTP_STATUSES.filter((s) => !low || `${s.code} ${s.name} ${s.desc}`.toLowerCase().includes(low)),
    [low],
  );
  const cidrs = useMemo(
    () => RESERVED_CIDRS.filter((c) => !low || `${c.cidr} ${c.rfc} ${c.desc}`.toLowerCase().includes(low)),
    [low],
  );

  const portColumns = useMemo<ColumnDef<PortRow>[]>(
    () => [
      {
        accessorKey: 'port',
        header: '端口',
        cell: ({ getValue }) => <span className="mono" style={{ fontWeight: 700 }}>{getValue<number>()}</span>,
      },
      {
        accessorKey: 'proto',
        header: '协议',
        cell: ({ getValue }) => <Pill sq mono>{getValue<string>()}</Pill>,
      },
      {
        accessorKey: 'service',
        header: '服务',
        cell: ({ getValue }) => <span style={{ fontWeight: 600 }}>{getValue<string>()}</span>,
      },
      {
        accessorKey: 'desc',
        header: '说明',
        enableSorting: false,
        cell: ({ getValue }) => <span style={{ color: 'var(--ink-2)' }}>{getValue<string>()}</span>,
      },
    ],
    [],
  );

  const httpColumns = useMemo<ColumnDef<HttpRow>[]>(
    () => [
      {
        accessorKey: 'code',
        header: '状态码',
        cell: ({ row }) => {
          const s = row.original;
          return (
            <Pill
              tone={s.group === '2xx' ? 'ok' : s.group === '3xx' ? 'accent' : s.group === '4xx' ? 'warn' : s.group === '5xx' ? 'err' : 'neutral'}
              sq
              mono
            >
              {s.code}
            </Pill>
          );
        },
      },
      {
        accessorKey: 'name',
        header: '名称',
        cell: ({ getValue }) => <span className="mono" style={{ fontWeight: 600 }}>{getValue<string>()}</span>,
      },
      {
        accessorKey: 'desc',
        header: '说明',
        enableSorting: false,
        cell: ({ getValue }) => <span style={{ color: 'var(--ink-2)' }}>{getValue<string>()}</span>,
      },
    ],
    [],
  );

  const cidrColumns = useMemo<ColumnDef<CidrRow>[]>(
    () => [
      {
        accessorKey: 'cidr',
        header: '网段 (CIDR)',
        cell: ({ getValue }) => <span className="mono" style={{ fontWeight: 700 }}>{getValue<string>()}</span>,
      },
      {
        accessorKey: 'rfc',
        header: '标准',
        cell: ({ getValue }) => <Pill sq mono>{getValue<string>()}</Pill>,
      },
      {
        accessorKey: 'desc',
        header: '用途说明',
        enableSorting: false,
        cell: ({ getValue }) => <span style={{ color: 'var(--ink-2)' }}>{getValue<string>()}</span>,
      },
    ],
    [],
  );

  return (
    <div className="stack">
      <PageHeader title="端口与协议速查" subtitle="离线秒搜常用 TCP/UDP 端口、HTTP 状态码与 RFC 保留网段，支持表头点击排序与分页" back badge={<Pill tone="ok">纯离线</Pill>} />

      <div className="row-wrap" style={{ justifyContent: 'space-between' }}>
        <div className="seg">
          <button type="button" className={`seg-btn${tab === 'ports' ? ' active' : ''}`} onClick={() => setTab('ports')}>常用端口 ({COMMON_PORTS.length})</button>
          <button type="button" className={`seg-btn${tab === 'http' ? ' active' : ''}`} onClick={() => setTab('http')}>HTTP 状态码 ({HTTP_STATUSES.length})</button>
          <button type="button" className={`seg-btn${tab === 'cidr' ? ' active' : ''}`} onClick={() => setTab('cidr')}>保留网段 ({RESERVED_CIDRS.length})</button>
        </div>
        <input className="input input-sm" style={{ width: 240 }} value={q} onChange={(e) => setQ(e.target.value)} placeholder="搜索端口号、协议、状态码..." />
      </div>

      <div className="card card-tight">
        {tab === 'ports' && (
          <NpDataTable
            key="ports"
            data={ports}
            columns={portColumns}
            pageSize={25}
            pageSizeOptions={[15, 25, 50, 100]}
            hidePaginationWhenSinglePage
            emptyText="未找到匹配的端口记录。"
          />
        )}
        {tab === 'http' && (
          <NpDataTable
            key="http"
            data={statuses}
            columns={httpColumns}
            pageSize={25}
            pageSizeOptions={[15, 25, 50, 100]}
            hidePaginationWhenSinglePage
            emptyText="未找到匹配的 HTTP 状态码。"
          />
        )}
        {tab === 'cidr' && (
          <NpDataTable
            key="cidr"
            data={cidrs}
            columns={cidrColumns}
            pageSize={25}
            pageSizeOptions={[15, 25, 50]}
            hidePaginationWhenSinglePage
            emptyText="未找到匹配的保留网段。"
          />
        )}
      </div>
    </div>
  );
};
