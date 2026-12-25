import React, { useEffect, useRef, useState } from 'react';
import { useDropzone, type Accept, type FileRejection } from 'react-dropzone';
import { FileUp, ShieldAlert } from 'lucide-react';
import { toast } from 'sonner';
import { isTauriNative } from '../services/nativeBridge';

export interface FileDropZoneApi {
  open: () => void;
  isDragActive: boolean;
}

export const FileDropZone: React.FC<{
  onFiles: (files: File[]) => void;
  onNativePaths?: (paths: string[]) => void;
  accept?: Accept;
  maxSize?: number;
  multiple?: boolean;
  hint?: string;
  className?: string;
  style?: React.CSSProperties;
  children: React.ReactNode | ((api: FileDropZoneApi) => React.ReactNode);
}> = ({
  onFiles,
  onNativePaths,
  accept,
  maxSize = 10 * 1024 * 1024,
  multiple = false,
  hint = '松手载入文件（自动识别 UTF-8 / GBK 编码）',
  className = '',
  style,
  children,
}) => {
  const rootElRef = useRef<HTMLDivElement | null>(null);
  const [nativeHover, setNativeHover] = useState(false);

  // Tauri v2 native drag-and-drop bridge (delivers real filesystem paths without copying large files into JS)
  useEffect(() => {
    if (!isTauriNative() || !onNativePaths) return;
    let unlisten: (() => void) | null = null;
    let alive = true;
    import('@tauri-apps/api/webview')
      .then(({ getCurrentWebview }) =>
        getCurrentWebview().onDragDropEvent((ev) => {
          if (!alive) return;
          const payload = ev.payload;
          const rect = rootElRef.current?.getBoundingClientRect();
          const inside = (pos?: { x: number; y: number }) => {
            if (!rect || !pos) return true;
            const dpr = window.devicePixelRatio || 1;
            const x = pos.x / dpr;
            const y = pos.y / dpr;
            return x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom;
          };
          if (payload.type === 'over' || payload.type === 'enter') {
            setNativeHover(inside(payload.position));
          } else if (payload.type === 'leave') {
            setNativeHover(false);
          } else if (payload.type === 'drop') {
            const hit = inside(payload.position);
            setNativeHover(false);
            if (hit && payload.paths.length > 0) {
              onNativePaths(multiple ? payload.paths : [payload.paths[0]]);
            }
          }
        }),
      )
      .then((fn) => {
        if (alive) unlisten = fn;
        else fn();
      })
      .catch(() => {
        // Fallback smoothly to web dropzone when webview drag listener is unavailable
      });

    return () => {
      alive = false;
      unlisten?.();
    };
  }, [onNativePaths, multiple]);

  const onDropAccepted = (files: File[]) => {
    if (files.length > 0) onFiles(files);
  };

  const onDropRejected = (rejections: FileRejection[]) => {
    const first = rejections[0];
    if (!first) return;
    const code = first.errors[0]?.code;
    if (code === 'file-too-large') {
      toast.error(`文件「${first.file.name}」超过 ${(maxSize / 1024 / 1024).toFixed(0)} MB 上限`);
    } else if (code === 'file-invalid-type') {
      toast.error(`不支持的文件类型：${first.file.name}`);
    } else {
      toast.error(`无法载入文件：${first.errors[0]?.message ?? first.file.name}`);
    }
  };

  const { getRootProps, getInputProps, isDragActive, isDragReject, open } = useDropzone({
    onDropAccepted,
    onDropRejected,
    accept,
    maxSize,
    multiple,
    noClick: true,
    noKeyboard: true,
  });

  const active = isDragActive || nativeHover;
  const rootProps = getRootProps();

  return (
    <div
      {...rootProps}
      ref={(node) => {
        rootElRef.current = node;
        if (typeof rootProps.ref === 'function') rootProps.ref(node);
      }}
      className={`np-dropzone${active ? ' active' : ''}${isDragReject ? ' reject' : ''}${className ? ` ${className}` : ''}`}
      style={style}
    >
      <input {...getInputProps()} />
      {typeof children === 'function' ? children({ open, isDragActive: active }) : children}
      {active && (
        <div className="np-dropzone-overlay">
          {isDragReject ? <ShieldAlert size={22} /> : <FileUp size={22} />}
          <span>{isDragReject ? '文件类型或大小不符合要求' : hint}</span>
        </div>
      )}
    </div>
  );
};
