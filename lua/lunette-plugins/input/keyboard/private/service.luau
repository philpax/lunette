-- Creates owner-scoped keyboards, and releases each one's panel, input source, and listener together.
local plugin = require '@lunette-plugin'
local focus = require '@lunette-contracts/focus'
local frame = require '@lunette-contracts/frame'
local inspection = require '@lunette-contracts/inspection'
local keyboard = require '@lunette-contracts/keyboard'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local protected = require '@lunette-plugins/diagnostics/protected-call'
local ui = require '@lunette-plugins/ui/react'
local config = require '../config'
local boards = require './board'
local keymaps = require './keymaps'
local kinds = require './kinds'
local rows = require './rows'
local view = require './view'

type Record = {
  owner: keyboard.Owner,
  board: boards.Board,
  shape: ui.WritableStore<view.Shape>,
  handle: keyboard.Keyboard,
}

local function build(context: plugin.Context, settings: config.Settings): keyboard.Service
  local focusService: focus.Service = context:require(focus.capability)
  local host = context:require(uiHost.capability)
  local components = context:require(uiComponents.capability)
  local constructors = kinds.register(host, context)
  local arrangements = rows.arrangements(settings.arrangements)
  -- The arrangement every keyboard shows, and the layer a new keyboard starts at, which the keyboard saves as they
  -- change.
  local chosen = 1
  for index, arrangement in arrangements do
    if arrangement.name == settings.arrangement then
      chosen = index
    end
  end
  local startLayer = settings.layer
  local records: { [keyboard.Keyboard]: Record } = {}
  local keymap = keymaps.start(context, settings.keymaps, settings.keymap)

  local function shapeOf(index: number): view.Shape
    local columns, lines = boards.extentOf(arrangements[index])
    return {
      arrangement = arrangements[index].name,
      keymap = keymap:current(),
      columns = columns,
      rows = lines,
    }
  end

  -- Sets the named keymap on every seat, after releasing what each keyboard holds under the previous one.
  local function chooseKeymap(name: string): ()
    if name == keymap:current() then
      return
    end
    for _, record in records do
      if not record.handle.dead then
        record.board:clear()
      end
    end
    if not keymap:choose(name) then
      return
    end
    context:save { keymap = name }
    for _, record in records do
      if not record.handle.dead then
        record.shape:set(shapeOf(chosen))
      end
    end
  end

  local function layered(layer: string): ()
    startLayer = layer
    context:save { layer = layer }
  end

  local names: { string } = {}
  for index, arrangement in arrangements do
    names[index] = arrangement.name
  end

  -- Shows the named arrangement on every keyboard, at its base layer.
  local function arrange(name: string): ()
    local index = table.find(names, name)
    if not index or index == chosen then
      return
    end
    chosen = index
    startLayer = nil
    context:save { arrangement = arrangements[chosen].name, layer = 'base' }
    for _, record in records do
      if not record.handle.dead then
        record.board:arrange(arrangements[chosen])
        record.shape:set(shapeOf(chosen))
      end
    end
  end
  context:require(frame.capability):onUpdate(context, {
    phase = 'scene',
    -- Before the UI host commits the frame's changes, at order -100.
    order = -200,
    run = function(_dt: number): ()
      for handle, record in records do
        if handle.visible then
          record.board:follow()
        end
      end
    end,
  })

  -- Builds a keyboard and the function that releases it. Each disposer is pushed as its resource is acquired, so a
  -- failed construction and a destroy release the same list.
  local function create(
    owner: keyboard.Owner,
    name: string,
    onHide: (() -> ())?,
    dispose: () -> ()
  ): (keyboard.Keyboard, () -> ())
    local state = { dead = false, visible = false }
    local disposers: { () -> () } = {}
    local function release(failures: { string }): ()
      state.dead, state.visible = true, false
      for index = #disposers, 1, -1 do
        local ok, failure = pcall(disposers[index])
        if not ok then
          failures[#failures + 1] = tostring(failure)
        end
      end
      table.clear(disposers)
      if #failures > 0 then
        error(table.concat(failures, '\n'), 0)
      end
    end
    local function hide(): ()
      if onHide and not state.dead then
        protected.call(`keyboard hide ({plugin.ownerLabel(owner)})`, onHide)
      end
    end
    local handle: keyboard.Keyboard
    local ok, failure = pcall(function(): ()
      local source = focusService:newSource(context)
      table.insert(disposers, function(): ()
        source:destroy()
      end)
      local keys = ui.store({} :: { view.ShownKey })
      local shape = ui.store(shapeOf(chosen))
      local board = boards.new {
        layout = arrangements[chosen],
        layer = startLayer,
        layered = layered,
        modifierKeys = settings.modifierKeys,
        locks = settings.locks,
        source = source,
        hide = hide,
        changed = function(shown: { view.ShownKey }): ()
          if not state.dead then
            keys:set(shown)
          end
        end,
      }
      keys:set(board:shown())
      local panel = host:newPanel(context, {
        name = name,
        workspaceExcluded = true,
        openReason = 'restore',
        size = 'content',
        visible = false,
        inputMethod = true,
      })
      table.insert(disposers, function(): ()
        panel:destroy()
      end)
      ui.mount(
        panel,
        view.Keyboard {
          keys = keys,
          kinds = constructors,
          shape = shape,
          arrangements = names,
          arrange = function(name: string): ()
            if not state.dead then
              arrange(name)
            end
          end,
          keymaps = keymap.names,
          chooseKeymap = function(name: string): ()
            if not state.dead then
              chooseKeymap(name)
            end
          end,
          keyUnit = settings.keyUnit,
          gap = settings.gap,
          legendSize = settings.legendSize,
          press = function(entry: view.ShownKey): ()
            if not state.dead and state.visible then
              board:press(entry.place.id, entry.place.source)
            end
          end,
          release = function(entry: view.ShownKey): ()
            if not state.dead then
              board:release(entry.place.id)
            end
          end,
          close = hide,
        },
        { components = components, owner = context }
      )
      -- Modifiers pressed for one receiver do not carry into the next, whose keymap the legends then follow.
      local changed = focusService:onChanged(context, {
        run = function(_change: focus.Change): ()
          if not state.dead then
            board:clear()
          end
        end,
      })
      table.insert(disposers, function(): ()
        changed:dispose()
      end)
      local fields = state :: any
      fields.panel = panel
      fields.setVisible = function(_self: keyboard.Keyboard, visible: boolean): ()
        if state.dead or state.visible == visible then
          return
        end
        state.visible = visible
        panel:setVisible(visible)
        if not visible then
          board:clear()
        end
      end
      fields.destroy = function(_self: keyboard.Keyboard): boolean
        if state.dead then
          return false
        end
        dispose()
        return true
      end
      handle = fields
      records[handle] = { owner = owner, board = board, shape = shape, handle = handle }
      table.insert(disposers, function(): ()
        records[handle] = nil
      end)
    end)
    if not ok then
      release { tostring(failure) }
    end
    return handle, function(): ()
      if not state.dead then
        release {}
      end
    end
  end

  return {
    inspect = function(_self: keyboard.Service): inspection.Snapshot
      local result: { inspection.Registration } = {}
      for handle, record in records do
        local width, height = handle.panel:size()
        result[#result + 1] = inspection.registration(
          'keyboard',
          'keyboard.new',
          record.owner,
          handle.panel.name,
          context:owns(record.owner) and not handle.dead,
          {
            width = width,
            height = height,
            visible = handle.visible,
            arrangement = arrangements[chosen].name,
            keymap = keymap:current(),
            layer = record.board:layer(),
          }
        )
      end
      return inspection.snapshot(result, nil, {})
    end,
    new = function(_self: keyboard.Service, owner: keyboard.Owner, options: keyboard.Options?): keyboard.Keyboard
      local given: keyboard.Options = options or {}
      local onHide, name = given.onHide, given.name or 'keyboard'
      if onHide ~= nil and type(onHide) ~= 'function' then
        error('keyboard: onHide is a function', 2)
      end
      if type(name) ~= 'string' or name == '' then
        error('keyboard: the name is a non-empty string', 2)
      end
      local effect: plugin.Effect? = nil
      local created, acquired = context:resource(owner, function(): (keyboard.Keyboard, () -> ())
        return create(owner, name, onHide, function(): ()
          local held = effect
          effect = nil
          if held then
            held:dispose()
          end
        end)
      end)
      effect = acquired
      return created
    end,
  }
end

return build
