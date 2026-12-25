import React, { useRef, useState } from 'react';
import {
  FloatingArrow,
  FloatingPortal,
  arrow,
  autoUpdate,
  flip,
  offset,
  shift,
  useDismiss,
  useFloating,
  useFocus,
  useHover,
  useInteractions,
  useMergeRefs,
  useRole,
  type Placement,
} from '@floating-ui/react';

export const Tooltip: React.FC<{
  content: React.ReactNode;
  placement?: Placement;
  delay?: number;
  disabled?: boolean;
  children: React.ReactElement;
}> = ({ content, placement = 'top', delay = 150, disabled = false, children }) => {
  const [open, setOpen] = useState(false);
  const arrowRef = useRef<SVGSVGElement | null>(null);

  const { refs, floatingStyles, context } = useFloating({
    open: !disabled && open,
    onOpenChange: setOpen,
    placement,
    strategy: 'fixed',
    whileElementsMounted: autoUpdate,
    middleware: [
      offset(8),
      flip({ fallbackAxisSideDirection: 'start' }),
      shift({ padding: 8 }),
      arrow({ element: arrowRef }),
    ],
  });

  const hover = useHover(context, { move: false, delay: { open: delay, close: 40 } });
  const focus = useFocus(context);
  const dismiss = useDismiss(context);
  const role = useRole(context, { role: 'tooltip' });
  const { getReferenceProps, getFloatingProps } = useInteractions([hover, focus, dismiss, role]);

  const childRef = (children as unknown as { ref?: React.Ref<HTMLElement> }).ref ?? null;
  const mergedRef = useMergeRefs([refs.setReference, childRef]);

  if (disabled || !content) return children;

  return (
    <>
      {React.cloneElement(children, {
        ref: mergedRef,
        ...getReferenceProps(children.props as Record<string, unknown>),
      })}
      {open && (
        <FloatingPortal>
          <div ref={refs.setFloating} style={floatingStyles} className="np-tooltip" {...getFloatingProps()}>
            {content}
            <FloatingArrow ref={arrowRef} context={context} width={10} height={5} fill="var(--ink)" />
          </div>
        </FloatingPortal>
      )}
    </>
  );
};
