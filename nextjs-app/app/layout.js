import './globals.css';
import NavBar from './components/NavBar';

export const metadata = {
  title: 'gha-ci-lab · Next.js hosting lab',
  description: 'SSG, SSR and ISR side by side',
};

export const viewport = { themeColor: '#1c2245', colorScheme: 'dark' };

export default function RootLayout({ children }) {
  return (
    <html lang="en">
      <body>
        <div className="container">
          <NavBar />
          {children}
        </div>
      </body>
    </html>
  );
}
