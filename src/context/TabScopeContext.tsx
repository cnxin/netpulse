import React, { createContext, useContext } from 'react';
import type { RouteState, TabActivity } from './AppContext';

export interface TabScopeValue {
  tabId: string;
  isActive: boolean;
  tabRoute: RouteState;
  setActivity: (activity: TabActivity | null) => void;
}

const TabScopeContext = createContext<TabScopeValue | null>(null);

export const TabScopeProvider: React.FC<{
  value: TabScopeValue;
  children: React.ReactNode;
}> = ({ value, children }) => (
  <TabScopeContext.Provider value={value}>{children}</TabScopeContext.Provider>
);

export function useTabScope(): TabScopeValue | null {
  return useContext(TabScopeContext);
}
