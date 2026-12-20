-- Keeps owner-scoped registrations in desktop composition order: by the composition position of each owner's entry,
-- then by registration order. A restarted or restored entry's registrations return to the entry's place rather than
-- moving behind later entries, so registration time does not decide the order.

local adapter = require '@lunette-plugin/adapter'

local ordered = {}

export type Entry<T> = {
  read owner: adapter.Owner,
  read value: T,
  -- Turns false when the registration ends, including during iteration over a snapshot.
  read active: boolean,
}

export type Ordered<T> = {
  -- Registers the value until the owner ends or the effect is disposed.
  add: (self: Ordered<T>, owner: adapter.Owner, value: T) -> adapter.Effect,
  -- A snapshot of the live registrations in order.
  list: (self: Ordered<T>) -> { Entry<T> },
}

type Item<T> = {
  owner: adapter.Owner,
  value: T,
  active: boolean,
}

-- `changed` runs after each registration joins and after each one leaves.
function ordered.new<T>(context: adapter.Context, changed: (() -> ())?): Ordered<T>
  local items: { Item<T> } = {}
  local function notify(): ()
    if changed then
      changed()
    end
  end
  -- Positions stay private to the registry, because they order owners only within one runtime.
  local positions: { [Item<T>]: number } = {}
  return {
    add = function(_self: Ordered<T>, owner: adapter.Owner, value: T): adapter.Effect
      local item: Item<T> = { owner = owner, value = value, active = true }
      -- Every owner that passes acquisition belongs to a runtime; an unknown position only keeps the order total.
      local position = adapter.ownerPosition(owner) or math.huge
      local effect = context:acquire(owner, function(): () -> ()
        local index = #items + 1
        for at, other in ipairs(items) do
          if position < positions[other] then
            index = at
            break
          end
        end
        positions[item] = position
        table.insert(items, index, item)
        return function(): ()
          item.active = false
          positions[item] = nil
          local found = table.find(items, item)
          if found then
            table.remove(items, found)
            notify()
          end
        end
      end)
      notify()
      return effect
    end,
    list = function(_self: Ordered<T>): { Entry<T> }
      return table.clone(items) :: any
    end,
  }
end

return ordered
