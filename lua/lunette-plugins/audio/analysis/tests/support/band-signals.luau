-- Synthesises mono signals and feeds them to a real feature analyser the way the provider does.
local features = require '../../private/features'

type Hop = features.Hop

local signals = {}

-- Feeds mono samples in render-sized blocks, as the provider does, and returns every completed hop.
function signals.hops(size: number, frames: number, sample: (number) -> number): { Hop }
  local analyser = features.new { size = size }
  local result: { Hop } = {}
  local block = 4800
  for index = 0, frames // block - 1 do
    analyser:beginFrame()
    local pcm = buffer.create(block * 8)
    for frame = 0, block - 1 do
      local value = sample(index * block + frame)
      buffer.writef32(pcm, frame * 8, value)
      buffer.writef32(pcm, frame * 8 + 4, value)
    end
    local metadata = { frameCount = block, generation = 1, sequence = index + 1, startFrame = index * block }
    for _, hop in analyser:feed(pcm, metadata).hops do
      table.insert(result, hop)
    end
  end
  return result
end

function signals.noise(seed: number): () -> number
  local state = seed
  return function(): number
    state = (state * 1103515245 + 12345) % 2147483648
    return state / 2147483648 * 2 - 1
  end
end

return signals
