-- Starts the keyboard chords with the panels, bindings, selection, interaction, and history services under fake XR,
-- with the head at the origin of the default workspace frame, offers the panels for pointing as the desktop renderer
-- does, presses keys as the physical keyboard does, and points a mouse pointer from the head.
local testing = require '@testing'
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local panelsContract = require '@lunette-contracts/panels'
local interaction = require '@lunette-contracts/interaction'
local selectionContract = require '@lunette-contracts/selection'
local frame = require '@lunette-contracts/frame'
local surfaces = require '@lunette-contracts/surfaces'
local history = require '@lunette-contracts/history'
local chords = require '../../'

export type Options = {
  read config: chords.Config?,
  -- Entries started before the chords, such as `desktop/snapping`.
  read entries: { testing.Entry }?,
}

export type Fixture = {
  session: testing.Session,
  native: testing.Native,
  panels: panelsContract.Service,
  owner: testing.Context,
  service: interaction.Service,
  pointers: testing.Context,
  offered: surfaces.Service,
  selection: selectionContract.Service,
  history: history.Service,
  -- The keys that reached the delivery phase, which the focused route follows, in order, with `+` marking a repeat.
  delivered: { string },
  -- A window of 800 by 600 logical pixels, 0.8 m wide, at the pose or one metre ahead of the head.
  window: (Fixture, number, Mat4?) -> panelsContract.Panel,
  target: (Fixture, panelsContract.Panel) -> interaction.Target,
  select: (Fixture, panelsContract.Panel) -> (),
  -- A mouse pointer, which the interaction service answers as the mouse's.
  mouse: (Fixture) -> interaction.Pointer,
  -- Points the pointer from the head through the point, with the buttons held, and lets a frame pass.
  point: (Fixture, interaction.Pointer, vector, { [string]: boolean }?) -> (),
  -- Presses the keys in order while each is held, releases them, and lets a frame pass.
  press: (Fixture, { KeyCode }) -> (),
  -- Presses a chord with the lunette modifier, Super.
  chord: (Fixture, KeyCode) -> (),
  -- Types each character of the text as the press of the key of that name, which types the character.
  type: (Fixture, string) -> (),
  -- Presses a key, which types the text on the user's layout, while the keys held are held, and lets a frame pass. A
  -- repeat marks the press and the text as a held key's repeat.
  key: (Fixture, KeyCode, string?, { KeyCode }?, boolean?) -> (),
  close: (Fixture) -> (),
}

local fixture = {}

-- The panel's live session, or nil.
function fixture.sessionOf(env: Fixture, panel: panelsContract.Panel): interaction.Session?
  return env.service:sessionOf(env:target(panel))
end

-- The position of a pose.
function fixture.position(pose: Mat4): vector
  return vector.pack(pose:getPosition())
end

-- Expects two positions to agree to within a tenth of a millimetre.
function fixture.near(actual: vector, wanted: vector, context: string): ()
  testing.expect.near(vector.magnitude(actual - wanted), 0, 1e-4, context)
end

function fixture.new(options: Options?): Fixture
  local native = testing.native()
  native.events.headPose:set(lovr.math.newMat4())
  local seat = lunette.newSeat { name = 'chords' }
  lunette.defaultSeat = function(): lunette.Seat
    return seat
  end
  local entries: { testing.Entry } =
    { 'frame', 'theme', 'panels', 'surfaces', 'drops', 'focus', 'bindings', 'interaction', 'history', 'selection' }
  for _, entry in options and options.entries or {} do
    table.insert(entries, entry)
  end
  table.insert(entries, { id = 'desktop/chords', definition = chords.definition, config = options and options.config })
  local session = testing.boot(entries, { native = native })
  local panels = session:observe(panelsContract.capability)
  local observed = session:observe(interaction.capability)
  local self = {} :: Fixture
  self.delivered = {}
  session:use(plugin.consumer<<{}, {}>>({
    name = 'testing/chords-observer',
    requires = { surfaces.capability, panelsContract.capability, frame.capability },
    init = function(context: plugin.Context, _settings: {}): ()
      local service: surfaces.Service = context:require(surfaces.capability)
      local registry: panelsContract.Service = context:require(panelsContract.capability)
      local frames: frame.Service = context:require(frame.capability)
      service:offer(context, {
        name = 'chords-panels',
        list = function(): { interaction.Surface }
          return (registry:all() :: any) :: { interaction.Surface }
        end,
      })
      frames:onKey(context, {
        phase = 'delivery',
        run = function(event: frame.HostKeyEvent): boolean?
          table.insert(self.delivered, event.key .. (if event.isRepeat then '+' else ''))
          return nil
        end,
      })
    end,
  }).definition)
  self.session = session
  self.native = native
  self.panels = assert(panels.service)
  self.owner = assert(panels.context)
  self.service = assert(observed.service)
  self.pointers = assert(observed.context)
  self.offered = assert(session:observe(surfaces.capability).service)
  self.selection = assert(session:observe(selectionContract.capability).service)
  self.history = assert(session:observe(history.capability).service)
  self.window = function(env: Fixture, id: number, pose: Mat4?): panelsContract.Panel
    local source = env.native.newWindow(id)
    source.width, source.height = 800, 600
    local panel = env.panels:fromWindow(env.owner, source, {
      pose = pose or lovr.math.newMat4():translate(0, 0, -1),
      width = 0.8,
    })
    env.session:update(0.016)
    return panel
  end
  self.target = function(env: Fixture, panel: panelsContract.Panel): interaction.Target
    return assert(env.service:targetFor(panel :: any), 'a window panel has a target')
  end
  self.select = function(env: Fixture, panel: panelsContract.Panel): ()
    assert(env.selection:select(env:target(panel)), 'the panel is selected')
    env.session:update(0.016)
  end
  self.mouse = function(env: Fixture): interaction.Pointer
    return env.service:newPointer(env.pointers, { kind = 'mouse' })
  end
  self.point = function(env: Fixture, pointer: interaction.Pointer, point: vector, buttons: { [string]: boolean }?): ()
    pointer:update({
      origin = vector.zero,
      direction = vector.normalize(point),
      pose = lovr.math.newMat4(),
      buttons = buttons or {},
      grip = false,
      dt = 0.016,
    }, env.offered:all())
    env.session:update(0.016)
  end
  self.press = function(env: Fixture, keys: { KeyCode }): ()
    for _, key in keys do
      env.native.events.held[key] = true
      lovr.keypressed(key, 0, false)
    end
    for index = #keys, 1, -1 do
      env.native.events.held[keys[index]] = nil
      lovr.keyreleased(keys[index], 0)
    end
    env.session:update(0.016)
  end
  self.chord = function(env: Fixture, key: KeyCode): ()
    env:press { 'lgui', key }
  end
  self.type = function(env: Fixture, text: string): ()
    for index = 1, #text do
      local character = string.sub(text, index, index)
      env:key(character :: KeyCode, character)
    end
  end
  self.key = function(env: Fixture, key: KeyCode, text: string?, held: { KeyCode }?, isRepeat: boolean?): ()
    for _, name in held or {} do
      env.native.events.held[name] = true
      lovr.keypressed(name, 0, false)
    end
    env.native.events.held[key] = true
    lovr.keypressed(key, 0, isRepeat == true)
    if text then
      lovr.textinput(text, utf8.codepoint(text, 1))
    end
    if not isRepeat then
      env.native.events.held[key] = nil
      lovr.keyreleased(key, 0)
      for _, name in held or {} do
        env.native.events.held[name] = nil
        lovr.keyreleased(name, 0)
      end
    end
    env.session:update(0.016)
  end
  self.close = function(env: Fixture): ()
    seat:destroy()
    env.session:close()
  end
  return self
end

return fixture
