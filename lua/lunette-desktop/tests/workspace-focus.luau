local testing = require '@testing'
local ui = require '@lunette-contracts/ui-host'
local components = require '@lunette-contracts/ui-components'
local workspaces = require '@lunette-contracts/workspaces'
local physical = require './support/physical'
local expect = testing.expect
local test = testing.suite()

local f = physical.boot {
  settings = {
    ['desktop/workspaces'] = { names = { 'one', 'two' } },
    ['desktop/keyboard-focus'] = { rule = 'click' },
  },
}
local ws = f.owner:require(workspaces.capability)
local one, two = ws:active().id, ''
for _, workspace in ws:list() do
  if workspace.name == 'two' then
    two = workspace.id
  end
end
assert(two ~= '')

local function active(id: workspaces.Id): ()
  expect.truthy(ws:activate(id), 'workspace activation succeeds')
end

local function textPanel(name: string, essential: boolean, x: number?): (ui.Panel, () -> string)
  local host, c = f.owner:require(ui.capability), f.owner:require(components.capability)
  local panel = host:newPanel(f.owner, {
    name = name,
    essential = essential,
    workspaceExcluded = essential,
    pose = lovr.math.newMat4():translate(x or 0, 1.5, -0.5),
    width = 0.3,
    height = 0.2,
  })
  local value = ''
  panel.root:bind {
    render = function(): ()
      panel.root:submit(c.Body {
        c.TextField {
          key = 'field',
          value = value,
          onChange = function(next: string): ()
            value = next
            panel.root:schedule()
          end,
        },
      })
    end,
  }
  physical.step()
  return panel, function(): string
    return value
  end
end

test('a switch immediately picks a newly visible window under the still mouse', function(): ()
  expect.truthy(ws:assign(f.panels.other, two), 'the second window joins the other workspace')
  physical.focus(f, 'window')
  f.panels.other:setPose(f.panels.window.pose)
  active(two)
  expect.equal(f.focus:focusedSink(), f.panels.other:sink(), 'the new hit wins even under click focus')
  physical.type(f, 'b')
  expect.equal(physical.received(f), 'other +b, other -b', 'typing never reaches the hidden window')
end)

test('empty space restores the last focus and gives nothing to a hidden candidate', function(): ()
  f.panels.other:setPose(lovr.math.newMat4():translate(-0.9, 1.5, -1))
  physical.focus(f, 'other')
  active(one)
  expect.equal(f.focus:focusedSink(), f.panels.window:sink(), 'the first workspace restores its focus')
  active(two)
  expect.equal(f.focus:focusedSink(), f.panels.other:sink(), 'the second workspace restores its focus')
  ws:assign(f.panels.other, one)
  expect.falsy(f.focus:focused(), 'sending the focused window out withdraws focus without a switch')
  active(one)
  active(two)
  expect.falsy(f.focus:focused(), 'a previous focus that moved out is not restored')
end)

test('a hidden toolkit field loses its route and receives text again on return', function(): ()
  local panel, value = textPanel('workspace field', false)
  local field = assert(panel:find 'field')
  expect.truthy(field:focus(), 'the field takes the keys')
  local input = f.focus:newSource(f.owner)
  input:text 'a'
  active(one)
  expect.truthy(panel.hidden and not field.state.focused, 'hidden fields lose focus immediately')
  input:text 'b'
  expect.equal(value(), 'a', 'the hidden field cannot receive text')
  active(two)
  expect.truthy(field.state.focused, 'the same field regains focus')
  input:text 'c'
  expect.equal(value(), 'ac', 'text reaches the restored field')
  input:destroy()
  panel:destroy()
end)

test('switching does not replace existing keyboard focus on an essential panel', function(): ()
  active(one)
  physical.point(f, 'window')
  active(two)
  local panel, value = textPanel('essential field', true, 0.9)
  local field = assert(panel:find 'field')
  expect.truthy(field:focus(), 'the essential field takes the keys')
  local target = f.focus:focused()
  active(one)
  expect.equal(
    assert(f.interaction:under('mouse', true)).surface,
    f.panels.window,
    'the revealed window is under the mouse'
  )
  expect.equal(f.focus:focused(), target, 'the essential field keeps its current route')
  local input = f.focus:newSource(f.owner)
  input:text 'd'
  expect.equal(value(), 'd', 'text still reaches the essential field')
  physical.close(f)
end)

return test
