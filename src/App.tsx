import { AboutPanel } from '~/components/AboutPanel';

export const App = () => (
  <main>
    <h1>Azure FE CI/CD Template</h1>
    <p>
      The application is deliberately trivial — the pipeline is the product. This page exists so a human can
      confirm, in the browser, exactly what the deploy summary claims: which build is serving and which
      environment&rsquo;s runtime configuration it loaded.
    </p>
    <AboutPanel />
  </main>
);

export default App;
