"use client";

import { useState } from "react";

/**
 * Input for an authenticator code, with a link to switch to a recovery code.
 * The backend tells them apart by format (6 digits vs. letters), so both go
 * in the same "code" field.
 */
export function SecondFactorInput({
  value,
  onChange,
  allowRecovery = true,
}: {
  value: string;
  onChange: (v: string) => void;
  allowRecovery?: boolean;
}) {
  const [recovery, setRecovery] = useState(false);

  const toggle = () => {
    setRecovery(!recovery);
    onChange("");
  };

  return (
    <>
      <label htmlFor="code">{recovery ? "Recovery code" : "6-digit code from the app"}</label>
      {recovery ? (
        <input
          id="code"
          className="code recovery"
          autoComplete="off"
          autoCapitalize="none"
          spellCheck={false}
          placeholder="xxxxx-xxxxx"
          maxLength={14}
          value={value}
          onChange={(e) => onChange(e.target.value)}
          autoFocus
        />
      ) : (
        <input
          id="code"
          className="code"
          inputMode="numeric"
          autoComplete="one-time-code"
          maxLength={6}
          value={value}
          onChange={(e) => onChange(e.target.value.replace(/\D/g, ""))}
          autoFocus
        />
      )}
      {allowRecovery && (
        <p className="small" style={{ margin: "8px 0 0" }}>
          <button type="button" className="link" onClick={toggle}>
            {recovery ? "Use the authenticator app instead" : "Lost your phone? Use a recovery code"}
          </button>
        </p>
      )}
    </>
  );
}

/** Whether the input is complete enough to submit. */
export const codeReady = (v: string) =>
  /^\d{6}$/.test(v) || v.replace(/[\s-]/g, "").length === 10;
