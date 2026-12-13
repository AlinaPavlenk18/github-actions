'use client';

import Link from 'next/link';
import { usePathname } from 'next/navigation';

const NAV_ITEMS = [
  { href: '/', label: 'Static (SSG)' },
  { href: '/ssr', label: 'SSR' },
  { href: '/isr', label: 'ISR (60s)' },
];

export default function NavBar() {
  const pathname = usePathname();

  return (
    <header className="navbar">
      <Link href="/" className="brand" style={{ color: 'inherit', textDecoration: 'none' }}>
        <span className="brand-dot" aria-hidden="true" />
        <span>gha-ci-lab · Next.js 15</span>
      </Link>
      <nav className="nav-links" aria-label="Main">
        {NAV_ITEMS.map((item) => {
          const active = pathname === item.href;
          return (
            <Link
              key={item.href}
              href={item.href}
              className={`nav-link${active ? ' active' : ''}`}
              aria-current={active ? 'page' : undefined}
            >
              {item.label}
            </Link>
          );
        })}
        <a href="/api/health" target="_blank" rel="noreferrer" className="nav-link">
          API ↗
        </a>
      </nav>
    </header>
  );
}
