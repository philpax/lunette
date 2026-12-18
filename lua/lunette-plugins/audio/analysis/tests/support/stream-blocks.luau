-- Builds the stereo test signal and copies slices of it, so streaming tests can split one stream into packets.

local blocks = {}

function blocks.signal(count: number): buffer
  local samples = buffer.create(count * 8)
  for frame = 0, count - 1 do
    local amplitude = if frame % 3000 < 1300 then 0.02 else 0.5
    local left = amplitude * math.sin(2 * math.pi * 1125 * frame / 48000)
    local right = -left + 0.1 * math.sin(2 * math.pi * 4500 * frame / 48000)
    buffer.writef32(samples, frame * 8, left)
    buffer.writef32(samples, frame * 8 + 4, right)
  end
  return samples
end

function blocks.block(samples: buffer, start: number, count: number): buffer
  local result = buffer.create(count * 8)
  buffer.copy(result, 0, samples, start * 8, count * 8)
  return result
end

return blocks
