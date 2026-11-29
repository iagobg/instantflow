# InstantFlow visual identity

This kit contains the design tokens, logo assets and a sample screen for product screenshots. [Design index](../index.md)

## Visual principles

1. **Clarity.** School staff work with dense screens. Reserve the brand violet, *Violeta Fluxo*, for the primary action, the active stage and keyboard focus.
2. **Light and dark themes.** Both themes have verified contrast.
   - The light theme uses a white background (`#FFFFFF`), subtle surfaces (`#FAFAFC` and `#F5F5F8`) and a Violet 700 accent (`#6128CC`) with 7.82:1 contrast against white.
   - The dark theme uses a graphite background (`#1B1B1F`), raised cards (`#232328` and `#2B2B31`) and Violet 600 primary buttons (`#7438E4`). Accent text and icons (`#B394FF`) have 7.03:1 contrast on the page and 6.40:1 on cards.
3. **Status indicators.** Pair each status icon with a Brazilian Portuguese label. The combination must remain legible in grayscale.
4. **Simulations and confidentiality.** Use the dashed teal marker (`--if-sim`, `#0E7068` / `#4FD1C1`) for simulated payments, notifications and account creation. Use the plum marker (`--if-restricted`, `#8A2C6B` / `#EE8FCB`) with a lock icon for restricted sections such as student counseling notes.
5. **Real-time feedback.** Keep editing notices such as “Ana está editando” discreet and advisory. When someone else updates a request, show “Esta solicitação foi atualizada”, preserve the local draft and keep the active item in place.

## Kit contents

| File | Purpose |
|---|---|
| [tokens.css](tokens.css) | CSS custom properties (`--if-*`) that define colors, type, spacing, corner radii, shadows and motion for both themes |
| [tailwind-theme.css](tailwind-theme.css) | Proposed token mapping for Tailwind v4 and daisyUI 5 in Phoenix 1.8 |
| [components.css](components.css) | Reference styles for buttons, badges, alerts, fields, tables, Kanban boards, budget meters and detail drawers |
| [brand-sheet.html](brand-sheet.html) | Logo, palette, typography, components and Brazilian Portuguese interface copy |
| [Field trip example](examples/painel-passeios.html) | Static *Aprovação de passeios* screen for screenshots. It supports the query parameters `?theme=light`, `?theme=dark` and `?drawer=closed`. |
| [Logo assets](logo/) | Primary and stacked wordmarks and brand symbols in SVG. Lettering is outlined so rendering does not require a font. |
| [Screenshots](screenshots/) | PNG previews in light and dark themes |

## Logos and symbols

In the **InstantFlow** wordmark, the stem of the **i** runs underneath *nstant*, curves up between the words and passes through the center of *flow* as a continuous arrow. A transparent cutout lets the background show through. The square mark and standalone glyph use the same S-shaped curve from the *i* to the arrow.

| Asset | Use |
|---|---|
| [Light wordmark](logo/instantflow-logo-light.svg) | Horizontal logo for light surfaces. *instant* uses `#1C1B22`. *flow* and the arrow use `#6128CC`. |
| [Dark wordmark](logo/instantflow-logo-dark.svg) | Horizontal logo for dark surfaces. *instant* uses `#EDEDF2`. *flow* and the arrow use `#A37CFA`. |
| [Wordmark on accent](logo/instantflow-logo-on-accent.svg) | Horizontal logo for violet backgrounds. *instant* uses `#FFFFFF`. *flow* and the arrow use `#D9C9FF`. |
| [Light stacked logo](logo/instantflow-logo-stacked-light.svg) · [Dark stacked logo](logo/instantflow-logo-stacked-dark.svg) | Vertical arrangement of icon and wordmark for sign-in and presentation screens |
| [Square mark](logo/instantflow-mark.svg) | Primary icon with a violet gradient from `#8A57F2` to `#5021A6` |
| [Monochrome mark](logo/instantflow-mark-mono.svg) | Single-color mark with a cutout, using `currentColor` |
| [White glyph](logo/instantflow-glyph-white.svg) | Standalone white glyph for colored backgrounds |
| [Favicon](logo/favicon.svg) | Vector application favicon |
