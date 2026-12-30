-- Covers the desktop simulator's window aims: an offset takes the shorter way round, and a head pose compares as the
-- same only when it has not moved.
local testing = require '@testing'
local window = require '../private/window'
local expect = testing.expect
local test = testing.suite()

test('an offset between aims takes the shorter way round', function()
  local across = window.offset({ yaw = 3, pitch = 0.1 }, { yaw = -3, pitch = 0.3 })
  expect.near(across.yaw, 2 * math.pi - 6, 1e-12, 'across the back, the short way')
  expect.near(across.pitch, 0.2, 1e-12, 'the pitch as it is')
  expect.near(window.offset({ yaw = -3, pitch = 0 }, { yaw = 3, pitch = 0 }).yaw, 6 - 2 * math.pi, 1e-12, 'and back')
  expect.near(window.offset({ yaw = 0.2, pitch = 0 }, { yaw = 0.5, pitch = 0 }).yaw, 0.3, 1e-12, 'a short offset')
  local converged = window.converge(across, { yaw = 0, pitch = 0 }, { yaw = 0.1, pitch = 0 })
  local shorter = assert(converged, 'part of the offset remains')
  expect.truthy(math.abs(shorter.yaw) < math.abs(across.yaw), 'converging shortens it')
  expect.truthy(shorter.yaw > 0, 'without turning it round')
end)

test('a head pose is the same only while it has not moved', function()
  local head = lovr.math.newMat4():translate(0.1, 1.6, 0.2):rotate(0.3, 0, 1, 0)
  expect.truthy(window.samePose(head, lovr.math.newMat4(head)), 'a copy is the same')
  local turned = lovr.math.newMat4(head):rotate(0.01, 0, 1, 0)
  expect.falsy(window.samePose(head, turned), 'a turn is not')
  local moved = lovr.math.newMat4():translate(0.1, 1.7, 0.2):rotate(0.3, 0, 1, 0)
  expect.falsy(window.samePose(head, moved), 'nor a move')
end)

return test
