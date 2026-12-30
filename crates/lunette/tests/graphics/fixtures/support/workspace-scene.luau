-- A desktop of workspaces whose windows hold painted content, rendered through real LÖVR graphics from the head's place.

local lunette = require '@lunette'
local panels = require '@lunette-contracts/panels'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local gridContract = require '@lunette-contracts/workspace-grid'
local workspaces = require '@lunette-contracts/workspaces'
local ui = require './ui'

local workspaceScene = {}

export type Kind = 'terminal' | 'document' | 'mail' | 'browser' | 'code' | 'photo'
export type Window = {
  read kind: Kind,
  read x: number,
  read y: number?,
  read z: number?,
  read width: number,
  read height: number,
}

export type Desk = {
  scene: ui.Scene,
  ws: workspaces.Service,
  grid: gridContract.Service,
  -- The draws of the latest rendered frame.
  draws: number,
  -- Makes a workspace with windows about the user, whose x is metres along an arc in front, in a cell.
  workspace: (Desk, vector, string?, { Window }) -> workspaces.Id,
  -- Opens a toolkit panel in the active workspace.
  toolkit: (Desk, string, Mat4) -> uiHost.Panel,
  close: (Desk) -> (),
}

workspaceScene.HEAD = vector.pack(0, 1.6, 0)

type Color = { number }
local INK: { [Kind]: { read back: Color, read bar: Color, read lines: { Color } } } = {
  terminal = {
    back = { 0.05, 0.06, 0.08 },
    bar = { 0.12, 0.13, 0.16 },
    lines = { { 0.4, 0.85, 0.5 }, { 0.8, 0.82, 0.85 } },
  },
  document = { back = { 0.96, 0.96, 0.94 }, bar = { 0.82, 0.82, 0.8 }, lines = { { 0.25, 0.25, 0.28 } } },
  mail = {
    back = { 0.93, 0.95, 0.98 },
    bar = { 0.25, 0.45, 0.75 },
    lines = { { 0.2, 0.25, 0.35 }, { 0.6, 0.65, 0.72 } },
  },
  browser = { back = { 1, 1, 1 }, bar = { 0.88, 0.9, 0.93 }, lines = { { 0.2, 0.4, 0.8 }, { 0.45, 0.45, 0.5 } } },
  code = {
    back = { 0.12, 0.13, 0.2 },
    bar = { 0.18, 0.2, 0.3 },
    lines = { { 0.85, 0.55, 0.85 }, { 0.5, 0.75, 0.95 }, { 0.9, 0.8, 0.5 } },
  },
  photo = { back = { 0.35, 0.55, 0.75 }, bar = { 0.1, 0.1, 0.1 }, lines = {} },
}

-- A small picture that reads as the kind of application it stands for.
local function paint(kind: Kind, width: number, height: number): Texture
  local image = lovr.data.newImage(width, height, 'rgba8')
  local look = INK[kind]
  local bar = math.floor(height * 0.1)
  for y = 0, height - 1 do
    for x = 0, width - 1 do
      local color: Color = look.back
      if y < bar then
        color = look.bar
      elseif kind == 'photo' then
        local hill = height * (0.62 + 0.12 * math.sin(x / width * 7) + 0.05 * math.sin(x / width * 19))
        local sun = math.sqrt((x - width * 0.72) ^ 2 + (y - height * 0.32) ^ 2) < height * 0.1
        color = if y > hill
          then { 0.16, 0.36 - 0.2 * (y - hill) / height, 0.2 }
          elseif sun then { 1, 0.9, 0.6 }
          else { 0.35 + 0.5 * y / height, 0.55 + 0.2 * y / height, 0.85 }
      else
        local row = math.floor((y - bar) / (height * 0.06))
        local within = ((y - bar) % (height * 0.06)) / (height * 0.06)
        local start = if kind == 'code' then (row * 5 % 4) * 0.05 else 0
        local length = 0.35 + 0.5 * (row * 37 % 11) / 11
        local across = x / width
        if row > 0 and within > 0.35 and within < 0.75 and across > 0.06 + start and across < 0.06 + start + length then
          if math.floor(across * 60 + row * 3) % 9 ~= 0 then
            color = look.lines[row % #look.lines + 1]
          end
        elseif kind == 'browser' and across > 0.62 and across < 0.94 and y > height * 0.2 and y < height * 0.55 then
          color = { 0.95, 0.6, 0.35 }
        end
      end
      image:setPixel(x, y, color[1], color[2], color[3], 1)
    end
  end
  return lovr.graphics.newTexture(image, { linear = true, mipmaps = true })
end

-- The plugin of an entry, which some modules export as a factory.
local function definitionOf(module: any): any
  return if type(module.definition) == 'function' then module.definition() else module.definition
end

function workspaceScene.boot(entries: { { definition: any, config: any } }): Desk
  local scene = ui.boot({ require('@lunette-plugins/ui/standard').definition }, {}, function() end)
  local native = scene.fixture.native
  local files = lovr.filesystem :: any
  local read = files.read
  files.read = function(path: string): (string?, string?)
    if string.sub(path, 1, 1) == '@' then
      return read(path)
    end
    return nil, 'Not found'
  end
  files.getSaveDirectory = function(): string
    return 'save'
  end
  scene.fixture:pose('head', lovr.math.newMat4():translate(workspaceScene.HEAD))
  local session = assert(scene.fixture.session)
  for _, path in { 'panels/service', 'panels/renderer', 'workspace/service', 'workspace/grid' } do
    local module: any = require('@lunette-plugins/' .. path)
    session:use(definitionOf(module), if path == 'workspace/service' then { names = { 'Main' } } else {})
  end
  for _, entry in entries do
    session:use(definitionOf(entry), entry.config)
  end
  local registry = session:observe(panels.capability)
  local components = session:observe(uiComponents.capability)
  local desk: Desk = {
    scene = scene,
    ws = assert(session:observe(workspaces.capability).service),
    grid = assert(session:observe(gridContract.capability).service),
  } :: any
  local textures: { [Kind]: Texture } = {}
  local windows = 0
  local first = true
  function desk:workspace(cell: vector, name: string?, content: { Window }): workspaces.Id
    local id = if first then self.ws:active().id else self.ws:create().id
    first = false
    if name then
      self.ws:rename(id, name)
    end
    assert(self.grid:place(id, cell))
    for _, given in content do
      windows += 1
      local window: any = native.newWindow(windows)
      window.width, window.height = math.round(given.width * 1000), math.round(given.height * 1000)
      window.title = given.kind
      local texture = textures[given.kind] or paint(given.kind, 320, 200)
      textures[given.kind] = texture
      window.getTexture = function(): Texture
        return texture
      end
      local radius = given.z or 1.1
      local angle = given.x / radius
      local pose = lovr.math
        .newMat4()
        :translate(math.sin(angle) * radius, 1.5 + (given.y or 0), -math.cos(angle) * radius)
        :rotate(-angle, 0, 1, 0)
      assert(registry.service):fromWindow(assert(registry.context), window, { pose = pose, width = given.width })
    end
    scene.fixture:step()
    return id
  end
  function desk:toolkit(title: string, pose: Mat4): uiHost.Panel
    local c = assert(components.service)
    local panel = scene.service:newPanel(scene.owner, { name = title, pose = pose, width = 0.36, height = 0.3 })
    panel.root:bind {
      render = function()
        panel.root:submit(c.Panel {
          title = title,
          c.Column {
            padding = 'md',
            gap = 'sm',
            c.Button { label = 'Resume', variant = 'primary', onActivate = function() end },
            c.Text { text = 'Three tracks left in the queue.' },
            c.Slider { label = 'Volume', value = 0.6, min = 0, max = 1, onChange = function() end },
          },
        })
      end,
    }
    scene.fixture:step()
    return panel
  end
  function desk:close()
    scene.fixture:close()
    for _, texture in textures do
      texture:release()
    end
  end
  return desk
end

-- Answers how many draws the frame took.
local function drawTo(texture: Texture, eye: vector, target: vector, fov: number): number
  local width, height = texture:getDimensions()
  local pass = lovr.graphics.newPass { texture = texture, depth = 'd32f', samples = 4 }
  pass:setClear(0.05, 0.06, 0.08, 1)
  pass:setViewPose(1, lovr.math.mat4():target(eye, target, vector.pack(0, 1, 0)))
  pass:setProjection(1, lovr.math.mat4():perspective(math.rad(fov), width / height, 0.01, 0))
  lovr.draw(pass)
  local draws = pass:getStats().draws
  lovr.graphics.submit(pass)
  return draws
end

-- The pixel at which a point lies in an image rendered from the head towards a target.
function workspaceScene.pixel(image: Image, target: vector, fov: number, point: vector): (number, number)
  local width, height = image:getDimensions()
  local forward = vector.normalize(target - workspaceScene.HEAD)
  local right = vector.normalize(vector.cross(forward, vector.pack(0, 1, 0)))
  local up = vector.cross(right, forward)
  local offset = point - workspaceScene.HEAD
  local reach = vector.dot(offset, forward) * math.tan(math.rad(fov / 2))
  local x, y = vector.dot(offset, right) / (reach * width / height), vector.dot(offset, up) / reach
  return math.floor((1 + x) / 2 * width), math.floor((1 - y) / 2 * height)
end

-- The part of the pixels, on a coarse grid, that differ between two images.
function workspaceScene.difference(a: Image, b: Image): number
  local width, height = a:getDimensions()
  local changed, count = 0, 0
  for y = 4, height - 1, 8 do
    for x = 4, width - 1, 8 do
      local r0, g0, b0 = a:getPixel(x, y)
      local r1, g1, b1 = b:getPixel(x, y)
      count += 1
      if math.abs(r0 - r1) + math.abs(g0 - g1) + math.abs(b0 - b1) > 0.02 then
        changed += 1
      end
    end
  end
  return changed / count
end

-- Renders the scene from the head towards a point, once its glyphs are in the atlas.
function workspaceScene.render(desk: Desk, width: number, height: number, target: vector, fov: number): Image
  local texture = lovr.graphics.newTexture(width, height, {
    format = 'rgba8',
    linear = false,
    mipmaps = false,
    usage = { 'render', 'transfer' },
  })
  local eye = workspaceScene.HEAD
  local atlas = lunette.glyphAtlas()
  local deadline = os.clock() + 30
  repeat
    assert(os.clock() < deadline, 'the glyph atlas did not finish generating the scene')
    drawTo(texture, eye, target, fov)
  until atlas.pending == 0
  desk.draws = drawTo(texture, eye, target, fov)
  local readback = texture:newReadback()
  lovr.graphics.submit {}
  readback:wait()
  local image = assert(readback:getImage(), 'the readback has no image')
  texture:release()
  local reported = desk.scene.fixture.native.events.reported
  if #reported > 0 then
    error('the scene reported: ' .. reported[1].message .. '\n' .. reported[1].traceback, 0)
  end
  return image
end

return workspaceScene
