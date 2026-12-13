import { headers } from 'next/headers';
import InteractivePanel from '../components/InteractivePanel';

export const dynamic = 'force-dynamic';

export default async function SsrPage() {
  const h = await headers();
  const renderedAt = new Date().toISOString();

  return (
    <main className="card">
      <span className="badge live">SSR · Dynamic per request</span>
      <h1>Server-side rendered</h1>
      <p className="subtitle">
        Rendered on the server for every HTTP request, with access to runtime env vars and request headers.
      </p>
      <ul className="info-list">
        <li>Rendered at: <code>{renderedAt}</code> (new on every request)</li>
        <li>Deploy target (runtime env): <code>{process.env.DEPLOY_TARGET ?? 'unset'}</code></li>
        <li>Node.js on the server: <code>{process.version}</code></li>
        <li>Host header: <code>{h.get('x-forwarded-host') ?? h.get('host') ?? '-'}</code></li>
        <li>User-Agent: <code>{h.get('user-agent') ?? '-'}</code></li>
      </ul>
      <InteractivePanel renderedAt={renderedAt} mode="ssr" />
    </main>
  );
}
