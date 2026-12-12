import InteractivePanel from '../components/InteractivePanel';

export const revalidate = 60;

export default function IsrPage() {
  const generatedAt = new Date().toISOString();

  return (
    <main className="card">
      <span className="badge">ISR · Revalidate 60s</span>
      <h1>Incremental static regeneration</h1>
      <p className="subtitle">
        Cached for 60 seconds, then regenerated in the background on the next request.
      </p>
      <ul className="info-list">
        <li>Generated at: <code>{generatedAt}</code></li>
        <li>Cache TTL: <code>60 seconds</code></li>
      </ul>
      <InteractivePanel renderedAt={generatedAt} mode="isr" />
    </main>
  );
}
