import logoUrl from '../assets/ToDoz-logo.svg';

/** The ToDoz logo (check-circle with the stacked name). `size` is its height in pixels. */
export function BrandMark({ size = 26 }: { size?: number }) {
  return (
    <img
      src={logoUrl}
      alt="ToDoz"
      className="brand-mark-img"
      height={size}
      width={Math.round(size * 1.1667)}
      style={{ display: 'inline-block', verticalAlign: 'middle', objectFit: 'contain' }}
    />
  );
}
