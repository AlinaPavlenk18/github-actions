'use client';

import { useEffect, useState, useTransition } from 'react';
import { useRouter } from 'next/navigation';

const ISR_TTL = 60;

function formatElapsed(s) {
  if (s < 60) return `${s}s`;
  const m = Math.floor(s / 60);
  if (m < 60) return `${m}m ${s % 60}s`;
  return `${Math.floor(m / 60)}h ${m % 60}m`;
}

export default function InteractivePanel({ renderedAt, mode }) {
  const router = useRouter();
  const [isPending, startTransition] = useTransition();
  const [elapsed, setElapsed] = useState(null); // null until mounted: avoids hydration mismatch
  const [apiResult, setApiResult] = useState(null);
  const [loadingApi, setLoadingApi] = useState(false);

  useEffect(() => {
    const start = Date.parse(renderedAt);
    const update = () => setElapsed(Math.max(0, Math.floor((Date.now() - start) / 1000)));
    update();
    const id = setInterval(update, 1000);
    return () => clearInterval(id);
  }, [renderedAt]);

  const handleRefresh = () => startTransition(() => router.refresh());

  const handleCheckApi = async () => {
    setLoadingApi(true);
    const t0 = performance.now();
    try {
      const res = await fetch('/api/health', { cache: 'no-store' });
      const data = await res.json();
      setApiResult({
        status: res.status,
        latencyMs: Math.round(performance.now() - t0),
        middlewareHeader: res.headers.get('x-rendered-by') ?? 'none',
        payload: data,
      });
    } catch (err) {
      setApiResult({ error: err.message });
    } finally {
      setLoadingApi(false);
    }
  };

  return (
    <div className="interactive-box">
      <div className="interactive-row">
        <span className="timer-pill" aria-live="polite">
          Time since render: <strong key={elapsed} className="tick">{elapsed === null ? '…' : formatElapsed(elapsed)}</strong>
          {mode === 'isr' && elapsed !== null && (
            <>
              {' '}· ISR cache:{' '}
              <strong>
                {elapsed < ISR_TTL ? `fresh (${ISR_TTL - elapsed}s left)` : 'stale — regenerates on next request'}
              </strong>
            </>
          )}
        </span>

        <div className="btn-group">
          <button type="button" className="btn primary" onClick={handleRefresh} disabled={isPending}>
            {isPending ? 'Refreshing…' : 'Refresh (router.refresh)'}
          </button>
          <button type="button" className="btn" onClick={handleCheckApi} disabled={loadingApi}>
            {loadingApi ? 'Requesting…' : 'Test /api/health'}
          </button>
        </div>
      </div>

      {apiResult && (
        <pre className={`api-preview${apiResult.error ? ' error' : ''}`}>
          {JSON.stringify(apiResult, null, 2)}
        </pre>
      )}
    </div>
  );
}
