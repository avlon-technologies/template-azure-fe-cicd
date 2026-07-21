import { readBuildInfo, shortCommit } from '~/lib/build-info';
import { env } from '~/lib/env';

/**
 * The operator-facing surface of the pipeline's guarantees: which build is
 * serving, which commit it came from, and which environment's runtime config
 * it picked up. Compare the label here against the deployment summary in the
 * Actions run to confirm a promotion landed.
 */
export const AboutPanel = () => {
  const info = readBuildInfo();

  return (
    <section aria-labelledby="about-heading">
      <h2 id="about-heading">Build &amp; environment</h2>
      <dl>
        <dt>Build label</dt>
        <dd data-testid="build-label">{info.label}</dd>

        <dt>Commit</dt>
        <dd title={info.commit}>{shortCommit(info.commit)}</dd>

        <dt>Branch</dt>
        <dd>{info.branch}</dd>

        <dt>Built at</dt>
        <dd>{info.builtAt || '—'}</dd>

        <dt>Environment</dt>
        <dd data-testid="environment-name">{env.PUBLIC_ENVIRONMENT_NAME}</dd>

        <dt>API base URL</dt>
        <dd>{env.PUBLIC_API_BASE_URL}</dd>
      </dl>
    </section>
  );
};

export default AboutPanel;
