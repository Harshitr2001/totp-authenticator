"use client";

import { useCallback, useEffect, useState } from "react";
import { useRouter } from "next/navigation";
import QRCode from "qrcode";
import {
  api,
  ApiError,
  clearToken,
  getToken,
  RECOVERY_NOTICE_KEY,
  type Me,
  type Setup,
} from "@/lib/api";
import { codeReady, SecondFactorInput } from "@/components/SecondFactorInput";
import { RecoveryCodes } from "@/components/RecoveryCodes";

/** Which "confirm with a code" form is open, if any. */
type Action = null | "disable" | "regenerate";

export default function Dashboard() {
  const router = useRouter();
  const [me, setMe] = useState<Me | null>(null);
  const [setup, setSetup] = useState<Setup | null>(null);
  const [qr, setQr] = useState<string | null>(null);
  const [code, setCode] = useState("");
  const [action, setAction] = useState<Action>(null);
  const [newCodes, setNewCodes] = useState<{ codes: string[]; afterEnable: boolean } | null>(null);
  const [recoveryLogin, setRecoveryLogin] = useState<number | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);

  const logout = useCallback(async () => {
    try {
      await api("/logout", {});
    } catch {
      // session may already be gone
    }
    clearToken();
    router.replace("/");
  }, [router]);

  const loadMe = useCallback(async () => {
    try {
      setMe(await api<Me>("/me"));
    } catch (e) {
      if (e instanceof ApiError && e.status === 401) {
        clearToken();
        router.replace("/");
      } else {
        setError(e instanceof Error ? e.message : String(e));
      }
    }
  }, [router]);

  useEffect(() => {
    if (!getToken()) {
      router.replace("/");
      return;
    }
    const left = sessionStorage.getItem(RECOVERY_NOTICE_KEY);
    if (left !== null) {
      sessionStorage.removeItem(RECOVERY_NOTICE_KEY);
      setRecoveryLogin(Number(left));
    }
    loadMe();
  }, [loadMe, router]);

  useEffect(() => {
    if (!setup) return setQr(null);
    QRCode.toDataURL(setup.otpauth_uri, { width: 240, margin: 1 }).then(setQr);
  }, [setup]);

  async function run(fn: () => Promise<void>) {
    setError(null);
    setNotice(null);
    setBusy(true);
    try {
      await fn();
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusy(false);
    }
  }

  const openAction = (a: Action) => {
    setAction(a);
    setCode("");
    setError(null);
    setNotice(null);
  };

  const startSetup = () =>
    run(async () => {
      setSetup(await api<Setup>("/totp/setup", {}));
      setCode("");
    });

  const confirmSetup = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      const r = await api<{ recovery_codes: string[] }>("/totp/enable", { code });
      setSetup(null);
      setCode("");
      setNewCodes({ codes: r.recovery_codes, afterEnable: true });
      await loadMe();
    });
  };

  const confirmAction = (e: React.FormEvent) => {
    e.preventDefault();
    run(async () => {
      if (action === "disable") {
        await api("/totp/disable", { code });
        setNotice("Two-factor auth is off. Your recovery codes were deleted.");
      } else if (action === "regenerate") {
        const r = await api<{ recovery_codes: string[] }>("/recovery-codes/regenerate", { code });
        setNewCodes({ codes: r.recovery_codes, afterEnable: false });
      }
      setAction(null);
      setCode("");
      setRecoveryLogin(null);
      await loadMe();
    });
  };

  if (!me) return <div className="card muted">Loading…</div>;

  // Fresh codes take over the page until the user confirms they saved them.
  if (newCodes) {
    return (
      <RecoveryCodes
        codes={newCodes.codes}
        username={me.username}
        onDone={() => {
          setNotice(
            newCodes.afterEnable
              ? "Two-factor auth is on. Sign out and back in to try it. (A code you just used won't work again: wait for the next one.)"
              : "New recovery codes saved. The old ones no longer work.",
          );
          setNewCodes(null);
        }}
      />
    );
  }

  const left = me.recovery_codes_remaining;

  return (
    <>
      <div className="card">
        <div className="row" style={{ justifyContent: "space-between" }}>
          <div>
            <h2>Hi, {me.username}</h2>
            <span className="muted small">You are signed in.</span>
          </div>
          <button className="secondary" style={{ marginTop: 0 }} onClick={logout}>
            Sign out
          </button>
        </div>
      </div>

      {recoveryLogin !== null && (
        <div className="alert warn" style={{ marginBottom: 20 }}>
          You signed in with a recovery code. {recoveryLogin} left. If you lost your phone, turn
          two-factor auth off and set it up again on your new phone, or generate new codes.
        </div>
      )}

      <div className="card">
        <div className="row" style={{ justifyContent: "space-between" }}>
          <h2>Two-factor authentication</h2>
          <span className={`badge ${me.totp_enabled ? "on" : "off"}`}>
            {me.totp_enabled ? "Enabled" : "Off"}
          </span>
        </div>

        {notice && <div className="alert ok">{notice}</div>}

        {!me.totp_enabled && !setup && (
          <>
            <p className="muted">
              Protect this account with codes from the authenticator app. You&apos;ll need a
              code each time you sign in.
            </p>
            <button onClick={startSetup} disabled={busy}>
              Set up authenticator
            </button>
          </>
        )}

        {setup && (
          <form onSubmit={confirmSetup}>
            <ol className="steps">
              <li>Open the authenticator app and tap <b>Scan QR code</b>.</li>
              <li>Point the camera at this code.</li>
              <li>Type the 6-digit code the app shows to finish.</li>
            </ol>
            {qr && <img className="qr" src={qr} width={240} height={240} alt="TOTP QR code" />}
            <h3>Can&apos;t scan? Enter this key by hand</h3>
            <div className="mono">{setup.secret.match(/.{1,4}/g)?.join(" ")}</div>
            <p className="muted small">
              {setup.issuer} · {setup.account} · {setup.algorithm} · {setup.digits} digits ·{" "}
              {setup.period}s
            </p>
            <details className="small">
              <summary className="muted">otpauth URI (what the QR code contains)</summary>
              <div className="mono" style={{ marginTop: 8 }}>
                {setup.otpauth_uri}
              </div>
            </details>
            <SecondFactorInput value={code} onChange={setCode} allowRecovery={false} />
            <div className="row">
              <button disabled={busy || code.length !== 6}>Verify and enable</button>
              <button type="button" className="secondary" onClick={() => setSetup(null)}>
                Cancel
              </button>
            </div>
          </form>
        )}

        {me.totp_enabled && !action && (
          <>
            <p className="muted">Signing in to this account needs a code from the app.</p>
            <button className="secondary" onClick={() => openAction("disable")}>
              Turn off two-factor auth
            </button>
          </>
        )}

        {me.totp_enabled && action === "disable" && (
          <form onSubmit={confirmAction}>
            <p className="muted">Enter a current code, or a recovery code, to confirm.</p>
            <SecondFactorInput value={code} onChange={setCode} />
            <div className="row">
              <button disabled={busy || !codeReady(code)}>Turn off</button>
              <button type="button" className="secondary" onClick={() => openAction(null)}>
                Cancel
              </button>
            </div>
          </form>
        )}

        {error && action !== "regenerate" && <div className="alert err">{error}</div>}
      </div>

      {me.totp_enabled && (
        <div className="card">
          <div className="row" style={{ justifyContent: "space-between" }}>
            <h2>Recovery codes</h2>
            <span className={`badge ${left > 3 ? "on" : "off"}`}>{left} of 10 left</span>
          </div>
          <p className="muted">
            Single-use codes for signing in if you lose your phone. Generating new ones cancels
            all the old ones.
          </p>
          {left <= 3 && (
            <div className="alert warn">
              {left === 0 ? "You have no recovery codes left." : "You're running low on recovery codes."}{" "}
              Generate a new set.
            </div>
          )}
          {action === "regenerate" ? (
            <form onSubmit={confirmAction}>
              <SecondFactorInput value={code} onChange={setCode} />
              {error && <div className="alert err">{error}</div>}
              <div className="row">
                <button disabled={busy || !codeReady(code)}>Generate new codes</button>
                <button type="button" className="secondary" onClick={() => openAction(null)}>
                  Cancel
                </button>
              </div>
            </form>
          ) : (
            <button className="secondary" onClick={() => openAction("regenerate")} disabled={!!action}>
              Generate new codes
            </button>
          )}
        </div>
      )}

      {me.debug && (me.totp_enabled || setup) && <DebugPanel key={setup?.secret ?? "enabled"} />}
    </>
  );
}

/** Shows the code the server expects right now, to compare with the phone. */
function DebugPanel() {
  const [data, setData] = useState<{ code: string; seconds_remaining: number } | null>(null);

  useEffect(() => {
    let alive = true;
    const tick = () =>
      api<{ code: string; seconds_remaining: number }>("/debug/totp")
        .then((d) => alive && setData(d))
        .catch(() => alive && setData(null));
    tick();
    const id = setInterval(tick, 1000);
    return () => {
      alive = false;
      clearInterval(id);
    };
  }, []);

  return (
    <div className="card debug">
      <h2>Debug: server-side code</h2>
      <p className="muted small">
        Shown because the backend runs with DEBUG=1. It should match the app on your phone.
      </p>
      {data ? (
        <div className="row" style={{ justifyContent: "space-between" }}>
          <span className="bigcode">{data.code}</span>
          <span className="muted">{data.seconds_remaining}s left</span>
        </div>
      ) : (
        <span className="muted">—</span>
      )}
    </div>
  );
}
