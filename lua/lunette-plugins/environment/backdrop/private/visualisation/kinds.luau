-- Registers the control panel's two views as kinds whose visuals draw volumes: the band skyline, a field of columns
-- with a short history, and the sky model, the backdrop's own sky and curtains in miniature with the facing, the
-- onset anchor, and the live onsets marked on its ground. Each volume reads the view's sources when it draws, so the
-- views move every frame without the panel recording them again.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local uiHost = require '@lunette-contracts/ui-host'
local model = require '../rendering/model'
local scene = require './scene'
local shader = require './shader'

local kinds = {}

export type Constructors = { read Skyline: uiHost.Constructor, read Model: uiHost.Constructor }

-- What the views draw from. The backdrop updates `observed` each frame and the panel samples `history`.
export type Sources = {
  read observed: scene.Observed,
  read history: scene.History,
  read palette: scene.Palette,
  -- Draws the backdrop as a model of a radius about the pass's origin, at an opacity.
  read miniature: (Pass, model.Frame, number, number?, number) -> (),
  read sectors: number,
  read hold: number,
}

-- Metres the skyline's history reaches out of the panel.
local SKYLINE_DEPTH = 0.05
-- How far the curtains reach past the sky's distance as they meander and fold, so the model fits its volume.
local CURTAIN_REACH = 1.4
-- Radians the model tips toward the viewer about the panel's horizontal axis.
local MODEL_TILT = math.pi / 4
local GROUND = table.freeze { 0.16, 0.18, 0.22, 0.9 }

type Resources = {
  read box: Mesh,
  read mark: Mesh,
  read shader: Shader,
}

local acquire: (plugin.Context, number) -> () -> Resources

function kinds.register(host: uiHost.Service, owner: plugin.Context, sources: Sources): Constructors
  local capacity = scene.capacity(sources.sectors)
  local resources = acquire(owner, capacity)
  -- A send copies its table, so every draw of these views fills in the same ones.
  local markers = scene.newMarkers(sources.sectors)
  local size, caps, shown = { 0, 0, 0, 0 }, table.create(model.SPECTRUM_BANDS, 0), { 0, 0 }
  local function sendShape(pass: Pass, volume: uiHost.Volume, shape: number): ()
    shown[1], shown[2] = 1 - volume.scrim, volume.opacity
    pass:send('viewShape', shape)
    pass:send('viewShown', shown)
  end
  local skyline = host:registerKind(owner, {
    name = 'desktop/backdrop/skyline',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return { height = props.height, grow = 1, alignSelf = 'stretch' }
      end,
    },
    visuals = { 'desktop/backdrop/skyline' },
  })
  host:registerVisual(owner, 'desktop/backdrop/skyline', function(node: uiHost.Node, draw: uiHost.Draw): ()
    local theme = node.theme
    draw:box(nil, { fill = theme.colors.sunken, radius = theme.radii.control })
    draw:volume(nil, {
      depth = SKYLINE_DEPTH,
      draw = function(pass: Pass, volume: uiHost.Volume): ()
        local held, history, palette = resources(), sources.history, sources.palette
        size[1], size[2], size[3], size[4] = volume.width * 0.94, volume.height * 0.9, volume.depth, history.rows
        pass:setShader(held.shader)
        pass:setDepthTest 'gequal'
        pass:setDepthWrite(true)
        sendShape(pass, volume, shader.SKYLINE)
        pass:send('skylineSize', size)
        pass:send('skylineLevels', history.levels)
        pass:send('skylineCaps', scene.caps(sources.observed.raw, caps))
        pass:send('skylineBass', palette.bass)
        pass:send('skylineMid', palette.mid)
        pass:send('skylineTreble', palette.treble)
        local boxes = history.rows * scene.COLUMNS + model.SPECTRUM_BANDS
        pass:draw(held.box, 0, 0, 0, 1, 0, 0, 1, 0, boxes)
      end,
    })
  end)
  local skyModel = host:registerKind(owner, {
    name = 'desktop/backdrop/model',
    layout = {
      kind = 'container',
      style = function(props: uiHost.Props): lunette.LayoutStyle
        return { width = props.size, height = props.size }
      end,
    },
    visuals = { 'desktop/backdrop/model' },
  })
  host:registerVisual(owner, 'desktop/backdrop/model', function(node: uiHost.Node, draw: uiHost.Draw): ()
    local theme = node.theme
    local size = node.props.size :: number
    draw:box(nil, { fill = theme.colors.sunken, radius = theme.radii.control })
    draw:volume(nil, {
      depth = size,
      draw = function(pass: Pass, volume: uiHost.Volume): ()
        local radius = math.min(volume.width, volume.height, volume.depth) / 2 / CURTAIN_REACH
        local held, observed = resources(), sources.observed
        scene.mark(markers, observed, sources.palette, sources.hold, node.theme.colors.accent :: { number })
        assert(markers.count <= capacity, 'backdrop: the sky model has more onsets than the pools hold')
        -- The model sits in the middle of the volume and turns with the world rather than the panel, so each of its
        -- directions is the direction in the sky it shows. It tips its top toward the viewer, so the ground and its
        -- marks face the panel's reader.
        pass:translate(0, 0, volume.depth / 2)
        pass:rotate(MODEL_TILT, 1, 0, 0)
        local angle, ax, ay, az = volume.pose:getOrientation()
        pass:rotate(-angle, ax, ay, az)
        pass:setShader(held.shader)
        pass:setDepthTest 'gequal'
        pass:setDepthWrite(true)
        sendShape(pass, volume, shader.PLAIN)
        local keep = 1 - volume.scrim
        pass:setColor(GROUND[1] * keep, GROUND[2] * keep, GROUND[3] * keep, GROUND[4] * volume.opacity)
        pass:cylinder(vector.create(0, -radius * 0.04, 0), vector.create(0, -radius * 0.015, 0), radius * 1.06, true)
        sendShape(pass, volume, shader.MARKS)
        pass:send('marks', markers.data)
        pass:draw(held.mark, 0, 0, 0, radius, 0, 0, 1, 0, markers.count)
        sources.miniature(pass, observed.frame, radius, observed.facing, volume.opacity * (1 - volume.scrim))
      end,
    })
  end)
  return table.freeze { Skyline = skyline, Model = skyModel }
end

-- The meshes and the shader, made when a view first draws and released with the owner.
acquire = function(owner: plugin.Context, capacity: number): () -> Resources
  local held: Resources? = nil
  return function(): Resources
    if held then
      return held
    end
    owner:effect(function(): () -> ()
      local made: { { release: (any) -> () } } = {}
      local function keep<T>(value: T): T
        table.insert(made, value :: any)
        return value
      end
      local function release(): ()
        for index = #made, 1, -1 do
          made[index]:release()
        end
      end
      local function mesh(template: shader.Template): Mesh
        local result = keep(lovr.graphics.newMesh(template.vertices, { storage = 'gpu' }))
        result:setIndices(template.indices)
        return result
      end
      local ok, failure = pcall(function(): ()
        held = {
          box = mesh(shader.box()),
          mark = mesh(shader.mark()),
          shader = keep(
            lovr.graphics.newShader(shader.vertex(capacity), shader.fragment, { label = 'desktop/backdrop/views' })
          ),
        }
      end)
      if not ok then
        release()
        error(failure, 0)
      end
      return release
    end)
    return assert(held, 'backdrop: the views have no resources')
  end
end

return kinds
