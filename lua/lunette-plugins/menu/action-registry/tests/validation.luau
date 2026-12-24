local testing = require '@testing'
local expect = testing.expect
local fixture = require './support/fixture'
local test = testing.suite()

test('registration rejects a malformed action and acquires nothing', function()
  local env = fixture.start()
  expect.raises(function()
    env.service:register(env.owner, { id = 'x', label = 'X', unknown = true, run = function() end })
  end, 'menu register: unknown field unknown', 'an unknown field')
  expect.raises(function()
    env.service:register(env.owner, { id = 'x', label = 'X', run = true })
  end, 'run is a function', 'a mistyped field')
  expect.equal(#env.service:list(), 0, 'validation failures acquire no registrations')
  env.session:close()
end)

test('disabled reasons reject empty and mistyped values before changing state', function()
  local env = fixture.start()
  for _, value in { '', true, 42, false } do
    expect.raises(function()
      env.service:register(env.owner, { id = 'reason', label = 'Reason', disabledReason = value, run = function() end })
    end, 'disabledReason is a non%-empty string')
  end
  local registration = env.service:register(env.owner, fixture.action 'reason')
  for _, value in { '', true, 42 } do
    expect.raises(function()
      registration:update { disabledReason = value }
    end, 'disabledReason is a non%-empty string')
  end
  expect.equal(env.service:list()[1].enabled, true, 'invalid updates preserve the action')
  env.session:close()
end)

test('panel registration and listing reject malformed input and acquire nothing', function()
  local env = fixture.start()
  local surface = fixture.surface 'only'
  local function run(): ()
    return
  end
  for _, case in
    {
      { { id = 'x', label = 'X', run = run, unknown = true }, 'menu registerPanelAction: unknown field unknown' },
      { { id = 'x', label = 'X', run = run, enabled = false }, 'menu registerPanelAction: unknown field enabled' },
      { { id = 'x', label = 'X', run = true }, 'run is a function' },
      { { id = 'x', label = 'X' }, 'run is a function' },
      { { id = 'x', label = 'X', run = run, offers = true }, 'offers is a function' },
      { { id = 'x', label = 'X', run = run, disabledReason = 'Static.' }, 'disabledReason is a function' },
      { { id = '', label = 'X', run = run }, 'id is a non%-empty string' },
      { { id = 'x', label = '', run = run }, 'label is a non%-empty string' },
      { { id = 'x', label = 'X', group = 4, run = run }, 'group is a string' },
      { { id = 'x', label = 'X', icon = '', run = run }, 'icon is a non%-empty SVG document' },
    }
  do
    expect.raises(function()
      env.service:registerPanelAction(env.owner, case[1])
    end, case[2])
  end
  expect.raises(function()
    env.service:registerPanelAction(env.owner, 'action')
  end, 'action is a plain table')
  expect.equal(#env.service:listPanel(surface), 0, 'validation failures acquire no registrations')
  local registration = env.service:registerPanelAction(env.owner, fixture.panelAction 'x')
  for _, state in { { selected = true }, { unknown = true }, { disabledReason = '' }, { enabled = 'no' } } do
    expect.raises(function()
      registration:update(state)
    end, 'menu update:')
  end
  expect.raises(function()
    env.service:listPanel(nil :: any)
  end, 'menu listPanel: surface is a surface')
  expect.raises(function()
    env.service:invokePanel('x', 'surface' :: any)
  end, 'menu invokePanel: surface is a surface')
  expect.raises(function()
    env.service:invokePanel('', surface)
  end, 'menu invokePanel: id is a non%-empty string')
  expect.equal(env.service:listPanel(surface)[1].enabled, true, 'invalid updates preserve the action')
  env.session:close()
end)

return test
