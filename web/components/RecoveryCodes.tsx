"use client";

import { useState } from "react";

/** Shows freshly generated recovery codes once, with copy and download. */
export function RecoveryCodes({
  codes,
  username,
  onDone,
}: {
  codes: string[];
  username: string;
  onDone: () => void;
}) {
  const [copied, setCopied] = useState(false);
  const [saved, setSaved] = useState(false);
  const text = codes.join("\n");

  const copy = async () => {
    await navigator.clipboard.writeText(text);
    setCopied(true);
    setTimeout(() => setCopied(false), 1500);
  };

  const download = () => {
    const body =
      `TOTP Demo Site recovery codes for ${username}\n` +
      `Generated ${new Date().toISOString()}\n\n` +
      `Each code works once. Keep them somewhere safe.\n\n${text}\n`;
    const url = URL.createObjectURL(new Blob([body], { type: "text/plain" }));
    const a = document.createElement("a");
    a.href = url;
    a.download = "totp-demo-recovery-codes.txt";
    a.click();
    URL.revokeObjectURL(url);
  };

  return (
    <div className="card recovery-card">
      <h2>Save your recovery codes</h2>
      <p className="muted">
        If you lose your phone, each of these codes lets you sign in once. This is the only time
        they are shown. The site stores only a fingerprint of each one.
      </p>
      <ul className="codes">
        {codes.map((c) => (
          <li key={c}>{c}</li>
        ))}
      </ul>
      <div className="row">
        <button type="button" className="secondary" onClick={copy}>
          {copied ? "Copied" : "Copy"}
        </button>
        <button type="button" className="secondary" onClick={download}>
          Download .txt
        </button>
      </div>
      <label className="check">
        <input type="checkbox" checked={saved} onChange={(e) => setSaved(e.target.checked)} />
        I&apos;ve saved these codes somewhere safe
      </label>
      <button onClick={onDone} disabled={!saved}>
        Done
      </button>
    </div>
  );
}
