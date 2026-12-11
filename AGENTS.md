# Popped layout and visual checks

- Use the existing Popped controls, type scale, color treatments, and panel spacing when making changes. Check Browse, Movie Streams, Series Episodes, and Series Streams together when editing a shared component.
- Use the visible parent surface as the alignment reference. In Streams, align the scrollbar thumb's right edge with Refresh and balance the gutter between the highlighted row and the panel edge. In Episodes, measure between the row edge and the preview panel. Check with enough rows to show each scrollbar.
- Size poster artwork and its enclosing highlight together. Keep the inset above and beside the artwork equal, and derive the outer radius from the art radius plus that inset. Keep the full portrait visible, and fit both rows above the footer at all zoom levels.
- Align the browse heading with the first poster's artwork. Match the gap from the bottom row's artwork to the top of the paging buttons to the outer artwork inset on either side of the window.
- In offscreen geometry checks, treat Alfred's resize dimensions as content dimensions. Add the toolkit's window padding outside that rectangle to model the installed window.
- Review rendered native layouts at every supported zoom before importing. Inspect keyboard-focus states, long captions, scrollbar gutters, and views with missing artwork. Verify keyboard traversal with isolated fixtures as well as looking at screenshots. Use offscreen renders and keep testing separate from the user's desktop and playback.
