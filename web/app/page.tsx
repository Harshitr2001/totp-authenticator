"use client";

import { useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import { api, getToken, RECOVERY_NOTICE_KEY, setToken } from "@/lib/api";
import { codeReady, SecondFactorInput } from "@/components/SecondFactorInput";

type Mode = "login" | "register";

type LoginResponse = {
  mfa_required: boolean;
  mfa_challenge?: string;
  token?: string;
};

export default function AuthPage() {
  const router = useRouter();
  const [mode, setMode] = useState<Mode>("login");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [challenge, setChallenge] = useState<string | null>(null);
  const [code, setCode] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (getToken()) router.replace("/dashboard");
  }, [router]);

  async function run(fn: () => Promise<void>) {
    setError(null);
    setBusy(true);
    try {
      await fn();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  }

  const submitCredentials = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      if (mode === "register") {
        const r = await api<{ token: string }>("/register", { username, password });
        setToken(r.token);
        router.push("/dashboard");
        return;
      }
      const r = await api<LoginResponse>("/login", { username, password });
      if (r.mfa_required && r.mfa_challenge) {
        setChallenge(r.mfa_challenge);
      } else if (r.token) {
        setToken(r.token);
        router.push("/dashboard");
      }
    });
  };

  const submitCode = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      const r = await api<{
        token: string;
        used_recovery_code: boolean;
        recovery_codes_remaining?: number;
      }>("/login/totp", { mfa_challenge: challenge, code });
      setToken(r.token);
      if (r.used_recovery_code) {
        sessionStorage.setItem(RECOVERY_NOTICE_KEY, String(r.recovery_codes_remaining ?? 0));
      }
      router.push("/dashboard");
    });
  };

  if (challenge) {
    return (
      <div className="card">
        <h2>Two-factor authentication</h2>
        <p className="muted">
          Open the authenticator app and enter the 6-digit code for <b>{username}</b>.
        </p>
        <form onSubmit={submitCode}>
          <SecondFactorInput value={code} onChange={setCode} />
          {error && <div className="alert err">{error}</div>}
          <div className="row">
            <button disabled={busy || !codeReady(code)}>Verify</button>
            <button
              type="button"
              className="secondary"
              onClick={() => {
                setChallenge(null);
                setCode("");
                setError(null);
              }}
            >
              Back
            </button>
          </div>
        </form>
        <p className="muted small">
          Each code works once. If it was just used, wait for the next one. Five wrong tries end
          this attempt.
        </p>
      </div>
    );
  }

  return (
    <div className="card">
      <div className="tabs">
        {(["login", "register"] as Mode[]).map((m) => (
          <button
            key={m}
            className={mode === m ? "active" : ""}
            onClick={() => {
              setMode(m);
              setError(null);
            }}
          >
            {m === "login" ? "Sign in" : "Create account"}
          </button>
        ))}
      </div>
      <form onSubmit={submitCredentials}>
        <label htmlFor="username">Username</label>
        <input
          id="username"
          autoComplete="username"
          value={username}
          onChange={(e) => setUsername(e.target.value)}
          autoFocus
        />
        <label htmlFor="password">Password</label>
        <input
          id="password"
          type="password"
          autoComplete={mode === "login" ? "current-password" : "new-password"}
          value={password}
          onChange={(e) => setPassword(e.target.value)}
        />
        {mode === "register" && <p className="muted small">At least 8 characters.</p>}
        {error && <div className="alert err">{error}</div>}
        <button disabled={busy || !username || !password}>
          {mode === "login" ? "Sign in" : "Create account"}
        </button>
      </form>
    </div>
  );
}
