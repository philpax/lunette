-- Native mutations retain their original sink and seat until every inverse has been attempted.
local lunette = require '@lunette'
local contract = require '@lunette-contracts/focus'
local protected = require '@lunette-plugins/diagnostics/protected-call'

local native = {}

type Target = { read seat: lunette.Seat?, read sink: lunette.Sink, read keymapSeat: lunette.Seat? }
type Inverse = { read label: string, read run: () -> boolean }
export type Driver = {
  read key: (Target, number, { read [number]: lunette.ModifierName }, () -> boolean) -> contract.Result,
  -- Sets the modifiers and presses the key, and leaves both down until `lift`, `reset`, or another operation.
  read press: (Target, number, { read [number]: lunette.ModifierName }, () -> boolean) -> contract.Result,
  -- Releases the held key and its modifiers, and returns whether a key was held with that code.
  read lift: (number?) -> boolean,
  read text: (Target, string, { string }, () -> boolean) -> contract.Result,
  read reset: () -> boolean,
  read blocked: () -> contract.Result?,
}

type Consumed = { read kind: 'consumed' }
type Unhandled = { read kind: 'unhandled' }
type Refused = { read kind: 'refused', read message: string }
type Failed = { read kind: 'failed', read message: string }
-- The shared results are frozen because every caller receives the same table.
local CONSUMED: Consumed = table.freeze({ kind = 'consumed' } :: Consumed)
native.CONSUMED = CONSUMED
native.UNHANDLED = table.freeze({ kind = 'unhandled' } :: Unhandled)
local function refused(message: string): Refused
  return { kind = 'refused', message = message }
end
native.refused = refused
local function failed(message: string): Failed
  return { kind = 'failed', message = message }
end
native.failed = failed

function native.new(label: string, cleanup: ((boolean) -> ())?): Driver
  local pending: { Inverse } = {}
  -- The inverses of a held key, kept apart from a stroke's so a held key does not block the next operation, which
  -- releases it first.
  local held: { code: number, inverses: { Inverse } }? = nil
  local cleaning = false
  local unsafe: contract.Result? = nil

  local function invoke(operation: string, run: () -> boolean): contract.Result
    local accepted = false
    if not protected.call(label .. ': ' .. operation, function(): ()
      accepted = run()
    end) then
      return failed(operation .. ' raised; see the reported callback error')
    end
    return if accepted then CONSUMED else refused(operation .. ' was refused')
  end

  local function blocked(): contract.Result?
    if unsafe then
      return unsafe
    end
    if cleaning or #pending > 0 then
      return refused 'native input is already delivering or releasing a stroke'
    end
    return nil
  end

  local function reset(): boolean
    if cleaning then
      return false
    end
    local release = pending
    pending = {}
    if held then
      local inverses = held.inverses
      held = nil
      table.move(release, 1, #release, #inverses + 1, inverses)
      release = inverses
    end
    cleaning = true
    if cleanup then
      cleanup(true)
    end
    for index = #release, 1, -1 do
      local inverse = release[index]
      local result = invoke(inverse.label, inverse.run)
      if result.kind ~= 'consumed' and (unsafe == nil or result.kind == 'failed') then
        unsafe = result
      end
    end
    cleaning = false
    if cleanup then
      cleanup(false)
    end
    return unsafe == nil
  end

  local function live(target: Target): boolean
    return not target.sink.dead and (target.seat == nil or not target.seat.dead)
  end

  local function finish(result: contract.Result): contract.Result
    reset()
    return unsafe or result
  end

  -- Releases a held key before any other operation, as a physical keyboard's next key ends the repeat of the last.
  local function lift(code: number?): boolean
    local current = held
    if current == nil or (code ~= nil and current.code ~= code) then
      return false
    end
    reset()
    return true
  end

  -- Sets the modifiers and presses the key, recording each inverse before its operation so a refusal releases what
  -- was done. With `hold`, the inverses outlive the call.
  local function stroke(
    target: Target,
    code: number,
    modifiers: { read [number]: lunette.ModifierName },
    valid: () -> boolean,
    hold: boolean
  ): contract.Result
    lift()
    local refusal = blocked()
    if refusal then
      return refusal
    end
    if not valid() or not live(target) then
      return refused 'the native route is no longer live'
    end
    pending[#pending + 1] = {
      label = 'release modifiers',
      run = function(): boolean
        -- A window or a monitor that has gone holds nothing to clear.
        return not live(target) or target.sink:setModifiers({}, target.seat)
      end,
    }
    local result = invoke('set modifiers', function(): boolean
      return target.sink:setModifiers(table.clone(modifiers) :: { lunette.ModifierName }, target.seat)
    end)
    if result.kind ~= 'consumed' then
      return finish(result)
    end
    if not valid() or not live(target) or unsafe then
      return finish(refused 'the native route changed while setting modifiers')
    end
    pending[#pending + 1] = {
      label = 'release key',
      run = function(): boolean
        return not live(target) or target.sink:key(code, false, target.seat)
      end,
    }
    result = invoke('press key', function(): boolean
      return target.sink:key(code, true, target.seat)
    end)
    if result.kind == 'consumed' and not valid() then
      result = refused 'the native route changed while pressing the key'
    end
    if hold and result.kind == 'consumed' then
      held = { code = code, inverses = pending }
      pending = {}
      return result
    end
    result = finish(result)
    return if result.kind == 'consumed' and not valid()
      then refused 'the native route changed while releasing the key'
      else result
  end

  local function key(
    target: Target,
    code: number,
    modifiers: { read [number]: lunette.ModifierName },
    valid: () -> boolean
  ): contract.Result
    return stroke(target, code, modifiers, valid, false)
  end

  local function press(
    target: Target,
    code: number,
    modifiers: { read [number]: lunette.ModifierName },
    valid: () -> boolean
  ): contract.Result
    return stroke(target, code, modifiers, valid, true)
  end

  local function text(target: Target, value: string, scalars: { string }, valid: () -> boolean): contract.Result
    lift()
    local refusal = blocked()
    if refusal then
      return refusal
    end
    if not live(target) or not valid() then
      return refused 'the native route is no longer live'
    end
    if target.sink.domain == 'host' or target.sink.directText then
      local result = invoke('enter text', function(): boolean
        return target.sink:typeText(value, target.seat)
      end)
      return if result.kind == 'consumed' and not valid()
        then refused 'the text route changed during delivery'
        else result
    end
    local seat = target.keymapSeat or target.seat
    if seat == nil or seat.dead then
      return refused 'window text needs a live keymap seat'
    end
    for _, scalar in ipairs(scalars) do
      if not valid() or not live(target) then
        return refused 'the text route changed between characters'
      end
      local stroke: lunette.Stroke? = nil
      if
        not protected.call(label .. ': resolve text stroke', function(): ()
          stroke = seat:strokeFor(scalar)
        end)
      then
        return failed 'resolving a text stroke raised; see the reported callback error'
      end
      if not valid() then
        return refused 'the text route changed while resolving a character'
      end
      local resolved = stroke
      if resolved == nil then
        return refused('the keymap cannot represent character ' .. scalar)
      end
      local result = key(target, resolved.keycode, resolved.modifiers, valid)
      if result.kind ~= 'consumed' then
        return result
      end
    end
    return CONSUMED
  end

  return { key = key, press = press, lift = lift, text = text, reset = reset, blocked = blocked }
end

return native
