const BASE =
  'inline-flex items-center justify-center gap-2 rounded-xl font-medium select-none whitespace-nowrap ' +
  'transition-[color,background-color,border-color,box-shadow,transform] duration-200 ease-out ' +
  'active:scale-[0.98] motion-reduce:active:scale-100 ' +
  'disabled:pointer-events-none disabled:opacity-60';

// Colours come from the theme tokens (index.css); on-primary is the AA-checked text colour
// for the primary background in each theme (white in light, dark brown in dark).
const VARIANTS = {
  primary: 'bg-primary text-on-primary shadow-sm hover:bg-primary-hover hover:shadow-glow',
  secondary:
    'border border-border bg-surface-muted text-fg hover:border-border-strong hover:shadow-glow',
  ghost: 'text-fg-muted hover:bg-surface-muted hover:text-fg',
  danger: 'bg-danger-solid text-white shadow-sm hover:opacity-90',
};

const SIZES = {
  sm: 'h-8 px-3 text-sm',
  md: 'h-10 px-4 text-sm',
  lg: 'h-12 px-6 text-base',
};

/** Shared by <Button>, <ButtonLink> and anything else that should look like a button. */
export function buttonClasses({ variant = 'primary', size = 'md', className = '' } = {}) {
  return `${BASE} ${VARIANTS[variant]} ${SIZES[size]} ${className}`;
}
