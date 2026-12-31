-- Covers the Settings popup's bend and axis as manipulation sessions: a dial drag is one session that enters the undo
-- history, a typed value is an exact proposal and a dial a motion one, the transform lock disables and refuses both,
-- and a frame change cancels a live drag and restores the panel.

local testing = require '@testing'
local fixture = require '@testing/ui-host'
local history = require '@lunette-contracts/history'
local interaction = require '@lunette-contracts/interaction'
local curvature = require '../private/curvature'
local expect = testing.expect
local test = testing.suite()

local POPUP = 'header/band/settings/popup/body'

local function boot(): fixture.State
  local state = fixture.boot {
    standard = true,
    width = 0.6,
    height = 0.5,
    plugins = { { definition = require('@lunette-plugins/session/history').definition(), config = {} } },
  }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      title = 'Workspace',
      onClose = function() end,
      c.Body { key = 'body', c.Text { key = 'text', text = 'Content' } },
    }
  )
  fixture.click(state, 'header/band/settings/gear')
  state.fixture:step()
  return state
end

local function find(state: fixture.State, path: string): any
  return assert(state.panel:find(`{POPUP}/{path}`), `no node at {path}`)
end

local function degrees(state: fixture.State): number
  local width, height = state.panel:size()
  return curvature.read({ curve = state.panel:curve(), axis = state.panel:curveAxis(), width = width, height = height }).bend
end

local function observe<T>(state: fixture.State, capability: any): (T, any)
  local observed = assert(state.fixture.session):observe(capability)
  return assert(observed.service) :: any, assert(observed.context)
end

-- Types a bend into the numeric entry and submits it.
local function enterBend(state: fixture.State, text: string): ()
  fixture.click(state, `{POPUP}/bend/heading/value`)
  state.fixture:step()
  local focusContract = require '@lunette-contracts/focus'
  local focus, owner = observe(state, focusContract.capability)
  local source = (focus :: any):newSource(owner)
  local codes = require('@lunette-contracts/keys').CODES
  for _ = 1, 12 do
    source:key { code = codes.backspace }
  end
  source:text(text)
  source:key { code = codes.enter }
  state.fixture:step()
end

test('a dial drag is one session that enters the undo history, and undo and redo apply it', function()
  local state = boot()
  local service: history.Service = observe(state, history.capability)
  local track = find(state, 'bend/track')
  track.props.onPreview(45)
  state.fixture:step()
  track.props.onPreview(90)
  state.fixture:step()
  expect.equal(#service:view().entries, 0, 'a preview records nothing')
  track.props.onFinish(90)
  state.fixture:step()
  expect.near(degrees(state), 90, 0.5, 'the release commits the bend')
  local entries = service:view().entries
  expect.equal(#entries, 1, 'the drag is one entry')
  expect.equal(entries[1].label, 'bend panel', 'named for the bend')
  expect.equal(service:undo().kind, 'applied', 'undo applies')
  expect.equal(state.panel:curve(), 0, 'undo flattens the panel')
  expect.equal(service:redo().kind, 'applied', 'redo applies')
  expect.near(degrees(state), 90, 0.5, 'redo bends it again')

  local axis = find(state, 'axis/track')
  axis.props.onFinish(45)
  state.fixture:step()
  expect.near(state.panel:curveAxis(), math.rad(45), 1e-9, 'an axis edit commits')
  expect.equal(#service:view().entries, 2, 'and enters the history too')
  fixture.click(state, 'body/text')
  state.fixture:close()
end)

test('a scaled panel bends to the angle that the dial and the entry show', function()
  local state = boot()
  fixture.click(state, 'body/text')
  local surface = assert(state.panel:surface())
  local setSize = assert(surface.setSize)
  setSize(surface, 0.9)
  state.fixture:step()
  fixture.click(state, 'header/band/settings/gear')
  state.fixture:step()
  find(state, 'bend/track').props.onFinish(45)
  state.fixture:step()
  expect.near(degrees(state), 45, 1e-6, 'the dial')
  enterBend(state, '30')
  expect.near(degrees(state), 30, 1e-6, 'the entry')
  expect.near(find(state, 'bend/track').props.value, 30, 1e-6, 'which the dial then shows')
  setSize(surface, 0.6)
  state.fixture:step()
  expect.near(degrees(state), 30, 1e-6, 'and a scale keeps')
  state.fixture:close()
end)

test('a typed value is an exact proposal, which an assist leaves alone, and a dial drag is a motion one', function()
  local state = boot()
  local service: interaction.Service, owner = observe(state, interaction.capability)
  -- An assist that flattens every motion proposal's bend.
  service:addStage(owner, {
    kind = 'assist',
    run = function(_session: interaction.Session, proposal: interaction.TargetState): interaction.TargetState
      local bend = proposal.curvature
      if bend == nil then
        return proposal
      end
      return {
        pose = proposal.pose,
        scale = proposal.scale,
        contentSize = proposal.contentSize,
        curvature = { curve = 0, axis = bend.axis },
      }
    end,
  })
  find(state, 'bend/track').props.onPreview(90)
  state.fixture:step()
  expect.equal(state.panel:curve(), 0, 'the assist acts on a dial drag')
  find(state, 'bend/track').props.onFinish(90)
  state.fixture:step()
  expect.equal(state.panel:curve(), 0, 'and on its release')
  enterBend(state, '22.5')
  expect.near(degrees(state), 22.5, 0.05, 'a typed bend passes the assist unchanged')
  state.fixture:close()
end)

test('the transform lock disables the bend and axis, states why, and refuses an edit', function()
  local state = boot()
  fixture.click(state, `{POPUP}/transform-lock`)
  state.fixture:step()
  expect.truthy(state.panel:transformLocked(), 'the toggle locks the transform')
  local bend, axis = find(state, 'bend/track'), find(state, 'axis/track')
  expect.truthy(bend.props.disabled, 'the bend dial is disabled')
  expect.equal(bend.props.disabledReason, 'The transform lock is on.', 'and states why')
  expect.truthy(axis.props.disabled, 'the axis dial is disabled')
  expect.truthy(find(state, 'bend/heading/value').props.disabled, 'the bend entry is disabled')
  expect.equal(find(state, 'curvature-reason').props.text, 'The transform lock is on.', 'the reason shows in place')
  bend.props.onFinish(90)
  state.fixture:step()
  expect.equal(state.panel:curve(), 0, 'an edit that reaches the control anyway is refused')
  state.fixture:close()
end)

test('a frame change cancels a live dial drag, restores the bend, and the readings follow', function()
  local state = boot()
  local service: history.Service = observe(state, history.capability)
  local track = find(state, 'bend/track')
  track.props.onPreview(90)
  state.fixture:step()
  expect.truthy(state.panel:curve() > 0, 'the drag bends the panel')
  expect.equal(find(state, 'bend/heading/value').props.value, '90.0', 'the entry follows the drag')
  local recenter = assert(lovr.recenter, 'the frame provider handles origin changes')
  recenter()
  state.fixture:step()
  expect.equal(state.panel:curve(), 0, 'the frame change restores the bend')
  expect.equal(find(state, 'bend/heading/value').props.value, '0.0', 'the entry reads the restored bend')
  expect.equal(#service:view().entries, 0, 'the cancelled drag records nothing')
  track = find(state, 'bend/track')
  track.props.onFinish(45)
  state.fixture:step()
  expect.near(degrees(state), 45, 0.5, 'a later edit begins a new session')
  state.fixture:close()
end)

test('a cancelled dial drag ends its session, restores the bend, and frees the panel', function()
  local state = boot()
  local service: interaction.Service, owner = observe(state, interaction.capability)
  local target = assert(service:targetFor(fixture.surface(state)), 'the panel has a target')
  find(state, 'bend/track').props.onPreview(90)
  state.fixture:step()
  expect.truthy(state.panel:curve() > 0, 'the drag bends the panel')
  expect.equal(service:begin(owner, { target = target }), nil, 'the drag holds the panel')
  -- The dial reports its value prop and then the cancellation when the toolkit cancels a drag.
  local track = find(state, 'bend/track')
  track.props.onCancel()
  state.fixture:step()
  expect.equal(state.panel:curve(), 0, 'the cancel restores the bend')
  expect.equal(find(state, 'bend/heading/value').props.value, '0.0', 'the entry reads the restored bend')
  expect.truthy(state.panel:find(POPUP), 'the popup stays open')
  local control = service:begin(owner, { target = target })
  expect.truthy(control, 'the panel is free for another session')
  if control then
    control:cancel 'user'
  end
  state.fixture:close()
end)

test('a commit that cannot begin leaves the panel as it is and the readings return to it', function()
  local state = boot()
  local service: interaction.Service, owner = observe(state, interaction.capability)
  local target = assert(service:targetFor(fixture.surface(state)), 'the panel has a target')
  local holder = assert(service:begin(owner, { target = target }), 'another session holds the panel')
  enterBend(state, '45')
  expect.equal(state.panel:curve(), 0, 'the refused commit leaves the panel flat')
  expect.equal(find(state, 'bend/heading/value').props.value, '0.0', 'the entry reads the panel again')
  expect.equal(find(state, 'axis/heading/value').props.value, '0.0', 'and so does the axis entry')
  holder:cancel 'user'
  enterBend(state, '45')
  expect.near(degrees(state), 45, 0.5, 'a commit with the panel free bends it')
  expect.equal(find(state, 'bend/heading/value').props.value, '45.0', 'and the entry shows it')
  state.fixture:close()
end)

return test
