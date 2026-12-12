import { NextResponse } from 'next/server';

export function middleware() {
  const res = NextResponse.next();
  res.headers.set('x-rendered-by', 'nextjs-middleware');
  return res;
}

export const config = { matcher: ['/api/:path*', '/ssr'] };
