-- Covers the history's order: a record discards the undone entries and the oldest beyond the capacity, a coalescing
-- key merges within the interval only, and a closed subject's changes leave without moving the other entries across
-- the position.
local testing = require '@testing'
local expect = testing.expect
local timeline = require '../private/timeline'

local test = testing.suite()

local LIMITS: timeline.Limits = { capacity = 3, interval = 1 }

local function change(subject: string, before: number, after: number): timeline.Change
  return { kind = 'test/value', version = 1, subject = subject, before = before, after = after }
end

local function record(label: string, changes: { timeline.Change }, coalesce: string?): timeline.Record
  return { label = label, changes = changes, coalesce = coalesce }
end

local function labels(history: timeline.Timeline): string
  local names: { string } = {}
  for _, entry in history.entries do
    table.insert(names, entry.label)
  end
  return table.concat(names, ' ') .. ' @' .. history.position
end

test('a record discards the undone entries and, beyond the capacity, the oldest entry', function()
  local history = timeline.new()
  for index, label in { 'a', 'b', 'c' } do
    timeline.record(history, record(label, { change('panel', index, index + 1) }), index * 10, LIMITS)
  end
  expect.equal(labels(history), 'a b c @3', 'three entries, all applied')
  timeline.moved(history, 'undo')
  timeline.moved(history, 'undo')
  expect.equal(timeline.next(history, 'redo').label, 'b', 'redo applies the entry after the position')
  timeline.record(history, record('d', { change('panel', 2, 9) }), 40, LIMITS)
  expect.equal(labels(history), 'a d @2', 'the record discards the undone entries')
  timeline.record(history, record('e', { change('panel', 9, 8) }), 50, LIMITS)
  timeline.record(history, record('f', { change('panel', 8, 7) }), 60, LIMITS)
  expect.equal(labels(history), 'd e f @3', 'the full history discards its oldest entry')
end)

test('a coalescing key merges into the newest entry within the interval and keeps its before values', function()
  local history = timeline.new()
  timeline.record(history, record('nudge', { change('panel', 1, 2) }, 'nudge'), 0, LIMITS)
  expect.equal(
    timeline.record(history, record('nudge again', { change('panel', 2, 3) }, 'nudge'), 0.5, LIMITS),
    'merged',
    'within the interval'
  )
  -- The interval runs from the entry's last record, so a steady stream keeps merging.
  expect.equal(
    timeline.record(history, record('nudge', { change('panel', 3, 4), change('other', 0, 1) }, 'nudge'), 1.4, LIMITS),
    'merged',
    'within the interval of the last merge'
  )
  local entry = history.entries[1]
  expect.equal(#history.entries, 1, 'one entry')
  expect.equal(entry.changes[1].before, 1, 'the entry keeps its before values')
  expect.equal(entry.changes[1].after, 4, 'and takes the new after values')
  expect.equal(entry.changes[2].subject, 'other', 'a new subject joins the group')

  expect.equal(
    timeline.record(history, record('nudge', { change('panel', 4, 5) }, 'nudge'), 2.5, LIMITS),
    'recorded',
    'after the interval'
  )
  expect.equal(
    timeline.record(history, record('wheel', { change('panel', 5, 6) }, 'wheel'), 2.6, LIMITS),
    'recorded',
    'with another key'
  )
  expect.equal(timeline.record(history, record('plain', { change('panel', 6, 7) }), 2.7, LIMITS), 'recorded')
  expect.equal(
    timeline.record(history, record('plain', { change('panel', 7, 8) }), 2.8, LIMITS),
    'recorded',
    'without a key'
  )

  timeline.record(history, record('drag', { change('panel', 8, 9) }, 'drag'), 3, LIMITS)
  timeline.moved(history, 'undo')
  timeline.moved(history, 'redo')
  expect.equal(
    timeline.record(history, record('drag', { change('panel', 9, 10) }, 'drag'), 3.1, LIMITS),
    'recorded',
    'after an undo and a redo'
  )

  local versioned = timeline.new()
  timeline.record(versioned, record('a', { change('panel', 1, 2) }, 'key'), 0, LIMITS)
  local newer: timeline.Change = { kind = 'test/value', version = 2, subject = 'panel', before = 2, after = 3 }
  expect.equal(timeline.record(versioned, record('b', { newer }, 'key'), 0.1, LIMITS), 'recorded', 'another version')
end)

test(
  'closing a subject drops its changes and empty entries, and keeps the rest on their side of the position',
  function()
    local history = timeline.new()
    local limits: timeline.Limits = { capacity = 10, interval = 1 }
    timeline.record(history, record('a', { change('closed', 0, 1) }), 0, limits)
    timeline.record(history, record('group', { change('closed', 1, 2), change('open', 0, 1) }), 10, limits)
    timeline.record(history, record('b', { change('open', 1, 2) }), 20, limits)
    timeline.record(history, record('c', { change('closed', 2, 3) }), 30, limits)
    timeline.record(history, record('d', { change('open', 2, 3) }), 40, limits)
    timeline.moved(history, 'undo')
    timeline.moved(history, 'undo')
    expect.equal(labels(history), 'a group b c d @3', 'two entries are undone')
    expect.truthy(timeline.close(history, 'closed'), 'the subject had changes')
    expect.equal(labels(history), 'group b d @2', 'the empty entries leave, and the position follows')
    expect.equal(#history.entries[1].changes, 1, 'the group keeps its other change')
    expect.equal(timeline.next(history, 'undo').label, 'b', 'undo applies the same entry')
    expect.equal(timeline.next(history, 'redo').label, 'd', 'and redo the same entry')
    expect.falsy(timeline.close(history, 'closed'), 'a second closure drops nothing')

    local bounded = timeline.new()
    for index = 1, 4 do
      timeline.record(bounded, record(tostring(index), { change('panel', index, index + 1) }), index, limits)
    end
    timeline.moved(bounded, 'undo')
    timeline.moved(bounded, 'undo')
    timeline.moved(bounded, 'undo')
    timeline.bound(bounded, 2)
    expect.equal(labels(bounded), '2 3 @0', 'a smaller capacity drops the oldest applied entry, then the newest undone')
  end
)

return test
