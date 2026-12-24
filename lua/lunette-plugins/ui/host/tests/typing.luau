-- Covers which input methods make a text field ask for the virtual keyboard.
local testing = require '@testing'
local fixture = require '@testing/ui-host'
local focus = require '@lunette-contracts/focus'
local keys = require '@lunette-contracts/keys'
local vocabulary = require '@lunette-contracts/vocabulary'
local expect = testing.expect
local test = testing.suite()

type Fixture = {
  state: fixture.State,
  service: focus.Service,
  -- The virtual keyboard's keys, and the physical keyboard's.
  virtual: focus.Source,
  physical: focus.PhysicalSource,
  -- Whether the focused target wants the virtual keyboard, as the latest focus change says.
  wants: boolean,
}

local function boot(): Fixture
  local state = fixture.boot { width = 0.3, height = 0.3, standard = true }
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.Button { key = 'button', label = 'Button' },
        c.TextField { key = 'first', value = 'first', onChange = function(): () end },
        c.TextField { key = 'second', value = 'second', onChange = function(): () end },
      },
    }
  )
  local observed = assert(state.fixture.session):observe(focus.capability)
  local service, owner = assert(observed.service), assert(observed.context)
  local f: Fixture = {
    state = state,
    service = service,
    virtual = service:newSource(owner),
    physical = service:newPhysicalSource(owner, {
      modifiers = function(): { number }
        return {}
      end,
    }),
    wants = false,
  }
  service:onChanged(owner, {
    run = function(change: focus.Change): ()
      f.wants = change.wantsKeyboard
    end,
  })
  return f
end

local function press(f: Fixture, kind: vocabulary.InteractorKind, path: string): ()
  local pointer = fixture.pointer()
  pointer.kind = kind
  local surface: any = assert(f.state.panel:surface())
  local bounds = assert(f.state.panel:find(path), path):panelBounds()
  local x, y = bounds.x + bounds.width / 2, bounds.y + bounds.height / 2
  for _, event in { 'enter', 'press', 'release', 'leave' } do
    surface:onPointer {
      kind = event,
      button = if event == 'press' or event == 'release' then 'left' else nil,
      pointer = pointer,
      x = x,
      y = y,
      inside = true,
      captured = event == 'release',
    }
  end
end

local function focused(f: Fixture, path: string): boolean
  return assert(f.state.panel:find(path), path).state.focused == true
    and f.service:focusedSurface() == f.state.panel:surface()
end

test('a controller and a hand ask for the virtual keyboard, and the mouse does not', function()
  for kind, wanted in { controller = true, hand = true, mouse = false } :: { [vocabulary.InteractorKind]: boolean } do
    local f = boot()
    press(f, kind, 'body/first')
    expect.truthy(focused(f, 'body/first'), `the {kind} focuses the field`)
    expect.equal(f.wants, wanted, `the {kind}`)
    f.state.fixture:close()
  end
end)

test('a fingertip asks for the virtual keyboard after the mouse was used', function()
  local f = boot()
  press(f, 'mouse', 'body/second')
  local node = assert(f.state.panel:find 'body/first')
  local skeleton: { { number } } = {}
  for joint = 1, 26 do
    skeleton[joint] = { 0, 0, 0, 0.005, 1, 0, 0, 0 }
  end
  local headset = lovr.headset :: any
  headset.getSkeleton = function(device: string): { { number } }?
    return if device == 'hand/right' then skeleton else nil
  end
  f.state.fixture:tracked('right', true)
  for _, depth in { 0.06, 0.02, 0.008, -0.003, -0.005, 0.004 } do
    local x, y, z = node:pose():mul(0, 0, 0.003 + depth)
    f.state.fixture.native.events.pokePoses['hand/right/poke'] = vector.create(x, y, z)
    f.state.fixture:step()
  end
  headset.getSkeleton = nil
  expect.truthy(focused(f, 'body/first'), 'the fingertip focuses the field')
  expect.truthy(f.wants, 'which asks for the keyboard')
  f.state.fixture:close()
end)

test('a field that has the virtual keyboard keeps it under the mouse, and another field does not take it', function()
  local f = boot()
  press(f, 'mouse', 'body/first')
  press(f, 'controller', 'body/first')
  expect.truthy(f.wants, 'a controller asks for it in the field that the mouse focused')
  press(f, 'mouse', 'body/first')
  expect.truthy(f.wants, 'the mouse moves the caret without closing it')
  press(f, 'mouse', 'body/second')
  expect.truthy(focused(f, 'body/second'), 'the mouse focuses the other field')
  expect.falsy(f.wants, 'without it')
  press(f, 'controller', 'body/first')
  assert(f.service:focused()):blur()
  press(f, 'mouse', 'body/first')
  expect.truthy(focused(f, 'body/first'), 'the mouse focuses the field again')
  expect.falsy(f.wants, 'and a keyboard that was put away stays away')
  f.state.fixture:close()
end)

test('traversal and a focus request follow the input method that the user used last', function()
  local f = boot()
  local function tab(source: focus.SourceKind): ()
    local result = if source == 'virtual'
      then f.virtual:key { code = keys.CODES.tab }
      else f.physical:press { code = keys.CODES.tab, modifiers = {}, isRepeat = false }
    expect.equal(result.kind, 'consumed', `the {source} Tab`)
  end
  press(f, 'mouse', 'body/first')
  tab 'physical'
  expect.truthy(focused(f, 'body/second'), 'Tab moves on')
  expect.falsy(f.wants, 'a physical key asks for no virtual keyboard')
  press(f, 'mouse', 'body/first')
  tab 'virtual'
  expect.truthy(focused(f, 'body/second'), 'Tab moves on')
  expect.truthy(f.wants, 'a virtual key does')
  press(f, 'mouse', 'body/button/face')
  assert(f.state.panel:find 'body/first'):focus()
  expect.falsy(f.wants, 'nor does a field that a mouse click opens')
  press(f, 'controller', 'body/button/face')
  assert(f.state.panel:find 'body/second'):focus()
  expect.truthy(f.wants, 'but one that a controller opens does')
  press(f, 'mouse', 'body/button/face')
  expect.truthy(f.state.service:navigate 'previous')
  expect.truthy(f.wants, 'and so does one that a controller moves to')
  f.state.fixture:close()
end)

test('the physical keyboard types a space into a text field, and activates a button with it', function()
  local presses, value = 0, ''
  local state = fixture.boot { width = 0.3, height = 0.3, standard = true }
  assert(state.fixture.session):use(require('@lunette-plugins/input/physical-routing').definition, {})
  local c = assert(state.components)
  fixture.show(
    state,
    c.Panel {
      c.Body {
        key = 'body',
        c.Button {
          key = 'button',
          label = 'Button',
          onActivate = function(): ()
            presses += 1
          end,
        },
        c.TextField {
          key = 'field',
          value = '',
          onChange = function(text: string): ()
            value = text
          end,
        },
      },
    }
  )
  local function typeSpace(): ()
    lovr.keypressed('space', 0, false)
    lovr.textinput(' ', 32)
    lovr.keyreleased('space', 0)
    state.fixture:step(1 / 90)
  end
  assert(state.panel:find 'body/field'):focus()
  lovr.keypressed('a', 0, false)
  lovr.textinput('a', 97)
  lovr.keyreleased('a', 0)
  state.fixture:step(1 / 90)
  typeSpace()
  expect.equal(value, 'a ', 'the field gets the space')
  assert(state.panel:find 'body/button/face'):focus()
  typeSpace()
  expect.equal(presses, 1, 'the button activates')
  expect.equal(value, 'a ', 'and the field gets nothing more')
  state.fixture:close()
end)

test('leaving a field that the mouse focused ends its focus', function()
  local f = boot()
  press(f, 'mouse', 'body/first')
  assert(f.state.panel:find 'body/first'):blur()
  expect.equal(f.service:focused(), nil, 'the panel gives up the keys')
  f.state.fixture:close()
end)

return test
