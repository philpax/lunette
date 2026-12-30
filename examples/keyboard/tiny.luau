-- A provider that implements the keyboard contract itself: a UI host panel with three standard buttons.
local plugin = require '@lunette-plugin'
local focusContract = require '@lunette-contracts/focus'
local inspection = require '@lunette-contracts/inspection'
local keyboard = require '@lunette-contracts/keyboard'
local keys = require '@lunette-contracts/keys'
local uiComponents = require '@lunette-contracts/ui-components'
local uiHost = require '@lunette-contracts/ui-host'
local ui = require '@lunette-plugins/ui/react'

export type Config = {}
export type Settings = {}

local KEYS = {
  { label = 'y', code = keys.CODES.y },
  { label = 'n', code = keys.CODES.n },
  { label = 'enter', code = keys.CODES.enter },
}

return plugin.provider<<Config, Settings, keyboard.Service>> {
  name = 'tiny-keyboard',
  requires = { focusContract.capability, uiHost.capability, uiComponents.capability },
  capability = keyboard.capability,
  build = function(context: plugin.Context, _settings: Settings): keyboard.Service
    local focus: focusContract.Service = context:require(focusContract.capability)
    local host = context:require(uiHost.capability)
    local components = context:require(uiComponents.capability)
    local boards: { [keyboard.Keyboard]: keyboard.Owner } = {}

    local function create(options: keyboard.Options, dispose: () -> ()): (keyboard.Keyboard, () -> ())
      local source = focus:newSource(context)
      local made, panel = pcall(host.newPanel, host, context, {
        name = options.name or 'tiny-keyboard',
        workspaceExcluded = true,
        openReason = 'restore',
        size = 'content',
        visible = false,
        -- Typing neither closes a popup whose field has the focus nor waits for a dialog.
        inputMethod = true,
      })
      if not made then
        source:destroy()
        error(panel, 0)
      end
      local state = { dead = false, visible = false, panel = panel }
      local fields = state :: any
      fields.setVisible = function(_self: keyboard.Keyboard, visible: boolean): ()
        if not state.dead and state.visible ~= visible then
          state.visible = visible
          panel:setVisible(visible)
          if not visible then
            source:reset()
          end
        end
      end
      fields.destroy = function(_self: keyboard.Keyboard): boolean
        if state.dead then
          return false
        end
        dispose()
        return true
      end
      local Board = ui.component('TinyKeyboard', function(): ui.Child
        local c = ui.useComponents()
        return c.Panel {
          title = 'Keyboard',
          onClose = options.onHide,
          c.Body {
            key = 'body',
            c.Row {
              key = 'keys',
              gap = 'sm',
              ui.map(KEYS, function(entry: { label: string, code: number }): ui.Child
                return c.Button {
                  key = entry.label,
                  label = entry.label,
                  onActivate = function(): ()
                    source:key { code = entry.code, modifiers = {}, isRepeat = false }
                  end,
                }
              end),
            },
          },
        }
      end)
      ui.mount(panel, Board {}, { components = components, owner = context })
      return fields,
        function(): ()
          state.dead, state.visible = true, false
          boards[fields] = nil
          panel:destroy()
          source:destroy()
        end
    end

    return {
      inspect = function(_self: keyboard.Service): inspection.Snapshot
        local registrations: { inspection.Registration } = {}
        for board, owner in boards do
          registrations[#registrations + 1] =
            inspection.registration('keyboard', 'tiny-keyboard', owner, board.panel.name, not board.dead)
        end
        return inspection.snapshot(registrations)
      end,
      new = function(_self: keyboard.Service, owner: keyboard.Owner, options: keyboard.Options?): keyboard.Keyboard
        local effect: plugin.Effect? = nil
        local board, acquired = context:resource(owner, function(): (keyboard.Keyboard, () -> ())
          return create(options or {}, function(): ()
            if effect then
              effect:dispose()
            end
          end)
        end)
        effect = acquired
        boards[board] = owner
        return board
      end,
    }
  end,
}
