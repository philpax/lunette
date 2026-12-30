-- The state of a keyboard manipulation in the manner of Blender's modal transforms: its operation, the constraint that
-- the axis and plane keys set, and the value that typed digits, a period, a minus, and Backspace set.
-- docs/development/ui/manipulation.md#precise-manipulation specifies the modal mapping.
local modal = {}

export type Mode = 'move' | 'rotate' | 'scale'

-- Whose axes a constraint follows: the target's own, or the workspace frame's.
export type Axes = 'target' | 'frame'

-- No constraint, an axis, or the plane that excludes an axis. `axis` is 1, 2, or 3 for x, y, or z.
export type Constraint =
  { read kind: 'free' }
  | { read kind: 'axis', read axis: number, read axes: Axes }
  | { read kind: 'plane', read axis: number, read axes: Axes }

-- A typed value is its sign and its digits, with at most one period among them. Nothing is typed while the digits are
-- empty and the sign is positive.
export type State = {
  read mode: Mode,
  constraint: Constraint,
  negative: boolean,
  digits: string,
}

-- The keys that type a value's characters on a common layout, which the value binding registers for inspection and
-- conflict checking. The session types the text that a key produces, so the user's layout decides the character.
local CHARACTER_KEYS: { KeyCode } = { '.', 'kp.', '-', 'kp-' }
for digit = 0, 9 do
  table.insert(CHARACTER_KEYS, tostring(digit) :: KeyCode)
  table.insert(CHARACTER_KEYS, `kp{digit}` :: KeyCode)
end
modal.CHARACTER_KEYS = table.freeze(CHARACTER_KEYS)

-- The value character that each typed character stands for. A comma is the decimal mark of many layouts, whose keypad
-- types it, so it stands for the period.
local CHARACTERS: { [string]: string } = { ['.'] = '.', [','] = '.', ['-'] = '-' }
for digit = 0, 9 do
  CHARACTERS[tostring(digit)] = tostring(digit)
end

-- The axis that each axis key names.
local AXES: { [KeyCode]: number } = { x = 1, y = 2, z = 3 }

-- A value longer than this is no value a user means, so further digits are ignored.
local LONGEST = 12

function modal.new(mode: Mode): State
  return { mode = mode, constraint = { kind = 'free' }, negative = false, digits = '' }
end

-- The value character that a typed character stands for, or nil for one that types no part of a value.
function modal.character(text: string): string?
  return CHARACTERS[text]
end

-- The axis that a key names, or nil for a key that names none.
function modal.axisOf(key: KeyCode): number?
  return AXES[key]
end

-- Constrains the manipulation to an axis, or to the plane that excludes it. The same key again switches from the
-- target's axes to the workspace frame's, and a third time clears the constraint, as in Blender. A new key starts with
-- the target's axes. A scale is uniform, so no axis or plane constrains it. Answers whether the constraint changed.
function modal.constrain(state: State, axis: number, plane: boolean): boolean
  if state.mode == 'scale' then
    return false
  end
  local kind: 'axis' | 'plane' = if plane then 'plane' else 'axis'
  local current = state.constraint
  local axes: Axes = 'target'
  if (current.kind == 'axis' or current.kind == 'plane') and current.kind == kind and current.axis == axis then
    if current.axes == 'frame' then
      state.constraint = { kind = 'free' }
      return true
    end
    axes = 'frame'
  end
  local constraint: Constraint = if plane
    then { kind = 'plane', axis = axis, axes = axes }
    else { kind = 'axis', axis = axis, axes = axes }
  state.constraint = constraint
  return true
end

-- Moves the constraint to the next axis: X, Y, Z, then none. The next axis keeps whose axes the current one follows. No
-- axis constrains a uniform scale. Answers whether the constraint changed.
function modal.cycle(state: State): boolean
  if state.mode == 'scale' then
    return false
  end
  local current = state.constraint
  local constraint: Constraint = if current.kind ~= 'axis'
    then { kind = 'axis', axis = 1, axes = 'target' }
    elseif current.axis < 3 then { kind = 'axis', axis = current.axis + 1, axes = current.axes }
    else { kind = 'free' }
  state.constraint = constraint
  return true
end

-- Types a character: a digit, the one period, or a minus, which switches the sign wherever it is typed. Answers
-- whether the typed value changed.
function modal.type(state: State, character: string): boolean
  if character == '-' then
    state.negative = not state.negative
    return true
  end
  if #state.digits >= LONGEST or (character == '.' and string.find(state.digits, '.', 1, true)) then
    return false
  end
  state.digits ..= character
  return true
end

-- Erases the last character typed: the last digit or period, and then the sign. Answers whether anything was erased.
function modal.erase(state: State): boolean
  if #state.digits > 0 then
    state.digits = string.sub(state.digits, 1, -2)
    return true
  elseif state.negative then
    state.negative = false
    return true
  end
  return false
end

-- Whether a value is typed, which then sets the manipulation in place of the mouse.
function modal.typing(state: State): boolean
  return state.negative or #state.digits > 0
end

-- The typed value, or nil while nothing is typed. Digits that are not yet a number, such as a lone period, are zero.
function modal.value(state: State): number?
  if not modal.typing(state) then
    return nil
  end
  local magnitude = tonumber(state.digits) or 0
  return if state.negative then -magnitude else magnitude
end

-- The typed value as the user typed it.
function modal.text(state: State): string
  return (if state.negative then '-' else '') .. state.digits
end

return modal
