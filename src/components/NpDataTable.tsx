import React, { useState } from 'react';
import {
  flexRender,
  getCoreRowModel,
  getFilteredRowModel,
  getPaginationRowModel,
  getSortedRowModel,
  useReactTable,
  type ColumnDef,
  type PaginationState,
  type SortingState,
  type VisibilityState,
} from '@tanstack/react-table';
import { ArrowDown, ArrowUp, ArrowUpDown, ChevronLeft, ChevronRight } from 'lucide-react';

const SortIcon: React.FC<{ dir: false | 'asc' | 'desc' }> = ({ dir }) =>
  dir === 'asc' ? (
    <ArrowUp size={12} />
  ) : dir === 'desc' ? (
    <ArrowDown size={12} />
  ) : (
    <ArrowUpDown size={11} style={{ opacity: 0.42 }} />
  );

export function NpDataTable<T>({
  data,
  columns,
  globalFilter,
  onGlobalFilterChange,
  initialSorting = [],
  pageSize = 25,
  pageSizeOptions = [15, 25, 50, 100],
  stickyFirstCol = false,
  columnVisibility,
  onColumnVisibilityChange,
  emptyText = '暂无匹配数据',
  maxHeight,
  tableClassName = 'np-table',
  getRowClassName,
  getRowStyle,
  onRowClick,
  scrollRef,
  hidePaginationWhenSinglePage = false,
  autoResetPageIndex = true,
}: {
  data: T[];
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  columns: ColumnDef<T, any>[];
  globalFilter?: string;
  onGlobalFilterChange?: (v: string) => void;
  initialSorting?: SortingState;
  pageSize?: number;
  pageSizeOptions?: number[];
  stickyFirstCol?: boolean;
  columnVisibility?: VisibilityState;
  onColumnVisibilityChange?: React.Dispatch<React.SetStateAction<VisibilityState>>;
  emptyText?: string;
  maxHeight?: number | string;
  tableClassName?: string;
  getRowClassName?: (row: T) => string | undefined;
  getRowStyle?: (row: T) => React.CSSProperties | undefined;
  onRowClick?: (row: T) => void;
  scrollRef?: React.RefObject<HTMLDivElement>;
  hidePaginationWhenSinglePage?: boolean;
  autoResetPageIndex?: boolean;
}) {
  const [sorting, setSorting] = useState<SortingState>(initialSorting);
  const [pagination, setPagination] = useState<PaginationState>({ pageIndex: 0, pageSize });
  const [innerVis, setInnerVis] = useState<VisibilityState>({});

  const table = useReactTable({
    data,
    columns,
    state: {
      sorting,
      pagination,
      globalFilter: globalFilter ?? '',
      columnVisibility: columnVisibility ?? innerVis,
    },
    onSortingChange: setSorting,
    onPaginationChange: setPagination,
    onGlobalFilterChange,
    onColumnVisibilityChange: onColumnVisibilityChange ?? setInnerVis,
    getCoreRowModel: getCoreRowModel(),
    getFilteredRowModel: getFilteredRowModel(),
    getSortedRowModel: getSortedRowModel(),
    getPaginationRowModel: getPaginationRowModel(),
    autoResetPageIndex,
  });

  const filteredCount = table.getFilteredRowModel().rows.length;
  const pageCount = Math.max(1, table.getPageCount());
  const rows = table.getRowModel().rows;
  const showPager = !(hidePaginationWhenSinglePage && pageCount <= 1 && filteredCount <= pageSize);

  return (
    <div>
      <div
        ref={scrollRef}
        className="table-wrap"
        style={maxHeight ? { maxHeight, overflowY: 'auto' } : undefined}
      >
        <table className={tableClassName}>
          <thead>
            {table.getHeaderGroups().map((hg) => (
              <tr key={hg.id}>
                {hg.headers.map((header, idx) => {
                  const sortable = header.column.getCanSort();
                  const sticky = stickyFirstCol && idx === 0;
                  return (
                    <th key={header.id} className={sticky ? 'np-sticky-col' : undefined}>
                      {header.isPlaceholder ? null : sortable ? (
                        <button
                          type="button"
                          className="np-th-sort"
                          onClick={header.column.getToggleSortingHandler()}
                        >
                          {flexRender(header.column.columnDef.header, header.getContext())}
                          <SortIcon dir={header.column.getIsSorted()} />
                        </button>
                      ) : (
                        flexRender(header.column.columnDef.header, header.getContext())
                      )}
                    </th>
                  );
                })}
              </tr>
            ))}
          </thead>
          <tbody>
            {rows.length === 0 ? (
              <tr>
                <td colSpan={Math.max(1, table.getVisibleLeafColumns().length)} style={{ textAlign: 'center', padding: 26, color: 'var(--muted)' }}>
                  {emptyText}
                </td>
              </tr>
            ) : (
              rows.map((row) => (
                <tr
                  key={row.id}
                  className={getRowClassName?.(row.original)}
                  style={{
                    ...(onRowClick ? { cursor: 'pointer' } : undefined),
                    ...getRowStyle?.(row.original),
                  }}
                  onClick={onRowClick ? () => onRowClick(row.original) : undefined}
                >
                  {row.getVisibleCells().map((cell, idx) => (
                    <td key={cell.id} className={stickyFirstCol && idx === 0 ? 'np-sticky-col' : undefined}>
                      {flexRender(cell.column.columnDef.cell, cell.getContext())}
                    </td>
                  ))}
                </tr>
              ))
            )}
          </tbody>
        </table>
      </div>

      {showPager && (
        <div className="np-pager">
          <span>
            共 <strong className="mono" style={{ color: 'var(--ink)' }}>{filteredCount}</strong> 条 · 第{' '}
            <strong className="mono" style={{ color: 'var(--ink)' }}>{pagination.pageIndex + 1}</strong> / {pageCount} 页
          </span>
          <div className="row" style={{ gap: 6 }}>
            <select
              className="select select-sm"
              style={{ height: 28, fontSize: 11.5 }}
              value={pagination.pageSize}
              onChange={(e) => table.setPageSize(Number(e.target.value))}
              aria-label="每页显示条数"
            >
              {pageSizeOptions.map((n) => (
                <option key={n} value={n}>
                  {n} 条/页
                </option>
              ))}
            </select>
            <button
              type="button"
              className="btn btn-sm btn-sq"
              style={{ height: 28, padding: '0 8px' }}
              disabled={!table.getCanPreviousPage()}
              onClick={() => table.previousPage()}
              aria-label="上一页"
            >
              <ChevronLeft size={13} />
            </button>
            <button
              type="button"
              className="btn btn-sm btn-sq"
              style={{ height: 28, padding: '0 8px' }}
              disabled={!table.getCanNextPage()}
              onClick={() => table.nextPage()}
              aria-label="下一页"
            >
              <ChevronRight size={13} />
            </button>
          </div>
        </div>
      )}
    </div>
  );
}
