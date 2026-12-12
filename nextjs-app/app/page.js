import InteractivePanel from './components/InteractivePanel';

export default function Home() {
  const renderedAt = new Date().toISOString();

  return (
    <main className="card">
      <span className="badge">SSG · Build-time</span>
      <h1>Static page</h1>
      <p className="subtitle">
        Generated at build time (<code>next build</code>) and served as static HTML.
      </p>
      <ul className="info-list">
        <li>Pre-rendered at build time: <code>{renderedAt}</code></li>
        <li>This timestamp changes only with a new build — reloading the page will not update it.</li>
      </ul>
      <InteractivePanel renderedAt={renderedAt} mode="ssg" />
    </main>
  );
}
