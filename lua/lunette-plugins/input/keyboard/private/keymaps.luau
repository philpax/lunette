-- The keymaps a keyboard chooses between, and the session keymap it sets from the chosen one. A keymap names the RMLVO
-- names a seat's keymap is compiled from; an absent name keeps the desktop's, so one with only a name is the desktop
-- keymap.
local lunette = require '@lunette'
local plugin = require '@lunette-plugin'
local protected = require '@lunette-plugins/diagnostics/protected-call'

local keymaps = {}

export type Keymap = {
  read name: string,
  read rules: string?,
  read model: string?,
  read layout: string?,
  read variant: string?,
  read options: string?,
}

export type Choice = {
  -- The names of the keymaps, in order.
  read names: { read [number]: string },
  -- The chosen keymap's name, or nil when there is no keymap to choose.
  read current: (Choice) -> string?,
  -- Sets the session keymap from the named keymap, answering whether it changed.
  read choose: (Choice, string) -> boolean,
}

local function apply(keymap: Keymap): boolean
  return protected.call(`keyboard keymap {keymap.name}`, function(): ()
    lunette.setKeymap {
      rules = keymap.rules,
      model = keymap.model,
      layout = keymap.layout,
      variant = keymap.variant,
      options = keymap.options,
    }
  end)
end

-- Sets the session keymap from the saved keymap, or the first, and returns the session to the desktop keymap when the
-- context ends. A keymap that does not compile is reported, and the session keymap stays as it was.
function keymaps.start(context: plugin.Context, given: { read [number]: Keymap }?, saved: string?): Choice
  local list = given or {}
  local names: { string } = {}
  local chosen: number? = nil
  for index, keymap in list do
    names[index] = keymap.name
    if keymap.name == saved then
      chosen = index
    end
  end
  if #list > 0 then
    chosen = chosen or 1
    apply(list[chosen :: number])
    context:effect(function(): () -> ()
      return function(): ()
        lunette.setKeymap {}
      end
    end)
  end
  return {
    names = names,
    current = function(_self: Choice): string?
      return if chosen then names[chosen] else nil
    end,
    choose = function(_self: Choice, name: string): boolean
      local index = table.find(names, name)
      if not index or index == chosen or not apply(list[index]) then
        return false
      end
      chosen = index
      return true
    end,
  }
end

return keymaps
