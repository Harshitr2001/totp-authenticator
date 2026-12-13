import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: "TOTP Demo Site",
  description: "A test site that uses TOTP two-factor auth with the authenticator app",
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en">
      <body>
        <header className="topbar">
          <span className="brand">TOTP Demo Site</span>
          <span className="muted small">consumer test site for the authenticator app</span>
        </header>
        <main className="container">{children}</main>
      </body>
    </html>
  );
}
