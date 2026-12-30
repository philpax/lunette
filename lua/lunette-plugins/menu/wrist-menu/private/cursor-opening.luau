-- Where and when the mouse and the keyboard open the wrist menu's list, for a user without a wrist to look at: a
-- secondary click on empty space brings it to the cursor, the menu binding brings it in front of the user, and a primary
-- click on empty space puts a list that was brought so away.
local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local registrations = require '@lunette-plugins/input/binding-registrations'
local summoning = require '@lunette-plugins/menu/summoning'

local cursorOpening = {}

-- Where the cursor was at a click, in runtime space.
export type Click = {
  read head: vector,
  read point: vector,
}

export type Handlers = {
  read open: (Click) -> (),
  read dismiss: () -> (),
  read summon: () -> (),
}

-- LÖVR's number for the secondary button.
local SECONDARY = 2
-- The mouse motion within which a press and its release are a click and not a drag. In the window, where a drag turns the
-- simulator's head, a unit is a pixel. A captured mouse reports counts, many to the millimetre, and a drag over empty
-- space does nothing there, so a hand that slips during the click still clicks.
local CLICK_TRAVEL: { [frame.InputSource]: number } = { window = 8, capture = 80 }
local function specs(summon: () -> ()): { bindings.Spec }
  return {
    {
      name = 'open-at-cursor',
      title = 'Open the menu',
      description = "Opens the wrist menu's list at the mouse cursor.",
      context = 'always',
      keyboardMouse = {
        label = 'Secondary click on empty space',
        inputs = { { kind = 'mouse', controls = { 'secondary' }, gestures = { 'tap' }, surfaces = { 'empty' } } },
      },
    },
    {
      name = 'summon',
      title = 'Open the menu',
      description = "Opens the wrist menu's list in front of the user with keyboard focus on its first action, and "
        .. 'closes it while it has keyboard focus.',
      context = 'always',
      keyboardMouse = { inputs = { { kind = 'key', controls = { 'm' }, modifiers = { 'lunette' } } } },
      run = function(_press: bindings.Press): ()
        summon()
      end,
    },
  }
end

-- Registers the bindings and calls the handlers for the mouse's clicks on empty space. `open` runs at the release, in
-- the scene phase before the handlers of a later order.
function cursorOpening.watch(
  context: plugin.Context,
  interactionService: interaction.Service,
  frameService: frame.Service,
  handlers: Handlers
): ()
  -- The secondary press that may yet be a click, and the mouse's travel since the button went down.
  local pressed: Click? = nil
  local released = false
  local source: frame.InputSource = 'window'
  local travel, farthest = vector.zero, 0
  local depth = summoning.depth()

  local bound = registrations.connect(context, 'desktop/menu/bindings', specs(handlers.summon))

  -- A release can arrive before the update that finds the press over empty space, so both wait for the scene phase.
  frameService:onMouse(context, {
    run = function(event: frame.HostMouseEvent): ()
      if event.kind == 'press' and event.button == SECONDARY then
        pressed, released, source, travel, farthest = nil, false, event.source, vector.zero, 0
      elseif event.kind == 'release' and event.button == SECONDARY then
        released = true
      elseif event.kind == 'move' and not released then
        travel += vector.create(event.dx, event.dy, 0)
        farthest = math.max(farthest, vector.magnitude(travel))
      elseif event.kind == 'wheel' and interactionService:under 'mouse' == nil then
        depth.moved()
      end
    end,
  })

  interactionService:onEdge(context, {
    run = function(_pointer: interaction.Pointer, _input: interaction.Input, _edge: interaction.Edge): () end,
    miss = function(pointer: interaction.Pointer, input: interaction.Input, missed: interaction.Miss): ()
      -- With a modifier the click is a gesture of its own.
      local modifiers = bound:modifiers()
      if pointer.kind ~= 'mouse' or (modifiers ~= nil and next(modifiers) ~= nil) then
        return
      end
      if missed.secondary and bound:applies('open-at-cursor', 'keyboardMouse') then
        pressed = { head = input.origin, point = input.origin + input.direction * depth.at(input.depth) }
      elseif missed.primary then
        handlers.dismiss()
      end
    end,
  })

  frameService:onUpdate(context, {
    phase = 'scene',
    run = function(_dt: number): ()
      local under = interactionService:under 'mouse'
      depth.over(if under then under.panel else nil)
      local click = pressed
      if click and released then
        pressed = nil
        if farthest < CLICK_TRAVEL[source] then
          handlers.open(click)
        end
      end
    end,
  })
end

return cursorOpening
