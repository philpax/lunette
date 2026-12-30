local testing = require '@testing'
local expect = testing.expect
local fixture = require './support/fixture'
local menu = require '@lunette-contracts/menu'
local test = testing.suite()

local function origin(): menu.Origin
  return { pose = lovr.math.newMat4():translate(1, 2, 3), close = function() end }
end

test('a submenu is built on demand, and an item runs with the menu it was chosen from', function()
  local env = fixture.start()
  local builds = 0
  local chosen: menu.Origin? = nil
  local registration = env.service:register(env.owner, {
    id = 'fixture.launch',
    label = 'Launch',
    submenu = function(): { menu.Item }
      builds += 1
      return {
        {
          id = 'one',
          label = 'One',
          group = 'Numbers',
          run = function(from: menu.Origin)
            chosen = from
          end,
        },
      }
    end,
  })
  expect.equal(env.service:list()[1].submenu, true, 'the row has a submenu')
  expect.equal(env.service:invoke('fixture.launch').kind, 'unavailable', 'the action itself runs nothing')
  expect.equal(builds, 0, 'nothing is built before it opens')

  local items = env.service:listItems 'fixture.launch'
  expect.equal(builds, 1, 'built once for the opening')
  expect.equal(`{items[1].id} {items[1].label} {items[1].group}`, 'one One Numbers')
  expect.equal(env.service:invokeItem(items[1], origin()).kind, 'invoked')
  local x, y, z = assert(chosen).pose:getPosition()
  expect.equal(`{x} {y} {z}`, '1 2 3', 'the item has the pose of the menu')

  registration:update { enabled = false }
  expect.equal(env.service:invokeItem(items[1], origin()).kind, 'unavailable', 'a disabled action')
  expect.equal(#env.service:listItems 'fixture.launch', 0, 'and it lists nothing')
  registration:dispose()
  expect.equal(env.service:invokeItem(items[1], origin()).kind, 'unavailable', 'a removed action')
  env.session:close()
end)

test('an action has run or a submenu, and an invalid item empties the submenu', function()
  local env = fixture.start()
  expect.raises(function()
    env.service:register(env.owner, {
      id = 'fixture.both',
      label = 'Both',
      run = function() end,
      submenu = function(): { menu.Item }
        return {}
      end,
    })
  end, 'has run or submenu, not both', 'both callbacks')
  env.service:register(env.owner, {
    id = 'fixture.twice',
    label = 'Twice',
    submenu = function(): { menu.Item }
      local item: menu.Item = { id = 'same', label = 'Same', run = function(_from: menu.Origin) end }
      return { item, item }
    end,
  })
  expect.equal(#env.service:listItems 'fixture.twice', 0, 'the error is reported and nothing is listed')
  env.session:close()
end)

return test
