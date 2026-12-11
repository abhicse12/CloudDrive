/**
 * Glass card: translucent surface + blur, rounded-2xl. `interactive` adds the hover lift
 * and glow (for cards that are clickable as a whole). `as` picks the element, so a card
 * can be a <section>, <li> or <article> without an extra wrapper.
 */
export function Card({ as: Element = 'div', interactive = false, className = '', ...props }) {
  return (
    <Element
      className={`glass rounded-2xl shadow-sm ${interactive ? 'lift' : ''} ${className}`}
      {...props}
    />
  );
}
