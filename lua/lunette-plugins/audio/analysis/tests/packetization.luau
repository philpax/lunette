-- Analysis of one stream is identical however the PCM is split into packets and render frames.
local testing = require '@testing'
local expect = testing.expect
local features = require '../private/features'
local blocks = require './support/stream-blocks'
local test = testing.suite()

type Config = features.Config
type Hop = features.Hop
type Metadata = features.Metadata

local signal, block = blocks.signal, blocks.block

local function collect(samples: buffer, config: Config, chunks: { number }, separateFrames: boolean): { Hop }
  local analyser = features.new(config)
  local result = {}
  local offset, sequence, packet = 0, 0, 1
  local batch = analyser:beginFrame()
  while offset < buffer.len(samples) / 8 do
    local count = math.min(chunks[packet % #chunks + 1], buffer.len(samples) / 8 - offset)
    packet += 1
    sequence += 1
    if separateFrames then
      batch = analyser:beginFrame()
    end
    local first = #batch.hops + 1
    local metadata: Metadata = {
      frameCount = count,
      generation = 7,
      sequence = sequence,
      startFrame = 10000 + offset,
    }
    analyser:feed(block(samples, offset, count), metadata)
    expect.falsy(batch.gap, 'contiguous packetization has no gap')
    for index = first, #batch.hops do
      table.insert(result, batch.hops[index])
    end
    offset += count
  end
  return result
end

test('analysis_is_packetization_invariant', function()
  local frames = 9000
  local samples = signal(frames)
  for _, size in { 512, 1024, 2048 } do
    for _, hop in { size / 4, size / 2 } do
      local config = { size = size, hop = hop }
      local whole = collect(samples, config, { frames }, false)
      local fragmented = collect(samples, config, { 0, 1, 17, 511, 67, 2049, 3, 129 }, false)
      local rendered = collect(samples, config, { 31, 2000, 0, 1, 701, 50 }, true)
      local expectedCount = 1 + math.floor((frames - size) / hop)
      expect.equal(#whole, expectedCount, 'complete sample-time hops')
      expect.equal(#fragmented, #whole, 'fragmented hop count')
      expect.equal(#rendered, #whole, 'render-frame-independent hop count')
      local onsets = 0
      for index, wanted in whole do
        expect.equal(wanted.generation, 7, 'the stream generation')
        expect.equal(wanted.endFrame, 10000 + size + (index - 1) * hop, 'the exclusive end frame')
        if wanted.onset > 0 then
          onsets += 1
        end
        for _, actual in { fragmented[index], rendered[index] } do
          for _, key in
            { 'generation', 'endFrame', 'bassPower', 'midPower', 'treblePower', 'rms', 'peak', 'flux', 'onset' }
          do
            expect.equal(actual[key], wanted[key], 'packetization-invariant ' .. key)
          end
          for _, key in { 'spectrum', 'leftSpectrum', 'rightSpectrum' } do
            for band = 1, 8 do
              expect.equal(actual[key][band], wanted[key][band], 'packetization-invariant ' .. key .. ' band ' .. band)
            end
          end
        end
      end
      expect.truthy(onsets >= 2, 'several onsets survive in one render frame')
    end
  end
end)

return test
