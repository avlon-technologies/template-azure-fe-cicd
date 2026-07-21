import { render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it } from 'vitest';
import { AboutPanel } from '~/components/AboutPanel';

afterEach(() => {
  window.__BUILD_INFO__ = undefined;
});

describe('AboutPanel', () => {
  it('renders the deployed build label', () => {
    window.__BUILD_INFO__ = { label: 'ms-2026.07.42', commit: 'abcdef1234567890' };
    render(<AboutPanel />);
    expect(screen.getByTestId('build-label')).toHaveTextContent('ms-2026.07.42');
    expect(screen.getByText('abcdef1')).toBeInTheDocument();
  });

  it('renders the environment name from runtime configuration', () => {
    render(<AboutPanel />);
    // No runtime-config.js in the test environment, so the schema default applies.
    expect(screen.getByTestId('environment-name')).toHaveTextContent('local');
  });
});
