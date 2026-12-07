# Popovers

A popover is a small panel that points at the control it belongs to with an
arrow (a callout): the settings of a slider, a color picker next to its
well. It belongs to its window as much as a drawer does: it moves with the
window in the same frame, bends along when the window wobbles, stays above
it, and its shadow follows its rounded body and arrow instead of the
rectangle of its X window.

Toolkits show a popover as a separate top-level window (`NSPopover`'s
panel). The client places it at its anchor and flips it to another side
when there is no room; the window manager only keeps it where the client
put it relative to its parent.

## The contract with clients: `WM_WINDOW_ROLE` = `popover`

Set before the window is mapped:

| Property           | Type      | Value                                        |
|--------------------|-----------|----------------------------------------------|
| `WM_TRANSIENT_FOR` | `WINDOW`  | the client window it points into             |
| `WM_WINDOW_ROLE`   | `STRING`  | `popover` (a trailing NUL is ignored)        |
| `_WM_SHAPE_PATH`   | `INTEGER` | its outline, body and arrow (see SHAPES.md)  |

- The offset from the parent's frame is read off the rect it is mapped at,
  and again from every configure request that moves it while the parent
  stands still (the client re-placing it at its anchor, flipped or not).
  While the parent is dragged or resized, the window manager moves the
  popover itself and ignores positions the client computed from where it
  last heard the parent was.
- Its size is the client's.
- The outline changes when the arrow moves along an edge or to another
  edge. The client writes `_WM_SHAPE_PATH` first and then asks for the new
  frame; the window manager reads the outline again with every configure
  request.
- Several popovers may hang from one window. A popover does not slide, and
  leaves the parent its focus; it takes the focus only when clicked or when
  its client gives it.

The client side is GershwinBehaviors' `NSPopover+GB.m` (gershwin-eau-theme).
