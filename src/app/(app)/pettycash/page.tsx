import { can } from "@/core/rbac/can";
import {
  canFilePettyCash,
  canSeeAllPettyCash,
  listPettyCashCategories,
  listPettyCashEntries,
  listVisibleProjects,
} from "@/modules/pettycash/data";
import { todayInIndia } from "@/modules/pettycash/analytics";
import { PettyCashView } from "@/modules/pettycash/components/pettycash-view";

/**
 * Expenses & Petty Cash — open to any signed-in employee (the (app) layout
 * already guards sign-in). People see their own claims; those who approve or pay
 * see the rest.
 */
export default async function PettyCashPage() {
  const [entries, categories, projects, canManageCategories, seesAll, canFile] = await Promise.all([
    listPettyCashEntries(),
    listPettyCashCategories(false),
    listVisibleProjects(),
    can("pettycash.category", "manage"),
    canSeeAllPettyCash(),
    canFilePettyCash(),
  ]);

  return (
    <PettyCashView
      entries={entries}
      categories={categories}
      projects={projects}
      canManageCategories={canManageCategories}
      seesAll={seesAll}
      canFilePettyCash={canFile}
      // Worked out on the server in India time, so it doesn't depend on the
      // viewer's clock.
      today={todayInIndia()}
    />
  );
}
