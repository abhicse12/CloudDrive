import { ArrowRight, ShieldCheck } from 'lucide-react';
import { useSelector } from 'react-redux';
import { ButtonLink } from '../../components/ui/Button.jsx';
import { selectAuthStatus } from '../auth/authSlice.js';
import { ProductPreview } from './ProductPreview.jsx';

export function Hero() {
  const loggedIn = useSelector(selectAuthStatus) === 'authenticated';

  return (
    <section className="relative overflow-hidden">
      {/* Soft gold glows behind the headline: plain CSS radial gradients (no images,
          nothing to download, CSP-safe). */}
      <div
        aria-hidden="true"
        className="pointer-events-none absolute inset-0 bg-[radial-gradient(60rem_32rem_at_50%_-6rem,rgb(209_164_80/0.28),transparent_70%),radial-gradient(28rem_20rem_at_15%_30%,rgb(242_215_164/0.35),transparent_70%),radial-gradient(26rem_18rem_at_85%_22%,rgb(166_107_46/0.18),transparent_70%)] dark:bg-[radial-gradient(60rem_32rem_at_50%_-6rem,rgb(209_164_80/0.22),transparent_70%),radial-gradient(28rem_20rem_at_15%_30%,rgb(166_107_46/0.18),transparent_70%),radial-gradient(26rem_18rem_at_85%_22%,rgb(242_215_164/0.08),transparent_70%)]"
      />

      <div className="relative mx-auto max-w-6xl px-4 pt-20 pb-16 text-center sm:px-6 sm:pt-28">
        <span className="glass inline-flex items-center gap-1.5 rounded-full px-3 py-1 text-xs font-medium text-fg-muted">
          <ShieldCheck className="size-3.5 text-brand-600 dark:text-brand-400" aria-hidden="true" />
          Private by default · 5 GB free
        </span>

        <h1 className="mx-auto mt-6 max-w-3xl text-4xl font-semibold tracking-tight text-balance sm:text-6xl">
          Your files, safe and{' '}
          {/* Bronze → brown on cream; bright champagne gold on the near-black canvas. */}
          <span className="bg-linear-to-r from-brand-600 to-accent-600 bg-clip-text text-transparent dark:from-brand-200 dark:via-brand-400 dark:to-brand-200">
            always within reach
          </span>
        </h1>

        <p className="mx-auto mt-6 max-w-xl text-base text-pretty text-fg-muted sm:text-lg">
          Upload, organise and preview everything in one place - then share exactly what you choose,
          with links you control.
        </p>

        <div className="mt-10 flex flex-col justify-center gap-3 sm:flex-row">
          {loggedIn ? (
            <ButtonLink to="/app" size="lg">
              Open your drive <ArrowRight className="size-4" aria-hidden="true" />
            </ButtonLink>
          ) : (
            <>
              <ButtonLink to="/register" size="lg">
                Get started free <ArrowRight className="size-4" aria-hidden="true" />
              </ButtonLink>
              <ButtonLink to="/login" variant="secondary" size="lg">
                Log in
              </ButtonLink>
            </>
          )}
        </div>

        <div className="mt-16 sm:mt-20">
          <ProductPreview />
        </div>
      </div>
    </section>
  );
}
