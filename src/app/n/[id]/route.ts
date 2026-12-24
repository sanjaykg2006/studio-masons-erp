import { NextResponse } from "next/server";

import { safePath } from "@/core/auth/safe-path";
import { createClient } from "@/core/supabase/server";

export const dynamic = "force-dynamic";

/** Where a pop-up leads: marks it read, then goes to the item (after signing in, if needed). */
export async function GET(request: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const supabase = await createClient();
  const { data: auth } = await supabase.auth.getUser();
  if (!auth.user) {
    return NextResponse.redirect(new URL(`/login?redirectTo=${encodeURIComponent(`/n/${id}`)}`, request.url));
  }
  const { data } = /^[0-9a-f-]{36}$/i.test(id)
    ? await supabase.rpc("open_notification", { p_id: id })
    : { data: null };
  return NextResponse.redirect(new URL(safePath(data as string | null), request.url));
}
