-- Covers the face action: the panel context menu offers it for a posed panel, it turns the panel to face the head with
-- roll from the workspace frame's up as a session that commits at once, it skips the registered stages, and the
-- transform lock disables it.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local menu = require '@lunette-contracts/menu'
local fixture = require './support/fixture'
local expect = testing.expect
local test = testing.suite()

local ID = 'desktop/grab/face'

local function find(service: menu.Service, surface: fixture.Surface): menu.PanelDescriptor?
  for _, descriptor in service:listPanel(surface :: any) do
    if descriptor.id == ID then
      return descriptor
    end
  end
  return nil
end

test('the face action turns a panel to face the head as one committed session, past the registered stages', function()
  local f = fixture { entries = { 'menu' } }
  local menus = assert(f.session:observe(menu.capability).service)
  local panel = f:surface 'panel'
  panel.pose:set(lovr.math.newMat4():translate(1, 0.5, -2):rotate(0.6, 0, 1, 0):rotate(0.3, 0, 0, 1))
  local staged = 0
  f.service:addStage(f.owner, {
    kind = 'constraint',
    run = function(_session: interaction.Session, state: interaction.TargetState): interaction.TargetState
      staged += 1
      return state
    end,
  })
  local descriptor = assert(find(menus, panel), 'the menu offers the action for a posed panel')
  expect.equal(descriptor.label, 'Face', 'with its label')
  expect.equal(menus:invokePanel(ID, panel :: any, descriptor.token).kind, 'invoked', 'the action runs')
  local fx, fy, fz = panel.pose:mul(0, 0, 1, 0)
  local px, py, pz = panel.pose:getPosition()
  local toward = vector.normalize(vector.pack(-px, -py, -pz))
  expect.near(vector.dot(vector.pack(fx, fy, fz), toward), 1, 1e-5, 'the panel faces the head')
  local rx, ry, rz = panel.pose:mul(1, 0, 0, 0)
  expect.near(vector.dot(vector.pack(rx, ry, rz), vector.pack(0, 1, 0)), 0, 1e-5, 'with its roll from the up')
  expect.equal(#f.drops, 1, 'as a session that commits at once')
  expect.equal(staged, 0, 'which skips the registered stages')
  f:close()
end)

test('the transform lock disables the face action, and a panel without a pose is not offered it', function()
  local f = fixture { entries = { 'menu' } }
  local menus = assert(f.session:observe(menu.capability).service)
  local panel = f:surface 'panel'
  panel.transformLocked = true
  local descriptor = assert(find(menus, panel), 'a locked panel still lists the action')
  expect.falsy(descriptor.enabled, 'disabled')
  expect.equal(menus:invokePanel(ID, panel :: any, descriptor.token).kind, 'unavailable', 'and refused')
  expect.equal(#f.drops, 0, 'so nothing moves')
  local unposed = f:surface 'unposed'
  unposed.setPose = nil :: any
  expect.equal(find(menus, unposed), nil, 'a surface that cannot be posed is not offered the action')
  f:close()
end)

return test
