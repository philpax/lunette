-- Carries the physical keyboard to the focused target. A key reaches a native target as a held press, and the source
-- keeps the sink and the seat of each press until it has released the key there. A local receiver gets the key, its
-- repeats, and the text that the key types.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local contract = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local native = require './source-native'
local routing = require './routing'
local validation = require './validation'

local physical = {}

-- A key held down on a sink. `keyboard` names the keyboard that the sink's keys share: the seat of a window sink, or
-- the host's one keyboard, which every monitor's sink reaches.
type Held = {
  read code: number,
  read sink: lunette.Sink,
  read seat: lunette.Seat?,
  read keyboard: string,
}
-- The claim of the latest key press on the text that follows it: the route it reached, and whether the receiver left
-- the key to type.
type Typing = { read revision: number, read open: boolean }
type MutableSource = {
  dead: boolean,
  press: (contract.PhysicalSource, contract.PhysicalKey) -> contract.Result,
  release: (contract.PhysicalSource, number) -> boolean,
  text: (contract.PhysicalSource, string) -> contract.Result,
  settle: (contract.PhysicalSource) -> (),
  reset: (contract.PhysicalSource) -> boolean,
  destroy: (contract.PhysicalSource) -> boolean,
}

local CONSUMED: contract.Result, UNHANDLED: contract.Result = native.CONSUMED, native.UNHANDLED
local refused, failed = native.refused, native.failed

local LOCKS: { lunette.ModifierName } = { 'capsLock', 'numLock' }
local LOCK_KEYS: { [number]: boolean } = { [keys.CODES.capsLock] = true, [keys.CODES.numLock] = true }

local function declined(result: contract.Result): boolean
  return result.kind == 'unhandled'
end

local function keyboardOf(sink: lunette.Sink, seat: lunette.Seat?): string
  if sink.domain == 'host' then
    return 'host'
  end
  local named = seat or lunette.defaultSeat()
  return if named then 'seat ' .. named.id else 'default seat'
end

-- Answers the source, how it leads the held modifiers onto a sink, and its inverse.
function physical.new(
  context: plugin.Context,
  owner: contract.Owner,
  options: contract.PhysicalOptions,
  given: routing.Routing
): (contract.PhysicalSource, (lunette.Sink) -> (), () -> ())
  validation.physicalOptions(options)
  local current: routing.Routing? = given
  local label = 'focus: physical source owner ' .. plugin.ownerLabel(owner)
  local dead, busy, releasing = false, false, false
  local unsafe: contract.Result? = nil
  local held: { Held } = {}
  -- The keys that a local receiver holds, each with the route revision it was pressed on.
  local localKeys: { [number]: number } = {}
  local typing: Typing? = nil
  -- The locks last set on each window keyboard.
  local locked: { [string]: string } = {}
  local source: MutableSource

  local function down(code: number, keyboard: string): boolean
    for _, entry in held do
      if entry.code == code and entry.keyboard == keyboard then
        return true
      end
    end
    return false
  end

  -- Forgets each entry before its release, so a release that re-enters the source never repeats. A live sink that
  -- refuses a release may keep the key down, so the source then delivers nothing further.
  local function letGo(entries: { Held }): boolean
    if #entries == 0 then
      return unsafe == nil
    end
    local outer = releasing
    releasing = true
    if not outer and given.cleanup then
      given.cleanup(true)
    end
    for index = #entries, 1, -1 do
      local entry = entries[index]
      local at = table.find(held, entry)
      if at then
        table.remove(held, at)
        local seat = entry.seat
        if seat == nil or not seat.dead then
          local accepted = false
          local ok = protected.call(label .. ': release key', function(): ()
            accepted = entry.sink:key(entry.code, false, seat)
          end)
          if not entry.sink.dead and not (ok and accepted) then
            unsafe = if ok
              then refused 'release key was refused'
              else failed 'release key raised; see the reported callback error'
          end
        end
      end
    end
    releasing = outer
    if not outer and given.cleanup then
      given.cleanup(false)
    end
    return unsafe == nil
  end

  local function reset(): boolean
    table.clear(localKeys)
    return letGo(table.clone(held))
  end

  -- Presses a key on a sink unless its keyboard already holds it there. The entry exists before the native call, so a
  -- route change during the call releases the key.
  local function hold(sink: lunette.Sink, seat: lunette.Seat?, code: number): contract.Result
    local keyboard = keyboardOf(sink, seat)
    if down(code, keyboard) then
      return CONSUMED
    end
    local entry: Held = table.freeze { code = code, sink = sink, seat = seat, keyboard = keyboard }
    table.insert(held, entry)
    local accepted = false
    local ok = protected.call(label .. ': press key', function(): ()
      accepted = sink:key(code, true, seat)
    end)
    if not ok then
      letGo { entry }
      return failed 'press key raised; see the reported callback error'
    elseif not table.find(held, entry) then
      return refused 'the native route changed while pressing the key'
    elseif not accepted then
      table.remove(held, table.find(held, entry) :: number)
      return refused 'press key was refused'
    end
    return CONSUMED
  end

  local function lead(sink: lunette.Sink, seat: lunette.Seat?): contract.Result
    for _, code in options.modifiers(sink.domain) do
      local result = hold(sink, seat, code)
      if result.kind ~= 'consumed' then
        return result
      end
    end
    return CONSUMED
  end

  -- Brings the lock state of a window's seat to the state the host event reports, before the first key held there. A
  -- lock key then toggles the seat's own state as it does the host's. The host keeps its own locks.
  local function syncLocks(
    sink: lunette.Sink,
    seat: lunette.Seat?,
    modifiers: { read [number]: lunette.ModifierName }
  ): contract.Result
    local keyboard = keyboardOf(sink, seat)
    for _, entry in held do
      if entry.keyboard == keyboard then
        return CONSUMED
      end
    end
    local locks: { lunette.ModifierName } = {}
    for _, name in LOCKS do
      if table.find(modifiers :: { lunette.ModifierName }, name) then
        table.insert(locks, name)
      end
    end
    local wanted = table.concat(locks, ' ')
    if wanted == '' and (locked[keyboard] or '') == '' then
      return CONSUMED
    end
    locked[keyboard] = wanted
    local accepted = false
    if
      not protected.call(label .. ': set locks', function(): ()
        accepted = sink:setModifiers(locks, seat)
      end)
    then
      return failed 'set locks raised; see the reported callback error'
    end
    return if accepted then CONSUMED else refused 'set locks was refused'
  end

  local function pressNative(target: contract.NativeTarget, key: contract.PhysicalKey): contract.Result
    local sink, seat = target.sink, target.seat
    if key.isRepeat then
      return CONSUMED
    end
    if sink.domain == 'window' and not LOCK_KEYS[key.code] then
      local synced = syncLocks(sink, seat, key.modifiers)
      if synced.kind ~= 'consumed' then
        return synced
      end
    end
    local led = lead(sink, seat)
    if led.kind ~= 'consumed' then
      return led
    end
    return hold(sink, seat, key.code)
  end

  local function receiver(snapshot: routing.Snapshot, operation: string, run: () -> ()): boolean
    return protected.call(
      `focus: receiver {plugin.ownerLabel(snapshot.owner or owner)}: {operation} (source owner {plugin.ownerLabel(owner)})`,
      run
    )
  end

  local function pressLocal(
    snapshot: routing.Snapshot,
    target: contract.LocalTarget,
    key: contract.PhysicalKey
  ): contract.Result
    if not key.isRepeat then
      localKeys[key.code] = snapshot.revision
    elseif localKeys[key.code] ~= snapshot.revision then
      return refused 'the key was pressed on another route'
    end
    local accepted = false
    local ok = receiver(snapshot, 'key', function(): ()
      accepted = target.receiver.key(table.freeze {
        code = key.code,
        modifiers = key.modifiers,
        source = 'physical' :: contract.SourceKind,
        isRepeat = key.isRepeat,
      })
    end)
    if not ok then
      return failed 'the receiver key callback raised; see the reported callback error'
    end
    return if accepted then CONSUMED else UNHANDLED
  end

  local function route(snapshot: routing.Snapshot, key: contract.PhysicalKey): contract.Result
    local target = snapshot.target
    if target == nil then
      return UNHANDLED
    elseif target.kind == 'native' then
      return pressNative(target, key)
    end
    return pressLocal(snapshot, target, key)
  end

  local function press(snapshot: routing.Snapshot, key: contract.PhysicalKey): contract.Result
    local result = route(snapshot, key)
    -- A modifier key types nothing, so the text of the key held before it still reaches its receiver.
    if keys.MODIFIER_KEYS[key.code] == nil then
      typing = table.freeze {
        revision = snapshot.revision,
        open = declined(result) and not keys.commandChord(key.modifiers),
      }
    end
    return result
  end

  local function typeLocal(snapshot: routing.Snapshot, target: contract.LocalTarget, value: string): contract.Result
    local accepted = false
    local ok = receiver(snapshot, 'text', function(): ()
      accepted = target.receiver.text(value)
    end)
    if not ok then
      return failed 'the receiver text callback raised; see the reported callback error'
    end
    return if accepted then CONSUMED else UNHANDLED
  end

  local function typeText(snapshot: routing.Snapshot, value: string): contract.Result
    local target = snapshot.target
    local claim = typing
    local open = claim == nil or (claim.open and claim.revision == snapshot.revision)
    if not open or target == nil or target.kind ~= 'local' then
      return UNHANDLED
    end
    return typeLocal(snapshot, target, value)
  end

  -- Runs one delivery with the current route, or refuses it. Delivery never re-enters.
  local function deliver(run: (routing.Snapshot) -> contract.Result): contract.Result
    local service = current
    if dead or service == nil or not context:owns(owner) then
      return refused 'the source is no longer live'
    elseif busy or releasing then
      return refused 'the source is already delivering an operation'
    elseif unsafe then
      return unsafe
    end
    local refusal = service.blocked()
    if refusal then
      return refusal
    end
    busy = true
    local result: contract.Result = UNHANDLED
    local ok = protected.call(label .. ': delivery', function(): ()
      result = run(service.snapshot())
    end)
    busy = false
    return if ok then result else failed 'source delivery raised; see the reported callback error'
  end

  local function destroy(notifyProvider: boolean): boolean
    if dead then
      return false
    end
    local release = if notifyProvider and current then current.dispose else nil
    dead, source.dead = true, true
    current = nil
    local cleaned = reset()
    if release and not protected.call(label .. ': release provider registration', release) then
      cleaned = false
    end
    return cleaned
  end

  source = {
    dead = false,
    press = function(_self: contract.PhysicalSource, key: contract.PhysicalKey): contract.Result
      local invalid = validation.physicalKey(key)
      if invalid then
        return refused(invalid)
      end
      return deliver(function(snapshot: routing.Snapshot): contract.Result
        return press(snapshot, key)
      end)
    end,
    release = function(_self: contract.PhysicalSource, code: number): boolean
      localKeys[code] = nil
      local entries: { Held } = {}
      for _, entry in held do
        if entry.code == code then
          table.insert(entries, entry)
        end
      end
      letGo(entries)
      return #entries > 0
    end,
    text = function(_self: contract.PhysicalSource, value: string): contract.Result
      if type(value) ~= 'string' or utf8.len(value) == nil then
        return refused 'text is not valid UTF-8'
      end
      return deliver(function(snapshot: routing.Snapshot): contract.Result
        return typeText(snapshot, value)
      end)
    end,
    settle = function(_self: contract.PhysicalSource): ()
      typing = nil
    end,
    reset = function(_self: contract.PhysicalSource): boolean
      return reset()
    end,
    destroy = function(_self: contract.PhysicalSource): boolean
      return destroy(true)
    end,
  }
  return source,
    function(sink: lunette.Sink): ()
      deliver(function(snapshot: routing.Snapshot): contract.Result
        local target = snapshot.target
        local focused = target ~= nil and target.kind == 'native' and target.sink == sink
        if sink.dead or not (focused or sink.domain == 'host') then
          return UNHANDLED
        end
        return lead(sink, if focused and target and target.kind == 'native' then target.seat else nil)
      end)
    end,
    function(): ()
      if not dead and not destroy(false) then
        error('focus source cleanup: native state could not be released', 0)
      end
    end
end

return physical
