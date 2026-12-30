-- The launcher on the shipped desktop by mouse: pointing at Applications opens its submenu, and the application chosen
-- there starts where the menu stood.
local testing = require '@testing'
local panels = require '@lunette-contracts/panels'
local uiHost = require '@lunette-contracts/ui-host'
local physical = require './support/physical'
local wristMenu = require '@testing/wrist-menu'
local expect = testing.expect
local test = testing.suite()

local MENU = 'desktop/menu/list'
local ROW = 'actions/' .. uiHost.keyOf 'desktop/launcher'
local ITEMS = ROW .. '/submenu/items'
local FIRST = ITEMS .. '/row-2/tool-01'
local HEADING = ITEMS .. '/row-1/%00Utilities/heading'
local LAST = ITEMS .. '/row-32/editor'

local f = physical.boot()

-- What the shell and the files of a host with these applications answer.
local function install(): ()
  local events = f.native.events
  local function add(id: string, name: string): ()
    events.hostFiles[`/data/applications/{id}.desktop`] =
      `[Desktop Entry]\nType=Application\nName={name}\nExec={id}\nCategories=Utility;\n`
  end
  for index = 1, 30 do
    add(string.format('tool-%02d', index), string.format('Tool %02d', index))
  end
  add('editor', 'Writer')
  f.native.emit(
    'onProcessOutput',
    { process = events.spawned[1], stream = 'stdout', text = '/home/u\n\n/data\n\n\n\n\n' }
  )
  for _ = 1, 20 do
    physical.step()
  end
end

local function node(path: string): uiHost.Node
  return assert(f.ui:node(MENU, path), 'no node at ' .. path)
end

local function inside(path: string, box: string): boolean
  local found = f.ui:node(MENU, path)
  if not found then
    return false
  end
  local inner, outer = found:panelBounds(), node(box):panelBounds()
  return inner.y >= outer.y and inner.y + inner.height <= outer.y + outer.height
end

local function open(window: testing.Window): ()
  table.insert(f.native.events.windows, window)
  f.native.emit('onWindowOpened', { window = window })
  physical.run(f, 4)
end

local function close(window: testing.Window): ()
  window.dead, window.sink.dead = true, true
  table.remove(f.native.events.windows, assert(table.find(f.native.events.windows, window)))
  f.native.emit('onWindowClosed', { window = window })
  physical.step()
end

test('an application chosen from the submenu takes the place of the menu, whatever its saved placement', function()
  local service: panels.Service = (f.owner :: any):require(panels.capability)
  local function pose(window: testing.Window): Mat4
    return assert(service:forSource(window :: any), 'the window has a panel').pose
  end
  local function apart(first: Mat4, second: Mat4): number
    local a, b = { first:unpack(true) }, { second:unpack(true) }
    local furthest = 0
    for index = 1, 16 do
      furthest = math.max(furthest, math.abs(a[index] - b[index]))
    end
    return furthest
  end

  install()

  -- A drop saves the arrangement, which holds the editor's place to the left.
  local editor = f.native.events.windows[2]
  local saved = lovr.math.newMat4(f.panels.other.pose)
  physical.titlebar(f, 'window')
  physical.button(f, 1, true)
  physical.step()
  physical.move(f, 40, 0)
  physical.button(f, 1, false)
  physical.step()
  close(editor)

  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  physical.over(f, node(ROW))
  physical.run(f, 15)
  expect.truthy(f.ui:node(MENU, FIRST), 'pointing at the row opens the submenu')

  physical.over(f, node(FIRST))
  physical.run(f, 60)
  expect.truthy(f.ui:node(MENU, FIRST), 'it stays open while the cursor is on it')
  local menuPose = lovr.math.newMat4(assert(f.ui:panel(MENU)):pose())
  local left = node(FIRST):pose():getPosition()
  expect.truthy(left > (menuPose:getPosition()), 'the submenu is to the right of the menu')
  local surface = assert(f.ui:panel(MENU)):surface() :: any
  local scale = surface.width / surface.contentWidth
  local bounds = node(ITEMS):panelBounds()
  local centre = node(ITEMS):pose():getPosition()
  local edge = centre - (bounds.x + bounds.width / 2) * scale
  expect.truthy(edge - menuPose:getPosition() - surface.width / 2 > 0.02, 'clear of the outline around the menu')
  local heading, first = node(HEADING):panelBounds(), node(FIRST):panelBounds()
  expect.truthy(first.y - heading.y - heading.height < heading.height / 2, 'a heading stands next to its first item')

  for _ = 1, 80 do
    if inside(LAST, ITEMS) then
      break
    end
    physical.wheel(f, -1)
  end
  expect.truthy(inside(LAST, ITEMS), 'the wheel scrolls the submenu')
  physical.over(f, node(LAST))
  physical.click(f)
  physical.run(f, 20)

  local spawned = f.native.events.spawned
  expect.equal(#spawned, 2, 'one process starts beside the shell that named the data directories')
  expect.equal(table.concat((spawned[2] :: any).argv, ' '), 'editor')
  expect.truthy(assert(f.ui:panel(MENU)):surface().hidden, 'the menu closes')

  local first = f.native.newWindow(3, 'editor', spawned[2])
  open(first)
  expect.truthy(apart(pose(first), menuPose) < 1e-3, 'the window stands where the menu was')

  close(first)
  local later = f.native.newWindow(4, 'editor', spawned[2])
  open(later)
  expect.truthy(apart(pose(later), saved) < 1e-3, 'a later window returns to the saved place')
end)

test('a controller ray opens the submenu on the wrist list, scrolls it, and chooses, which closes the list', function()
  local function aim(path: string): ()
    local target = assert(f.ui:node(wristMenu.LIST, path), 'no node at ' .. path)
    f.controls:aim(
      { pose = f.ui:placed(target:pose()), width = 1, height = 1, logicalWidth = 1, logicalHeight = 1, visible = true },
      0.5,
      0.5,
      'right'
    )
  end
  local started = #f.native.events.spawned
  wristMenu.open(f.controls, f.ui)
  aim(ROW)
  physical.run(f, 1)
  aim(ROW)
  physical.run(f, 15)
  expect.truthy(f.ui:node(wristMenu.LIST, FIRST), 'pointing at the row opens the submenu')

  aim(FIRST)
  physical.run(f, 40)
  expect.truthy(f.ui:node(wristMenu.LIST, FIRST), 'it stays open while the ray is on it')
  aim(ITEMS)
  for _ = 1, 200 do
    if f.ui:node(wristMenu.LIST, LAST) then
      break
    end
    f.controls:axis('right', 0, -0.6)
    physical.run(f, 1)
  end
  f.controls:axis('right', 0, 0)
  physical.run(f, 1)
  f.ui:click(f.controls, wristMenu.LIST, LAST)
  physical.run(f, 4)

  expect.equal(#f.native.events.spawned, started + 1, 'the application starts')
  expect.falsy(f.ui:pressable(wristMenu.LIST), 'the list closes')

  physical.notices(f)
  local process = f.native.events.spawned[#f.native.events.spawned]
  f.native.emit('onProcessExited', { process = process, outcome = 'spawnFailed', message = 'no such program' })
  physical.step()
  expect.equal(physical.notices(f), 'no such program', 'a failed start is reported')
end)

local FILTER = ROW .. '/submenu/filter'

local function results(): string
  local titles: { string } = {}
  for index = 1, 40 do
    for _, id in { 'editor', 'tool-01', 'tool-12' } do
      local found = f.ui:node(MENU, `{ITEMS}/row-{index}/{id}`)
      if found then
        titles[#titles + 1] = found.props.title .. (if found.props.selected then '*' else '')
      end
    end
  end
  return table.concat(titles, ' ')
end

test('typing while the submenu is open filters it, and Enter starts the best match', function()
  f.controls:tracked('left', false)
  f.controls:tracked('right', false)
  physical.point(f, 'window')
  physical.click(f)
  physical.settle(f)
  physical.received(f)
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  physical.over(f, node(ROW))
  physical.run(f, 15)
  physical.type(f, 'ol 12')
  physical.run(f, 3)
  expect.equal(node(FILTER).props.value, 'ol 12', 'the field has what was typed')
  expect.equal(results(), 'Tool 12*', 'every word is found, anywhere in the name')
  expect.equal(physical.received(f), '', 'and the window under the menu receives none of it')
  physical.away(f)
  physical.run(f, 60)
  expect.truthy(f.ui:node(MENU, FILTER), 'the submenu stays while the user types, wherever the cursor is')
  local started = #f.native.events.spawned
  physical.chord(f, 'return')
  physical.run(f, 20)
  expect.equal(#f.native.events.spawned, started + 1, 'Enter starts one application')
  expect.equal(table.concat((f.native.events.spawned[started + 1] :: any).argv, ' '), 'tool-12')
  expect.truthy(assert(f.ui:panel(MENU)):surface().hidden, 'and the menu closes')
  physical.type(f, 'a')
  expect.equal(physical.received(f), 'window +a, window -a', 'the window has the keys again')
end)

test('typing into the menu that Super+M opens searches the applications', function()
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  physical.type(f, 'wri')
  physical.run(f, 6)
  expect.equal(node(FILTER).props.value, 'wri', 'the first letters are not lost while the submenu opens')
  expect.equal(results(), 'Writer*')
  physical.chord(f, 'escape')
  physical.run(f, 20)
  expect.falsy(f.ui:node(MENU, FILTER), 'Escape closes the submenu')
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  if not assert(f.ui:panel(MENU)):surface().hidden then
    physical.chord(f, 'lgui', 'm')
    physical.run(f, 6)
  end
  expect.truthy(assert(f.ui:panel(MENU)):surface().hidden, 'and the binding closes the menu')
end)

-- Starts the application through the menu, and answers its process.
local function start(): any
  physical.chord(f, 'lgui', 'm')
  physical.run(f, 6)
  physical.over(f, node(ROW))
  physical.run(f, 15)
  physical.over(f, node(FIRST))
  physical.click(f)
  physical.run(f, 20)
  physical.notices(f)
  return f.native.events.spawned[#f.native.events.spawned]
end

local function ends(process: any, code: number): ()
  f.native.emit('onProcessExited', { process = process, outcome = 'exited', code = code })
end

local function wait(seconds: number): string
  for _ = 1, seconds * 10 do
    physical.step(0.1)
  end
  return physical.notices(f)
end

test('an application that ends without a window is reported, with the status that it ended with', function()
  f.controls:tracked('left', false)
  f.controls:tracked('right', false)
  ends(start(), 1)
  expect.equal(wait(3), "It ended with status 1. What it printed is in lunette's log.", 'a failure is reported soon')
  ends(start(), 0)
  expect.equal(wait(3), '', 'one that ended well may have handed over')
  expect.equal(
    wait(7),
    "It may already be open on the host desktop. What it printed is in lunette's log.",
    'and is reported when no window comes'
  )
end)

test('an application that had a window, or handed over to one, is not reported', function()
  local process = start()
  local window = f.native.newWindow(20, 'tool', process)
  open(window)
  close(window)
  ends(process, 1)
  expect.equal(wait(10), '', 'it had a window')
  ends(start(), 0)
  physical.step()
  local other = f.native.newWindow(21, 'tool')
  open(other)
  expect.equal(wait(10), '', 'another process opened one')
  close(other)
end)

return test
