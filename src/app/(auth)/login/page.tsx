import { redirect } from "next/navigation";

import { getUser } from "@/core/auth/get-user";
import { safePath } from "@/core/auth/safe-path";
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from "@/components/ui/card";
import { AuthForm } from "./auth-form";

/** Public login page. Already-authenticated users skip straight to the app. */
export default async function LoginPage({
  searchParams,
}: {
  searchParams: Promise<{ redirectTo?: string }>;
}) {
  const user = await getUser();
  if (user) redirect("/dashboard");

  const { redirectTo } = await searchParams;
  const safeRedirect = safePath(redirectTo);

  return (
    <div className="bg-muted/40 flex min-h-screen items-center justify-center p-4">
      <Card className="w-full max-w-sm">
        <CardHeader className="text-center">
          <CardTitle className="text-xl">
            Studio-<span className="text-primary">Masons</span> ERP
          </CardTitle>
          <CardDescription>Sign in to continue</CardDescription>
        </CardHeader>
        <CardContent>
          <AuthForm redirectTo={safeRedirect} />
        </CardContent>
      </Card>
    </div>
  );
}
