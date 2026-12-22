-- Covers edge observers and session input: composition order, a pointer that joins a session on its edge, secondary
-- and scroll edges with their consumption, and the protected boundary around observers and mechanism input.
local testing = require '@testing'
local interaction = require '@lunette-contracts/interaction'
local fixture = require './support/sessions'
local expect = testing.expect
local test = testing.suite()

local function frame(buttons: { [string]: boolean }?, grip: boolean?): interaction.Input
  return {
    origin = vector.pack(0, 0, 0),
    direction = vector.pack(0, 0, -1),
    pose = lovr.math.newMat4(),
    buttons = buttons or {},
    grip = grip or false,
    dt = 0.016,
  }
end

local function count(list: { string }, wanted: string): number
  local found = 0
  for _, value in list do
    if value == wanted then
      found += 1
    end
  end
  return found
end

test('edge observers run in composition order, and one that attaches the pointer ends the frame', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local log: { string } = {}
  local take = false
  local control: interaction.SessionControl? = nil
  f.service:onEdge(f.other, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
      log[#log + 1] = 'late'
      expect.truthy(edge.offered(edge.surface), 'the hit is offered')
    end,
  })
  f.service:onEdge(f.owner, {
    run = function(edged: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
      log[#log + 1] = if edge.primary then 'early primary' else 'early grip'
      if take then
        control = f.service:begin(f.owner, { target = f:target(surface), interactor = edged })
      end
    end,
  })
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(table.concat(log, ' '), 'early primary late', 'the earlier entry observes first')
  expect.equal(count(f.events, 'press'), 1, 'an edge nobody takes reaches the surface')
  pointer:update(frame(), { surface :: any })
  pointer:update(frame(), { surface :: any })
  expect.equal(#log, 2, 'no edge, no observer')

  table.clear(log)
  take = true
  pointer:update(frame({ left = true }, true), { surface :: any })
  expect.equal(table.concat(log, ' '), 'early primary', 'an attach skips the remaining observers')
  expect.equal(pointer.session, assert(control).session, 'the pointer joined the session')
  expect.equal(count(f.events, 'press'), 1, 'the edge that joined delivers nothing')
  assert(control):commit()
  pointer:update(frame({ left = true }, true), { surface :: any })
  expect.equal(count(f.events, 'press'), 1, 'the held edge waits for a release')
  expect.raises(function()
    f.service:onEdge(f.owner, { run = function() end, phase = 'early' } :: any)
  end, 'phase', 'an unknown observer field')
  f:close()
end)

test('a raising observer is reported, and the edge still reaches later observers and the surface', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local later = 0
  f.service:onEdge(f.owner, {
    run = function()
      error('the observer broke', 0)
    end,
  })
  f.service:onEdge(f.other, {
    run = function()
      later += 1
    end,
  })
  pointer:update(frame { left = true }, { surface :: any })
  local reports = f:reports()
  expect.equal(#reports, 1, 'one report')
  expect.truthy(reports[1]:find('interaction: edge observer: the observer broke', 1, true), reports[1])
  expect.equal(later, 1, 'the later observer runs')
  expect.equal(count(f.events, 'press'), 1, 'the press is not lost')
  pointer:update(frame(), { surface :: any })
  expect.equal(count(f.events, 'release'), 1, 'and releases normally')
  f:close()
end)

test('a raising mechanism input is reported, and the session and its pointer go on', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local calls = 0
  local control = assert(f.service:begin(f.owner, {
    target = f:target(surface),
    interactor = pointer,
    onInput = function()
      calls += 1
      error('the mechanism broke', 0)
    end,
  }))
  pointer:update(frame(), { surface :: any })
  pointer:update(frame(), { surface :: any })
  expect.equal(calls, 2, 'each update reaches the mechanism')
  local reports = f:reports()
  expect.equal(#reports, 2, 'each failure is reported')
  expect.truthy(reports[1]:find('interaction: session input', 1, true), reports[1])
  expect.truthy(control.session.live, 'the session continues')
  control:commit()
  pointer:update(frame(), { surface :: any })
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(count(f.events, 'press'), 1, 'the pointer presses again after the session')
  f:close()
end)

test(
  'a secondary press and a scroll are edges, and a consumed edge reaches neither later observers nor the surface',
  function()
    local f = fixture()
    local surface = f:surface()
    local pointer = f:pointer 'mouse'
    local seen: { string } = {}
    local consume = true
    f.service:onEdge(f.owner, {
      run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
        seen[#seen + 1] = if edge.secondary then 'secondary' elseif edge.scroll then 'scroll' else 'other'
        if consume then
          edge.consume()
        end
      end,
    })
    f.service:onEdge(f.other, {
      run = function()
        seen[#seen + 1] = 'late'
      end,
    })
    local scrolling = frame()
    pointer:update({
      origin = scrolling.origin,
      direction = scrolling.direction,
      pose = scrolling.pose,
      buttons = {},
      grip = false,
      scrollY = 2,
      dt = 0.5,
    }, { surface :: any })
    expect.equal(table.concat(seen, ' '), 'scroll', 'a consumed scroll edge skips the later observer')
    expect.equal(count(f.events, 'scroll'), 0, 'and scrolls nothing')
    expect.equal(count(f.events, 'enter'), 1, 'while hover still reaches the surface')
    table.clear(seen)
    pointer:update(frame { right = true }, { surface :: any })
    expect.equal(table.concat(seen, ' '), 'secondary', 'a secondary press is an edge')
    expect.equal(count(f.events, 'press'), 0, 'a consumed press does not reach the surface')
    pointer:update(frame { right = true }, { surface :: any })
    expect.equal(count(f.events, 'press'), 0, 'and waits for its release')
    pointer:update(frame(), { surface :: any })
    consume = false
    table.clear(seen)
    pointer:update(frame { right = true }, { surface :: any })
    expect.equal(table.concat(seen, ' '), 'secondary late', 'an edge nobody consumes reaches every observer')
    expect.equal(count(f.events, 'press'), 1, 'and the surface')
    f:close()
  end
)

test('a claimed edge reaches later observers, and its claim runs only when none of them takes it', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local unclaimed, later, takes = 0, 0, true
  f.service:onEdge(f.owner, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
      edge.claim(function(): ()
        unclaimed += 1
      end)
    end,
  })
  f.service:onEdge(f.other, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
      later += 1
      if takes then
        edge.consume()
      end
    end,
  })
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(`{later} {unclaimed}`, '1 0', 'a later observer takes it')
  pointer:update(frame(), { surface :: any })
  takes = false
  pointer:update(frame { left = true }, { surface :: any })
  expect.equal(`{later} {unclaimed}`, '2 1', 'nobody takes it')
  expect.equal(count(f.events, 'press'), 0, 'and the surface receives neither press')
  f:close()
end)

test('until a taken press is released, the surface receives hover alone', function()
  local f = fixture()
  local surface = f:surface()
  local pointer = f:pointer()
  local edges = 0
  f.service:onEdge(f.owner, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, edge: interaction.Edge)
      edges += 1
      if edge.primary then
        edge.consume()
      end
    end,
  })
  local function hold(buttons: { [string]: boolean }, scrollY: number?): ()
    local given: any = table.clone(frame(buttons))
    given.scrollY = scrollY
    pointer:update(given, { surface :: any })
  end
  pointer:update(frame(), { surface :: any })
  table.clear(f.events)
  hold { left = true }
  hold { left = true, middle = true }
  hold({ left = true }, 5)
  hold { left = true, right = true }
  expect.equal(table.concat(f.events, ' '), '', 'no press, scroll, or motion')
  expect.equal(edges, 1, 'and no observer hears another edge')
  hold {}
  hold { middle = true }
  expect.equal(count(f.events, 'press'), 1, 'the next press is the surface again')
  f:close()
end)

test('an observer hears a press or a scroll that hits nothing', function()
  local f = fixture()
  local pointer = f:pointer()
  local missed: { string } = {}
  f.service:onEdge(f.owner, {
    run = function(): ()
      table.insert(missed, 'edge')
    end,
    miss = function(_pointer: interaction.Pointer, _input: interaction.Input, miss: interaction.Miss): ()
      table.insert(missed, if miss.primary then 'primary' elseif miss.scroll then 'scroll' else 'other')
    end,
  })
  pointer:update(frame { left = true }, {})
  pointer:update(frame { left = true }, {})
  local scrolled: any = table.clone(frame())
  scrolled.scrollY = 5
  pointer:update(scrolled, {})
  expect.equal(table.concat(missed, ' '), 'primary scroll', 'once for each')
  expect.raises(function()
    f.service:onEdge(f.owner, { run = function() end, miss = true } :: any)
  end, 'miss')
  f:close()
end)

return test
