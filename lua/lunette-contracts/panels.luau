-- The panel registry owns panel lifetimes and owner-scoped visibility overrides.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local vocabulary = require '@lunette-contracts/vocabulary'

local panels = {}

export type Owner = plugin.Owner
export type Surface = vocabulary.Surface
export type Source = lunette.Textured
export type Kind = 'window' | 'monitor'

-- One of `width` and `height` sets the size in metres and keeps the content size; the panel keeps that dimension and
-- the other follows the content's aspect. Both fix the panel at that size whatever its content. A window panel can also
-- request a content size in logical pixels, which puts it at the density that `width` gives, or `height` without a
-- width, so its size in metres follows its content in both dimensions.
export type Options = {
  -- Only a creator can opt its panel out of workspace membership.
  read workspaceExcluded: boolean?,
  -- A launcher can request the workspace of its first window.
  read workspaceTarget: string?,
  -- An automatic opening can restore membership instead of joining the active workspace.
  read workspaceRestore: boolean?,
  -- This panel can return on its own at the next startup.
  read workspaceReturns: boolean?,
  read pose: Mat4?,
  read width: number?,
  read height: number?,
  read contentWidth: number?,
  read contentHeight: number?,
  read priority: number?,
  read title: string?,
  read chrome: boolean?,
  read locked: boolean?,
  -- A signed curve, and the axis in radians it bends about. A tilted or negative panel draws in the scene.
  read curve: number?,
  read curveAxis: number?,
  -- Transform lock: the pointer grab path refuses to move or resize the panel. Its owner still poses and sizes it.
  read transformLocked: boolean?,
}

-- What a panel has asked its client for: the content size, and the size in metres and the pose that go with it.
export type Awaited = {
  read contentWidth: number,
  read contentHeight: number,
  read width: number,
  read height: number,
  read pose: Mat4,
}

type PanelFields = {
  read workspaceExcluded: boolean,
  read workspaceTarget: string?,
  read workspaceRestore: boolean,
  read workspaceReturns: boolean,
  -- Whether closure or explicit removal, rather than the end of the creation owner, removed the panel.
  read explicitlyRemoved: boolean,
  read attachFrame: ((Surface, Owner, vocabulary.FrameStyle) -> vocabulary.FrameAttachment)?,
  read requestClose: (Surface) -> boolean,
  read pose: Mat4,
  read width: number,
  read height: number,
  -- The content size in logical pixels, nil while the source has none, and whether a requested content size awaits
  -- the client's answer. A resized panel's size in metres follows its content at the density it keeps.
  read contentWidth: number?,
  read contentHeight: number?,
  read resizing: boolean,
  -- Content units per metre across while a content request or a restore holds the panel at a density, and nil while
  -- it keeps a width, a height, or both.
  read density: number?,
  read priority: number,
  read title: string?,
  read chrome: boolean,
  read curve: number,
  read curveAxis: number,
  -- Whether the creator gave the property, so the properties store fills only what it omitted.
  read curveExplicit: boolean,
  read curveAxisExplicit: boolean,
  read hidden: boolean,
  read locked: boolean,
  read lockedExplicit: boolean,
  read transformLocked: boolean,
  read transformLockedExplicit: boolean,
  read highlighted: boolean,
  read granted: boolean,
  read dead: boolean,
  read sink: (Surface) -> lunette.Sink?,
  read raycast: (Surface, vector, vector, boolean?) -> (number?, number?, number?),
  read setPose: (Surface, Mat4) -> (),
  read setSize: (Surface, number?, number?) -> (),
  -- A window panel requests a content size within its client's size hints, and a monitor mirror has neither, because
  -- its content size is fixed. `vocabulary.Surface` states both.
  read setContentSize: ((Surface, number, number, number?, vocabulary.Anchor?) -> ())?,
  read contentLimits: ((Surface) -> vocabulary.ContentLimits)?,
  read abandonResize: ((Surface) -> ())?,
  -- What the panel waits for while `resizing`, or nil.
  read awaited: (Panel) -> Awaited?,
  -- How many times larger the panel shows its content than a panel at its usual size does, which is the density that
  -- windows open at, or the width that a mirror opened at. A scale changes it, and a resize does not.
  read magnification: (Panel) -> number,
  -- Sets the curve and, when given, the axis. A commit notifies listeners, and a preview does not. Answers whether
  -- anything changed.
  read setCurve: (Panel, number, number?, boolean?) -> boolean,
  -- Takes the seconds since the last update.
  read update: (Panel, number?) -> (),
  read draw: (Panel, Pass) -> (),
  read setHidden: (Panel, Owner, boolean) -> plugin.Effect,
  -- A hide does not displace or get displaced by another owner's visibility override.
  read hide: (Panel, Owner) -> plugin.Effect,
  read setLocked: (Panel, Owner, boolean) -> boolean,
  read setTransformLocked: (Panel, Owner, boolean) -> boolean,
  -- Requests window closure or dismisses and removes a monitor panel; the caller must be live.
  read close: (Panel, Owner) -> boolean,
  read destroy: (Panel, Owner) -> boolean,
}

export type WindowPanel = PanelFields & { read kind: 'window', read source: lunette.Window }
export type MonitorPanel = PanelFields & { read kind: 'monitor', read source: lunette.Monitor }
export type Panel =
  PanelFields
  & ({ read kind: 'window', read source: lunette.Window } | { read kind: 'monitor', read source: lunette.Monitor })
export type PanelCallback = (Panel) -> ()

-- A removed listener can filter notifications by panel.
export type AddedListener = {
  read run: PanelCallback,
}

export type RemovedListener = {
  read panel: Panel?,
  read run: PanelCallback,
}

local inspection = require '@lunette-contracts/inspection'

export type Service = {
  read inspect: (Service) -> inspection.Snapshot,
  read fromWindow: (Service, Owner, lunette.Window, Options?) -> WindowPanel,
  read fromMonitor: (Service, Owner, lunette.Monitor, Options?) -> MonitorPanel,
  read all: (Service) -> { Panel },
  read forSource: (Service, Source) -> Panel?,
  -- Takes the seconds since the last update.
  read update: (Service, number?) -> (),
  read draw: (Service, Pass) -> (),
  -- Draws a live panel, even if hidden, without layers or placement changes. The pose is in pass coordinates,
  -- scale is a positive finite multiplier, and opacity is in [0, 1]. Inherits the pass's depth state.
  -- Returns true when it submits a draw, including a placeholder when the source has no texture.
  read drawAt: (Service, vocabulary.Surface, Pass, Mat4, number, number) -> boolean,
  read isInputLocked: (Service, lunette.Sink) -> boolean,
  read onLockChanged: (Service, Owner, AddedListener) -> plugin.Effect,
  read onCurveChanged: (Service, Owner, AddedListener) -> plugin.Effect,
  read onTransformLockChanged: (Service, Owner, AddedListener) -> plugin.Effect,
  -- Runs when a panel is hidden or shown again, such as by a workspace switch or the hide panels action.
  read onHiddenChanged: (Service, Owner, AddedListener) -> plugin.Effect,
  read onAdded: (Service, Owner, AddedListener) -> plugin.Effect,
  read onRemoved: (Service, Owner, RemovedListener) -> plugin.Effect,
}

export type Capability = plugin.Capability<Service>

local capability = plugin.capability<<Service>> { name = 'lunette/panels', version = 13 }

panels.capability = capability

return panels
