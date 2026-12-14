import { useGetHealthQuery } from '../../services/configApi.js';

// The git commit this build was made from; the deploy workflow sets it (npm run build
// without it, and `npm run dev`, say "dev").
const WEB_VERSION = import.meta.env.VITE_APP_VERSION || 'dev';

/**
 * Which commits are live. The two can differ: a deploy only replaces the part that
 * changed. Reload the page to see a new web app version.
 */
export function AppVersion() {
  // Asked again on every visit: a cached answer could hide a deploy.
  const { data, isLoading } = useGetHealthQuery(undefined, { refetchOnMountOrArgChange: true });
  const apiVersion = isLoading ? '…' : (data?.version ?? 'unknown');

  return (
    <>
      Web <code className="font-mono">{WEB_VERSION}</code> · API{' '}
      <code className="font-mono">{apiVersion}</code>
    </>
  );
}
