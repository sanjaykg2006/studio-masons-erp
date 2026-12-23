"use client";

import { createContext, useContext, type ReactNode } from "react";

/** How many items are waiting per module id, for the sidebar's badges. */
const NavCountsContext = createContext<Record<string, number>>({});

export function NavCountsProvider({
  counts,
  children,
}: {
  counts: Record<string, number>;
  children: ReactNode;
}) {
  return <NavCountsContext.Provider value={counts}>{children}</NavCountsContext.Provider>;
}

export const useNavCounts = () => useContext(NavCountsContext);
