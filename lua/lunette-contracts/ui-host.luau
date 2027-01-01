-- The UI toolkit host: panels, mount points, the element format, element kinds, visuals, and the drawing API.
-- Panel coordinates are metres from the panel's top-left corner, with x right and y down. Elevation is metres along
-- the panel's normal, towards the viewer.

local plugin = require '@lunette-plugin'
local lunette = require '@lunette'
local inspection = require '@lunette-contracts/inspection'
local vocabulary = require '@lunette-contracts/vocabulary'
local theme = require '@lunette-contracts/theme'
local panelProperties = require '@lunette-contracts/panel-properties'

local uiHost = {}

export type Owner = plugin.Owner
export type Color = theme.Color
-- The resolved theme tokens, which the theme contract defines.
export type Typography = theme.Typography
export type Colors = theme.Colors
export type Spacing = theme.Spacing
export type Radii = theme.Radii
export type Elevation = theme.Elevation
export type Sizes = theme.Sizes
export type TypeScale = theme.TypeScale
export type Theme = theme.Theme
export type Props = { read [string]: any }

-- A framework's own constructs never appear in a host element; it expands them into elements that name kinds.
export type Element = {
  read kind: string,
  read key: string?,
  read ref: Ref?,
  read props: Props,
  read children: { read [number]: Element },
  -- Each child's identity among its siblings: its key, or its position in the constructor's arguments. Positions
  -- count nil and false children, so a conditional child does not shift the identity of the children after it.
  -- A framework that builds elements by hand may omit it, and the host then keys unkeyed children by index.
  read slots: { read [number]: string }?,
}

-- The host's portal kind, 'lunette/portal', renders its children into an overlay panel raised above the portal's
-- parent, which it uses as the anchor. Its props are `placement` ('below' or 'above', flipping when the overlay does
-- not fit, 'right' of the anchor, or 'beside' the whole opener, level with the anchor and clear of the outline around
-- the opener), `matchWidth` to take at least the anchor's width, `hit` (false for an overlay that takes no input),
-- `onDismiss`, which runs on a press outside the overlay and its opener, `handoff`, which moves a ray press held
-- inside the parent onto the new overlay so the press can be released on an item there, and `sticky`, which parents
-- the overlay to its opener so it keeps the local pose it opened at until it is dismissed.

-- A child of an element constructor: nil and false hold their position, and arrays flatten in place.
export type Child = Element | { read [number]: Child } | false | nil

-- Receives the node handle when the node is created and nil when it is removed.
export type Ref = { current: Node? }

export type Rect = { read x: number, read y: number, read width: number, read height: number }

-- What a kind, a visual, or a ref holder sees of a node.
export type Node = {
  read id: number,
  read kind: string,
  read key: string?,
  read props: Props,
  -- Host state (hovered, pressed, dragging) and the kind's declared state.
  read state: { read [string]: any },
  -- The node's box in its own coordinates, so x and y are zero.
  read bounds: Rect,
  read theme: Theme,
  read dead: boolean,
  read parent: Node?,
  -- Calls a prop callback under a protected call, reporting an error against the consumer.
  read emit: (Node, string, ...any) -> (),
  -- Merges fields into the kind's state and redraws or re-expands the node.
  read setState: (Node, { [string]: any } | ({ read [string]: any }) -> { [string]: any }) -> (),
  -- The node's box in panel coordinates.
  read panelBounds: (Node) -> Rect,
  -- The pose of the centre of the node's surface in the workspace frame, facing out of its panel.
  read pose: (Node) -> Mat4,
  -- Focuses the node, taking session focus for a text node, and answers whether the node is focusable.
  read focus: (Node) -> boolean,
  read blur: (Node) -> (),
  -- Pulses each pointer that holds the node, as a value control does when its value passes a detent. It does nothing
  -- while haptics are off or no pointer holds the node.
  read feedback: (Node, 'detent') -> (),
  -- Animates a channel, such as 'opacity' or 'progress', to a target with the theme's motion. Visuals read channel
  -- values through `channel`.
  read animate: (Node, string, number) -> (),
  read channel: (Node, string) -> number,
  -- The live keyed descendant at a path such as 'face/label', searching through unkeyed nodes.
  read descendant: (Node, string) -> Node?,
  -- Shaped lines of a text node, in node coordinates.
  read textLines: (Node) -> { lunette.LayoutLine }?,
  -- The extent of the node's children from its origin, before scrolling.
  read contentSize: (Node) -> (number, number),
  -- Scrolls every scrolling ancestor by the least that brings the node into view. Focus moved by traversal does this.
  read scrollIntoView: (Node) -> (),
  -- Sets or moves the vertical offset of a node that scrolls, held within its content; a node that does not scroll
  -- raises.
  read scrollTo: (Node, number) -> (),
  read scrollBy: (Node, number) -> (),
}

export type BoxSpec = {
  read fill: Color?,
  read border: number?,
  read borderColor: Color?,
  read radius: number?,
  -- Metres above the node's surface for the box's top face.
  read offset: number?,
  -- Metres the box's sides extend below its top face; nil means down to the parent's surface.
  read depth: number?,
  -- Colour of the sides. A box without one is drawn as a flat face.
  read side: Color?,
  -- Draws the theme's light top edge and dark bottom edge on the face.
  read edges: boolean?,
  -- Radians about the box's centre in the panel plane, clockwise as drawn.
  read rotation: number?,
}

export type TextSpec = {
  read color: Color?,
  read offset: number?,
}

-- An image to draw: an SVG document, rasterised at the size it is drawn; an image file LÖVR can read; or a texture
-- the caller owns and keeps alive while it is drawn.
export type ImageSource =
  { read kind: 'svg', read data: string }
  | { read kind: 'file', read path: string }
  | { read kind: 'texture', read texture: Texture }

export type ImageSpec = {
  read source: ImageSource,
  -- Multiplies the image's colours, such as the ink colour for a monochrome icon.
  read tint: Color?,
  read offset: number?,
}

-- What a volume's draw callback knows of the volume it fills.
export type Volume = {
  read width: number,
  read height: number,
  read depth: number,
  -- The node's opacity, which the content applies itself, such as while the node fades out.
  read opacity: number,
  -- How far the content's colours move towards black while a dialog blocks the panel.
  read scrim: number,
  -- Where the host placed the pass, in the pass's coordinates before the callback, such as the world for the scene
  -- pass, for the length of the call. Content that keeps its own orientation, such as a model aligned with the world,
  -- undoes its rotation.
  read pose: Mat4,
}

-- Three-dimensional content its owner draws every frame. The host places the pass at the centre of the volume's
-- base, on the node's surface lifted by `offset`, with x right, y up, and z out of the panel, in metres; on a curved
-- panel the base is tangent to the curve there. The content stays within the base's width and height and the
-- volume's depth: the host does not clip it, and it hides the whole volume while any of the base lies outside the
-- clip of an ancestor, such as a scroll view. The host restores the pass's state and transform after the callback,
-- and a callback that raises is reported and not called again until the node draws again. The callback balances
-- its own pushes.
export type VolumeSpec = {
  read depth: number,
  read offset: number?,
  read draw: (pass: Pass, volume: Volume) -> (),
}

export type Draw = {
  -- A box in node coordinates; nil draws the node's bounds.
  read box: (Draw, Rect?, BoxSpec) -> (),
  -- The node's own shaped text, for a text kind.
  read text: (Draw, TextSpec) -> (),
  -- An image filling a box in node coordinates; nil draws over the node's bounds.
  read image: (Draw, Rect?, ImageSpec) -> (),
  -- A straight line with round ends between two points in node coordinates, such as a graph's edge.
  read line: (Draw, number, number, number, number, LineSpec) -> (),
  -- Three-dimensional content above a box in node coordinates; nil uses the node's bounds.
  read volume: (Draw, Rect?, VolumeSpec) -> (),
}

export type LineSpec = {
  read width: number,
  read color: Color,
  read offset: number?,
}

export type Visual = (node: Node, draw: Draw, base: (Node, Draw) -> ()) -> ()

-- Positions are in the target node's coordinates.
export type Event =
  { read kind: 'hover-enter' }
  | { read kind: 'hover-leave' }
  -- Source tells a ray press from a fingertip, since an opener acts on a ray press but on a touch release.
  | { read kind: 'press', read x: number, read y: number, read source: ('ray' | 'touch')? }
  | { read kind: 'release', read x: number, read y: number, read inside: boolean }
  | { read kind: 'activate' }
  | { read kind: 'cancel', read reason: string }
  | { read kind: 'drag-start', read x: number, read y: number }
  | { read kind: 'drag', read x: number, read y: number, read dx: number, read dy: number }
  | { read kind: 'drag-end', read x: number, read y: number }
  -- A scroll carries the pointer's position in the receiving node, so a canvas can zoom about it.
  | { read kind: 'scroll', read dx: number, read dy: number, read x: number, read y: number }
  | { read kind: 'change', read key: string?, read value: any }
  -- Keys and committed text reach the panel's focused node and bubble to its ancestors. Source is 'controller' for
  -- traversal from a controller, which value controls handle only while engaged.
  | {
    read kind: 'key',
    read code: number,
    read modifiers: { read [number]: string },
    read isRepeat: boolean,
    read source: ('physical' | 'virtual' | 'controller')?,
  }
  | { read kind: 'text', read text: string }

export type EventHandler = (node: Node, event: Event, base: (Node, Event) -> ()) -> ()

-- Container kinds size and lay out their children through a style; text kinds are measured natively.
export type Layout =
  {
    read kind: 'container',
    read style: ((props: Props, theme: Theme, state: { read [string]: any }) -> lunette.LayoutStyle)?,
  }
  | {
    read kind: 'text',
    read text: (props: Props, theme: Theme) -> string,
    read style: ((props: Props, theme: Theme) -> lunette.LayoutStyle)?,
    read textStyle: (props: Props, theme: Theme) -> lunette.LayoutTextStyle,
  }

-- The bend the panel is drawn at: the curve it was given, clamped by the shared half-turn limit, and the axis. The curve
-- and the size are in the metres of the panel's surface, which include its scale.
export type Bend = {
  read curve: number,
  read axis: number,
  read width: number,
  read height: number,
}

-- Actions are plain functions, so a composite's callbacks can close over them. The property actions read and write
-- the panel the node is in; a commit notifies the properties listeners, and a preview does not.
export type Actions = {
  read setState: ({ [string]: any } | ({ read [string]: any }) -> { [string]: any }) -> (),
  read emit: (string, ...any) -> (),
  read bend: () -> Bend,
  -- The stored curve and axis before the half-turn clamp, so a control can restore exactly what it found.
  read curve: () -> number,
  read curveAxis: () -> number,
  read setCurve: (number, number?, boolean?) -> (),
  read locked: () -> boolean,
  read setLocked: (boolean, boolean?) -> (),
  read transformLocked: () -> boolean,
  read setTransformLocked: (boolean, boolean?) -> (),
  -- Whether the transform lock can apply: a dialog or follow panel has no placement a grab can move.
  read transformAvailable: () -> boolean,
  -- The surface that the node's panel offers for pointing, or nil once the panel is destroyed.
  read surface: () -> vocabulary.Surface?,
}

export type Role =
  'button'
  | 'checkbox'
  | 'switch'
  | 'radio'
  | 'radiogroup'
  | 'slider'
  | 'textbox'
  | 'combobox'
  | 'menu'
  | 'menuitem'
  | 'list'
  | 'listitem'
  | 'table'
  | 'row'
  | 'tab'
  | 'tablist'
  | 'link'
  | 'heading'
  | 'text'
  | 'image'
  | 'progressbar'
  | 'dialog'
  | 'alert'
  | 'group'
  | 'scrollbar'

export type Semantics = {
  read name: string?,
  read value: (string | number)?,
  read min: number?,
  read max: number?,
  read checked: boolean?,
  read selected: boolean?,
  read expanded: boolean?,
  read disabled: boolean?,
}

export type KindRegistration = {
  read name: string,
  read version: { read major: number, read minor: number }?,
  read layout: Layout?,
  read visuals: { read [number]: string }?,
  read event: EventHandler?,
  -- An elevation token name, or metres above the parent's surface.
  read elevation: (string | number | (props: Props, theme: Theme) -> number)?,
  -- The host lifts the node on hover and presses it in on press.
  read response: { read lift: boolean?, read travel: boolean? }?,
  -- 'text' takes session focus when pressed, so typing goes to the node; 'pointer' becomes the panel's focused node
  -- when pressed; 'none', the default, never takes focus.
  read focus: ('text' | 'pointer' | 'none')?,
  -- A value control that traversal engages before directions adjust its value.
  read engage: boolean?,
  -- Transitions when a node appears and when it is removed. An exiting node fades out at its last position.
  read motion: { read enter: ('fade' | 'none')?, read exit: ('fade' | 'none')? }?,
  -- An object schema for the kind's props. The host validates each element's props against it when they change and
  -- reports unknown or invalid props against the kind's owner; the node still renders with the props it was given.
  read props: { read parse: (unknown, string?) -> any }?,
  -- The node's role from the closed set, and its accessible name, value, range, and states.
  read role: Role?,
  read semantics: ((props: Props, state: { read [string]: any }) -> Semantics)?,
  -- Whether the node is a hit target, and the drags it claims.
  read interactive: ((props: Props) -> boolean)?,
  read claims: { read drag: ('x' | 'y' | 'both')? }?,
  -- Children are clipped to the node's bounds.
  read clip: boolean?,
  -- A trigger press on the node where no hit target lies grabs its panel, as a titlebar does. It applies to a panel
  -- that is grabbable.
  read handle: boolean?,
  read state: { read [string]: any }?,
  -- A composite kind expands into other elements instead of drawing. An override's expansion receives the
  -- expansion beneath it as `base`.
  read expand: Expand?,
  -- A node that stays usable while its panel's input lock is on, such as a panel's own header band. Content is
  -- locked; a header that carries the Settings control must stay reachable, or the panel could not be unlocked.
  read lockFree: boolean?,
}

export type Expand = (
  props: Props,
  children: { read [number]: Element },
  state: { read [string]: any },
  actions: Actions,
  base: Expand?
) -> Child

-- An element constructor takes one table: named fields are props, array entries are children.
export type Constructor = (props: { [any]: any }?) -> Element

export type Adapter = {
  read render: () -> (),
  read unmount: (() -> ())?,
}

export type Mount = {
  read bind: (Mount, Adapter) -> (),
  read schedule: (Mount) -> (),
  -- Reconciles the mount point's content against a whole element tree. Only valid inside `render`.
  read submit: (Mount, Element?) -> (),
  read committed: (Mount) -> boolean,
}

-- A kind's or an outlet's interface version. A minor version adds only optional fields, and a major version changes
-- or removes them.
export type Version = { read major: number, read minor: number }

-- The object schema of an outlet's props, from `@lunette-plugin/schema`.
export type OutletSchema = { read parse: (unknown, string?) -> any, read inspect: () -> any }

-- What an outlet's ordering function compares: the definition name of the plugin that contributed.
export type OutletEntry = { read contributor: string }

-- A named, typed point in a tree where other plugins contribute subtrees. `uiHost.outlet` declares one, and a tree
-- places it with the host's outlet kind, 'lunette/outlet', whose props are `outlet`, `props`, which the host
-- validates against the outlet's schema and passes to every contribution, and `maxHeight`, the metres each
-- contribution may take before it is clipped. Each placement is a separate instance, so every contribution renders
-- once for each placement, with separate state and effects. Contributions render in the outlet's order: its `order`
-- function, which answers whether the first entry goes before the second, or the contributors' names, so a reload
-- does not move them. An attributed outlet draws each contribution in a host-drawn frame that names the contributing
-- plugin and clips the contribution.
export type Outlet<S> = {
  read name: string,
  read version: Version,
  read props: S,
  read attributed: boolean,
  read order: ((OutletEntry, OutletEntry) -> boolean)?,
}

export type OutletSpec<S> = {
  read name: string,
  read version: Version,
  read props: S,
  read attributed: boolean?,
  read order: ((OutletEntry, OutletEntry) -> boolean)?,
}

-- One placement's mount point for a contribution: a mount point whose props are the placement's. The host schedules
-- it when the placement's props change.
export type OutletMount = Mount & { read props: (Mount) -> Props }

export type Contribution = {
  -- The outlet version the contribution is built against: the contributed outlet's version when omitted. The host
  -- accepts it at a placement of the same major version and an equal or higher minor version.
  read version: Version?,
  -- Binds the mount point of one placement of the outlet. The host calls it once for each placement, and calls the
  -- adapter's `unmount` when the placement or the contribution ends.
  read bind: (OutletMount) -> (),
}

-- A place relative to the head: metres ahead of it along the ground, and metres below eye level. The panel leans back or
-- forward to face the head. `side` then moves it that many metres to the right within its own plane, so panels that open
-- at one distance and drop stand beside each other.
export type Opening = { read distance: number, read drop: number, read side: number? }

export type OpenReason = 'explicit' | 'restore'
export type RemovalReason = 'explicit' | 'owner-ended'

export type PanelOptions = {
  read name: string,
  -- A non-empty key unique among this entry's live panels. The host scopes it to the creator's root entry id.
  read persistenceKey: string?,
  -- Excludes the panel from workspace membership independently of whether it is essential.
  read workspaceExcluded: boolean?,
  -- An omitted reason is explicit. Startup restoration does not request reassignment to the active workspace.
  read openReason: OpenReason?,
  -- Fixed sizes in metres; a content-sized panel takes its content's size, up to these when given.
  read width: number?,
  read height: number?,
  read size: ('fixed' | 'content')?,
  -- A world panel without a pose opens ahead of the head, at the host's `distance` or before what stands nearer, and
  -- stays there until it is moved. A grabbable world panel that a grab left somewhere in an earlier session opens there
  -- instead.
  read pose: Mat4?,
  -- Where a world panel without a pose opens instead of straight ahead.
  read opens: Opening?,
  read grabbable: boolean?,
  -- A panel created hidden shows when setVisible is called.
  read visible: boolean?,
  -- Runs when Escape, or a controller's upper face button, backs out of the panel while it has the keys and no control is
  -- engaged and no overlay is open, for a panel that closes then. Without it, backing out clears the panel's focus.
  read onDismiss: (() -> ())?,
  -- 'world' stays where it is put; 'follow' lazily follows the head, as toasts do; 'dialog' floats in front of its
  -- parent panel, or in front of the head without one, and is modal.
  read presentation: ('world' | 'follow' | 'dialog' | 'attach')?,
  -- Bends the panel as a cylinder of radius 1 / |curve| metres: towards the viewer when positive, and away when negative,
  -- as a band wraps a wrist. Zero is flat. The arc wraps at most half a turn either side of the centre line, and a
  -- tighter curve is drawn and hit at that limit. The metres are those of the layout, as the panel's width is, so a
  -- scale keeps the bend; the panel's surface reports the curve in the metres that the scale gives.
  read curve: number?,
  -- Radians the cylinder's axis turns anticlockwise from the panel's vertical; zero bends the panel's width.
  read curveAxis: number?,
  -- The panel's content takes no input while the input lock is on; a node marked lockFree still does.
  read locked: boolean?,
  -- The pointer grab path refuses to move or resize the panel; its owner still poses and sizes it.
  read transformLocked: boolean?,
  -- An attached panel sits below the bottom edge of a surface, such as a window panel, is at least as wide as it,
  -- growing to fit content that needs more, and moves it when grabbed; `gap` is metres between the two.
  read target: vocabulary.Surface?,
  read gap: number?,
  read parent: Panel?,
  -- A dialog blocks presses on its parent panel, or on every other toolkit panel when it is session-modal.
  read modality: ('panel' | 'session')?,
  -- An essential panel, such as the wrist menu, stays shown while panels are hidden together. Its overlays and
  -- dialogs are essential with it.
  read essential: boolean?,
  -- A panel the user types with, such as a virtual keyboard. A press on it does not dismiss the overlays of other
  -- panels, and dialogs do not block it, because it types into them.
  read inputMethod: boolean?,
  -- A panel beside what the user works in, such as a notification or the wrist gauntlet. The mouse moving over it leaves
  -- keyboard focus where it is, as over an input method.
  read passive: boolean?,
}

export type Panel = {
  read kind: 'toolkit',
  read name: string,
  read persistenceKey: string?,
  -- Attachments and parented dialogs always follow their target instead of joining independently.
  read workspaceExcluded: boolean,
  read dead: boolean,
  -- The panel is withdrawn from input. It can still be fading out.
  read hidden: boolean,
  read root: Mount,
  read pose: (Panel) -> Mat4,
  read setPose: (Panel, Mat4) -> (),
  read size: (Panel) -> (number, number),
  read setVisible: (Panel, boolean) -> (),
  -- Gives the panel the keys without focusing a control or showing the virtual keyboard, and answers whether it has them.
  -- Traversal then starts at its first control. A panel that does not show yet takes none.
  read takeKeys: (Panel) -> boolean,
  -- Announces an explicit open or reopen without changing the owner's visibility or any hide effect.
  read requestOpen: (Panel) -> (),
  -- Fades a visible panel toward an opacity from 0 to 1 with the theme's motion, or at once under reduced motion. A
  -- panel that is fading out, or that is nearly transparent, takes no pointer, touch, or focus input.
  read setOpacity: (Panel, number) -> (),
  read curve: (Panel) -> number,
  read curveAxis: (Panel) -> number,
  -- Sets the curve, and the axis when given. A commit, the default, notifies the properties listeners; a preview
  -- does not.
  read setCurve: (Panel, number, number?, boolean?) -> (),
  read locked: (Panel) -> boolean,
  read setLocked: (Panel, boolean, boolean?) -> (),
  read transformLocked: (Panel) -> boolean,
  read setTransformLocked: (Panel, boolean, boolean?) -> (),
  read grabbable: (Panel) -> boolean,
  -- The same surface for the lifetime of the panel, including while hidden. Returns nil after destruction.
  read surface: (Panel) -> vocabulary.Surface?,
  -- The shared value the properties store saves and restores.
  read properties: (Panel) -> panelProperties.PanelProperties,
  -- Sets a fixed panel's size, or a content-sized panel's maximum, in metres.
  read setSize: (Panel, number?, number?) -> (),
  -- Whether the grip and a header's trigger drag move a world or attached panel.
  read setGrabbable: (Panel, boolean) -> (),
  -- Sets the gap in metres between an attached panel and its target.
  read setGap: (Panel, number) -> (),
  -- Scales an attached panel, which starts at a scale of one. It stays as wide as its target, so its layout gets wider
  -- or narrower instead. The gap does not scale. A panel of another presentation scales through its surface.
  read setScale: (Panel, number) -> (),
  -- Sets or clears the name placement memory remembers the panel by. A grabbable world panel starts with its own name.
  read setPlacementKey: (Panel, string?) -> (),
  read destroy: (Panel) -> (),
  -- The live node with this key path, such as 'controls/enabled', for tests and inspection.
  read find: (Panel, string) -> Node?,
}

export type Service = {
  read newPanel: (Service, Owner, PanelOptions) -> Panel,
  -- The live top-level panels and their creation options. Overlay panels have no handle and are excluded.
  read panels: (Service) -> { PanelEntry },
  read onPanelAdded: (Service, Owner, PanelAddedListener) -> plugin.Effect,
  read onPanelRemoved: (Service, Owner, PanelRemovedListener) -> plugin.Effect,
  read onPanelOpened: (Service, Owner, PanelOpenedListener) -> plugin.Effect,
  -- Each owner can hide a panel independently. Passing false or disposing its effect releases only its own hide.
  read setPanelHidden: (Service, Owner, Panel, boolean) -> plugin.Effect,
  -- Acquires the same owner-scoped hide by surface identity. Returns nil for a foreign or ended surface.
  read hideSurface: (Service, Owner, vocabulary.Surface) -> plugin.Effect?,
  -- Draws a live panel with the panels attached to it, even while an effect hides it, without changing its placement.
  -- For a surface of another service, it draws only the panels attached to it, such as a window's titlebar. The pose is
  -- in pass coordinates, scale is a positive finite multiplier, and opacity is in [0, 1]. Inherits the pass's depth
  -- state. Returns true when it submits a draw, which it does not for a panel that its owner keeps invisible.
  read drawAt: (Service, vocabulary.Surface, Pass, Mat4, number, number) -> boolean,
  read onPropertiesChanged: (Service, Owner, PropertiesChangedListener) -> plugin.Effect,
  -- Hides every panel that is not essential, including panels made while it holds, until the effect is disposed or
  -- its owner ends. Hidden panels give up their focus and take no input.
  read hidePanels: (Service, Owner) -> plugin.Effect,
  read registerKind: (Service, Owner, KindRegistration) -> Constructor,
  read registerVisual: (Service, Owner, string, Visual) -> plugin.Effect,
  -- Replaces a registered kind under its name for the owner's lifetime. The newest live override is current, fields
  -- it omits keep the previous registration's, and its `event` and `expand` reach the previous ones as `base`. Nodes
  -- of the kind are made again when the current registration changes.
  read overrideKind: (Service, Owner, string, KindRegistration) -> plugin.Effect,
  -- Contributes to an outlet for the owner's lifetime. It raises when the contribution's version is incompatible with
  -- the outlet's, or when another live declaration of the outlet's name and version has a different schema. Errors
  -- the contribution raises are reported against its owner and leave the rest of the tree rendering.
  read contribute: (Service, Owner, Outlet<any>, Contribution) -> plugin.Effect,
  -- Default appearance renders every panel with the base registration of every kind, the base visual of every
  -- visual name, and the base theme, while the accessibility settings still apply. A held chord of both thumbstick
  -- clicks toggles it as well.
  read setDefaultAppearance: (Service, boolean) -> (),
  read defaultAppearance: (Service) -> boolean,
  -- The theme panels draw with: the theme service's current theme, or its base theme in default appearance.
  read theme: (Service) -> Theme,
  -- The accessibility settings the host applies: text scale and high contrast reach the theme, reduced motion snaps
  -- hover lift and press travel, and haptics off silences press feedback.
  read setAccessibility: (Service, AccessibilityOptions) -> (),
  -- Traversal of the panel that holds session focus, for bindings and switch access: a direction, activation,
  -- dismissal, and moving session focus to the next panel. Each answers whether it did anything.
  read navigate: (Service, 'up' | 'down' | 'left' | 'right' | 'next' | 'previous') -> boolean,
  read activate: (Service) -> boolean,
  read dismiss: (Service) -> boolean,
  read nextPanel: (Service) -> boolean,
  -- Panels and their sizes, as the plugin manager and other brokers' inspection show them.
  read inspect: (Service) -> inspection.Snapshot,
  -- Every node with a role, with its id, semantics, box, and states, for tests and assistive plugins. It is separate
  -- from inspect, because a panel that shows inspection would otherwise show its own growing node list.
  read inspectNodes: (Service) -> inspection.Snapshot,
  -- The live node with an id of a panel's name and a key path, such as 'Widget gallery:pages/display', for tests and
  -- inspection.
  read find: (Service, string) -> Node?,
  -- The first live node with a role and an accessible name, searching every panel, as a user who sees the panel
  -- would describe it.
  read findByRole: (Service, Role, string) -> Node?,
}

-- A listener for a top-level panel's arrival. Overlay panels have no public handle and are not announced.
export type PanelAddedListener = {
  read run: (Panel, PanelOptions) -> (),
}

-- A listener for removal. The panel is dead and no longer enumerated when the listener runs.
export type PanelRemovedListener = {
  read run: (Panel, RemovalReason) -> (),
}

-- A listener for an explicit creation (after added) or a call to requestOpen on a live panel.
export type PanelOpenedListener = {
  read run: (Panel) -> (),
}

-- A listener for a committed property change on a top-level panel: a curve or axis commit, or either lock toggle.
export type PropertiesChangedListener = {
  read run: (Panel) -> (),
}

-- A live top-level panel and the options it was made with, which tell whether its owner gave a property or left it
-- for the properties store to fill.
export type PanelEntry = {
  read panel: Panel,
  read options: PanelOptions,
}

export type AccessibilityOptions = {
  read textScale: number?,
  read highContrast: boolean?,
  read reducedMotion: boolean?,
  read haptics: boolean?,
}

export type Capability = plugin.Capability<Service>

uiHost.capability = plugin.capability<<Service>> { name = 'lunette/ui-host', version = 9 }

local function highest(list: { [any]: any }): number
  local count = 0
  for index in list do
    if type(index) == 'number' and index > count then
      count = index
    end
  end
  return count
end

-- Positional slots start with '#', which a key cannot contain, so a slot never collides with a key.
local function flatten(child: any, into: { Element }, slots: { string }, position: string): ()
  if child == nil or child == false then
    return
  end
  assert(type(child) == 'table', 'ui: a child is an element, an array of elements, nil, or false')
  if child.kind ~= nil then
    into[#into + 1] = child
    slots[#slots + 1] = child.key or position
    return
  end
  for index = 1, highest(child) do
    flatten(child[index], into, slots, position .. ':' .. index)
  end
end

-- Builds an element for a kind. Array entries of `props` are children; `key` and `ref` are taken out of the props.
function uiHost.element(kind: string, props: { [any]: any }?): Element
  local fields: { [string]: any } = {}
  local children: { Element } = {}
  local slots: { string } = {}
  local key: string? = nil
  local ref: Ref? = nil
  if props then
    for name, value in props do
      if name == 'key' then
        key = tostring(value)
      elseif name == 'ref' then
        ref = value
      elseif type(name) == 'string' then
        fields[name] = value
      end
    end
    for index = 1, highest(props) do
      flatten(props[index], children, slots, '#' .. index)
    end
  end
  if key then
    assert(not string.find(key, '[/:@#]'), `ui: the key '{key}' contains a separator character`)
  end
  return table.freeze {
    kind = kind,
    key = key,
    ref = ref,
    props = table.freeze(fields),
    children = table.freeze(children),
    slots = table.freeze(slots),
  }
end

local OUTLET_FIELDS: { [string]: boolean } =
  { name = true, version = true, props = true, attributed = true, order = true }

local function wholeNumber(value: unknown): boolean
  return type(value) == 'number' and value >= 0 and value == math.floor(value) and value < math.huge
end

-- Declares an outlet. It is a pure function, so a contract module can declare its outlets and be required twice.
function uiHost.outlet<S>(spec: OutletSpec<S>): Outlet<S>
  assert(type(spec) == 'table', 'ui: an outlet declaration is a table')
  for field in spec :: any do
    assert(OUTLET_FIELDS[field], `ui: '{tostring(field)}' is not an outlet field`)
  end
  local name = spec.name
  assert(type(name) == 'string' and name ~= '', 'ui: an outlet has a name')
  local version = spec.version
  assert(
    type(version) == 'table' and wholeNumber(version.major) and wholeNumber(version.minor),
    `ui: the outlet {name} has a version of whole major and minor numbers`
  )
  local props = spec.props :: any
  assert(
    type(props) == 'table' and type(props.parse) == 'function' and type(props.inspect) == 'function',
    `ui: the outlet {name} has a props schema`
  )
  local attributed = spec.attributed
  assert(attributed == nil or type(attributed) == 'boolean', `ui: the outlet {name} is attributed or not`)
  local order = spec.order
  assert(order == nil or type(order) == 'function', `ui: the outlet {name} orders with a function`)
  return table.freeze {
    name = name,
    version = table.freeze { major = version.major, minor = version.minor },
    props = spec.props,
    attributed = attributed == true,
    order = order,
  }
end

-- A key for an arbitrary identifier, such as a plugin id: the separator characters and '%' are percent-encoded,
-- so distinct identifiers give distinct keys.
function uiHost.keyOf(identifier: string): string
  return (
    string.gsub(identifier, '[%%/:@#]', function(character: string): string
      return string.format('%%%02X', string.byte(character))
    end)
  )
end

-- Flattens constructor children into a list of elements and their slots.
function uiHost.children(child: Child): ({ Element }, { string })
  local list: { Element } = {}
  local slots: { string } = {}
  flatten(child, list, slots, '#')
  return list, slots
end

return uiHost
