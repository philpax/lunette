-- Reads the marks of the sky model back from the numbers a draw sends.
local scene = require '../../private/visualisation/scene'

local marks = {}

export type Mark = { from: vector, to: vector, radius: number, color: { number } }

function marks.read(data: { number }, count: number): { Mark }
  local result: { Mark } = {}
  for index = 0, count - 1 do
    local base = index * scene.MARK_NUMBERS
    result[index + 1] = {
      from = vector.create(data[base + 1], data[base + 2], data[base + 3]),
      to = vector.create(data[base + 5], data[base + 6], data[base + 7]),
      radius = data[base + 4],
      color = { data[base + 9], data[base + 10], data[base + 11], data[base + 12] },
    }
  end
  return result
end

return marks
