-- A panel reaches its activation through its host, which keeps provider state activation-scoped.

local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contracts = require '@lunette-contracts/panels'
local layer = require './layer'
local shape = require './shape'
local drawing = require './draw'
local passState = require '@lunette-plugins/graphics/pass-state'
local cleanup = require '@lunette-plugins/lifecycle/cleanup'
local appearance = require './appearance'
local vocabulary = require '@lunette-contracts/vocabulary'
local frame = require './frame'
local silhouette = require './silhouette'
local children = require './children'
local curved = require '@lunette-plugins/graphics/curved-surface'

local panel = {}

export type Owner = contracts.Owner
export type Panel = contracts.Panel
export type Options = contracts.Options

local config = require '../config'

export type Settings = config.Settings

export type Host = {
  read active: () -> boolean,
  -- Raises unless the owner is still a live owner of this activation.
  read checkOwner: (Owner) -> (),
  -- Checks the owner and registers a resource with its lifetime.
  read acquire: (Owner, () -> () -> ()) -> plugin.Effect,
  read settings: Settings,
  read paint: () -> appearance.Paint,
  -- The activation's colour conversion shader for opaque or premultiplied captured content.
  read contentShader: (boolean) -> Shader?,
  -- Called once a panel is dead and its claim released.
  read removed: (State) -> (),
  read lockChanged: (State) -> (),
  read curveChanged: (State) -> (),
  read transformLockChanged: (State) -> (),
  read hiddenChanged: (State) -> (),
  -- Whether the headset composites curved layers, cached once per update.
  read layerCurve: () -> boolean,
  -- A temporary runtime-space pose for a pose in the workspace frame.
  read toRuntime: (Mat4) -> Mat4,
}

type Override = {
  owner: Owner,
  hidden: boolean,
  effect: plugin.Effect?,
}

-- A content size asked of the client, and the width in metres that it takes once the client commits it.
type Request = { read width: number, read height: number, read metres: number? }

type PanelData = {
  pose: Mat4,
  width: number,
  height: number,
  -- The dimension that the creator or the last scale gave in metres. Outside fixed sizing, the size in metres follows
  -- the content at the kept density, and the dimension only chooses where the density comes from before the content
  -- has a size. A fixed panel keeps both dimensions whatever its content.
  sizeAxis: 'width' | 'height' | 'fixed',
  sourceAspect: number,
  -- Content units per metre across, once the content has a size, outside fixed sizing.
  density: number?,
  -- The content size that the size in metres was last computed from.
  seenWidth: number?,
  seenHeight: number?,
  contentWidth: number?,
  contentHeight: number?,
  -- The content size last asked of a window's client, until it commits that size.
  requested: Request?,
  resizing: boolean,
  priority: number,
  title: string?,
  chrome: boolean,
  curve: number,
  curveAxis: number,
  curveExplicit: boolean,
  curveAxisExplicit: boolean,
  hidden: boolean,
  locked: boolean,
  lockedExplicit: boolean,
  transformLocked: boolean,
  transformLockedExplicit: boolean,
  highlighted: boolean,
  granted: boolean,
  dead: boolean,
  claim: layer.Claim?,
  appliedViewport: layer.Viewport?,
  owner: Owner,
  host: Host,
  overrides: { Override },
  mesh: Mesh?,
  meshKey: string?,
  meshCurve: number?,
  meshCurveAxis: number?,
  meshTransform: string?,
  meshCrop: string?,
  outline: drawing.Outline?,
  childMeshes: children.Cache?,
  contour: silhouette.Cache?,
  frame: frame.Record?,
  effect: plugin.Effect?,
}

type PanelMethods = {
  read attachFrame: (vocabulary.Surface, Owner, vocabulary.FrameStyle) -> vocabulary.FrameAttachment,
  read setHighlighted: (vocabulary.Surface, boolean) -> (),
  read setPose: (vocabulary.Surface, Mat4) -> (),
  read setSize: (vocabulary.Surface, number?, number?) -> (),
  read setContentSize: ((vocabulary.Surface, number, number, number?) -> ())?,
  read contentLimits: ((vocabulary.Surface) -> vocabulary.ContentLimits)?,
  read raycast: (vocabulary.Surface, vector, vector, boolean?) -> (number?, number?, number?),
  read sink: (vocabulary.Surface) -> lunette.Sink?,
  read update: (Panel) -> (),
  read draw: (Panel, Pass) -> (),
  read setHidden: (Panel, Owner, boolean) -> plugin.Effect,
  read setLocked: (Panel, Owner, boolean) -> boolean,
  read setCurve: (Panel, number, number?, boolean?) -> boolean,
  read setTransformLocked: (Panel, Owner, boolean) -> boolean,
  read close: (Panel, Owner) -> boolean,
  read destroy: (Panel, Owner) -> boolean,
}
export type Source =
  { read kind: 'window', read source: lunette.Window }
  | { read kind: 'monitor', read source: lunette.Monitor }
export type State = PanelData & PanelMethods & Source

local function checkCurve(curve: unknown, level: number): number
  if type(curve) ~= 'number' or curve ~= curve or math.abs(curve) == math.huge then
    error('panels: a curve is a finite number, not ' .. tostring(curve), level)
  end
  return curve :: number
end

-- The axis is stored canonically, so equivalent angles compare and persist as one value.
local function checkAxis(axis: unknown, level: number): number
  if type(axis) ~= 'number' or axis ~= axis or math.abs(axis) == math.huge then
    error('panels: a curve axis is a finite angle, not ' .. tostring(axis), level)
  end
  return curved.normalizeAxis(axis :: number)
end

function panel.new(host: Host, owner: Owner, source: Source, options: Options?): State
  if source.source == nil then
    error('panels: a panel is over a source, and nil is not one', 4)
  end
  local settings: Options = options or {}
  if settings.locked ~= nil and type(settings.locked) ~= 'boolean' then
    error('panels: locked is a boolean, not a ' .. type(settings.locked), 4)
  end
  if settings.transformLocked ~= nil and type(settings.transformLocked) ~= 'boolean' then
    error('panels: transformLocked is a boolean, not a ' .. type(settings.transformLocked), 4)
  end
  local curve = checkCurve(if settings.curve == nil then 0 else settings.curve, 4)
  local curveAxis = checkAxis(if settings.curveAxis == nil then 0 else settings.curveAxis, 4)
  local created: State
  local exposed: PanelMethods = {
    attachFrame = function(
      _self: vocabulary.Surface,
      caller: Owner,
      style: vocabulary.FrameStyle
    ): vocabulary.FrameAttachment
      return frame.attach(created, caller, style)
    end,
    setHighlighted = function(_self: vocabulary.Surface, value: boolean)
      if not created.dead then
        created.highlighted = value
      end
    end,
    setPose = function(_self: vocabulary.Surface, pose: Mat4)
      created.pose:set(pose)
    end,
    setSize = function(_self: vocabulary.Surface, width: number?, height: number?)
      panel.resize(created, width, height)
    end,
    -- A monitor mirror's content size is fixed, so it scales and does not resize.
    setContentSize = if source.kind == 'window'
      then function(_self: vocabulary.Surface, width: number, height: number, metres: number?)
        panel.request(created, width, height, metres)
      end
      else nil,
    contentLimits = if source.kind == 'window'
      then function(_self: vocabulary.Surface): vocabulary.ContentLimits
        return panel.limits(created)
      end
      else nil,
    raycast = function(
      _self: vocabulary.Surface,
      origin: vector,
      direction: vector,
      backFace: boolean?
    ): (number?, number?, number?)
      if created.dead or created.hidden then
        return nil, nil, nil
      end
      return panel.raycast(created, origin, direction, backFace)
    end,
    sink = function(_self: vocabulary.Surface): lunette.Sink?
      if created.dead or created.source.dead or created.locked then
        return nil
      end
      return created.source.sink
    end,
    update = function(_self: Panel)
      panel.update(created)
    end,
    draw = function(_self: Panel, pass: Pass)
      if created.dead or created.hidden or created.source.dead then
        return
      end
      local paint = host.paint()
      local function current(): boolean
        return host.active() and not created.dead and not created.hidden and not created.source.dead
      end
      local function render(font: Font?): ()
        passState.withRestore(pass, function()
          pass:setShader()
          pass:setMaterial(nil)
          pass:setColor(1, 1, 1, 1)
          if created.granted then
            local previous = created.mesh
            created.mesh, created.meshKey, created.meshCurveAxis = nil, nil, nil
            if previous then
              previous:release()
            end
            if created.chrome then
              drawing.border(created, pass, paint.style)
            else
              drawing.clearOutline(created)
            end
          end
          if created.chrome and font and not (created.frame and created.frame.live) then
            pass:setFont(font)
            drawing.chrome(created, pass, paint.style, font)
          end
          if current() and host.paint() == paint and not created.granted then
            if created.chrome or frame.joined(created.frame) then
              drawing.border(created, pass, paint.style)
            else
              drawing.clearOutline(created)
            end
            drawing.content(created, pass, paint.style, host.contentShader)
          end
        end)
      end
      if created.chrome then
        render(paint.font)
      else
        render(nil)
      end
    end,
    setHidden = function(_self: Panel, caller: Owner, hidden: boolean): plugin.Effect
      if type(hidden) ~= 'boolean' then
        error('panels setHidden: hidden is a boolean, not a ' .. type(hidden), 2)
      end
      return panel.setHidden(created, caller, hidden)
    end,
    setLocked = function(_self: Panel, caller: Owner, locked: boolean): boolean
      if type(locked) ~= 'boolean' then
        error('panels setLocked: locked is a boolean, not a ' .. type(locked), 2)
      end
      host.checkOwner(caller)
      if created.dead or created.source.dead or created.locked == locked then
        return false
      end
      created.locked = locked
      host.lockChanged(created)
      return true
    end,
    setCurve = function(_self: Panel, curve: number, axis: number?, commit: boolean?): boolean
      local value = checkCurve(curve, 2)
      local angle = if axis == nil then created.curveAxis else checkAxis(axis, 2)
      if created.dead then
        return false
      end
      local changed = created.curve ~= value or created.curveAxis ~= angle
      -- A commit notifies even when the value is unchanged; a preview of the same value does nothing.
      if not changed and commit ~= true then
        return false
      end
      created.curve, created.curveAxis = value, angle
      -- The next update re-decides whether the layer or the scene draws the curve.
      if created.claim then
        layer.release(created)
      end
      if commit == true then
        host.curveChanged(created)
      end
      return true
    end,
    setTransformLocked = function(_self: Panel, caller: Owner, locked: boolean): boolean
      if type(locked) ~= 'boolean' then
        error('panels setTransformLocked: transformLocked is a boolean, not a ' .. type(locked), 2)
      end
      host.checkOwner(caller)
      if created.dead or created.source.dead or created.transformLocked == locked then
        return false
      end
      created.transformLocked = locked
      host.transformLockChanged(created)
      return true
    end,
    close = function(_self: Panel, caller: Owner): boolean
      if created.dead or created.source.dead then
        return false
      end
      host.checkOwner(caller)
      if created.kind == 'window' then
        return created.source:close()
      end
      created.source:dismiss()
      return panel.retire(created)
    end,
    destroy = function(_self: Panel, caller: Owner): boolean
      if created.dead then
        return false
      end
      if caller ~= created.owner then
        error('panels: only the owner that created a panel destroys it', 2)
      end
      return panel.retire(created)
    end,
  }
  local metatable = { __index = exposed }
  local pose = settings.pose and lovr.math.newMat4(settings.pose) or lovr.math.newMat4()
  local priority = settings.priority or host.settings.priority
  local chrome = if settings.chrome == nil then host.settings.chrome else settings.chrome
  local target = {
    kind = source.kind,
    source = source.source,
    pose = pose,
    width = 0,
    height = 0,
    sizeAxis = 'fixed',
    sourceAspect = host.settings.aspect,
    density = nil,
    seenWidth = nil,
    seenHeight = nil,
    contentWidth = nil,
    contentHeight = nil,
    requested = nil,
    resizing = false,
    priority = priority,
    title = settings.title,
    chrome = chrome,
    curve = curve,
    curveAxis = curveAxis,
    curveExplicit = settings.curve ~= nil,
    curveAxisExplicit = settings.curveAxis ~= nil,
    hidden = false,
    locked = settings.locked == true,
    lockedExplicit = settings.locked ~= nil,
    transformLocked = settings.transformLocked == true,
    transformLockedExplicit = settings.transformLocked ~= nil,
    highlighted = false,
    granted = false,
    dead = false,
    owner = owner,
    host = host,
    overrides = {},
    contour = silhouette.new(),
  }
  created = (setmetatable(target, metatable) :: unknown) :: State

  local contentWidth, contentHeight = settings.contentWidth, settings.contentHeight
  if (contentWidth == nil) ~= (contentHeight == nil) then
    error('panels: a content size has a width and a height', 4)
  end
  if settings.width or settings.height then
    panel.resize(created, settings.width, settings.height)
  else
    panel.resize(created, nil, host.settings.height)
  end
  if contentWidth and contentHeight then
    if created.kind ~= 'window' then
      error('panels: only a window panel requests a content size', 4)
    end
    -- The density comes from the width, or from the height where only a height is given.
    local height = settings.height
    local metres = settings.width or (if height then height * contentWidth / contentHeight else nil)
    panel.request(created, contentWidth, contentHeight, metres)
  end
  panel.follow(created)
  return created
end

-- Marks a panel dead, releases its claim, mesh, and visibility overrides, and emits the removal event.
-- Returns false when the panel is already dead.
function panel.release(target: State): boolean
  if target.dead then
    return false
  end
  target.dead = true
  target.contour = nil
  local overrides = table.clone(target.overrides)
  table.clear(target.overrides)
  target.hidden = false
  local mesh = target.mesh
  target.mesh, target.meshKey, target.meshCurveAxis = nil, nil, nil
  local operations: { () -> () } = {
    function(): ()
      frame.clear(target)
    end,
    function(): ()
      drawing.clearOutline(target)
    end,
    function(): ()
      drawing.clearChildren(target)
    end,
    function(): ()
      layer.release(target)
    end,
  }
  if mesh then
    operations[#operations + 1] = function(): ()
      mesh:release()
    end
  end
  for _, override in ipairs(overrides) do
    local effect = override.effect
    override.effect = nil
    if effect then
      operations[#operations + 1] = function(): ()
        effect:dispose()
      end
    end
  end
  operations[#operations + 1] = function(): ()
    target.host.removed(target)
  end
  cleanup.run('panels release', operations)
  return true
end

-- Panel release precedes effect disposal. Owner authority remains live during release for removal listeners.
function panel.retire(target: State): boolean
  if target.dead then
    return false
  end
  local effect = target.effect
  target.effect = nil
  local ok, failure = pcall(panel.release, target)
  local disposed, disposalFailure = pcall(function(): ()
    if effect then
      effect:dispose()
    end
  end)
  if not ok then
    error(tostring(failure) .. (if disposed then '' else '; ' .. tostring(disposalFailure)), 0)
  end
  if not disposed then
    error(disposalFailure, 0)
  end
  return true
end

-- The most recent live override decides; with none the panel is shown. Hiding releases the layer claim at
-- once so the compositor does not draw it for another frame.
local function settle(target: State): ()
  local top = target.overrides[#target.overrides]
  local hidden = if top then top.hidden else false
  if target.hidden == hidden then
    return
  end
  target.hidden = hidden
  if hidden then
    layer.release(target)
  end
  target.host.hiddenChanged(target)
end

function panel.setHidden(target: State, caller: Owner, hidden: boolean): plugin.Effect
  -- A moved override becomes the most recent.
  for index, override in ipairs(target.overrides) do
    local effect = override.effect
    if override.owner == caller and effect then
      target.host.checkOwner(caller)
      table.remove(target.overrides, index)
      override.hidden = hidden
      table.insert(target.overrides, override)
      settle(target)
      return effect
    end
  end
  local entry: Override = { owner = caller, hidden = hidden, effect = nil }
  local acquired = target.host.acquire(caller, function(): () -> ()
    if not target.dead then
      table.insert(target.overrides, entry)
      settle(target)
    end
    return function(): ()
      local index = table.find(target.overrides, entry)
      if index then
        table.remove(target.overrides, index)
        settle(target)
      end
    end
  end)
  if not target.dead then
    entry.effect = acquired
  end
  return acquired
end

function panel.sourceSize(target: State): (number?, number?)
  local source: lunette.Textured = target.source
  if source.dead then
    return nil, nil
  end
  return source.width, source.height
end

-- A layer copy takes the window's texture pixel for pixel, so a claim is sized by the texture, which
-- is larger than the window when the client scales it down with a viewport or a buffer scale.
function panel.textureSize(target: State): (number?, number?)
  local described: drawing.Source = target
  if described.kind ~= 'window' or described.source.dead then
    return nil, nil
  end
  local texture = described.source:getTexture()
  if not texture then
    return nil, nil
  end
  local width, height = texture:getDimensions()
  return width, height
end

-- The pixel rectangle of a window's texture that its source crop selects.
local function cropViewport(target: State, textureWidth: number, textureHeight: number): layer.Viewport
  local x, y, width, height = 0, 0, 1, 1
  local described: drawing.Source = target
  if described.kind == 'window' then
    x, y, width, height = described.source:getSourceCrop()
  end
  local left, top = math.round(x * textureWidth), math.round(y * textureHeight)
  return {
    x = left,
    y = top,
    width = math.max(1, math.round((x + width) * textureWidth) - left),
    height = math.max(1, math.round((y + height) * textureHeight) - top),
  }
end

local function sourceAspect(target: State): number
  if target.kind == 'monitor' then
    local width, height = target.source.logicalWidth, target.source.logicalHeight
    if width and height and width > 0 and height > 0 then
      return width / height
    end
  end
  local width, height = panel.sourceSize(target)
  if width and height and width > 0 and height > 0 then
    return width / height
  end
  return target.host.settings.aspect
end

-- The content size in logical units: a window's committed surface size, which a change of its buffer scale leaves
-- alone, or a monitor's logical size. Nil while the source reports none.
function panel.contentSize(target: State): (number?, number?)
  local width, height
  if target.kind == 'monitor' then
    width, height = target.source.logicalWidth, target.source.logicalHeight
    if not (width and height and width > 0 and height > 0) then
      width, height = panel.sourceSize(target)
    end
  else
    width, height = panel.sourceSize(target)
  end
  if width and height and width > 0 and height > 0 and width < math.huge and height < math.huge then
    return width, height
  end
  return nil, nil
end

local function finite(value: number?): boolean
  return value ~= nil and value > 0 and value < math.huge
end

-- Sets the size in metres from the creator or a scale: both dimensions fix the panel, and one sets the density, so
-- the content size is kept and the other dimension follows it. The given dimension is kept exactly.
function panel.resize(target: State, width: number?, height: number?)
  if not width and not height then
    error 'panels: a size needs a width, a height, or both'
  end
  if (width ~= nil and not finite(width)) or (height ~= nil and not finite(height)) then
    error(`panels: a panel is at least as large as nothing, and {width}x{height} is not`, 3)
  end
  local aspect = sourceAspect(target)
  target.sourceAspect = aspect
  if width and height then
    target.width, target.height = width, height
    target.sizeAxis, target.density = 'fixed', nil
    return
  end
  target.sizeAxis = if width then 'width' else 'height'
  local contentWidth, contentHeight = panel.contentSize(target)
  if contentWidth and contentHeight then
    local density = if width then contentWidth / width else contentHeight / (height :: number)
    target.density = density
    target.seenWidth, target.seenHeight = contentWidth, contentHeight
    target.width = width or contentWidth / density
    target.height = height or contentHeight / density
  else
    -- Without content the density waits for the first content size, and the aspect stands in for it.
    target.density = nil
    target.width = width or (height :: number) * aspect
    target.height = height or (width :: number) / aspect
  end
end

-- The content sizes a window's client accepts: its size hints in whole logical pixels.
function panel.limits(target: State): vocabulary.ContentLimits
  local described: drawing.Source = target
  local minWidth, minHeight, maxWidth, maxHeight = 1, 1, math.huge, math.huge
  if described.kind == 'window' then
    local window = described.source
    maxWidth, maxHeight = window.maxWidth or math.huge, window.maxHeight or math.huge
    -- The compositor raises a request to the minimum only as far as the maximum it allows.
    minWidth = math.max(1, math.min(window.minWidth or 1, maxWidth))
    minHeight = math.max(1, math.min(window.minHeight or 1, maxHeight))
  end
  return table.freeze {
    minWidth = minWidth,
    minHeight = minHeight,
    maxWidth = maxWidth,
    maxHeight = maxHeight,
    whole = true,
  }
end

-- Asks a window's client for a content size in whole logical pixels within its size hints, keeping the density, so
-- the size in metres follows the size the client commits. `metres` sets the density from the requested width instead.
-- A fixed panel takes the density of its current width.
function panel.request(target: State, width: number, height: number, metres: number?): ()
  if not finite(width) or not finite(height) then
    error(`panels: a content size is positive and finite, and {width}x{height} is not`, 3)
  end
  if metres ~= nil and not finite(metres) then
    error(`panels: a width in metres is positive and finite, not {metres}`, 3)
  end
  local described: drawing.Source = target
  if described.kind ~= 'window' then
    error('panels: a monitor mirror has a fixed content size', 3)
  end
  if target.dead or described.source.dead then
    return
  end
  local limits = panel.limits(target)
  local wanted = math.clamp(math.round(width), limits.minWidth, limits.maxWidth)
  local high = math.clamp(math.round(height), limits.minHeight, limits.maxHeight)
  local contentWidth = (panel.contentSize(target))
  if metres then
    -- The density is the one the caller asked for, even where the client's hints change the size.
    target.density = width / metres
  elseif target.sizeAxis == 'fixed' or target.density == nil then
    target.density = (contentWidth or wanted) / target.width
  end
  if target.sizeAxis == 'fixed' then
    target.sizeAxis = 'width'
  end
  -- The size in metres is computed again from the content at the density, now or once the content has a size.
  target.seenWidth, target.seenHeight = nil, nil
  local request: Request =
    table.freeze { width = wanted, height = high, metres = if metres then metres * wanted / width else nil }
  target.requested = request
  target.resizing = true
  described.source:resize(wanted, high)
  panel.follow(target)
end

-- Follows the content size at the kept density, and settles a request once the client commits its size. A request's
-- width in metres applies exactly when its size arrives, so the state a session restores reads back unchanged.
function panel.follow(target: State): ()
  local contentWidth, contentHeight = panel.contentSize(target)
  target.contentWidth, target.contentHeight = contentWidth, contentHeight
  local request = target.requested
  if request and contentWidth == request.width and contentHeight == request.height then
    target.requested, target.resizing = nil, false
  end
  if target.sizeAxis == 'fixed' or not contentWidth or not contentHeight then
    return
  end
  local density = target.density
  if density == nil then
    density = if target.sizeAxis == 'width' then contentWidth / target.width else contentHeight / target.height
    target.density = density
    target.seenWidth, target.seenHeight = contentWidth, contentHeight
    if target.sizeAxis == 'width' then
      target.height = contentHeight / density
    else
      target.width = contentWidth / density
    end
    return
  end
  if contentWidth == target.seenWidth and contentHeight == target.seenHeight then
    return
  end
  target.seenWidth, target.seenHeight = contentWidth, contentHeight
  local metres = if request
      and contentWidth == request.width
      and contentHeight == request.height
    then request.metres
    else nil
  if metres then
    target.width, target.height = metres, contentHeight * metres / contentWidth
  else
    target.width, target.height = contentWidth / density, contentHeight / density
  end
end

-- The flat quad, or the arc a nonzero curve gives.
function panel.raycast(
  target: State,
  origin: vector,
  direction: vector,
  backFace: boolean?
): (number?, number?, number?)
  local pixelWidth, pixelHeight = panel.sourceSize(target)
  if not pixelWidth or not pixelHeight then
    return nil, nil, nil
  end
  local polygon
  if not target.granted then
    local _, _, contour, rounded = silhouette.get(target, target.host.paint().style)
    if rounded then
      polygon = contour
    end
  end
  -- The frame is rigid, so a hit's distance along the runtime ray is its distance in the frame.
  return shape.hit({
    polygon = polygon,
    pose = target.host.toRuntime(target.pose),
    width = target.width,
    height = target.height,
    pixelWidth = pixelWidth,
    pixelHeight = pixelHeight,
    backFace = backFace,
    curve = target.curve,
    curveAxis = target.curveAxis,
  }, origin, direction)
end

-- Acquires or replaces a window panel's layer claim when its source needs one.
-- A hidden panel holds none, and neither does a window showing popups or subsurfaces: a layer is composited
-- over the scene, where they are drawn, and would cover them.
function panel.claim(target: State)
  if target.dead or target.hidden or target.source.dead or target.host.settings.rendering ~= 'layer' then
    return
  end
  -- The layer holds an untilted positive curve, and a flat window whatever its axis. A negative or tilted curve,
  -- or a compositor without cylinder layers, draws in the scene.
  if target.kind == 'window' then
    local curve, axis = target.curve, target.curveAxis
    if curve < 0 or (curve > 0 and (axis ~= 0 or not target.host.layerCurve())) then
      if target.claim then
        layer.release(target)
      end
      return
    end
  end
  local described: drawing.Source = target
  if described.kind == 'window' and #described.source:getChildSurfaces() > 0 then
    if target.claim then
      layer.release(target)
    end
    return
  end
  local pixelWidth, pixelHeight = panel.textureSize(target)
  if not pixelWidth or not pixelHeight or pixelWidth <= 0 or pixelHeight <= 0 then
    return
  end
  if layer.needed(target, pixelWidth, pixelHeight) then
    target.host.checkOwner(target.owner)
    layer.acquire(target, pixelWidth, pixelHeight)
  end
end

function panel.update(target: State)
  if target.dead then
    return
  end
  if target.source.dead then
    panel.retire(target)
    return
  end
  target.host.paint()
  local aspect = sourceAspect(target)
  if aspect ~= target.sourceAspect then
    target.sourceAspect = aspect
    -- Without content, the aspect stands in for the density.
    if target.density == nil and target.sizeAxis == 'width' then
      target.height = target.width / aspect
    elseif target.density == nil and target.sizeAxis == 'height' then
      target.width = target.height * aspect
    end
  end
  panel.follow(target)
  if target.hidden then
    if target.claim then
      layer.release(target)
    end
    return
  end

  local pixelWidth, pixelHeight = panel.sourceSize(target)
  if not pixelWidth or not pixelHeight or pixelWidth <= 0 or pixelHeight <= 0 then
    return
  end
  if not target.host.active() then
    return
  end
  panel.claim(target)
  if target.kind ~= 'window' or target.host.settings.rendering ~= 'layer' then
    return
  end
  -- A flat window is driven with a flat layer whatever its axis; a curved one only when it is untilted.
  if target.curve < 0 or (target.curve > 0 and target.curveAxis ~= 0) then
    return
  end
  local textureWidth, textureHeight = panel.textureSize(target)
  if textureWidth and textureHeight then
    layer.drive(target, cropViewport(target, textureWidth, textureHeight), function(held: Layer): ()
      local pose = target.host.toRuntime(target.pose)
      held:setPosition(pose:getPosition())
      held:setOrientation(pose:getOrientation())
      held:setDimensions(target.width, target.height)
      -- One shared clamp serves the layer, the hit test, and the scene mesh.
      held:setCurve(curved.curvature(target.width, target.height, target.curve, target.curveAxis))
    end)
  end
end

return panel
