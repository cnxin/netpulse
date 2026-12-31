import React, { useEffect, useRef, useState } from 'react';
import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  PointerSensor,
  closestCenter,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
} from '@dnd-kit/core';
import {
  SortableContext,
  arrayMove,
  sortableKeyboardCoordinates,
  useSortable,
  verticalListSortingStrategy,
} from '@dnd-kit/sortable';
import { CSS } from '@dnd-kit/utilities';
import { restrictToVerticalAxis } from '@dnd-kit/modifiers';
import { Copy, FilePenLine, GripVertical, Trash2 } from 'lucide-react';
import { toast as sonnerToast } from 'sonner';
import {
  defaultRecipeParams,
  RECIPE_OPS,
  RECIPE_PRESETS,
  recipeOpLabel,
  runRecipe,
  type RecipeRunResult,
  type RecipeStep,
  type SavedRecipe,
} from '../../utils/codecRecipe';
import { copyText } from '../../utils/format';
import { writeEditorHandoff } from '../../utils/terminalHelpers';
import { Banner, Pill } from '../../components/ui';
import { Tooltip } from '../../components/Tooltip';
import { useApp } from '../../context/AppContext';

const STORAGE_KEY = 'np_web_codec_recipes_v1';

function loadSaved(): SavedRecipe[] {
  try {
    const raw = localStorage.getItem(STORAGE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed : [];
  } catch {
    return [];
  }
}

interface SortableStepCardProps {
  step: RecipeStep;
  index: number;
  total: number;
  trace?: RecipeRunResult['traces'][number];
  onUpdate: (patch: Partial<RecipeStep>) => void;
  onSetParam: (k: string, v: string) => void;
  onMove: (delta: number) => void;
  onRemove: () => void;
}

const SortableStepCard: React.FC<SortableStepCardProps> = ({
  step: s,
  index: i,
  total,
  trace: tr,
  onUpdate,
  onSetParam,
  onMove,
  onRemove,
}) => {
  const { attributes, listeners, setNodeRef, transform, transition, isDragging } = useSortable({ id: s.id });
  const hasErr = Boolean(tr?.error);

  return (
    <div
      ref={setNodeRef}
      className={`card card-tight stack np-sortable-card${isDragging ? ' dragging' : ''}`}
      style={{
        gap: 6,
        borderColor: hasErr ? 'var(--err)' : undefined,
        background: 'var(--surface-2)',
        transform: CSS.Transform.toString(transform),
        transition,
      }}
    >
      <div className="row-wrap" style={{ alignItems: 'center', justifyContent: 'space-between' }}>
        <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
          <Tooltip content="按住拖拽调整执行顺序">
            <button
              type="button"
              className="np-drag-handle"
              aria-label={`拖拽步骤 #${i + 1}`}
              {...attributes}
              {...listeners}
            >
              <GripVertical size={14} />
            </button>
          </Tooltip>
          <input type="checkbox" checked={s.enabled} onChange={(e) => onUpdate({ enabled: e.target.checked })} />
          <Pill mono sq>#{i + 1}</Pill>
          <strong style={{ fontSize: 13, color: s.enabled ? 'var(--ink)' : 'var(--muted)' }}>{recipeOpLabel(s.op)}</strong>
          {tr && <Pill mono sq tone={hasErr ? 'err' : 'ok'}>{hasErr ? '失败' : `${tr.byteLength} B`}</Pill>}
        </div>
        <div className="row-wrap" style={{ gap: 4 }}>
          <button type="button" className="btn btn-sm btn-sq" disabled={i === 0} onClick={() => onMove(-1)} aria-label="上移">↑</button>
          <button type="button" className="btn btn-sm btn-sq" disabled={i === total - 1} onClick={() => onMove(1)} aria-label="下移">↓</button>
          <button type="button" className="btn btn-sm btn-sq" onClick={onRemove}>删除</button>
        </div>
      </div>
      {s.op === 'b64_enc' && (
        <button type="button" className={`chip${s.params.urlSafe === '1' ? ' active' : ''}`} onClick={() => onSetParam('urlSafe', s.params.urlSafe === '1' ? '0' : '1')}>
          Base64URL
        </button>
      )}
      {s.op === 'hex_enc' && (
        <select className="select" style={{ width: 140 }} value={s.params.sep ?? ' '} onChange={(e) => onSetParam('sep', e.target.value)}>
          <option value=" ">空格分隔</option>
          <option value="none">无分隔符</option>
          <option value=":">冒号分隔</option>
        </select>
      )}
      {s.op === 'hash' && (
        <select className="select mono" style={{ width: 140 }} value={s.params.algo ?? 'SHA-256'} onChange={(e) => onSetParam('algo', e.target.value)}>
          <option value="MD5">MD5</option>
          <option value="SHA-1">SHA-1</option>
          <option value="SHA-256">SHA-256</option>
          <option value="SHA-512">SHA-512</option>
        </select>
      )}
      {s.op === 'case_op' && (
        <select className="select" style={{ width: 150 }} value={s.params.mode ?? 'trim'} onChange={(e) => onSetParam('mode', e.target.value)}>
          <option value="trim">去除首尾空白</option>
          <option value="upper">全部大写</option>
          <option value="lower">全部小写</option>
          <option value="reverse">字符反转</option>
        </select>
      )}
      {s.op === 'lines_op' && (
        <select className="select" style={{ width: 160 }} value={s.params.mode ?? 'sort_unique'} onChange={(e) => onSetParam('mode', e.target.value)}>
          <option value="unique">去重（保持顺序）</option>
          <option value="sort">排序</option>
          <option value="sort_unique">去重并排序</option>
          <option value="drop_empty">移除空行</option>
          <option value="count">统计非空行数</option>
        </select>
      )}
      {s.op === 'regex_extract' && (
        <input className="input mono" value={s.params.pattern ?? ''} onChange={(e) => onSetParam('pattern', e.target.value)} placeholder="正则模式" />
      )}
      {s.op === 'regex_replace' && (
        <div className="grid-2">
          <input className="input mono" value={s.params.pattern ?? ''} onChange={(e) => onSetParam('pattern', e.target.value)} placeholder="查找正则" />
          <input className="input mono" value={s.params.replacement ?? ''} onChange={(e) => onSetParam('replacement', e.target.value)} placeholder="替换为" />
        </div>
      )}
    </div>
  );
};

export const CodecRecipePanel: React.FC = () => {
  const { toast, navigate } = useApp();
  const seqRef = useRef(1);
  const [input, setInput] = useState('eyJhcHAiOiJOZXRQdWxzZSIsInZlcnNpb24iOiIxLjMuMCIsIm1vZGUiOiJvZmZsaW5lIn0%3D');
  const [steps, setSteps] = useState<RecipeStep[]>(() => RECIPE_PRESETS[0].steps.map((s) => ({ ...s, params: { ...s.params } })));
  const [saved, setSaved] = useState<SavedRecipe[]>(loadSaved);
  const [nextOp, setNextOp] = useState('b64_dec');
  const [autoRun, setAutoRun] = useState(true);
  const [recipeName, setRecipeName] = useState('');
  const [result, setResult] = useState<RecipeRunResult>({ ok: true, output: '', traces: [] });
  const [activeDragId, setActiveDragId] = useState<string | null>(null);

  const sensors = useSensors(
    useSensor(PointerSensor, { activationConstraint: { distance: 5 } }),
    useSensor(KeyboardSensor, { coordinateGetter: sortableKeyboardCoordinates }),
  );

  const execute = async (curInput: string, curSteps: RecipeStep[]) => {
    const r = await runRecipe(curInput, curSteps);
    setResult(r);
  };

  useEffect(() => {
    if (!autoRun) return;
    let alive = true;
    runRecipe(input, steps).then((r) => {
      if (alive) setResult(r);
    });
    return () => { alive = false; };
  }, [input, steps, autoRun]);

  const addStep = () => {
    const id = `st_${seqRef.current++}_${Date.now()}`;
    setSteps((prev) => [...prev, { id, op: nextOp, enabled: true, params: defaultRecipeParams(nextOp) }]);
  };

  const updateStep = (idx: number, patch: Partial<RecipeStep>) => {
    setSteps((prev) => prev.map((s, i) => (i === idx ? { ...s, ...patch } : s)));
  };

  const setParam = (idx: number, k: string, v: string) => {
    setSteps((prev) => prev.map((s, i) => (i === idx ? { ...s, params: { ...s.params, [k]: v } } : s)));
  };

  const moveStep = (idx: number, delta: number) => {
    setSteps((prev) => {
      const j = idx + delta;
      if (j < 0 || j >= prev.length) return prev;
      return arrayMove(prev, idx, j);
    });
  };

  const removeStep = (idx: number) => {
    const removed = steps[idx];
    if (!removed) return;
    setSteps((prev) => prev.filter((_, i) => i !== idx));
    sonnerToast(`已移除步骤「${recipeOpLabel(removed.op)}」`, {
      duration: 5000,
      action: {
        label: '撤销',
        onClick: () => {
          setSteps((prev) => {
            if (prev.some((x) => x.id === removed.id)) return prev;
            const copy = [...prev];
            copy.splice(Math.min(idx, copy.length), 0, removed);
            return copy;
          });
        },
      },
    });
  };

  const handleDragStart = (ev: DragStartEvent) => {
    setActiveDragId(String(ev.active.id));
  };

  const handleDragEnd = (ev: DragEndEvent) => {
    const { active, over } = ev;
    setActiveDragId(null);
    if (!over || active.id === over.id) return;
    setSteps((prev) => {
      const oldIndex = prev.findIndex((x) => x.id === String(active.id));
      const newIndex = prev.findIndex((x) => x.id === String(over.id));
      if (oldIndex < 0 || newIndex < 0) return prev;
      return arrayMove(prev, oldIndex, newIndex);
    });
  };

  const saveCurrent = () => {
    const name = recipeName.trim();
    if (!name || steps.length === 0) {
      toast('请输入配方名称并确保至少有 1 个步骤');
      return;
    }
    const next = [{ id: `rec_${Date.now()}`, name, steps }, ...saved].slice(0, 40);
    setSaved(next);
    setRecipeName('');
    try { localStorage.setItem(STORAGE_KEY, JSON.stringify(next)); } catch {}
    toast(`已保存配方「${name}」`);
  };

  const deleteSaved = (id: string) => {
    const idx = saved.findIndex((r) => r.id === id);
    const removed = idx >= 0 ? saved[idx] : undefined;
    const next = saved.filter((r) => r.id !== id);
    setSaved(next);
    try { localStorage.setItem(STORAGE_KEY, JSON.stringify(next)); } catch {}
    if (removed) {
      sonnerToast(`已删除配方「${removed.name}」`, {
        duration: 5000,
        action: {
          label: '撤销',
          onClick: () => {
            setSaved((prev) => {
              if (prev.some((x) => x.id === removed.id)) return prev;
              const copy = [...prev];
              copy.splice(Math.min(idx, copy.length), 0, removed);
              try { localStorage.setItem(STORAGE_KEY, JSON.stringify(copy)); } catch {}
              return copy;
            });
          },
        },
      });
    }
  };

  const applyPreset = (p: SavedRecipe) => {
    setSteps(p.steps.map((s) => ({ ...s, id: `${s.id}_${seqRef.current++}`, params: { ...s.params } })));
  };

  const activeDragIndex = activeDragId ? steps.findIndex((x) => x.id === activeDragId) : -1;
  const activeDragStep = activeDragIndex >= 0 ? steps[activeDragIndex] : null;

  const inputLines = input ? input.split('\n').length : 0;
  const outputLines = result.output ? result.output.split('\n').length : 0;

  return (
    <div className="stack" style={{ gap: 10 }}>
      {/* Top Compact Preset & Saved Recipes Bar */}
      <div className="card stack" style={{ gap: 8, padding: '12px 14px' }}>
        <div className="row-wrap" style={{ justifyContent: 'space-between', alignItems: 'center', gap: 8 }}>
          <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
            <strong style={{ fontSize: 13.5 }}>多步骤编解码配方管道</strong>
            <span style={{ fontSize: 12, color: 'var(--muted)' }}>
              18 个纯离线算子 · 拖拽重排 · 实时预览
            </span>
          </div>
          <div className="row-wrap" style={{ gap: 6 }}>
            <button type="button" className={`chip${autoRun ? ' active' : ''}`} onClick={() => setAutoRun((v) => !v)}>
              自动执行
            </button>
            {!autoRun && (
              <button type="button" className="btn btn-cta btn-sm" onClick={() => execute(input, steps)}>
                执行管道
              </button>
            )}
          </div>
        </div>

        <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
          <span style={{ fontSize: 12, color: 'var(--muted)' }}>预设：</span>
          {RECIPE_PRESETS.map((p) => (
            <button key={p.id} type="button" className="chip" onClick={() => applyPreset(p)}>{p.name}</button>
          ))}
        </div>

        {saved.length > 0 && (
          <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
            <span style={{ fontSize: 12, color: 'var(--muted)' }}>已保存：</span>
            {saved.map((r) => (
              <span key={r.id} className="row-wrap" style={{ gap: 2 }}>
                <button type="button" className="chip" onClick={() => applyPreset(r)}>{r.name}</button>
                <button type="button" className="btn btn-sm btn-sq" onClick={() => deleteSaved(r.id)} aria-label="删除">×</button>
              </span>
            ))}
          </div>
        )}
      </div>

      {/* CyberChef-Style 2-Column Desktop Workbench: Left Steps | Right Full-Height Input + Output */}
      <div className="recipe-workbench">
        <div className="card recipe-col-steps" style={{ gap: 10 }}>
          <div className="row-wrap" style={{ alignItems: 'center', justifyContent: 'space-between', gap: 6 }}>
            <strong style={{ fontSize: 13.5 }}>流水线步骤 ({steps.length})</strong>
            {steps.length > 0 && (
              <button type="button" className="btn btn-sm btn-sq" onClick={() => setSteps([])}>
                清空步骤
              </button>
            )}
          </div>

          <div className="row-wrap" style={{ alignItems: 'center', gap: 6 }}>
            <select className="select select-sm" style={{ flex: '1 1 170px' }} value={nextOp} onChange={(e) => setNextOp(e.target.value)}>
              {RECIPE_OPS.map((m) => <option key={m.id} value={m.id}>[{m.category}] {m.label}</option>)}
            </select>
            <button type="button" className="btn btn-cta btn-sm" onClick={addStep}>+ 添加步骤</button>
          </div>

          <div className="recipe-steps-scroll">
            {steps.length === 0 ? (
              <div style={{ fontSize: 12, color: 'var(--muted)', padding: '14px 4px' }}>
                暂无步骤，输出将直接等于输入。从上方选择算子并点击「+ 添加步骤」即可串联。
              </div>
            ) : (
              <DndContext
                sensors={sensors}
                collisionDetection={closestCenter}
                modifiers={[restrictToVerticalAxis]}
                onDragStart={handleDragStart}
                onDragEnd={handleDragEnd}
                onDragCancel={() => setActiveDragId(null)}
              >
                <SortableContext items={steps.map((s) => s.id)} strategy={verticalListSortingStrategy}>
                  <div className="stack" style={{ gap: 8 }}>
                    {steps.map((s, i) => (
                      <SortableStepCard
                        key={s.id}
                        step={s}
                        index={i}
                        total={steps.length}
                        trace={result.traces[i]}
                        onUpdate={(patch) => updateStep(i, patch)}
                        onSetParam={(k, v) => setParam(i, k, v)}
                        onMove={(delta) => moveStep(i, delta)}
                        onRemove={() => removeStep(i)}
                      />
                    ))}
                  </div>
                </SortableContext>
                <DragOverlay>
                  {activeDragStep ? (
                    <div className="np-sortable-overlay row" style={{ gap: 8 }}>
                      <GripVertical size={14} style={{ color: 'var(--accent)' }} />
                      <Pill mono sq>#{activeDragIndex + 1}</Pill>
                      <strong style={{ fontSize: 13 }}>{recipeOpLabel(activeDragStep.op)}</strong>
                    </div>
                  ) : null}
                </DragOverlay>
              </DndContext>
            )}
          </div>

          <div className="row-wrap" style={{ alignItems: 'center', gap: 6, paddingTop: 8, borderTop: '1px solid var(--border)' }}>
            <input
              className="input input-sm"
              style={{ flex: '1 1 130px' }}
              value={recipeName}
              onChange={(e) => setRecipeName(e.target.value)}
              placeholder="输入配方名保存当前步骤..."
            />
            <button type="button" className="btn btn-sm btn-sq" onClick={saveCurrent}>保存配方</button>
          </div>
        </div>

        <div className="recipe-col-io">
          <div className="io-pane">
            <div className="io-pane-head">
              <div className="io-pane-title">
                <span className="io-pane-dot" />
                <span>输入文本</span>
                <span className="io-pane-meta">{inputLines} 行 · {input.length} 字</span>
              </div>
              <div className="io-pane-actions">
                <button
                  type="button"
                  className="io-pane-btn"
                  onClick={async () => {
                    if (input && (await copyText(input))) toast('已复制输入文本');
                  }}
                >
                  <Copy size={11} /> 复制
                </button>
                <button type="button" className="io-pane-btn" onClick={() => setInput('')}>
                  <Trash2 size={11} /> 清空
                </button>
              </div>
            </div>
            <textarea
              className="io-textarea mono"
              value={input}
              onChange={(e) => setInput(e.target.value)}
              placeholder="粘贴待处理的原始数据（支持多行日志、Base64、URL、JSON 等）..."
            />
          </div>

          <div className="io-pane" style={{ borderColor: result.ok ? undefined : 'var(--err)' }}>
            <div className="io-pane-head">
              <div className="io-pane-title">
                <span className={`io-pane-dot ${result.ok ? 'ok' : 'warn'}`} />
                <span>实时输出结果</span>
                <span className="io-pane-meta">{outputLines} 行 · {result.output.length} 字</span>
              </div>
              <div className="io-pane-actions">
                <button type="button" className="io-pane-btn" title="将输出结果回填到输入框" onClick={() => setInput(result.output)}>
                  回填
                </button>
                <button
                  type="button"
                  className="io-pane-btn"
                  title="复制管道输出"
                  onClick={async () => {
                    if (result.output && (await copyText(result.output))) toast('已复制管道输出');
                  }}
                >
                  <Copy size={11} /> 复制
                </button>
                <button
                  type="button"
                  className="io-pane-btn accent"
                  title="送入文本编辑器打开"
                  onClick={() => {
                    if (!result.output) return;
                    writeEditorHandoff(result.output, 'recipe-output.txt');
                    navigate('/tools/text-editor', { newTab: true });
                  }}
                >
                  <FilePenLine size={11} /> 编辑器
                </button>
              </div>
            </div>
            {result.error && (
              <div style={{ padding: '8px 10px 0' }}>
                <Banner tone="err">{result.error}</Banner>
              </div>
            )}
            <pre className="io-pre mono">{result.output || '（空）'}</pre>
          </div>
        </div>
      </div>
    </div>
  );
};
