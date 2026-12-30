-- Covers a panel carried over the head: it keeps the roll it had while it is overhead, and eases back to upright once it
-- leaves, without turning over in one frame.
local testing = require '@testing'
local panelDesk = require '@testing/panel-desk'
local facing = require '@lunette-plugins/manipulation/facing'
local expect = testing.expect
local test = testing.suite()

test('a panel carried through the zenith keeps its roll and eases back upright', function()
  for _, aside in { 0, 0.15 } do
    local desk = panelDesk.boot()
    -- The hand is under the head's axis, so a turn of the wrist carries the panel over the head and down behind.
    desk.hand = vector.create(aside, 1.5, 0)
    local panel = desk:window(panelDesk.facing(vector.create(aside, 1.5, -1.5)))
    desk:grab(panel)
    local largest = 0
    local last = lovr.math.newMat4(panel.pose)
    local function carry(from: number, to: number, frames: number): ()
      for frame = 1, frames do
        desk:aim(0, math.rad(from + (to - from) * frame / frames))
        desk:run()
        largest = math.max(largest, panelDesk.turn(last, panel.pose))
        last:set(panel.pose)
      end
    end
    carry(0, 90, 100)
    local rx = panel.pose:mul(1, 0, 0, 0)
    expect.truthy(rx > 0.7, 'overhead the panel keeps the roll it had')
    carry(90, 160, 100)
    carry(160, 160, 144)
    -- The panel turns two and a half degrees a frame to ease back, and a little more to keep facing the head.
    expect.truthy(largest < 5, `no frame turns the panel far, but one turned it {largest} degrees`)
    local _, up = panel.pose:mul(0, 1, 0, 0)
    expect.truthy(up > 0.8, 'and it ends upright behind the head')
    desk:close()
  end
end)

return test
