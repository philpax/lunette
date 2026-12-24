local testing = require '@testing'
local expect = testing.expect
local fixture = require './support/fixture'
local test = testing.suite()

local function ids(rows: { { id: string } }): string
  local names: { string } = {}
  for _, row in rows do
    names[#names + 1] = row.id
  end
  return table.concat(names, ',')
end

test('a panel action is listed for the surfaces that it offers itself for, sorted by group, label, and id', function()
  local env = fixture.start()
  local left, right = fixture.surface 'left', fixture.surface 'right'
  env.service:register(env.owner, fixture.action 'face')
  env.service:registerPanelAction(env.owner, fixture.panelAction 'face')
  env.service:registerPanelAction(env.owner, { id = 'b', label = 'A', run = function() end })
  env.service:registerPanelAction(env.owner, { id = 'a', label = 'A', run = function() end })
  env.service:registerPanelAction(env.owner, { id = 'late', label = 'Late', group = 'z', run = function() end })
  env.service:registerPanelAction(env.owner, {
    id = 'left-only',
    label = 'Left only',
    icon = '<svg/>',
    offers = function(surface: any): boolean
      return surface.name == 'left'
    end,
    run = function() end,
  })
  expect.equal(ids(env.service:listPanel(left)), 'a,b,left-only,face,late', 'every action on the left surface')
  expect.equal(ids(env.service:listPanel(right)), 'a,b,face,late', 'an action that declines the surface is absent')
  expect.equal(ids(env.service:list()), 'face', 'panel actions never join the global list')
  local row = env.service:listPanel(left)[4]
  expect.equal(row.group, '', 'the group default')
  expect.equal(row.enabled, true, 'the enabled default')
  expect.equal(row.disabledReason, nil, 'no reason')
  expect.equal(env.service:listPanel(left)[3].icon, '<svg/>', 'the icon')
  expect.equal(#env.service:inspect().registrations, 6, 'the global action and five panel actions are inspectable')
  env.session:close()
end)

test('invoking a panel action runs it on the surface that the menu opened for', function()
  local env = fixture.start()
  local left, right = fixture.surface 'left', fixture.surface 'right'
  local ran: { string } = {}
  env.service:registerPanelAction(
    env.owner,
    fixture.panelAction('face', function(surface: any)
      ran[#ran + 1] = surface.name
    end)
  )
  local row = env.service:listPanel(left)[1]
  expect.equal(env.service:invokePanel('face', left, row.token).kind, 'invoked', 'the listed token')
  expect.equal(env.service:invokePanel('face', right).kind, 'invoked', 'no expected token')
  expect.equal(table.concat(ran, ','), 'left,right', 'each run receives its own surface')
  env.session:close()
end)

test('a stale token, a dead surface, a declined surface, and a disabled action are unavailable', function()
  local env = fixture.start()
  local left, right = fixture.surface 'left', fixture.surface 'right'
  local calls = 0
  local function count(): ()
    calls += 1
  end
  local first = env.service:registerPanelAction(env.owner, fixture.panelAction('reused', count))
  local stale = env.service:listPanel(left)[1]
  first:dispose()
  env.service:registerPanelAction(env.owner, fixture.panelAction('reused', count))
  expect.equal(env.service:invokePanel('reused', left, stale.token).kind, 'unavailable', 'a stale row')
  expect.equal(env.service:invokePanel('missing', left).kind, 'unavailable', 'an unknown id')
  expect.equal(calls, 0, 'a refusal never runs the replacement')
  local current = env.service:listPanel(left)[1]
  expect.equal(env.service:invokePanel('reused', left, current.token).kind, 'invoked', 'the current row')
  expect.equal(calls, 1)

  left.dead = true
  expect.equal(#env.service:listPanel(left), 0, 'a dead surface lists nothing')
  expect.equal(env.service:invokePanel('reused', left).kind, 'unavailable', 'a dead surface')

  env.service:registerPanelAction(env.owner, {
    id = 'left-only',
    label = 'Left only',
    offers = function(surface: any): boolean
      return surface.name == 'left'
    end,
    run = count,
  })
  expect.equal(env.service:invokePanel('left-only', right).kind, 'unavailable', 'an action that declines the surface')
  env.service:registerPanelAction(env.owner, {
    id = 'no-right',
    label = 'No right',
    disabledReason = function(surface: any): string?
      return if surface.name == 'right' then 'Not on the right.' else nil
    end,
    run = count,
  })
  expect.equal(env.service:invokePanel('no-right', right).kind, 'unavailable', 'a disabled action')
  expect.equal(calls, 1, 'no refusal ran an action')
  local rows = env.service:listPanel(right)
  expect.equal(ids(rows), 'no-right,reused', 'the declined action is absent and the disabled one is listed')
  expect.truthy(rows[1].enabled == false and rows[1].disabledReason == 'Not on the right.', 'the reason is listed')
  expect.equal(env.service:invokePanel('no-right', fixture.surface 'left').kind, 'invoked', 'enabled elsewhere')
  env.session:close()
end)

test('a registration disables a panel action for every surface, and clearing it enables the action again', function()
  local env = fixture.start()
  local surface = fixture.surface 'only'
  local registration = env.service:registerPanelAction(env.owner, {
    id = 'both',
    label = 'Both',
    disabledReason = function(): string?
      return 'The surface objects.'
    end,
    run = function() end,
  })
  expect.equal(env.service:listPanel(surface)[1].disabledReason, 'The surface objects.', 'the surface reason')
  expect.equal(registration:update { disabledReason = 'The runtime objects.' }, true, 'the registration updates')
  expect.equal(env.service:listPanel(surface)[1].disabledReason, 'The runtime objects.', 'the registration reason wins')
  expect.equal(registration:update { disabledReason = false, enabled = false }, true)
  local row = env.service:listPanel(surface)[1]
  expect.truthy(row.enabled == false and row.disabledReason == nil, 'a disabled flag needs no reason')
  expect.equal(env.service:invokePanel('both', surface).kind, 'unavailable', 'a disabled registration')
  registration:update { enabled = true, icon = '<svg/>' }
  row = env.service:listPanel(surface)[1]
  expect.truthy(
    row.icon == '<svg/>' and row.disabledReason == 'The surface objects.',
    'the icon and the surface reason'
  )
  registration:dispose()
  expect.equal(registration:update { enabled = true }, false, 'a disposed registration cannot update')
  expect.equal(#env.service:listPanel(surface), 0, 'an update does not recreate the action')
  env.session:close()
end)

test('an owner that ends removes its panel actions, and every change is announced', function()
  local env = fixture.start()
  local surface = fixture.surface 'only'
  local watcher = fixture.probe(env, 'menu-watcher')
  local owned = fixture.probe(env, 'menu-owned')
  local heard = 0
  env.service:onChanged(watcher.owner, {
    run = function()
      heard += 1
    end,
  })
  local registration = env.service:registerPanelAction(env.owner, fixture.panelAction 'kept')
  expect.equal(heard, 1, 'the registration is announced')
  registration:update { enabled = false }
  expect.equal(heard, 2, 'the update is announced')
  registration:update { enabled = false }
  expect.equal(heard, 2, 'an unchanged update is not announced')
  owned.service:registerPanelAction(owned.owner, fixture.panelAction 'owned')
  expect.equal(heard, 3)
  expect.raises(function()
    env.service:registerPanelAction(env.owner, fixture.panelAction 'owned')
  end, 'menu registerPanelAction: owned is already registered', 'a duplicate panel id')
  env.service:register(env.owner, fixture.action 'owned')
  expect.equal(ids(env.service:listPanel(surface)), 'kept,owned', 'a global id does not collide with a panel id')
  local token = env.service:listPanel(surface)[2].token
  owned.instance:disable()
  expect.equal(heard, 5, 'the owner end and the global registration are announced')
  expect.equal(ids(env.service:listPanel(surface)), 'kept', 'the owner end removes its panel action')
  expect.equal(env.service:invokePanel('owned', surface, token).kind, 'unavailable', 'a removed action')
  registration:dispose()
  expect.equal(heard, 6, 'the removal is announced')
  env.session:close()
end)

test('a check or an action that raises is reported, and each failure stays inside its action', function()
  local env = fixture.start()
  local surface = fixture.surface 'only'
  env.service:registerPanelAction(env.owner, {
    id = 'hidden',
    label = 'Hidden',
    offers = function(): boolean
      error 'the offers check raises'
    end,
    run = function() end,
  })
  env.service:registerPanelAction(env.owner, {
    id = 'unsure',
    label = 'Unsure',
    disabledReason = function(): string?
      error 'the reason check raises'
    end,
    run = function() end,
  })
  env.service:registerPanelAction(env.owner, {
    id = 'wrong',
    label = 'Wrong',
    offers = function(): boolean
      return 'yes' :: any
    end,
    run = function() end,
  })
  env.service:registerPanelAction(
    env.owner,
    fixture.panelAction('failing', function()
      error 'the panel callback raises'
    end)
  )
  local rows = env.service:listPanel(surface)
  expect.equal(ids(rows), 'failing,unsure', 'a failed offers check hides, whatever its answer')
  expect.equal(rows[2].enabled, false, 'a failed reason check disables')
  expect.truthy(type(rows[2].disabledReason) == 'string' and #rows[2].disabledReason > 0, 'with a reason')
  expect.equal(env.service:invokePanel('unsure', surface).kind, 'unavailable', 'the disabled action')
  expect.equal(env.service:invokePanel('hidden', surface).kind, 'unavailable', 'the hidden action')
  local result = env.service:invokePanel('failing', surface)
  expect.equal(result.kind, 'failed', 'a failed run is explicit')
  expect.truthy(type(result.message) == 'string' and #result.message > 0, 'the result has a failure message')
  local reports = env.native.events.reported
  local messages: { string } = {}
  for _, report in reports do
    messages[#messages + 1] = report.message
  end
  testing.takeReports()
  local text = table.concat(messages, '\n')
  for _, wanted in
    { 'the offers check raises', 'the reason check raises', 'offers is a boolean', 'the panel callback raises' }
  do
    expect.truthy(text:find(wanted, 1, true), 'a report names ' .. wanted)
  end
  expect.equal(#env.service:inspect().registrations, 4, 'failures do not dispose the registrations')
  env.session:close()
end)

return test
