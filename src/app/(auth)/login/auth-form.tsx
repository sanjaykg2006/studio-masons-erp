"use client";

import { useActionState, useState } from "react";

import { requestPasswordReset, signIn, signInWithMagicLink } from "@/core/auth/actions";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { PasswordInput } from "@/components/ui/password-input";
import { cn } from "@/lib/utils";

type Mode = "signin" | "magic" | "reset";

/**
 * Login form for an invite-only ERP — sign-in only, no self-registration.
 * For existing accounts:
 *   - signin → email + password   (Server Action: signIn)
 *   - magic  → passwordless link   (Server Action: signInWithMagicLink)
 *   - reset  → link to choose a new password (Server Action: requestPasswordReset)
 *
 * Adding Microsoft Entra ID SSO later means dropping an OAuth button here that
 * calls supabase.auth.signInWithOAuth({ provider: "azure" }). No other change.
 */
export function AuthForm({ redirectTo }: { redirectTo: string }) {
  const [mode, setMode] = useState<Mode>("signin");

  const [signinState, signinAction, signinPending] = useActionState(
    signIn,
    null
  );
  const [magicState, magicAction, magicPending] = useActionState(
    signInWithMagicLink,
    null
  );

  const [resetState, resetAction, resetPending] = useActionState(
    requestPasswordReset,
    null
  );

  const { action, pending, state } = {
    signin: { action: signinAction, pending: signinPending, state: signinState },
    magic: { action: magicAction, pending: magicPending, state: magicState },
    reset: { action: resetAction, pending: resetPending, state: resetState },
  }[mode];

  return (
    <div className="space-y-4">
      <div className="bg-muted text-muted-foreground grid grid-cols-2 gap-1 rounded-lg p-1 text-sm">
        {(
          [
            ["signin", "Password"],
            ["magic", "Magic link"],
          ] as const
        ).map(([value, label]) => (
          <button
            key={value}
            type="button"
            onClick={() => setMode(value)}
            className={cn(
              "rounded-md px-2 py-1.5 font-medium transition-colors",
              mode === value || (mode === "reset" && value === "signin")
                ? "bg-background text-foreground shadow-sm"
                : "hover:text-foreground"
            )}
          >
            {label}
          </button>
        ))}
      </div>

      {mode === "reset" && (
        <p className="text-muted-foreground text-sm">
          Enter your email and we&apos;ll send you a link to choose a new
          password.
        </p>
      )}

      <form action={action} className="space-y-4">
        <input type="hidden" name="redirectTo" value={redirectTo} />

        <div className="space-y-2">
          <Label htmlFor="email">Email</Label>
          <Input
            id="email"
            name="email"
            type="email"
            autoComplete="email"
            placeholder="you@studio-masons.com"
            required
          />
        </div>

        {mode === "signin" && (
          <div className="space-y-2">
            <div className="flex items-center justify-between">
              <Label htmlFor="password">Password</Label>
              <button
                type="button"
                onClick={() => setMode("reset")}
                className="text-muted-foreground hover:text-foreground text-sm underline-offset-4 hover:underline"
              >
                Forgot password?
              </button>
            </div>
            <PasswordInput
              id="password"
              name="password"
              autoComplete="current-password"
              placeholder="••••••••"
              required
            />
          </div>
        )}

        {state && state.ok === false && (
          <p role="alert" className="text-destructive text-sm">{state.error}</p>
        )}

        {mode === "magic" && magicState?.ok && (
          <p className="text-sm text-green-600 dark:text-green-500">
            If that account exists, a sign-in link is on its way — check your
            email.
          </p>
        )}

        {mode === "reset" && resetState?.ok && (
          <p role="status" className="text-sm text-green-600 dark:text-green-500">
            If that account exists, a link to choose a new password is on its
            way — check your email. Open it in this same browser.
          </p>
        )}

        <Button type="submit" className="w-full" disabled={pending}>
          {pending
            ? "Please wait…"
            : mode === "signin"
              ? "Sign in"
              : mode === "magic"
                ? "Send magic link"
                : "Send reset link"}
        </Button>

        {mode === "reset" && (
          <Button
            type="button"
            variant="ghost"
            className="w-full"
            onClick={() => setMode("signin")}
          >
            Back to sign in
          </Button>
        )}
      </form>
    </div>
  );
}
