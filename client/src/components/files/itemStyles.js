/** Ring + tint on selected items: one look for cards and rows. Unselected = glass. */
export const selectedStyle = (selected) =>
  selected
    ? 'border-focus bg-primary/12 ring-1 ring-focus'
    : 'glass hover:border-border-strong hover:shadow-glow';
