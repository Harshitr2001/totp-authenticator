import type { NextConfig } from "next";

// The browser only ever talks to Next.js; /api/* is proxied to the Go
// backend, so there is no CORS to configure.
const backend = process.env.BACKEND_URL ?? "http://localhost:8080";

const nextConfig: NextConfig = {
  async rewrites() {
    return [{ source: "/api/:path*", destination: `${backend}/api/:path*` }];
  },
};

export default nextConfig;
