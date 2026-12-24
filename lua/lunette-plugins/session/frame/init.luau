-- LÖVR callbacks dispatch to the active frame provider and do nothing during provider outages.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/frame'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local inspection = require '@lunette-contracts/inspection'
local presses = require '@self/private/presses'
local translation = require '@self/private/translation'
local drawPasses = require '@self/private/draw-passes'

local frame = {}

export type Hooks = {
  read start: () -> (),
  read stop: () -> (),
}

type Dispatcher = {
  update: (number) -> (),
  draw: (Pass) -> { Pass }?,
  key: (KeyCode, number, boolean, translation.LovrModifiers?, contract.InputSource) -> (),
  release: (KeyCode, contract.InputSource, boolean) -> (),
  text: (string, number, translation.LovrModifiers?, contract.InputSource) -> (),
  mouse: (contract.HostMouseEvent) -> (),
  -- Answers whether any handler took the simulation.
  simulate: (number) -> boolean,
  quit: () -> (),
  recenter: () -> (),
}

type Entry<T> = {
  owner: contract.Owner,
  rank: number,
  order: number,
  sequence: number,
  run: T,
  active: boolean,
}

-- A single frame activation owns LÖVR callbacks at a time.
local bound: Dispatcher? = nil

local function ranks(names: { read [number]: string }): { [string]: number }
  local result: { [string]: number } = {}
  for index = 1, #names do
    result[names[index]] = index
  end
  return result
end

-- The fields one registration operation accepts. An operation without phases takes only `run`.
type Spec = {
  read phases: { read ranks: { [string]: number }, read names: string, read default: string? }?,
}

-- LÖVR's desktop window passes no source; host input capture passes 'capture' after LÖVR's own arguments.
local function sourceOf(source: string?): contract.InputSource
  return if source == 'capture' then 'capture' else 'window'
end

local INPUT_RANKS = ranks(contract.INPUT_PHASES)
local UNPHASED: Spec = {}
local UPDATE: Spec = {
  phases = { ranks = ranks(contract.UPDATE_PHASES), names = table.concat(contract.UPDATE_PHASES, ', ') },
}
local DRAW: Spec = {
  phases = { ranks = ranks(contract.DRAW_PHASES), names = table.concat(contract.DRAW_PHASES, ', ') },
}
local INPUT: Spec = {
  phases = { ranks = INPUT_RANKS, names = table.concat(contract.INPUT_PHASES, ', '), default = 'binding' },
}

local MOUSE: Spec = {
  phases = { ranks = INPUT_RANKS, names = table.concat(contract.INPUT_PHASES, ', '), default = 'delivery' },
}

-- Each mouse event is reported under the name of the LÖVR callback that delivered it.
local MOUSE_LABELS: { [string]: string } = {
  move = 'lovr.mousemoved',
  press = 'lovr.mousepressed',
  release = 'lovr.mousereleased',
  wheel = 'lovr.wheelmoved',
}

local PHASED_KEYS: { string } = { 'phase', 'order', 'run' }
local UNPHASED_KEYS: { string } = { 'run' }
local HOOK_KEYS: { string } = { 'start', 'stop' }

local function validate(operation: string, handler: unknown, spec: Spec): (number, number)
  local level = 3
  if type(handler) ~= 'table' then
    error(string.format('frame %s: a handler is a table of fields, not a %s', operation, type(handler)), level)
  end
  if getmetatable(handler) ~= nil then
    error(string.format('frame %s: a handler is a plain table', operation), level)
  end
  local phases = spec.phases
  if phases then
    plugin.rejectUnknownFields('frame ' .. operation, handler, PHASED_KEYS, level)
  else
    plugin.rejectUnknownFields('frame ' .. operation, handler, UNPHASED_KEYS, level)
  end
  local raw = handler :: { [unknown]: unknown }
  if type(raw.run) ~= 'function' then
    error(string.format('frame %s: run is a function, not a %s', operation, type(raw.run)), level)
  end
  local order = raw.order
  if order ~= nil and (type(order) ~= 'number' or order ~= order or math.abs(order) == math.huge) then
    error(string.format('frame %s: order is a finite number, not %s', operation, tostring(order)), level)
  end
  local rank = 0
  if phases then
    local phase = raw.phase
    if phase == nil then
      phase = phases.default
    end
    local found = type(phase) == 'string' and phases.ranks[phase] or nil
    if found == nil then
      error(string.format('frame %s: phase is one of %s, not %s', operation, phases.names, tostring(phase)), level)
    end
    rank = found
  end
  return rank, (order :: number?) or 0
end

local function before<T>(a: Entry<T>, b: Entry<T>): boolean
  if a.rank ~= b.rank then
    return a.rank < b.rank
  end
  if a.order ~= b.order then
    return a.order < b.order
  end
  return a.sequence < b.sequence
end

local function create(context: plugin.Context): (contract.Service, Dispatcher)
  local sequence = 0
  local updates: { Entry<(number) -> ()> } = {}
  local draws: { Entry<drawPasses.Run> } = {}
  local keys: { Entry<(contract.HostKeyEvent) -> boolean?> } = {}
  local releases: { Entry<(contract.HostKeyRelease) -> ()> } = {}
  local beforeKeys: { Entry<() -> ()> } = {}
  local texts: { Entry<(contract.HostTextEvent) -> boolean?> } = {}
  local mice: { Entry<(contract.HostMouseEvent) -> boolean?> } = {}
  local simulations: { Entry<(number) -> ()> } = {}
  local quits: { Entry<() -> ()> } = {}
  local recenters: { Entry<() -> ()> } = {}
  type Taker = Entry<(contract.HostKeyEvent) -> boolean?>
  -- `lovr.system.isKeyDown` reports only the desktop window's keys, so the captured keys also answer the key state.
  local held = presses.new<<Taker>>()
  -- The handler that consumed the latest press, which typed the text now arriving. It is nil when none did, and from
  -- the next update, so an input method's own text passes.
  local typist: Taker? = nil
  local function isDown(source: contract.InputSource): (...KeyCode) -> boolean
    if source == 'window' then
      return lovr.system.isKeyDown
    end
    return function(...: KeyCode): boolean
      for index = 1, select('#', ...) do
        if held:find('capture', (select(index, ...))) then
          return true
        end
      end
      return false
    end
  end

  local function register<T>(
    list: { Entry<T> },
    owner: contract.Owner,
    rank: number,
    order: number,
    run: T
  ): (plugin.Effect, Entry<T>)
    sequence += 1
    local entry: Entry<T> = {
      owner = owner,
      rank = rank,
      order = order,
      sequence = sequence,
      run = run,
      active = true,
    }
    local effect = context:acquire(owner, function(): () -> ()
      list[#list + 1] = entry
      table.sort(list, before)
      return function(): ()
        entry.active = false
        local index = table.find(list, entry)
        if index then
          table.remove(list, index)
        end
      end
    end)
    return effect, entry
  end

  -- Answers the handler that consumed the event. A handler disposed or unloaded during dispatch is skipped, and so is
  -- one that `accepts` refuses.
  local function dispatch<T>(
    label: string,
    list: { Entry<T> },
    call: (T) -> boolean?,
    accepts: ((Entry<T>) -> boolean)?
  ): Entry<T>?
    for _, entry in ipairs(table.clone(list)) do
      if entry.active and context:owns(entry.owner) and (accepts == nil or accepts(entry)) then
        local consumed: boolean? = nil
        local ok = protected.call(label, function(): ()
          consumed = call(entry.run)
        end)
        if ok and consumed == true then
          return entry
        end
      end
    end
    return nil
  end

  local function beforeKey(): ()
    dispatch('frame.onBeforeKey', beforeKeys, function(run: () -> ()): boolean?
      run()
      return nil
    end)
  end

  local function release(key: KeyCode, source: contract.InputSource, ended: boolean): ()
    local event: contract.HostKeyRelease =
      table.freeze { key = key, code = translation.FROM_LOVR[key], source = source, ended = ended }
    dispatch('lovr.keyreleased', releases, function(run: (contract.HostKeyRelease) -> ()): boolean?
      run(event)
      return nil
    end)
    held:remove(source, key)
  end

  -- The native layer delivers no release of what capture still holds, on any ending path: the last input it delivered
  -- comes first and then the end. The frame dispatches the releases of the keys that capture held, latest first and
  -- marked as ended, so that a handler can tell them from the user letting go.
  context:on {
    event = lunette.onInputCaptureChanged,
    run = function(event: lunette.InputCaptureChangedEvent): ()
      if event.change == 'ended' then
        for _, key in held:keys 'capture' do
          release(key, 'capture', true)
        end
      end
    end,
  }

  local dispatcher: Dispatcher = {
    update = function(dt: number): ()
      typist = nil
      -- An update consumes nothing, so it needs no more than the protected call.
      for _, entry in table.clone(updates) do
        if entry.active and context:owns(entry.owner) then
          protected.call('lovr.update', entry.run, dt)
        end
      end
    end,
    draw = function(pass: Pass): { Pass }?
      return drawPasses.dispatch(context, draws, pass)
    end,
    key = function(
      key: KeyCode,
      scancode: number,
      isRepeat: boolean,
      host: translation.LovrModifiers?,
      source: contract.InputSource
    ): ()
      local current = held:find(source, key)
      local down = isDown(source)
      local snapshot = if host ~= nil then translation.snapshot(host) else nil
      local function translate(): contract.HostKeyEvent
        local event: contract.HostKeyEvent = {
          key = key,
          scancode = scancode,
          isRepeat = isRepeat,
          code = translation.FROM_LOVR[key],
          modifiers = table.freeze(
            if snapshot ~= nil then translation.fromHost(snapshot, down) else translation.held(down)
          ),
          physicalModifiers = snapshot,
          source = source,
        }
        return table.freeze(event)
      end
      if isRepeat and current and current.taker then
        local taker: Taker = current.taker
        local event = translate()
        typist = taker
        dispatch('lovr.keypressed', keys, function(run: (contract.HostKeyEvent) -> boolean?): boolean?
          return run(event)
        end, function(entry: Taker): boolean
          return entry == taker
        end)
        return
      end
      beforeKey()
      -- The key counts as held before its event is translated, because a captured event's modifiers include its own key.
      local press = held:press(source, key, translation.FROM_LOVR[key])
      local event = translate()
      press.event = event
      local taker = dispatch('lovr.keypressed', keys, function(run: (contract.HostKeyEvent) -> boolean?): boolean?
        return run(event)
      end)
      press.taker = taker
      -- A modifier key commits no text, so consuming one leaves the text of the key held before it alone.
      if not translation.MODIFIER_KEYS[key] then
        typist = taker
      end
    end,
    release = function(key: KeyCode, source: contract.InputSource, ended: boolean): ()
      beforeKey()
      release(key, source, ended)
    end,
    text = function(text: string, code: number, host: translation.LovrModifiers?, source: contract.InputSource): ()
      local down = isDown(source)
      local event: contract.HostTextEvent = table.freeze {
        text = text,
        code = code,
        modifiers = table.freeze(
          if host ~= nil then translation.fromHost(translation.snapshot(host), down) else translation.held(down)
        ),
        source = source,
      }
      local writer = typist
      if writer and not writer.active then
        return
      end
      -- What a binding handler consumed goes no further, and neither does its text.
      local owner = if writer and writer.rank == INPUT_RANKS.binding then writer.owner else nil
      dispatch(
        'lovr.textinput',
        texts,
        function(run: (contract.HostTextEvent) -> boolean?): boolean?
          return run(event)
        end,
        if owner
          then function(entry: Entry<(contract.HostTextEvent) -> boolean?>): boolean
            return entry.owner == owner
          end
          else nil
      )
    end,
    mouse = function(event: contract.HostMouseEvent): ()
      local frozen = table.freeze(event)
      dispatch(MOUSE_LABELS[event.kind], mice, function(run: (contract.HostMouseEvent) -> boolean?): boolean?
        return run(frozen)
      end)
    end,
    simulate = function(dt: number): boolean
      local ran = false
      dispatch('lovr.simulate', simulations, function(run: (number) -> ()): boolean?
        ran = true
        run(dt)
        return nil
      end)
      return ran
    end,
    quit = function(): ()
      dispatch('lovr.quit', quits, function(run: () -> ()): boolean?
        run()
        return nil
      end)
    end,
    recenter = function(): ()
      dispatch('lovr.recenter', recenters, function(run: () -> ()): boolean?
        run()
        return nil
      end)
    end,
  }

  local function describe<T>(
    result: { inspection.Registration },
    source: string,
    list: { Entry<T> },
    phases: { read [number]: string },
    unphased: string?
  ): ()
    for _, entry in ipairs(list) do
      result[#result + 1] = inspection.registration(
        'handler',
        source,
        entry.owner,
        nil,
        entry.active and context:owns(entry.owner),
        { phase = phases[entry.rank] or unphased or 'quit', order = entry.order, sequence = entry.sequence }
      )
    end
  end
  local service: contract.Service = {
    inspect = function(_self: contract.Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      describe(result, 'frame.onUpdate', updates, contract.UPDATE_PHASES)
      describe(result, 'frame.onDraw', draws, contract.DRAW_PHASES)
      describe(result, 'frame.onKey', keys, contract.INPUT_PHASES)
      describe(result, 'frame.onKeyRelease', releases, contract.INPUT_PHASES)
      describe(result, 'frame.onBeforeKey', beforeKeys, {}, 'before-key')
      describe(result, 'frame.onText', texts, contract.INPUT_PHASES)
      describe(result, 'frame.onMouse', mice, contract.INPUT_PHASES)
      describe(result, 'frame.onSimulate', simulations, {}, 'simulate')
      describe(result, 'frame.onQuit', quits, {})
      describe(result, 'frame.onRecenter', recenters, {}, 'recenter')
      return inspection.snapshot(result, { active = context:active() })
    end,
    forwardKey = function(_self: contract.Service, event: contract.HostKeyEvent): boolean
      local press = held:find(event.source, event.key)
      local taker = if press then press.taker else nil
      if
        not context:active()
        or not press
        or press.event ~= event
        or press.forwarded
        or not taker
        or taker.rank ~= INPUT_RANKS.binding
      then
        return false
      end
      press.forwarded = true
      return dispatch('frame.forwardKey', keys, function(run: (contract.HostKeyEvent) -> boolean?): boolean?
        return run(event)
      end, function(entry: Taker): boolean
        return entry.rank >= INPUT_RANKS.delivery
      end) ~= nil
    end,
    isKeyDown = function(_self: contract.Service, key: KeyCode): boolean
      return held:find('capture', key) ~= nil or lovr.system.isKeyDown(key)
    end,
    isTyping = function(_self: contract.Service): boolean
      return held:any(function(key: KeyCode): boolean
        return translation.MODIFIER_KEYS[key] ~= true
      end)
    end,
    heldModifiers = function(_self: contract.Service, source: contract.InputSource): { number }
      return held:codes(source, function(key: KeyCode): boolean
        return translation.MODIFIER_KEYS[key] == true
      end)
    end,
    onUpdate = function(_self: contract.Service, owner: contract.Owner, handler: contract.UpdateHandler): plugin.Effect
      local rank, order = validate('onUpdate', handler, UPDATE)
      return (register(updates, owner, rank, order, handler.run))
    end,
    onDraw = function(_self: contract.Service, owner: contract.Owner, handler: contract.DrawHandler): plugin.Effect
      local rank, order = validate('onDraw', handler, DRAW)
      return (register(draws, owner, rank, order, handler.run))
    end,
    onKey = function(_self: contract.Service, owner: contract.Owner, handler: contract.KeyHandler): plugin.Effect
      local rank, order = validate('onKey', handler, INPUT)
      return (register(keys, owner, rank, order, handler.run))
    end,
    onKeyRelease = function(
      _self: contract.Service,
      owner: contract.Owner,
      handler: contract.KeyReleaseHandler
    ): plugin.Effect
      local rank, order = validate('onKeyRelease', handler, INPUT)
      return (register(releases, owner, rank, order, handler.run))
    end,
    onBeforeKey = function(
      _self: contract.Service,
      owner: contract.Owner,
      handler: contract.BeforeKeyHandler
    ): plugin.Effect
      local rank, order = validate('onBeforeKey', handler, UNPHASED)
      return (register(beforeKeys, owner, rank, order, handler.run))
    end,
    onText = function(_self: contract.Service, owner: contract.Owner, handler: contract.TextHandler): plugin.Effect
      local rank, order = validate('onText', handler, INPUT)
      return (register(texts, owner, rank, order, handler.run))
    end,
    onMouse = function(_self: contract.Service, owner: contract.Owner, handler: contract.MouseHandler): plugin.Effect
      local rank, order = validate('onMouse', handler, MOUSE)
      return (register(mice, owner, rank, order, handler.run :: (contract.HostMouseEvent) -> boolean?))
    end,
    onSimulate = function(
      _self: contract.Service,
      owner: contract.Owner,
      handler: contract.SimulateHandler
    ): plugin.Effect
      local rank, order = validate('onSimulate', handler, UNPHASED)
      return (register(simulations, owner, rank, order, handler.run))
    end,
    onQuit = function(_self: contract.Service, owner: contract.Owner, handler: contract.QuitHandler): plugin.Effect
      local rank, order = validate('onQuit', handler, UNPHASED)
      return (register(quits, owner, rank, order, handler.run))
    end,
    onRecenter = function(
      _self: contract.Service,
      owner: contract.Owner,
      handler: contract.RecenterHandler
    ): plugin.Effect
      local rank, order = validate('onRecenter', handler, UNPHASED)
      return (register(recenters, owner, rank, order, handler.run))
    end,
  }
  return service, dispatcher
end

export type Config = {}
export type Settings = {}
export type Service = contract.Service

-- Callback binding belongs to the provider effect, including when a plugin wraps its service.
local function build(context: plugin.Context): Service
  local service, dispatcher = create(context)
  context:effect(function(): () -> ()
    if bound then
      error('frame: another frame activation already receives the LÖVR callbacks', 0)
    end
    bound = dispatcher
    return function(): ()
      if bound == dispatcher then
        bound = nil
      end
    end
  end)
  return service
end

local provider = plugin.provider<<Config, Settings, Service>> {
  name = 'frame',
  capability = contract.capability,
  build = build,
}
frame.definition = provider.definition

-- Covers the pixels that the lenses hide at the near plane, so the depth test rejects everything drawn over them.
local function drawMask(pass: Pass): ()
  local mask = if lovr.headset then lovr.headset.getMask() else nil
  if mask then
    pass:push 'state'
    protected.call('lovr.draw', function(): ()
      pass:setShader 'mask'
      pass:setColor(0, 0, 0, 1)
      pass:draw(mask)
    end)
    pass:pop 'state'
  end
end

-- Starts from `lovr.load` and stops after quit handlers. `lovr.quit` always returns false.
function frame.install(hooks: Hooks): ()
  if type(hooks) ~= 'table' then
    error('frame install: the hooks are a table of fields, not a ' .. type(hooks), 2)
  end
  plugin.rejectUnknownFields('frame install', hooks, HOOK_KEYS, 2)
  local start, stop = hooks.start, hooks.stop
  if type(start) ~= 'function' or type(stop) ~= 'function' then
    error('frame install: start and stop are functions', 2)
  end

  function lovr.load(...: unknown)
    start()
  end

  function lovr.update(dt: number)
    local current = bound
    if current then
      current.update(dt)
    end
  end

  function lovr.draw(pass: Pass): (boolean, { Pass }?)
    drawMask(pass)
    local current = bound
    return false, if current then current.draw(pass) else nil
  end

  function lovr.keypressed(
    key: KeyCode,
    scancode: number,
    isrepeat: boolean,
    modifiers: translation.LovrModifiers?,
    source: string?
  )
    local current = bound
    if current then
      current.key(key, scancode, isrepeat, modifiers, sourceOf(source))
    end
  end

  function lovr.keyreleased(key: KeyCode, _scancode: number, _modifiers: translation.LovrModifiers?, source: string?)
    local current = bound
    if current then
      current.release(key, sourceOf(source), false)
    end
  end

  function lovr.textinput(text: string, code: number, modifiers: translation.LovrModifiers?, source: string?)
    local current = bound
    if current then
      current.text(text, code, modifiers, sourceOf(source))
    end
  end

  function lovr.mousemoved(x: number, y: number, dx: number, dy: number, source: string?)
    local current = bound
    if current then
      current.mouse { kind = 'move', x = x, y = y, dx = dx, dy = dy, source = sourceOf(source) }
    end
  end

  function lovr.mousepressed(x: number, y: number, button: number, source: string?)
    local current = bound
    if current then
      current.mouse { kind = 'press', x = x, y = y, button = button, source = sourceOf(source) }
    end
  end

  function lovr.mousereleased(x: number, y: number, button: number, source: string?)
    local current = bound
    if current then
      current.mouse { kind = 'release', x = x, y = y, button = button, source = sourceOf(source) }
    end
  end

  function lovr.wheelmoved(dx: number, dy: number, source: string?)
    local current = bound
    if current then
      current.mouse { kind = 'wheel', dx = dx, dy = dy, source = sourceOf(source) }
    end
  end

  -- LÖVR's simulator stays the fallback for a session with no simulate handler, or during a provider outage.
  local fallback = lovr.simulate
  function lovr.simulate(dt: number)
    local current = bound
    if current and current.simulate(dt) then
      return
    end
    if fallback then
      fallback(dt)
    end
  end

  function lovr.recenter()
    local current = bound
    if current then
      current.recenter()
    end
  end

  function lovr.quit(): boolean
    local current = bound
    if current then
      current.quit()
    end
    protected.call('lovr.quit', stop)
    return false
  end
end

return frame
