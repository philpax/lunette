-- Drives the backdrop through synthetic audio and counts its live resources and registrations for the lifetime tests.
local testing = require '@testing'
local expect = testing.expect
local lunette = require '@lunette'
local vrUi = require '@testing/vr-ui'
local audio = require '@lunette-contracts/audio'
local frame = require '@lunette-contracts/frame'
local menu = require '@lunette-contracts/menu'
local uiHost = require '@lunette-contracts/ui-host'
local recorded = require './panels'
local render = require '@testing/render'
local lifetimes = require './lifetimes'

type Services = lifetimes.Services

export type Totals = {
  audio: number,
  meshes: number,
  shaders: number,
  textures: number,
  samplers: number,
  frame: number,
  menu: number,
  host: number,
  panels: number,
  surfaces: number,
}

-- What the control panel shows, read from its nodes.
export type Shown = {
  enabled: boolean,
  reactive: boolean,
  mode: string,
  response: number,
  motion: number,
  pinned: string?,
}

local checks = {}
checks.panelName = 'desktop/backdrop/controls'
checks.backdropName = 'desktop/backdrop'
-- The shader label prefix that the backdrop renderer and its views use.
local SHADER_LABEL = 'desktop/backdrop'

function checks.shown(recorder: recorded.Recorder): Shown
  local function node(path: string): uiHost.Node
    return recorded.node(recorder, checks.panelName, path)
  end
  local pinned: string? = nil
  for serial = 1, 20 do
    local token = 'application-' .. tostring(serial)
    local row = recorded.panel(recorder, checks.panelName):find('body/applications/content/scroll/rows/' .. token)
    if row and row.props.selected then
      pinned = token
    end
  end
  return {
    enabled = node('body/enabled').props.value,
    reactive = node('body/reactive').props.value,
    mode = node('body/source/content/mode').props.value,
    response = node('body/intensity/content/response').props.value,
    motion = node('body/intensity/content/motion').props.value,
    pinned = pinned,
  }
end

function checks.click(driver: vrUi.Fixture, recorder: recorded.Recorder, path: string): ()
  recorded.click(driver, recorder, checks.panelName, path)
end

-- The number of handles in the list whose flag is still unset.
function checks.live(list: { any }, released: string?): number
  local count = 0
  for _, handle in list do
    if not handle[released or 'dead'] then
      count += 1
    end
  end
  return count
end

function checks.instance(snapshot: lunette.PluginRuntimeSnapshot, name: string): lunette.PluginInstanceSnapshot?
  for _, entry in snapshot.instances do
    if entry.name == name and not entry.retired then
      return entry
    end
  end
  return nil
end

function checks.registrations(
  service: frame.Service | menu.Service | uiHost.Service,
  kind: string?,
  name: string?
): number
  local count = 0
  for _, entry in service:inspect().registrations do
    if entry.live and (kind == nil or entry.kind == kind) and (name == nil or entry.name == name) then
      count += 1
    end
  end
  return count
end

-- One 0.1 s frame. Analysis needs a full 2048-sample window before it publishes, so one push of the tone is enough.
function checks.step(native: testing.Native, source: audio.Source?, state: audio.State?, pcm: buffer?): ()
  if source then
    native.setAudioState(source, state or { kind = 'active', provenance = 'pipewire-client' })
    if pcm then
      native.pushAudio(source, pcm)
    end
  end
  native.advanceFrame(0.1)
  lovr.update(0.1)
end

function checks.tone(): buffer
  local frames = 2048
  local pcm = buffer.create(frames * 8)
  for index = 0, frames - 1 do
    local sample = 0.2 * math.sin(2 * math.pi * 220 * index / 48000)
    buffer.writef32(pcm, index * 8, sample)
    buffer.writef32(pcm, index * 8 + 4, sample)
  end
  return pcm
end

function checks.open(driver: vrUi.Fixture, services: Services): ()
  expect.equal(
    services.menu:invoke('desktop/backdrop/open').kind,
    'invoked',
    'the public Backdrop action opens controls'
  )
  -- The panel renders what the action changed at the next commit.
  driver:step(0)
end

-- Whether the source status or its notice shows the text.
function checks.statusContains(recorder: recorded.Recorder, needle: string): boolean
  local panel = recorded.panel(recorder, checks.panelName)
  for _, path in { 'body/source/content/status', 'body/source/content/notice' } do
    local text = panel:find(path)
    if text and string.find(text.props.text, needle, 1, true) then
      return true
    end
  end
  return false
end

-- The control panel shows the configured values.
function checks.defaults(services: Services): ()
  local current = checks.shown(assert(services.recorder))
  expect.equal(current.enabled, true, 'configuration restores enabled')
  expect.equal(current.reactive, true, 'configuration restores reactivity')
  expect.equal(current.mode, 'system', 'configuration restores the system mix')
  expect.equal(current.response, 1, 'configuration restores response')
  expect.equal(current.motion, 1, 'configuration restores motion')
  expect.equal(current.pinned, nil, 'configuration forgets the pinned application')
end

-- The shaders the renderer and its views acquired so far, found by their label.
function checks.backdropShaders(native: testing.Native): { render.Shader }
  local found = {}
  for _, shader in native.events.render.shaderAcquisitions do
    local label = shader.options and shader.options.label
    if type(label) == 'string' and string.find(label, SHADER_LABEL, 1, true) == 1 then
      found[#found + 1] = shader
    end
  end
  return found
end

-- The textures the renderer allocates by size, as opposed to the image textures that the UI caches and reloads.
function checks.liveAllocated(textures: { render.Texture }): number
  local count = 0
  for _, texture in textures do
    if texture.width ~= nil and not texture.released then
      count += 1
    end
  end
  return count
end

function checks.totals(native: testing.Native, services: Services): Totals
  return {
    audio = checks.live(native.events.audio),
    meshes = checks.live(native.events.render.meshAcquisitions, 'released'),
    shaders = checks.live(native.events.render.shaderAcquisitions, 'released'),
    textures = checks.liveAllocated(native.events.render.textureAcquisitions),
    samplers = checks.live(native.events.render.samplerAcquisitions, 'released'),
    frame = checks.registrations(services.frame),
    menu = checks.registrations(services.menu),
    host = checks.registrations(services.host),
    panels = checks.registrations(services.host, 'panel'),
    surfaces = #services.surfaces:all(),
  }
end

function checks.sameTotals(native: testing.Native, services: Services, expected: Totals, label: string): ()
  for name, count in checks.totals(native, services) do
    expect.equal(count, expected[name], label .. ' keeps the live ' .. name .. ' count')
  end
end

-- The backdrop instance and its live children by name.
function checks.children(
  snapshot: lunette.PluginRuntimeSnapshot
): (lunette.PluginInstanceSnapshot, { [string]: lunette.PluginInstanceSnapshot })
  local result = {}
  local parent = assert(checks.instance(snapshot, checks.backdropName), 'the backdrop parent is present')
  for _, entry in snapshot.instances do
    if entry.parentId == parent.id and not entry.retired then
      result[entry.name] = entry
    end
  end
  return parent, result
end

return checks
