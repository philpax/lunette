-- A bass onset adds light in the bass palette hue. Each band has a fixture of its own, because a band's onset
-- check builds a fresh backdrop for each of its 16 snapshots and the fixtures run in parallel.

local testing = require '@testing'
local bands = require './support/bands'
local test = testing.suite()

test('a bass onset adds light in the bass palette hue', function(): ()
  bands.expectOnsetHue 'bass'
end)

return test
