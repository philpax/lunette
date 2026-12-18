local testing = require '@testing'
local expect = testing.expect
local features = require '../private/features'
local blocks = require './support/stream-blocks'
local test = testing.suite()

local signal, block = blocks.signal, blocks.block

test('duplicate old sequences and generations are consumed at most once', function()
  local analyser = features.new { size = 512 }
  local samples = signal(512)
  local batch = analyser:feed(samples, { frameCount = 512, generation = 2, sequence = 4, startFrame = 0 })
  expect.equal(#batch.hops, 1, 'the original block')
  analyser:feed(samples, { frameCount = 512, generation = 2, sequence = 4, startFrame = 0, gap = true })
  analyser:feed(samples, { frameCount = 512, generation = 2, sequence = 3, startFrame = 0 })
  analyser:feed(samples, { frameCount = 512, generation = 1, sequence = 100, startFrame = 0 })
  expect.equal(#batch.hops, 1, 'repeated retained blocks do not duplicate hops')
  expect.equal(batch.acceptedFrames, 512, 'repeated blocks use no input budget')
  expect.falsy(batch.gap, 'repeated blocks do not reset history')
  analyser:beginFrame()
  batch = analyser:feed(buffer.create(0), { frameCount = 0, generation = 2, sequence = 5, startFrame = 512 })
  expect.equal(#batch.hops, 0, 'a zero-frame block emits nothing')
  expect.falsy(batch.gap, 'a zero-frame block preserves continuity')
end)

test('every discontinuity resets carried windows and onset history', function()
  for _, discontinuity in
    {
      { generation = 2, sequence = 2, startFrame = 384 },
      { generation = 1, sequence = 3, startFrame = 384 },
      { generation = 1, sequence = 2, startFrame = 500 },
      { generation = 1, sequence = 2, startFrame = 384, gap = true },
    }
  do
    local analyser = features.new { size = 512 }
    local samples = signal(1024)
    analyser:feed(block(samples, 0, 384), { frameCount = 384, generation = 1, sequence = 1, startFrame = 0 })
    analyser:beginFrame()
    local batch = analyser:feed(block(samples, 384, 128), {
      frameCount = 128,
      generation = discontinuity.generation,
      sequence = discontinuity.sequence,
      startFrame = discontinuity.startFrame,
      gap = discontinuity.gap,
    })
    expect.truthy(batch.gap, 'the discontinuity is explicit')
    expect.equal(#batch.hops, 0, 'old carry cannot complete a new window')
    analyser:feed(block(samples, 512, 384), {
      frameCount = 384,
      generation = discontinuity.generation,
      sequence = discontinuity.sequence + 1,
      startFrame = discontinuity.startFrame + 128,
    })
    expect.equal(#batch.hops, 1, 'a complete new window')
    expect.equal(batch.hops[1].flux, 0, 'the flux baseline resets')
    expect.equal(batch.hops[1].endFrame, discontinuity.startFrame + 512, 'new sample time')
    analyser:reset()
    analyser:beginFrame()
    batch = analyser:feed(block(samples, 0, 512), { frameCount = 512, generation = 0, sequence = 0, startFrame = 0 })
    expect.equal(#batch.hops, 1, 'reset accepts a fresh stream')
    expect.falsy(batch.gap, 'explicit reset has no implicit previous generation')
  end
end)

test('a gap after complete hops cannot create a false onset from the previous stream', function()
  local analyser = features.new { size = 512 }
  analyser:feed(signal(2048), { frameCount = 2048, generation = 1, sequence = 1, startFrame = 0 })
  analyser:beginFrame()
  local batch = analyser:feed(signal(512), {
    frameCount = 512,
    generation = 1,
    sequence = 2,
    startFrame = 2048,
    gap = true,
  })
  expect.truthy(batch.gap, 'the gap after complete output is explicit')
  expect.equal(#batch.hops, 1, 'the new stream needs a full window')
  expect.equal(batch.hops[1].flux, 0, 'the previous magnitudes are not a flux baseline')
  expect.equal(batch.hops[1].onset, 0, 'the gap cannot create an onset')
  expect.equal(batch.latest, batch.hops[1], 'a fresh complete window after a reset becomes current steady data')
end)

test('input budgets malformed PCM and invalid samples have bounded explicit outcomes', function()
  local analyser = features.new { size = 512 }
  local samples = signal(12000)
  local reusable = analyser:beginFrame()
  local batch = analyser:feed(samples, { frameCount = 12000, generation = 1, sequence = 1, startFrame = 0 })
  expect.equal(batch, reusable, 'the batch is reused')
  expect.truthy(#batch.hops <= 94, 'the output hop bound')
  expect.equal(batch.acceptedFrames, 12000, 'the input frame bound')
  local priorCount = #batch.hops
  analyser:feed(block(samples, 0, 1), { frameCount = 1, generation = 1, sequence = 2, startFrame = 12000 })
  expect.truthy(batch.gap, 'excess input produces a gap')
  expect.equal(batch.gapReason, 'capacity', 'the capacity reason')
  expect.equal(batch.droppedFrames, 1, 'the discarded frame count')
  expect.equal(#batch.hops, priorCount, 'existing output records remain available')
  expect.equal(batch.latest, nil, 'the capacity reset clears current steady history despite earlier output')
  expect.equal(analyser:beginFrame(), reusable, 'the next frame retains the batch allocation')
  expect.equal(#batch.hops, 0, 'the next frame clears its output')
  batch = analyser:feed(block(samples, 0, 128), { frameCount = 128, generation = 1, sequence = 3, startFrame = 12001 })
  expect.equal(#batch.hops, 0, 'the excess reset carry')
  local oversized = buffer.create(12001 * 8)
  analyser:beginFrame()
  batch = analyser:feed(oversized, { frameCount = 12001, generation = 1, sequence = 4, startFrame = 12129 })
  expect.equal(batch.droppedFrames, 12001, 'an oversized block is dropped without scanning')
  expect.equal(batch.acceptedFrames, 0, 'oversized input is not accepted')
  local invalid = signal(512)
  buffer.writef32(invalid, 0, 0 / 0)
  analyser:beginFrame()
  batch = analyser:feed(invalid, { frameCount = 512, generation = 1, sequence = 5, startFrame = 24130 })
  expect.equal(batch.gapReason, 'invalidSamples', 'non-finite PCM is explicit')
  expect.equal(#batch.hops, 0, 'invalid PCM produces no partial result')
  local badMetadata = {
    { frameCount = -1, generation = 1, sequence = 6, startFrame = 0 },
    { frameCount = 0, generation = 0 / 0, sequence = 6, startFrame = 0 },
    { frameCount = 0, generation = 1, sequence = 6.5, startFrame = 0 },
    { frameCount = 1, generation = 1, sequence = 6, startFrame = 9007199254740991 },
    { frameCount = 1, generation = 1, sequence = 6, startFrame = 0 },
  }
  for _, metadata in badMetadata do
    expect.raises(function()
      analyser:feed(buffer.create(0), metadata)
    end, 'audio analysis:')
  end
  for _, config in { { size = 256 }, { size = 512, hop = 64 }, { sampleRate = 44100 } } do
    expect.raises(function()
      features.new(config)
    end, 'audio analysis:')
  end
end)

return test
