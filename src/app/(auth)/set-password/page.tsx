import { redirect } from "next/navigation";

import { getUser } from "@/core/auth/get-user";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { SetPasswordForm } from "./set-password-form";

/**
 * Where someone lands after clicking their invite or "Forgot password?" link.
 *
 * The link already signed them in (that is how Supabase links work), so this
 * page is reached WITH a session — it just gives them a password of their own
 * so they aren't dependent on magic links from here on. Anyone arriving without
 * a session has no account to set a password for, so they go to /login.
 */
export default async function SetPasswordPage() {
  const user = await getUser();
  if (!user) redirect("/login");

  return (
    <div className="bg-muted/40 flex min-h-screen items-center justify-center p-4">
      <Card className="w-full max-w-sm">
        <CardHeader className="text-center">
          <CardTitle className="text-xl">
            Studio-<span className="text-primary">Masons</span> ERP
          </CardTitle>
          <CardDescription>
            Choose a password{user.email ? ` for ${user.email}` : ""}. You&apos;ll
            use it to sign in from now on.
          </CardDescription>
        </CardHeader>
        <CardContent>
          <SetPasswordForm />
        </CardContent>
      </Card>
    </div>
  );
}
