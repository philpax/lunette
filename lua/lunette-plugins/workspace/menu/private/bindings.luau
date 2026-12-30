-- Registers workspace key chords and routes the mouse wheel over empty space.

local plugin = require '@lunette-plugin'
local bindings = require '@lunette-contracts/bindings'
local frame = require '@lunette-contracts/frame'
local interaction = require '@lunette-contracts/interaction'
local selection = require '@lunette-contracts/selection'
local workspaces = require '@lunette-contracts/workspaces'

local workspaceBindings = {}

export type Hooks = {
  read service: workspaces.Service,
  read frames: frame.Service,
  read interaction: interaction.Service,
  read selection: () -> selection.Service?,
  read ordered: () -> { read [number]: workspaces.Workspace },
  read reorderActive: (number) -> (),
  read nameActive: () -> (),
}

local DIGITS: { KeyCode } = { '1', '2', '3', '4', '5', '6', '7', '8', '9' }
local PAGES: { KeyCode } = { 'pageup', 'pagedown' }
local WHEEL_INTERVAL = 0.15

function workspaceBindings.install(context: plugin.Context, hooks: Hooks): ()
  local service = hooks.service
  local function pointed(): workspaces.PanelList?
    local under = hooks.interaction:under('mouse', true)
    return if under then workspaces.together(service, hooks.selection(), under.panel) else nil
  end

  -- Goes to a new workspace at the end of the list, or sends the panels to one. An active workspace that is new itself
  -- stays, because leaving it would only replace it.
  local function past(targets: workspaces.PanelList?): ()
    if targets then
      service:assignToNew(targets)
    elseif service:active().name ~= nil or #service:members(service:active().id) > 0 then
      service:create()
    end
  end

  local function step(direction: number, send: boolean): ()
    local targets = if send then pointed() else nil
    if send and not targets then
      return
    end
    local ordered, active = hooks.ordered(), service:active()
    for index, workspace in ordered do
      if workspace.id == active.id then
        local nextWorkspace = ordered[index + direction]
        if nextWorkspace then
          if targets then
            service:assignMany(targets, nextWorkspace.id)
          else
            service:activate(nextWorkspace.id)
          end
        elseif direction == 1 then
          past(targets)
        end
        return
      end
    end
  end

  local function byDigit(press: bindings.Press, send: boolean): ()
    local index = table.find(DIGITS, press.key)
    local targets = if send then pointed() else nil
    if not index or (send and not targets) then
      return
    end
    local workspace = hooks.ordered()[index]
    if not workspace then
      past(targets)
    elseif targets then
      service:assignMany(targets, workspace.id)
    else
      service:activate(workspace.id)
    end
  end

  local function several(): boolean
    return #hooks.ordered() > 1
  end
  local function sendable(): boolean
    local under = hooks.interaction:under 'mouse'
    return under ~= nil and service:canAssign(under.panel)
  end

  local specs: { bindings.Spec } = {
    {
      name = 'switch-by-position',
      title = 'Switch workspace',
      description = 'Switches to one of the first nine workspaces in the list. A number past its end creates a '
        .. 'workspace there.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+1 to Super+9',
        inputs = { { kind = 'key', controls = DIGITS, modifiers = { 'lunette' } } },
      },
      run = function(press: bindings.Press): ()
        byDigit(press, false)
      end,
    },
    {
      name = 'switch-adjacent',
      title = 'Switch workspace',
      description = 'Switches to the previous or next workspace in the list.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+Page Up or Super+Page Down',
        inputs = { { kind = 'key', controls = PAGES, modifiers = { 'lunette' } } },
      },
      run = function(press: bindings.Press): ()
        step(if press.key == 'pageup' then -1 else 1, false)
      end,
    },
    -- A mouse grab leaves the key chords of its own context to the broker and consumes every other key, so switching
    -- with a held panel needs bindings there.
    {
      name = 'carry-by-position',
      title = 'Take to workspace',
      description = 'Switches to one of the first nine workspaces in the list and takes the held panels along. A '
        .. 'number past its end creates a workspace there.',
      context = 'grab',
      keyboardMouse = {
        label = 'Super+1 to Super+9',
        inputs = { { kind = 'key', controls = DIGITS, modifiers = { 'lunette' } } },
      },
      run = function(press: bindings.Press): ()
        byDigit(press, false)
      end,
    },
    {
      name = 'carry-adjacent',
      title = 'Take to workspace',
      description = 'Switches to the previous or next workspace in the list and takes the held panels along.',
      context = 'grab',
      keyboardMouse = {
        label = 'Super+Page Up or Super+Page Down',
        inputs = { { kind = 'key', controls = PAGES, modifiers = { 'lunette' } } },
      },
      run = function(press: bindings.Press): ()
        step(if press.key == 'pageup' then -1 else 1, false)
      end,
    },
    {
      name = 'send-by-position',
      title = 'Send to workspace',
      offered = sendable,
      description = 'Sends the panel under the cursor or its selected group without switching workspaces. A number '
        .. 'past the end of the list creates a workspace for them.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = {
        label = 'Super+Ctrl+1 to Super+Ctrl+9',
        inputs = { { kind = 'key', controls = DIGITS, modifiers = { 'lunette', 'control' } } },
      },
      run = function(press: bindings.Press): ()
        byDigit(press, true)
      end,
    },
    {
      name = 'send-adjacent',
      title = 'Send to workspace',
      offered = sendable,
      description = 'Sends the panel under the cursor or its selected group without switching workspaces.',
      context = 'always',
      subject = 'panel',
      keyboardMouse = {
        label = 'Super+Ctrl+Page Up or Super+Ctrl+Page Down',
        inputs = { { kind = 'key', controls = PAGES, modifiers = { 'lunette', 'control' } } },
      },
      run = function(press: bindings.Press): ()
        step(if press.key == 'pageup' then -1 else 1, true)
      end,
    },
    {
      name = 'reorder',
      title = 'Reorder workspace',
      offered = several,
      description = 'Moves the active workspace one position earlier or later in the list.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+Shift+Page Up or Super+Shift+Page Down',
        inputs = { { kind = 'key', controls = PAGES, modifiers = { 'lunette', 'shift' } } },
      },
      run = function(press: bindings.Press): ()
        hooks.reorderActive(if press.key == 'pageup' then -1 else 1)
      end,
    },
    {
      name = 'name',
      title = 'Name workspace',
      -- A name is what keeps an unnamed workspace.
      offered = function(): boolean
        return service:active().name == nil
      end,
      description = 'Opens the name field for the active workspace.',
      context = 'always',
      keyboardMouse = {
        inputs = { { kind = 'key', controls = { 'n' }, modifiers = { 'lunette' } } },
      },
      run = function(_press: bindings.Press): ()
        hooks.nameActive()
      end,
    },
    {
      name = 'switch-wheel',
      title = 'Switch workspace',
      description = 'Switches to the previous or next workspace when a wheel gesture starts over empty space.',
      context = 'always',
      keyboardMouse = {
        label = 'Super+wheel over empty space',
        inputs = { { kind = 'mouse', controls = { 'wheel' }, modifiers = { 'lunette' }, surfaces = { 'empty' } } },
      },
    },
  }

  context:child(plugin.consumer<<{}, {}>>({
    name = 'desktop/workspace-menu/bindings',
    requires = { bindings.capability, frame.capability },
    init = function(child: plugin.Context, _settings: {}): ()
      local broker = child:require(bindings.capability)
      local modifier = broker:list().modifier
      local wheel: bindings.Registration? = nil
      for _, spec in specs do
        -- Ctrl cannot distinguish send from switch when it is itself the lunette modifier.
        if modifier == 'control' and (spec.name == 'send-by-position' or spec.name == 'send-adjacent') then
          continue
        end
        local registration = broker:register(child, spec)
        if spec.name == 'switch-wheel' then
          wheel = registration
        end
      end
      local wheelBinding = assert(wheel)
      local time, lastWheel, lastSwitch = 0, -math.huge, -math.huge
      local source: frame.InputSource? = nil
      local beganOverEmpty = false
      hooks.frames:onUpdate(child, {
        phase = 'input',
        run = function(dt: number): ()
          time += dt
        end,
      })
      hooks.frames:onMouse(child, {
        -- The broker sees the gesture before the pointer accumulates its scroll for the next update.
        order = -1,
        run = function(event: frame.HostMouseEvent): boolean?
          if event.kind ~= 'wheel' or event.dy == 0 then
            return nil
          end
          local overPanel = hooks.interaction:under 'mouse' ~= nil
          local pointer = hooks.interaction:pointerOf 'mouse'
          local busy = (pointer ~= nil and pointer.session ~= nil) or broker:entered('payload', 'keyboardMouse')
          local modifiers = broker:modifiers()
          local eligible = not busy and modifiers[modifier] == true and wheelBinding:applies 'keyboardMouse'
          for name, down in modifiers do
            if down and name ~= modifier then
              eligible = false
              break
            end
          end
          if event.source ~= source or time - lastWheel >= WHEEL_INTERVAL then
            beganOverEmpty = eligible and not overPanel
          end
          lastWheel, source = time, event.source
          if not eligible or overPanel or not beganOverEmpty then
            return nil
          end
          if time - lastSwitch >= WHEEL_INTERVAL then
            lastSwitch = time
            step(if event.dy > 0 then -1 else 1, false)
          end
          return true
        end,
      })
    end,
  }).definition)
end

return workspaceBindings
