-- The keys that each source's dispatched events show held, each with the handler that took its press, which alone
-- receives its repeats.
local contract = require '@lunette-contracts/frame'

local presses = {}

export type Press<T> = {
  read key: KeyCode,
  read code: number?,
  event: contract.HostKeyEvent?,
  taker: T?,
  -- Whether `forwardKey` has sent the press on to delivery, which it does once.
  forwarded: boolean,
}

export type Held<T> = {
  read find: (Held<T>, contract.InputSource, KeyCode) -> Press<T>?,
  -- Records a press. A press of a key that already counts as held lost its release, so it starts over.
  read press: (Held<T>, contract.InputSource, KeyCode, number?) -> Press<T>,
  read remove: (Held<T>, contract.InputSource, KeyCode) -> (),
  -- The held keys, latest first.
  read keys: (Held<T>, contract.InputSource) -> { KeyCode },
  -- The evdev codes of the held keys that the predicate accepts, in press order.
  read codes: (Held<T>, contract.InputSource, (KeyCode) -> boolean) -> { number },
  -- Whether any source holds a key that the predicate accepts.
  read any: (Held<T>, (KeyCode) -> boolean) -> boolean,
}

function presses.new<T>(): Held<T>
  local held: { [contract.InputSource]: { Press<T> } } = { window = {}, capture = {} }
  local function indexOf(source: contract.InputSource, key: KeyCode): number?
    for index, press in held[source] do
      if press.key == key then
        return index
      end
    end
    return nil
  end
  local function remove(source: contract.InputSource, key: KeyCode): ()
    local index = indexOf(source, key)
    if index then
      table.remove(held[source], index)
    end
  end
  return {
    find = function(_self: Held<T>, source: contract.InputSource, key: KeyCode): Press<T>?
      local index = indexOf(source, key)
      return if index then held[source][index] else nil
    end,
    press = function(_self: Held<T>, source: contract.InputSource, key: KeyCode, code: number?): Press<T>
      remove(source, key)
      local press: Press<T> = { key = key, code = code, event = nil, taker = nil, forwarded = false }
      table.insert(held[source], press)
      return press
    end,
    remove = function(_self: Held<T>, source: contract.InputSource, key: KeyCode): ()
      remove(source, key)
    end,
    keys = function(_self: Held<T>, source: contract.InputSource): { KeyCode }
      local list = held[source]
      local keys: { KeyCode } = {}
      for index = #list, 1, -1 do
        table.insert(keys, list[index].key)
      end
      return keys
    end,
    codes = function(_self: Held<T>, source: contract.InputSource, accepts: (KeyCode) -> boolean): { number }
      local codes: { number } = {}
      for _, press in held[source] do
        local code = press.code
        if code and accepts(press.key) then
          table.insert(codes, code)
        end
      end
      return codes
    end,
    any = function(_self: Held<T>, accepts: (KeyCode) -> boolean): boolean
      for _, list in held do
        for _, press in list do
          if accepts(press.key) then
            return true
          end
        end
      end
      return false
    end,
  }
end

return presses
