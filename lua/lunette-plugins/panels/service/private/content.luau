-- A panel's content size and the density that relates it to the size in metres: the size that the source reports, the
-- size in metres that the creator, an owner, or a scale sets, and the content size that a window panel asks of its
-- client and follows once the client commits, with the pose that an anchored request gives each size.

local lunette = require '@lunette'
local panels = require '@lunette-contracts/panels'
local vocabulary = require '@lunette-contracts/vocabulary'
local curved = require '@lunette-plugins/graphics/curved-surface'

local content = {}

-- A content size asked of the client, and the width in metres that it takes once the client commits it.
export type Request = { read width: number, read height: number, read metres: number? }

-- How the size in metres follows the content. A width or a height keeps that dimension, which the creator or an owner
-- gave, and the other follows the content's aspect, so a client that resizes itself keeps the panel's footprint. A
-- fixed panel keeps both dimensions. A panel at a density, which a content request puts it at, follows the content in
-- both dimensions, so a resize keeps the size of one content unit.
export type SizeAxis = 'width' | 'height' | 'fixed' | 'density'

-- How long, in seconds, a request's anchor outlasts the client's answer. A client can answer with the size that it had
-- and draw the new one a few frames later, while a size that it takes later than this is its own.
local ANCHOR_REST = 2

type Source =
  { read kind: 'window', read source: lunette.Window }
  | { read kind: 'monitor', read source: lunette.Monitor }

type SizedFields = {
  read dead: boolean,
  read pose: Mat4,
  read curve: number,
  width: number,
  height: number,
  sizeAxis: SizeAxis,
  sourceAspect: number,
  -- Content units per metre across, at a density.
  density: number?,
  -- The width in metres that the panel opened at, before an owner or a scale changed it.
  openedWidth: number,
  -- The content size that the size in metres was last computed from.
  seenWidth: number?,
  seenHeight: number?,
  contentWidth: number?,
  contentHeight: number?,
  -- The content size last asked of a window's client, until the client answers it, a new size in metres replaces it,
  -- or the interaction service stops waiting for it.
  requested: Request?,
  resizing: boolean,
  -- What places the panel at each size that its client commits, and the seconds since the client answered. The panel
  -- drops it once something else poses, sizes, or bends the panel, or some time after the answer.
  anchor: vocabulary.Anchor?,
  anchorRest: number,
  read host: { read settings: { read aspect: number, read density: number } },
}

export type Sized = SizedFields & Source

function content.sourceSize(target: Sized): (number?, number?)
  local source: lunette.Textured = target.source
  if source.dead then
    return nil, nil
  end
  return source.width, source.height
end

function content.sourceAspect(target: Sized): number
  if target.kind == 'monitor' then
    local width, height = target.source.logicalWidth, target.source.logicalHeight
    if width and height and width > 0 and height > 0 then
      return width / height
    end
  end
  local width, height = content.sourceSize(target)
  if width and height and width > 0 and height > 0 then
    return width / height
  end
  return target.host.settings.aspect
end

-- The content size in logical units: a window's committed surface size, which a change of its buffer scale leaves
-- alone, or a monitor's logical size. Nil while the source reports none.
function content.size(target: Sized): (number?, number?)
  local width, height
  if target.kind == 'monitor' then
    width, height = target.source.logicalWidth, target.source.logicalHeight
    if not (width and height and width > 0 and height > 0) then
      width, height = content.sourceSize(target)
    end
  else
    width, height = content.sourceSize(target)
  end
  if vocabulary.positiveSize(width) and vocabulary.positiveSize(height) then
    return width, height
  end
  return nil, nil
end

-- How many times larger the panel shows its content than a panel at its usual size does. A window's usual size is the
-- density that windows open at, so a resize at a constant density leaves this alone, and a window has the same answer
-- after a restart, whatever size it opened at. Mirrors share no density, because each shows a whole monitor at the width
-- that its creator chose, so a mirror's usual size is that width.
function content.magnification(target: Sized): number
  if target.kind == 'monitor' then
    return target.width / target.openedWidth
  end
  -- The content size that the size in metres was computed from, rather than one that the client has since committed.
  local width = target.contentWidth
  return if width then target.width * target.host.settings.density / width else 1
end

-- Sets the size in metres from the creator, an owner, or a scale. Both dimensions fix the panel. One dimension keeps
-- the content size: a panel at a density takes the density that the dimension gives, and another panel keeps that
-- dimension while the other follows the content's aspect. The given dimension is kept exactly, and the panel stops
-- waiting for a content size it requested.
function content.resize(target: Sized, width: number?, height: number?)
  if not width and not height then
    error 'panels: a size needs a width, a height, or both'
  end
  if
    (width ~= nil and not vocabulary.positiveSize(width)) or (height ~= nil and not vocabulary.positiveSize(height))
  then
    error(`panels: a panel is at least as large as nothing, and {width}x{height} is not`, 3)
  end
  content.abandon(target)
  target.anchor = nil
  local aspect = content.sourceAspect(target)
  target.sourceAspect = aspect
  if width and height then
    target.width, target.height = width, height
    target.sizeAxis, target.density = 'fixed', nil
    return
  end
  local contentWidth, contentHeight = content.size(target)
  if target.sizeAxis == 'density' and contentWidth and contentHeight then
    local density = if width then contentWidth / width else contentHeight / (height :: number)
    target.density = density
    target.seenWidth, target.seenHeight = contentWidth, contentHeight
    target.width = width or contentWidth / density
    target.height = height or contentHeight / density
    return
  end
  target.sizeAxis, target.density = if width then 'width' else 'height', nil
  target.width = width or (height :: number) * aspect
  target.height = height or (width :: number) / aspect
end

-- Keeps a panel that keeps one dimension in step with its content's aspect.
function content.followAspect(target: Sized): ()
  local aspect = content.sourceAspect(target)
  if aspect == target.sourceAspect then
    return
  end
  target.sourceAspect = aspect
  if target.sizeAxis == 'width' then
    target.height = target.width / aspect
  elseif target.sizeAxis == 'height' then
    target.width = target.height * aspect
  end
end

-- The content sizes a window's client is asked for: the limits that the compositor holds a request within, in whole
-- logical pixels.
function content.limits(target: Sized): vocabulary.ContentLimits
  local source: Source = target
  local minWidth, minHeight, maxWidth, maxHeight = 1, 1, math.huge, math.huge
  if source.kind == 'window' then
    local window = source.source
    minWidth, minHeight = window.minWidth or 1, window.minHeight or 1
    maxWidth, maxHeight = window.maxWidth or math.huge, window.maxHeight or math.huge
  end
  return table.freeze {
    minWidth = minWidth,
    minHeight = minHeight,
    maxWidth = maxWidth,
    maxHeight = maxHeight,
    whole = true,
  }
end

-- Asks a window's client for a content size in whole logical pixels within its size hints and puts the panel at a
-- density, so its size in metres follows the size the client commits. `metres` sets the density from the requested
-- width; otherwise the panel keeps the density of its current width. `anchor` places the panel at the sizes that follow,
-- and without one the panel keeps its pose.
function content.request(target: Sized, width: number, height: number, metres: number?, anchor: vocabulary.Anchor?): ()
  if not vocabulary.positiveSize(width) or not vocabulary.positiveSize(height) then
    error(`panels: a content size is positive and finite, and {width}x{height} is not`, 3)
  end
  if metres ~= nil and not vocabulary.positiveSize(metres) then
    error(`panels: a width in metres is positive and finite, not {metres}`, 3)
  end
  local source: Source = target
  if source.kind ~= 'window' then
    error('panels: a monitor mirror has a fixed content size', 3)
  end
  if target.dead or source.source.dead then
    return
  end
  local limits = content.limits(target)
  local wanted = math.clamp(math.round(width), limits.minWidth, limits.maxWidth)
  local high = math.clamp(math.round(height), limits.minHeight, limits.maxHeight)
  if metres then
    -- The density is the one the caller asked for, even where the client's hints change the size.
    target.density = width / metres
  elseif target.sizeAxis ~= 'density' or target.density == nil then
    target.density = ((content.size(target)) or wanted) / target.width
  end
  target.sizeAxis = 'density'
  -- The size in metres is computed again from the content at the density, now or once the content has a size.
  target.seenWidth, target.seenHeight = nil, nil
  local request: Request =
    table.freeze { width = wanted, height = high, metres = if metres then metres * wanted / width else nil }
  target.requested = request
  target.resizing = true
  target.anchor, target.anchorRest = anchor, 0
  source.source:resize(wanted, high)
  content.follow(target)
end

-- Whether a window's client has yet to answer the last size requested of it.
local function configuring(target: Sized): boolean
  local source: Source = target
  return source.kind == 'window' and not source.source.dead and source.source.configuring
end

-- Stops waiting for the requested content size, as a new size in metres does, and as the interaction service asks once
-- its resize deadline passes, so a client that never answers stops holding the panel's resizes. The panel still
-- follows whatever the client commits later at its density and its anchor.
function content.abandon(target: Sized): ()
  target.requested, target.resizing = nil, false
end

-- Publishes the content size, settles a request once the client answers it with a commit, whatever size that commit
-- carries, and keeps a panel at a density in step with its content. A request's width in metres applies exactly when
-- the size it asked for arrives, so the state a session restores reads back unchanged; another size takes the size in
-- metres that the density gives it. A panel has the width that a request gives while it waits, whatever size the client
-- shows meanwhile, so a change of content size alone does not make it shrink and grow again. An anchored panel takes the
-- pose that belongs to a new content size with that size, and an answer that changes no size leaves the pose alone.
function content.follow(target: Sized): ()
  local contentWidth, contentHeight = content.size(target)
  local committed = contentWidth ~= target.contentWidth or contentHeight ~= target.contentHeight
  target.contentWidth, target.contentHeight = contentWidth, contentHeight
  local request = target.requested
  local waiting = request ~= nil and configuring(target)
  if request and not waiting then
    content.abandon(target)
    target.seenWidth, target.seenHeight = nil, nil
  end
  local density = target.density
  if target.sizeAxis ~= 'density' or density == nil or not contentWidth or not contentHeight then
    return
  end
  if contentWidth == target.seenWidth and contentHeight == target.seenHeight then
    return
  end
  target.seenWidth, target.seenHeight = contentWidth, contentHeight
  local metres = if request and (waiting or (contentWidth == request.width and contentHeight == request.height))
    then request.metres
    else nil
  if metres then
    target.width, target.height = metres, contentHeight * metres / contentWidth
  else
    target.width, target.height = contentWidth / density, contentHeight / density
  end
  local anchor = target.anchor
  if anchor and committed then
    target.pose:set(curved.anchored(anchor, target.width, target.height, target.curve))
  end
end

-- Counts the seconds since the client answered an anchored request, and ends the anchor once they are over.
function content.rest(target: Sized, dt: number): ()
  if target.anchor and not configuring(target) then
    target.anchorRest += dt
    if target.anchorRest >= ANCHOR_REST then
      target.anchor = nil
    end
  end
end

-- What the panel has asked its client for, with the size in metres and the pose that it takes if the client commits
-- exactly that, or nil while it waits for nothing.
function content.awaited(target: Sized): panels.Awaited?
  local request, density = target.requested, target.density
  if request == nil or density == nil then
    return nil
  end
  local width = request.metres or request.width / density
  local height = request.height * width / request.width
  local anchor = target.anchor
  return table.freeze {
    contentWidth = request.width,
    contentHeight = request.height,
    width = width,
    height = height,
    pose = if anchor then curved.anchored(anchor, width, height, target.curve) else lovr.math.newMat4(target.pose),
  }
end

return content
