/** @type {import('next').NextConfig} */
const nextConfig = {
  // 'standalone' only for the container image (the Dockerfile sets NEXT_OUTPUT);
  // 'export' only to demonstrate static-export limits
  output:
    process.env.NEXT_OUTPUT === 'standalone' ? 'standalone'
    : process.env.NEXT_OUTPUT === 'export' ? 'export'
    : undefined,
  poweredByHeader: false,
  eslint: { ignoreDuringBuilds: true },
};

export default nextConfig;